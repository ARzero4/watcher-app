// Plays legal torrents for the app, and serves the film to the player as it downloads. It takes
// .torrent files from the sites the admin approved, and magnet links only by info hash, which the
// app sends only for torrents the admin approved on the service.
//
//   watcher-torrent <folder> <token> [approved,sites]
//
// Prints "port <n>" once listening on this device alone, and leaves when the app closes its
// input. Downloads go in <folder>, which is emptied each start: nothing is kept or left seeding.
use std::collections::HashMap;
use std::io::SeekFrom;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};

use librqbit::{
    AddTorrent, AddTorrentOptions, AddTorrentResponse, ManagedTorrent, Session, SessionOptions,
};
use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncSeekExt, AsyncWriteExt, BufReader};
use tokio::net::{TcpListener, TcpStream};

#[cfg(target_os = "android")]
mod android;

const VIDEO: [&str; 7] = ["mp4", "mkv", "webm", "mov", "avi", "m4v", "ogv"];
const CHUNK: usize = 256 * 1024;

const STARTING_SITES: [&str; 2] = ["archive.org", "download.blender.org"];

// A .torrent is taken only from an approved site or its own subdomains, over https.
fn approved(url: &str, sites: &[String]) -> bool {
    if let Some(rest) = url.strip_prefix("magnet:?xt=urn:btih:") {
        return magnet_ok(rest);
    }
    let Some(rest) = url.strip_prefix("https://") else {
        return false;
    };
    let Some((host, path)) = rest.split_once('/') else {
        return false;
    };
    if !path.split('?').next().unwrap_or("").ends_with(".torrent") || path.contains("..") {
        return false;
    }
    sites.iter().any(|site| {
        host == site || (host.ends_with(&format!(".{site}")) && host.len() > site.len() + 1)
    })
}

// An info hash, then only trackers.
fn magnet_ok(rest: &str) -> bool {
    let mut parts = rest.split('&');
    let hash = parts.next().unwrap_or("");
    hash.len() == 40
        && hash.bytes().all(|b| b.is_ascii_hexdigit())
        && parts.all(|p| p.starts_with("tr=") && p.len() < 400)
}

fn hex(c: u8) -> Option<u8> {
    (c as char).to_digit(16).map(|d| d as u8)
}

fn decode(text: &str) -> String {
    let b = text.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'%' && i + 2 < b.len() {
            if let (Some(a), Some(c)) = (hex(b[i + 1]), hex(b[i + 2])) {
                out.push(a * 16 + c);
                i += 3;
                continue;
            }
        }
        out.push(if b[i] == b'+' { b' ' } else { b[i] });
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

fn query(path: &str) -> HashMap<String, String> {
    path.split_once('?')
        .map(|(_, q)| q)
        .unwrap_or("")
        .split('&')
        .filter_map(|pair| pair.split_once('='))
        .map(|(k, v)| (k.to_string(), decode(v)))
        .collect()
}

// The biggest video in a torrent is the film.
fn film_in<'a>(files: impl Iterator<Item = (&'a str, u64)>) -> Option<usize> {
    files
        .enumerate()
        .filter(|(_, (name, _))| {
            let lower = name.to_lowercase();
            VIDEO.iter().any(|e| lower.ends_with(&format!(".{e}")))
        })
        .max_by_key(|(_, (_, len))| *len)
        .map(|(i, _)| i)
}

struct Open {
    session: Arc<Session>,
    sites: Vec<String>,
    token: String,
    port: u16,
    playing: Mutex<HashMap<usize, (Arc<ManagedTorrent>, usize)>>,
}

