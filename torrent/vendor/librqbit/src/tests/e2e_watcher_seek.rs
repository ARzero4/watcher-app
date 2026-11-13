// Watcher: a seek while a peer is part way through a piece. The piece at the new playhead is asked
// for before the rest of the old one, so it arrives first (it used to wait for the old one).
use std::{io::SeekFrom, net::Ipv4Addr, num::NonZeroU32, time::Duration};

use anyhow::Context;
use tempfile::TempDir;
use tokio::{
    io::{AsyncReadExt, AsyncSeekExt},
    time::timeout,
};

use crate::{
    AddTorrent, AddTorrentOptions, CreateTorrentOptions, PeerConnectionOptions, Session,
    SessionOptions, create_torrent, limits::LimitsConfig, listen::ListenerOptions,
    spawn_utils::BlockingSpawner, tests::test_util::setup_test_logging,
};

use super::test_util::create_default_random_dir_with_torrents;

const MIB: usize = 1024 * 1024;

// Nothing but this device: no DHT, trackers or local discovery; only the seeder listens, on
// 127.0.0.1.
fn quiet(listen: bool, upload_bps: Option<u32>) -> SessionOptions {
    SessionOptions {
        dht: None,
        persistence: None,
        disable_trackers: true,
        disable_local_service_discovery: true,
        ratelimits: LimitsConfig {
            upload_bps: upload_bps.and_then(NonZeroU32::new),
            download_bps: None,
        },
        listen: listen.then(|| ListenerOptions {
            listen_addr: (Ipv4Addr::LOCALHOST, 0).into(),
            ..Default::default()
        }),
        ..Default::default()
    }
}

async fn seek_part_way_through_a_piece() -> anyhow::Result<()> {
    setup_test_logging();
    // 16 pieces of 1 MiB, sent at 300 kB/s (after a first 300 kB at once: the limiter's burst).
    let files = create_default_random_dir_with_torrents(1, 16 * MIB, Some("watcher_seek"));
    let torrent = create_torrent(
        files.path(),
        CreateTorrentOptions {
            name: None,
            piece_length: Some(MIB as u32),
            ..Default::default()
        },
        &BlockingSpawner::new(1),
    )
    .await?;
    let film = std::fs::read(files.path().join("0.data"))?;

    let seeder = Session::new_with_opts(files.path().into(), quiet(true, Some(300_000))).await?;
    timeout(
        Duration::from_secs(10),
        seeder
            .add_torrent(
                AddTorrent::from_bytes(torrent.as_bytes()?),
                Some(AddTorrentOptions {
                    output_folder: Some(files.path().to_str().unwrap().to_owned()),
                    overwrite: true,
                    ..Default::default()
                }),
            )
            .await?
            .into_handle()
            .unwrap()
            .wait_until_completed(),
    )
    .await??;
    let peer = seeder.listen_addr().context("the seeder listens")?;

    // A request window of 16 chunks (256 KiB), a quarter of a piece.
    let dir = TempDir::with_prefix("watcher_seek_client")?;
    let client = Session::new_with_opts(dir.path().into(), quiet(false, None)).await?;
    let handle = client
        .add_torrent(
            AddTorrent::from_bytes(torrent.as_bytes()?),
            Some(AddTorrentOptions {
                initial_peers: Some(vec![peer]),
                peer_opts: Some(PeerConnectionOptions {
                    max_request_window: Some(16),
                    ..Default::default()
                }),
                ..Default::default()
            }),
        )
        .await?
        .into_handle()
        .unwrap();
    handle.wait_until_initialized().await?;

    // Playing from the start: once piece 0 is arriving (the burst, then a quarter of a piece
    // asked for), about half of it is still to ask for when the player seeks to piece 10.
    let mut stream = handle.clone().stream(0).await?;
    timeout(Duration::from_secs(10), async {
        while handle
            .stats()
            .live
            .as_ref()
            .map_or(0, |l| l.snapshot.fetched_bytes)
            == 0
        {
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
    })
    .await
    .context("nothing arrived")?;
    let at = 10 * MIB;
    stream.seek(SeekFrom::Start(at as u64)).await?;
    let mut buf = vec![0u8; 4096];
    let n = timeout(Duration::from_secs(20), stream.read(&mut buf)).await??;
    assert!(n > 0);
    assert_eq!(buf[..n], film[at..at + n]);

    // Piece 10 is here before the rest of piece 0.
    assert!(
        !handle.file_range_ready(0, 0, MIB as u64)?,
        "piece 0 was finished before the piece at the new playhead was asked for"
    );

    drop(stream);
    client.stop().await;
    seeder.stop().await;
    Ok(())
}

#[tokio::test(flavor = "multi_thread")]
async fn watcher_a_seek_part_way_through_a_piece_is_served_before_the_rest_of_it()
-> anyhow::Result<()> {
    timeout(Duration::from_secs(40), seek_part_way_through_a_piece()).await?
}