impl Open {
    async fn add(&self, src: &str, wanted: Option<usize>) -> anyhow::Result<String> {
        #[cfg(target_os = "android")]
        let source = if src.starts_with("https://") {
            AddTorrent::from_bytes(android::fetch(src).await?)
        } else {
            AddTorrent::from_url(src.to_string())
        };
        #[cfg(not(target_os = "android"))]
        let source = AddTorrent::from_url(src.to_string());
        let listed = self
            .session
            .add_torrent(
                source,
                Some(AddTorrentOptions { list_only: true, ..Default::default() }),
            )
            .await?;
        let AddTorrentResponse::ListOnly(list) = listed else {
            anyhow::bail!("Unexpected answer");
        };
        let mut names = Vec::new();
        for details in list.info.iter_file_details() {
            names.push((details.filename.to_string(), details.len));
        }
        // The file the add-on named, if there is one, else the biggest video.
        let file = wanted
            .filter(|i| *i < names.len())
            .or_else(|| film_in(names.iter().map(|(n, l)| (n.as_str(), *l))))
            .ok_or_else(|| anyhow::anyhow!("This torrent has no film in it"))?;
        let added = self
            .session
            .add_torrent(
                AddTorrent::from_bytes(list.torrent_bytes),
                Some(AddTorrentOptions {
                    only_files: Some(vec![file]),
                    overwrite: true,
                    ..Default::default()
                }),
            )
            .await?;
        let handle = added.into_handle().ok_or_else(|| anyhow::anyhow!("Not added"))?;
        handle.wait_until_initialized().await?;
        let id = handle.id();
        self.playing.lock().unwrap().insert(id, (handle, file));
        Ok(format!(
            "http://127.0.0.1:{}/film/{id}?token={}",
            self.port, self.token
        ))
    }

    async fn serve(&self, id: usize, range: Option<u64>, out: &mut TcpStream) -> anyhow::Result<()> {
        let found = self.playing.lock().unwrap().get(&id).cloned();
        let Some((handle, file)) = found else {
            return reply(out, "404 Not Found", "text/plain", "Not found").await;
        };
        let mut stream = handle.stream(file).await?;
        let total = stream.len();
        let start = range.unwrap_or(0).min(total);
        stream.seek(SeekFrom::Start(start)).await?;
        let head = if range.is_some() {
            format!(
                "HTTP/1.1 206 Partial Content\r\nContent-Type: video/mp4\r\nAccept-Ranges: bytes\r\nContent-Length: {}\r\nContent-Range: bytes {start}-{}/{total}\r\nConnection: close\r\n\r\n",
                total - start,
                total.saturating_sub(1)
            )
        } else {
            format!(
                "HTTP/1.1 200 OK\r\nContent-Type: video/mp4\r\nAccept-Ranges: bytes\r\nContent-Length: {total}\r\nConnection: close\r\n\r\n"
            )
        };
        out.write_all(head.as_bytes()).await?;
        let mut chunk = vec![0; CHUNK];
        loop {
            let n = stream.read(&mut chunk).await?;
            if n == 0 {
                return Ok(());
            }
            out.write_all(&chunk[..n]).await?;
        }
    }
}

async fn reply(out: &mut TcpStream, status: &str, kind: &str, body: &str) -> anyhow::Result<()> {
    let head = format!(
        "HTTP/1.1 {status}\r\nContent-Type: {kind}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
        body.len()
    );
    out.write_all(head.as_bytes()).await?;
    out.write_all(body.as_bytes()).await?;
    Ok(())
}

async fn handle(open: Arc<Open>, mut socket: TcpStream) -> anyhow::Result<()> {
    let (reader, _) = socket.split();
    let mut reader = BufReader::new(reader);
    let mut line = String::new();
    reader.read_line(&mut line).await?;
    let path = line.split_whitespace().nth(1).unwrap_or("/").to_string();
    let mut range = None;
    loop {
        let mut header = String::new();
        if reader.read_line(&mut header).await? == 0 || header.trim().is_empty() {
            break;
        }
        let lower = header.to_lowercase();
        if let Some(value) = lower.strip_prefix("range: bytes=") {
            range = value.trim().split('-').next().and_then(|n| n.parse::<u64>().ok());
        }
    }
    drop(reader);
    let asked = query(&path);
    if asked.get("token") != Some(&open.token) {
        return reply(&mut socket, "403 Forbidden", "text/plain", "Forbidden").await;
    }
    if path.starts_with("/open?") {
        let src = asked.get("src").map(String::as_str).unwrap_or("");
        if !approved(src, &open.sites) {
            return reply(&mut socket, "403 Forbidden", "text/plain", "Not an approved source").await;
        }
        let wanted = asked.get("file").and_then(|n| n.parse::<usize>().ok());
        return match open.add(src, wanted).await {
            Ok(url) => reply(&mut socket, "200 OK", "text/plain", &url).await,
            Err(_) => reply(&mut socket, "502 Bad Gateway", "text/plain", "It wouldn't open").await,
        };
    }
    let id = path
        .strip_prefix("/film/")
        .and_then(|rest| rest.split('?').next())
        .and_then(|n| n.parse::<usize>().ok());
    match id {
        Some(id) => open.serve(id, range, &mut socket).await,
        None => reply(&mut socket, "404 Not Found", "text/plain", "Not found").await,
    }
}

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    let mut args = std::env::args().skip(1);
    let (Some(folder), Some(token)) = (args.next(), args.next()) else {
        anyhow::bail!("usage: watcher-torrent <folder> <token> [approved,sites]");
    };
    let sites: Vec<String> = match args.next() {
        Some(list) => list
            .split(',')
            .map(|s| s.trim().to_lowercase())
            .filter(|s| !s.is_empty() && s.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'.' || b == b'-'))
            .collect(),
        None => STARTING_SITES.iter().map(|s| s.to_string()).collect(),
    };
    let folder = PathBuf::from(folder);
    let _ = std::fs::remove_dir_all(&folder);
    std::fs::create_dir_all(&folder)?;
    // Peers come from the torrent's own trackers, and the helper only ever connects out. With no
    // DHT, local discovery or listening port, nothing waits for connections from the network, so
    // the system firewall never asks about it, and nothing is kept between runs.
    let options = SessionOptions {
        dht: None,
        listen: None,
        disable_local_service_discovery: true,
        persistence: None,
        fastresume: false,
        client_name_and_version: Some(format!("Watcher {}", env!("CARGO_PKG_VERSION"))),
        ..Default::default()
    };
    let session = Session::new_with_opts(folder.clone(), options).await?;
    let listener = TcpListener::bind(("127.0.0.1", 0)).await?;
    let port = listener.local_addr()?.port();
    let open = Arc::new(Open { session, sites, token, port, playing: Mutex::new(HashMap::new()) });
    println!("port {port}");

    // Leaves with the app, taking the downloads with it.
    let gone = folder.clone();
    tokio::spawn(async move {
        let mut input = BufReader::new(tokio::io::stdin());
        let mut line = String::new();
        while matches!(input.read_line(&mut line).await, Ok(n) if n > 0) {
            line.clear();
        }
        let _ = std::fs::remove_dir_all(gone);
        std::process::exit(0);
    });

    loop {
        // A connection the player dropped mid-seek, or a moment with too many open files, fails
        // just that one connection; the helper carries on for the rest.
        let socket = match listener.accept().await {
            Ok((socket, _)) => socket,
            Err(_) => {
                tokio::time::sleep(std::time::Duration::from_millis(50)).await;
                continue;
            }
        };
        let open = open.clone();
        tokio::spawn(async move {
            let _ = handle(open, socket).await;
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_approved_torrents_are_taken() {
        let sites: Vec<String> = STARTING_SITES.iter().map(|s| s.to_string()).collect();
        let approved = |url: &str| approved(url, &sites);
        assert!(approved("https://archive.org/download/film/film_archive.torrent"));
        assert!(approved("https://ia800.us.archive.org/1/items/film/film_archive.torrent"));
        assert!(approved("https://download.blender.org/demo/movies/Sintel.torrent"));
        assert!(approved("magnet:?xt=urn:btih:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa&tr=udp%3A%2F%2Ft.example%3A80"));
        for refused in [
            "magnet:?xt=urn:btih:0000",
            "magnet:?xt=urn:btih:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa&xs=https://evil.example/x.torrent",
            "http://archive.org/download/film/film_archive.torrent",
            "https://evil.example/film.torrent",
            "https://archive.org.evil.example/film.torrent",
            "https://notarchive.org/film.torrent",
            "https://archive.org/download/film/film.mp4",
            "https://archive.org/../film.torrent",
            "https://.archive.org/film.torrent",
        ] {
            assert!(!approved(refused), "{refused}");
        }
        let own = vec!["example.org".to_string()];
        assert!(super::approved("https://example.org/films/a.torrent", &own));
        assert!(!super::approved("https://archive.org/download/a/a.torrent", &own));
    }

    #[test]
    fn the_biggest_video_is_the_film() {
        let files = [("poster.jpg", 900), ("short.mp4", 10), ("film.MKV", 500), ("notes.txt", 999)];
        assert_eq!(film_in(files.into_iter()), Some(2));
        assert_eq!(film_in([("notes.txt", 5)].into_iter()), None);
    }

    #[test]
    fn addresses_decode() {
        let asked = query("/open?src=https%3A%2F%2Farchive.org%2Fa.torrent&token=t");
        assert_eq!(asked["src"], "https://archive.org/a.torrent");
        assert_eq!(asked["token"], "t");
    }
}
