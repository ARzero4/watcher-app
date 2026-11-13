// Changed for Watcher (see torrent/Cargo.toml): the read-ahead can be set per torrent
// (set_stream_read_ahead) instead of a fixed 32 MiB; a file's first and last bytes can be asked
// for before the rest of any read-ahead (stream_edges_first), for the container's header and
// index; the pieces right at each playhead come first and are named (urgent_pieces), so a slow
// peer can lose them sooner; a span of a file (where a film resumes) can be asked for with the
// edges until a stream reads there (stream_span_first); file_range_ready tells whether a range
// of a file is here; and a count of changes to the pieces at the playheads (urgent_generation),
// with a notice, tells peers part way through a piece when to look at them again. A stream can
// read in the background (set_background: a download copying the file), with no pieces urgent and
// its read-ahead after every other stream's. A file whose edges or a span are wanted keeps the
// torrent's peers, and brings back those let go, as a stream of it does (wanted_file_ids).
use std::{
    collections::VecDeque,
    io::SeekFrom,
    sync::{
        Arc,
        atomic::{AtomicU64, AtomicUsize, Ordering},
    },
    task::{Poll, Waker},
    time::Instant,
};

use anyhow::Context;
use dashmap::DashMap;

use librqbit_core::lengths::{CurrentPiece, Lengths, ValidPieceIndex};
use tokio::{
    io::{AsyncRead, AsyncSeek},
    sync::{Notify, OwnedSemaphorePermit},
};
use tracing::{debug, trace};

use crate::{ManagedTorrent, file_info::FileInfo, storage::TorrentStorage};

use super::{ManagedTorrentHandle, TorrentMetadata};

type StreamId = usize;

// 32 mb lookahead by default.
const PER_STREAM_BUF_DEFAULT: u64 = 32 * 1024 * 1024;

// Watcher: the bytes just past a playhead that are fetched before anything else, and at least
// (at most) this many pieces of them.
const URGENT_BYTES: u64 = 2 * 1024 * 1024;
const URGENT_PIECES_MIN: u64 = 2;
const URGENT_PIECES_MAX: u64 = 8;

// Watcher: the pieces a span of the torrent covers, [start, end) in torrent bytes.
fn pieces_between(
    lengths: &Lengths,
    start: u64,
    end: u64,
) -> impl Iterator<Item = ValidPieceIndex> + use<'_> {
    let dpl = (lengths.default_piece_length() as u64).max(1);
    let start_id: u32 = (start / dpl).try_into().unwrap_or(u32::MAX);
    let end_id: u32 = if end <= start {
        start_id
    } else {
        end.div_ceil(dpl).try_into().unwrap_or(u32::MAX)
    };
    (start_id..end_id).filter_map(|i| lengths.validate_piece_index(i))
}

// Watcher: how many pieces from the playhead count as urgent.
fn urgent_piece_count(lengths: &Lengths) -> u64 {
    let dpl = (lengths.default_piece_length() as u64).max(1);
    URGENT_BYTES
        .div_ceil(dpl)
        .clamp(URGENT_PIECES_MIN, URGENT_PIECES_MAX)
}

// Watcher: a file whose first and last bytes are wanted early.
#[derive(Clone, Copy)]
struct Edges {
    file_abs_offset: u64,
    file_len: u64,
    bytes: u64,
}

impl Edges {
    fn pieces<'a>(&self, lengths: &'a Lengths) -> impl Iterator<Item = ValidPieceIndex> + use<'a> {
        let start = self.file_abs_offset;
        let end = start + self.file_len;
        let bytes = self.bytes.min(self.file_len);
        pieces_between(lengths, start, start + bytes)
            .chain(pieces_between(lengths, end - bytes, end))
    }
}

// Watcher: a span of a file, [start, end) in file bytes, wanted with its edges until a stream of
// the file reads in it: where a film resumes, fetched before the player has asked for it.
#[derive(Clone, Copy)]
struct Span {
    file_abs_offset: u64,
    start: u64,
    end: u64,
}

impl Span {
    fn pieces<'a>(&self, lengths: &'a Lengths) -> impl Iterator<Item = ValidPieceIndex> + use<'a> {
        pieces_between(
            lengths,
            self.file_abs_offset + self.start,
            self.file_abs_offset + self.end,
        )
    }
}

struct StreamState {
    file_id: usize,
    file_len: u64,
    file_abs_offset: u64,
    position: u64,
    waker: Option<Waker>,
    // Watcher: reads in the background (a download), not for a player waiting on it.
    background: bool,
}

impl StreamState {
    fn current_piece(&self, lengths: &Lengths) -> Option<CurrentPiece> {
        lengths.compute_current_piece(self.position, self.file_abs_offset)
    }

    // Watcher: `read_ahead` bytes from the playhead, not a fixed 32 MiB.
    fn queue<'a>(
        &self,
        lengths: &'a Lengths,
        read_ahead: u64,
    ) -> impl Iterator<Item = ValidPieceIndex> + use<'a> {
        let start = self.file_abs_offset + self.position;
        let end = start
            .saturating_add(read_ahead)
            .min(self.file_abs_offset + self.file_len);
        pieces_between(lengths, start, end)
    }

    // Watcher: the first few pieces from the playhead, which the player waits on now.
    fn urgent<'a>(&self, lengths: &'a Lengths) -> impl Iterator<Item = ValidPieceIndex> + use<'a> {
        self.queue(lengths, u64::MAX)
            .take(urgent_piece_count(lengths) as usize)
    }
}

#[derive(Default)]
pub(crate) struct TorrentStreams {
    next_stream_id: AtomicUsize,
    streams: DashMap<StreamId, StreamState>,
    // Watcher: the read-ahead in bytes (0: the 32 MiB default), and files whose edges come first.
    read_ahead: AtomicU64,
    edges: DashMap<usize, Edges>,
    // Watcher: spans wanted with the edges, by file.
    spans: DashMap<usize, Span>,
    // Watcher: bumped, and notified, whenever the pieces at the playheads may have changed (a
    // stream starts, or its playhead moves to another piece) or one of them is wanted again.
    urgent_generation: AtomicU64,
    urgent_notify: Notify,
}

impl TorrentStreams {
    // Watcher.
    fn read_ahead(&self) -> u64 {
        match self.read_ahead.load(Ordering::Relaxed) {
            0 => PER_STREAM_BUF_DEFAULT,
            n => n,
        }
    }

    pub(crate) fn set_read_ahead(&self, bytes: u64) {
        self.read_ahead.store(bytes, Ordering::Relaxed);
    }

    // Watcher: the pieces right at each stream's playhead, a stream at a time; none for a stream
    // reading in the background.
    pub(crate) fn urgent_pieces(&self, lengths: &Lengths) -> Vec<ValidPieceIndex> {
        let all: Vec<Vec<ValidPieceIndex>> = self
            .streams
            .iter()
            .filter(|s| !s.background)
            .map(|s| s.urgent(lengths).collect())
            .collect();
        let most = all.iter().map(Vec::len).max().unwrap_or(0);
        let mut out = Vec::with_capacity(most * all.len());
        for i in 0..most {
            out.extend(all.iter().filter_map(|v| v.get(i).copied()));
        }
        out
    }

    // Watcher: how many times the pieces at the playheads may have changed.
    pub(crate) fn urgent_generation(&self) -> u64 {
        self.urgent_generation.load(Ordering::Acquire)
    }

    // Watcher: the pieces at the playheads may have changed, or one of them is wanted again (its
    // peer died, or it failed its check): peers look at them again.
    pub(crate) fn urgent_changed(&self) {
        self.urgent_generation.fetch_add(1, Ordering::AcqRel);
        self.urgent_notify.notify_waiters();
    }

    // Watcher: woken by the next urgent_changed.
    pub(crate) fn urgent_notified(&self) -> tokio::sync::futures::Notified<'_> {
        self.urgent_notify.notified()
    }

    // Watcher.
    fn set_edges(&self, file_id: usize, edges: Option<Edges>) {
        match edges {
            Some(e) => {
                self.edges.insert(file_id, e);
            }
            None => {
                self.edges.remove(&file_id);
            }
        }
    }

    // Watcher.
    fn set_span(&self, file_id: usize, span: Option<Span>) {
        match span {
            Some(s) => {
                self.spans.insert(file_id, s);
            }
            None => {
                self.spans.remove(&file_id);
            }
        }
    }

    // Watcher: a stream of the file reads at `position`; a span it reads in is no longer put
    // first, as the stream's own pieces now are.
    fn reached(&self, file_id: usize, position: u64) {
        self.spans
            .remove_if(&file_id, |_, s| (s.start..s.end).contains(&position));
    }

    // Watcher: a stream's playhead moves; moving to another piece changes the pieces at it,
    // unless the stream reads in the background.
    fn set_position(&self, stream_id: StreamId, position: u64, lengths: &Lengths) {
        let moved = {
            let mut s = self.streams.get_mut(&stream_id).unwrap();
            let before = s.current_piece(lengths).map(|p| p.id);
            s.position = position;
            !s.background && before != s.current_piece(lengths).map(|p| p.id)
        };
        if moved {
            self.urgent_changed();
        }
    }

    // Watcher: a stream reads in the background, or no longer does.
    fn set_background(&self, stream_id: StreamId, background: bool) {
        if let Some(mut s) = self.streams.get_mut(&stream_id) {
            s.background = background;
        }
        self.urgent_changed();
    }

    fn next_id(&self) -> usize {
        self.next_stream_id.fetch_add(1, Ordering::Relaxed)
    }

    fn register_waker(&self, stream_id: StreamId, waker: Waker) {
        if let Some(mut s) = self.streams.get_mut(&stream_id) {
            let vm = s.value_mut();
            vm.waker = Some(waker);
        }
    }

    // Interleave 1st, 2nd etc pieces from each active stream in turn until they get 1/10th of the file .
    pub(crate) fn iter_next_pieces<'a>(
        &'a self,
        lengths: &'a Lengths,
    ) -> impl Iterator<Item = ValidPieceIndex> + 'a {
        struct Interleave<I> {
            all: VecDeque<I>,
        }

        impl<I: Iterator<Item = ValidPieceIndex>> Iterator for Interleave<I> {
            type Item = ValidPieceIndex;

            fn next(&mut self) -> Option<Self::Item> {
                while let Some(mut it) = self.all.pop_front() {
                    if let Some(piece) = it.next() {
                        self.all.push_back(it);
                        return Some(piece);
                    }
                }
                None
            }
        }

        let read_ahead = self.read_ahead();
        // Watcher: the read-aheads of streams reading in the background apart, to come last.
        let queues = |background: bool| {
            let mut all: Vec<_> = self
                .streams
                .iter()
                .filter(|s| s.background == background)
                .map(|s| s.queue(lengths, read_ahead))
                .collect();
            // Shuffle to decrease determinism and make queueing fairer.
            use rand::seq::SliceRandom;
            all.shuffle(&mut rand::rng());
            Interleave { all: all.into() }
        };
        let (foreground, background) = (queues(false), queues(true));

        // Watcher: the pieces at each playhead first, then the first and last bytes of files
        // that asked for them (a film's header and index), then the spans asked for (where a
        // film resumes), then the rest of each read-ahead, those of streams reading in the
        // background after all the others.
        let edges: Vec<Edges> = self.edges.iter().map(|e| *e.value()).collect();
        let spans: Vec<Span> = self.spans.iter().map(|s| *s.value()).collect();
        self.urgent_pieces(lengths)
            .into_iter()
            .chain(edges.into_iter().flat_map(move |e| e.pieces(lengths)))
            .chain(spans.into_iter().flat_map(move |s| s.pieces(lengths)))
            .chain(foreground)
            .chain(background)
    }

    pub(crate) fn wake_streams_on_piece_completed(
        &self,
        piece_id: ValidPieceIndex,
        lengths: &Lengths,
    ) {
        for mut w in self.streams.iter_mut() {
            if w.value().current_piece(lengths).map(|p| p.id) == Some(piece_id)
                && let Some(waker) = w.value_mut().waker.take()
            {
                debug!(
                    stream_id = *w.key(),
                    piece_id = piece_id.get(),
                    "waking stream"
                );
                waker.wake();
            }
        }
    }

    fn drop_stream(&self, stream_id: StreamId) -> Option<StreamState> {
        debug!(stream_id, "dropping stream");
        self.streams.remove(&stream_id).map(|s| s.1)
    }

    pub(crate) fn streamed_file_ids(&self) -> impl Iterator<Item = usize> + '_ {
        self.streams.iter().map(|s| s.value().file_id)
    }

    // Watcher: the files read by a stream, or whose edges or a span are wanted. While any of them
    // isn't all here, the torrent keeps its peers even with none of its files selected (a torrent
    // looked at before Play, the film's ends fetched ahead of it).
    pub(crate) fn wanted_file_ids(&self) -> Vec<usize> {
        let mut ids: Vec<usize> = self.streamed_file_ids().collect();
        ids.extend(self.edges.iter().map(|e| *e.key()));
        ids.extend(self.spans.iter().map(|s| *s.key()));
        ids.sort_unstable();
        ids.dedup();
        ids
    }
}

pub struct FileStream {
    torrent: ManagedTorrentHandle,
    metadata: Arc<TorrentMetadata>,
    streams: Arc<TorrentStreams>,
    stream_id: usize,
    file_id: usize,
    position: u64,

    // file params
    file_len: u64,
    file_torrent_abs_offset: u64,

    // Watcher: reads in the background (set_background).
    background: bool,

    _blocking_permit: OwnedSemaphorePermit,
}

macro_rules! map_io_err {
    ($e:expr) => {
        $e.map_err(|e| std::io::Error::new(std::io::ErrorKind::Other, e))
    };
}

macro_rules! poll_try_io {
    ($e:expr) => {{
        let e = map_io_err!($e);
        match e {
            Ok(r) => r,
            Err(e) => {
                debug!("stream error {e:#}");
                return Poll::Ready(Err(e));
            }
        }
    }};
}

impl AsyncRead for FileStream {
    fn poll_read(
        mut self: std::pin::Pin<&mut Self>,
        cx: &mut std::task::Context<'_>,
        tbuf: &mut tokio::io::ReadBuf<'_>,
    ) -> Poll<std::io::Result<()>> {
        // if the file is over, return 0
        if self.position == self.file_len {
            debug!(
                stream_id = self.stream_id,
                file_id = self.file_id,
                "stream completed, EOF"
            );
            return Poll::Ready(Ok(()));
        }

        let current = poll_try_io!(
            self.metadata
                .lengths()
                .compute_current_piece(self.position, self.file_torrent_abs_offset)
                .context("invalid position")
        );

        // if the piece is not there, register to wake when it is
        // check if we have the piece for real
        let have = poll_try_io!(self.torrent.with_chunk_tracker(|ct| {
            let have = ct.get_have_pieces().as_slice()[current.id.get() as usize];
            if !have {
                self.streams
                    .register_waker(self.stream_id, cx.waker().clone());
            }
            have
        }));
        if !have {
            debug!(stream_id = self.stream_id, file_id = self.file_id, piece_id = %current.id, "poll pending, not have");
            return Poll::Pending;
        }

        // actually stream the piece
        let buf = tbuf.initialize_unfilled();
        let file_remaining = self.file_len - self.position;
        let bytes_to_read: usize = poll_try_io!(
            (buf.len() as u64)
                .min(current.piece_remaining as u64)
                .min(file_remaining)
                .try_into()
        );

        let buf = &mut buf[..bytes_to_read];

        let start = Instant::now();
        poll_try_io!(poll_try_io!(self.torrent.shared.spawner.block_in_place(
            || {
                self.torrent.with_storage_and_file(
                    self.file_id,
                    |files, _fi| {
                        files.pread_exact(self.file_id, self.position, buf)?;
                        Ok::<_, anyhow::Error>(())
                    },
                    &self.metadata,
                )
            }
        )));

        trace!(
            buflen = buf.len(),
            stream_id = self.stream_id,
            file_id = self.file_id,
            read_time = ?start.elapsed(),
            "will write bytes"
        );

        self.as_mut().advance(bytes_to_read as u64);
        tbuf.advance(bytes_to_read);

        Poll::Ready(Ok(()))
    }
}

impl AsyncSeek for FileStream {
    fn start_seek(
        mut self: std::pin::Pin<&mut Self>,
        position: std::io::SeekFrom,
    ) -> std::io::Result<()> {
        let end_i64 = map_io_err!(TryInto::<i64>::try_into(self.file_len))?;
        let new_pos: i64 = match position {
            SeekFrom::Start(s) => map_io_err!(s.try_into())?,
            SeekFrom::End(e) => map_io_err!(TryInto::<i64>::try_into(self.file_len))? + e,
            SeekFrom::Current(o) => map_io_err!(TryInto::<i64>::try_into(self.position))? + o,
        };

        if new_pos < 0 || new_pos > end_i64 {
            return Err(std::io::Error::new(
                std::io::ErrorKind::InvalidInput,
                anyhow::anyhow!("invalid seek"),
            ));
        }

        self.as_mut().set_position(map_io_err!(new_pos.try_into())?);
        debug!(stream_id = self.stream_id, position = self.position, "seek");
        Ok(())
    }

    fn poll_complete(
        self: std::pin::Pin<&mut Self>,
        _cx: &mut std::task::Context<'_>,
    ) -> Poll<std::io::Result<u64>> {
        Poll::Ready(Ok(self.position))
    }
}

impl Drop for FileStream {
    fn drop(&mut self) {
        self.streams.drop_stream(self.stream_id);
    }
}

impl ManagedTorrent {
    fn with_storage_and_file<F, R>(
        &self,
        file_id: usize,
        f: F,
        metadata: &TorrentMetadata,
    ) -> anyhow::Result<R>
    where
        F: FnOnce(&dyn TorrentStorage, &FileInfo) -> R,
    {
        self.with_state(|s| {
            let files = match s {
                crate::ManagedTorrentState::Paused(p) => &*p.files,
                crate::ManagedTorrentState::Live(l) => &*l.files,
                s => anyhow::bail!("with_storage_and_file: invalid state: {}", s.name()),
            };
            let fi = metadata.file_infos.get(file_id).context("invalid file")?;
            Ok(f(files, fi))
        })
    }

    fn streams(&self) -> anyhow::Result<Arc<TorrentStreams>> {
        self.with_state(|s| match s {
            crate::ManagedTorrentState::Paused(p) => Ok(p.streams.clone()),
            crate::ManagedTorrentState::Live(l) => Ok(l.streams.clone()),
            s => anyhow::bail!("streams: invalid state {}", s.name()),
        })
    }

    fn maybe_reconnect_needed_peers_for_file(&self, file_id: usize) -> bool {
        // If we have the full file, don't bother.
        if self.is_file_finished(file_id) {
            return false;
        }
        self.with_state(|state| {
            if let crate::ManagedTorrentState::Live(l) = &state {
                l.reconnect_all_not_needed_peers();
            }
        });
        true
    }

    fn is_file_finished(&self, file_id: usize) -> bool {
        let metadata = self.metadata.load();
        let metadata = match metadata.as_ref() {
            Some(r) => r,
            None => return false,
        };
        // TODO: would be nice to remove locking
        self.with_chunk_tracker(|ct| ct.is_file_finished(&metadata.file_infos[file_id]))
            .unwrap_or(false)
    }

    /// Watcher: how far ahead of each playhead to fetch, in bytes (0: librqbit's 32 MiB). The
    /// torrent must be live or paused.
    pub fn set_stream_read_ahead(&self, bytes: u64) -> anyhow::Result<()> {
        self.streams()?.set_read_ahead(bytes);
        Ok(())
    }

    /// Watcher: fetch the first and last `bytes` of a file before the rest of any read-ahead
    /// (a film's header and its index), or, with 0, stop doing so.
    pub fn stream_edges_first(&self, file_id: usize, bytes: u64) -> anyhow::Result<()> {
        let metadata = self
            .metadata
            .load_full()
            .context("torrent metadata is not resolved")?;
        let fi = metadata.file_infos.get(file_id).context("invalid file")?;
        let edges = (bytes > 0).then_some(Edges {
            file_abs_offset: fi.offset_in_torrent,
            file_len: fi.len,
            bytes,
        });
        self.streams()?.set_edges(file_id, edges);
        // Peers let go while nothing was wanted (a torrent looked at before Play) are tried
        // again, as for a stream.
        if bytes > 0 {
            self.maybe_reconnect_needed_peers_for_file(file_id);
        }
        Ok(())
    }

    /// Watcher: fetch `len` bytes of a file from `start` with its first and last bytes, before the
    /// rest of any read-ahead, until a stream of the file reads in them (where a film resumes,
    /// before the player gets there); with `len` 0, stop doing so.
    pub fn stream_span_first(&self, file_id: usize, start: u64, len: u64) -> anyhow::Result<()> {
        let metadata = self
            .metadata
            .load_full()
            .context("torrent metadata is not resolved")?;
        let fi = metadata.file_infos.get(file_id).context("invalid file")?;
        let start = start.min(fi.len);
        let end = start.saturating_add(len).min(fi.len);
        let span = (end > start).then_some(Span {
            file_abs_offset: fi.offset_in_torrent,
            start,
            end,
        });
        self.streams()?.set_span(file_id, span);
        // Watcher: as for the edges.
        if end > start {
            self.maybe_reconnect_needed_peers_for_file(file_id);
        }
        Ok(())
    }

    /// Watcher: whether all `len` bytes from `start` in a file are downloaded and verified.
    pub fn file_range_ready(&self, file_id: usize, start: u64, len: u64) -> anyhow::Result<bool> {
        let metadata = self
            .metadata
            .load_full()
            .context("torrent metadata is not resolved")?;
        let fi = metadata.file_infos.get(file_id).context("invalid file")?;
        let start = start.min(fi.len);
        let end = start.saturating_add(len).min(fi.len);
        if end <= start {
            return Ok(true);
        }
        let lengths = metadata.lengths();
        self.with_chunk_tracker(|ct| {
            let have = ct.get_have_pieces().as_slice();
            pieces_between(lengths, fi.offset_in_torrent + start, fi.offset_in_torrent + end)
                .all(|p| have.get(p.get_usize()).map(|b| *b).unwrap_or(false))
        })
    }

    pub async fn stream(self: Arc<Self>, file_id: usize) -> anyhow::Result<FileStream> {
        // Streams need live or paused state, so wait out the initial check
        // of existing data instead of failing while it runs.
        self.wait_until_initialized().await?;
        let metadata = self
            .metadata
            .load_full()
            .context("torrent metadata is not resolved")?;
        let (fd_len, fd_offset) = self.with_storage_and_file(
            file_id,
            |_fd, fi| (fi.len, fi.offset_in_torrent),
            &metadata,
        )?;
        let streams = self.streams()?;
        let blocking_permit = self.shared().spawner.semaphore().acquire_owned().await?;
        let s = FileStream {
            stream_id: streams.next_id(),
            streams: streams.clone(),
            file_id,
            position: 0,

            file_len: fd_len,
            file_torrent_abs_offset: fd_offset,
            background: false,
            _blocking_permit: blocking_permit,
            torrent: self,
            metadata,
        };
        s.torrent.maybe_reconnect_needed_peers_for_file(file_id);
        streams.streams.insert(
            s.stream_id,
            StreamState {
                file_id,
                position: 0,
                waker: None,
                file_len: fd_len,
                file_abs_offset: fd_offset,
                background: false,
            },
        );
        // Watcher.
        streams.urgent_changed();

        debug!(stream_id = s.stream_id, file_id, "started stream");

        Ok(s)
    }
}

impl FileStream {
    pub fn position(&self) -> u64 {
        self.position
    }

    fn advance(&mut self, diff: u64) {
        self.set_position(self.position + diff)
    }

    fn set_position(&mut self, new_pos: u64) {
        self.position = new_pos;
        // Watcher: through TorrentStreams, which also tells when the playhead's piece changes.
        self.streams
            .set_position(self.stream_id, new_pos, self.metadata.lengths());
        // Watcher: a download reading through where the film resumes doesn't end that span.
        if !self.background {
            self.streams.reached(self.file_id, new_pos);
        }
    }

    /// Watcher: this stream reads in the background (a download copying the file), not for a
    /// player waiting on it: none of its pieces are urgent, and its read-ahead comes after every
    /// other stream's.
    pub fn set_background(&mut self, background: bool) {
        self.background = background;
        self.streams.set_background(self.stream_id, background);
    }

    pub fn len(&self) -> u64 {
        self.file_len
    }
}

// Watcher: the order pieces are asked for in while streaming.
#[cfg(test)]
mod watcher_tests {
    use super::*;

    const MIB: u64 = 1024 * 1024;

    fn ids(it: impl Iterator<Item = ValidPieceIndex>) -> Vec<u32> {
        it.map(|p| p.get()).collect()
    }

    fn streams_at(position: u64) -> (TorrentStreams, Lengths) {
        // A 100 MiB file in 1 MiB pieces.
        let lengths = Lengths::new(100 * MIB, MIB as u32).unwrap();
        let streams = TorrentStreams::default();
        streams.streams.insert(
            0,
            StreamState {
                file_id: 0,
                file_len: 100 * MIB,
                file_abs_offset: 0,
                position,
                waker: None,
                background: false,
            },
        );
        (streams, lengths)
    }

    #[test]
    fn watcher_playhead_then_edges_then_read_ahead() {
        let (streams, lengths) = streams_at(10 * MIB + 5);
        streams.set_read_ahead(8 * MIB);
        streams.set_edges(
            0,
            Some(Edges {
                file_abs_offset: 0,
                file_len: 100 * MIB,
                bytes: 2 * MIB,
            }),
        );
        assert_eq!(streams.urgent_pieces(&lengths), vec![10, 11].into_iter().map(|i| lengths.validate_piece_index(i).unwrap()).collect::<Vec<_>>());
        assert_eq!(
            ids(streams.iter_next_pieces(&lengths)),
            vec![10, 11, 0, 1, 98, 99, 10, 11, 12, 13, 14, 15, 16, 17, 18]
        );
        // Without edges, and with the default 32 MiB.
        streams.set_edges(0, None);
        streams.set_read_ahead(0);
        let all = ids(streams.iter_next_pieces(&lengths));
        assert_eq!(&all[..3], &[10, 11, 10]);
        assert_eq!(*all.last().unwrap(), 42);
    }

    #[test]
    fn watcher_read_ahead_stops_at_the_end_of_the_file() {
        let (streams, lengths) = streams_at(97 * MIB);
        streams.set_read_ahead(256 * MIB);
        assert_eq!(
            ids(streams.iter_next_pieces(&lengths)),
            vec![97, 98, 97, 98, 99]
        );
    }

    #[test]
    fn watcher_edges_of_a_small_file_are_the_whole_file() {
        let lengths = Lengths::new(3 * MIB, MIB as u32).unwrap();
        let e = Edges {
            file_abs_offset: MIB,
            file_len: MIB,
            bytes: 2 * MIB,
        };
        assert_eq!(ids(e.pieces(&lengths)), vec![1, 1]);
    }

    #[test]
    fn watcher_a_span_comes_with_the_edges_until_a_stream_reads_there() {
        let (streams, lengths) = streams_at(0);
        streams.set_read_ahead(4 * MIB);
        streams.set_edges(
            0,
            Some(Edges {
                file_abs_offset: 0,
                file_len: 100 * MIB,
                bytes: MIB,
            }),
        );
        streams.set_span(
            0,
            Some(Span {
                file_abs_offset: 0,
                start: 60 * MIB,
                end: 63 * MIB,
            }),
        );
        assert_eq!(
            ids(streams.iter_next_pieces(&lengths)),
            vec![0, 1, 0, 99, 60, 61, 62, 0, 1, 2, 3]
        );
        // Reading short of it, or past it, changes nothing; reading in it ends it.
        streams.reached(0, 10 * MIB);
        streams.reached(1, 61 * MIB);
        streams.reached(0, 63 * MIB);
        assert!(streams.spans.contains_key(&0));
        streams.reached(0, 61 * MIB);
        assert!(!streams.spans.contains_key(&0));
        assert_eq!(
            ids(streams.iter_next_pieces(&lengths)),
            vec![0, 1, 0, 99, 0, 1, 2, 3]
        );
    }

    // Watcher: the count of changes to the pieces at the playheads moves when a playhead goes to
    // another piece (playing on into it, or a seek), not within one, and wakes whoever waits.
    #[test]
    fn watcher_urgent_generation_moves_with_the_playheads_piece() {
        use futures::FutureExt;
        let (streams, lengths) = streams_at(10 * MIB + 5);
        let start = streams.urgent_generation();
        streams.set_position(0, 10 * MIB + 200_000, &lengths);
        streams.set_position(0, 11 * MIB - 1, &lengths);
        assert_eq!(streams.urgent_generation(), start, "the same piece");
        let woken = streams.urgent_notified();
        streams.set_position(0, 11 * MIB, &lengths);
        assert_eq!(streams.urgent_generation(), start + 1, "played into the next");
        assert!(woken.now_or_never().is_some());
        streams.set_position(0, 60 * MIB + 7, &lengths);
        assert_eq!(streams.urgent_generation(), start + 2, "a seek");
        assert_eq!(
            ids(streams.urgent_pieces(&lengths).into_iter()),
            vec![60, 61]
        );
        assert_eq!(streams.streams.get(&0).unwrap().position, 60 * MIB + 7);
    }

    // Watcher: a stream reading in the background (a download) has no urgent pieces, its
    // read-ahead comes after a player's, and its moving on doesn't wake peers.
    #[test]
    fn watcher_a_background_stream_comes_last() {
        let (streams, lengths) = streams_at(10 * MIB);
        streams.set_read_ahead(3 * MIB);
        streams.streams.insert(
            1,
            StreamState {
                file_id: 0,
                file_len: 100 * MIB,
                file_abs_offset: 0,
                position: 50 * MIB,
                waker: None,
                background: false,
            },
        );
        streams.set_background(1, true);
        assert_eq!(ids(streams.urgent_pieces(&lengths).into_iter()), vec![10, 11]);
        assert_eq!(
            ids(streams.iter_next_pieces(&lengths)),
            vec![10, 11, 10, 11, 12, 50, 51, 52]
        );
        let start = streams.urgent_generation();
        streams.set_position(1, 70 * MIB, &lengths);
        assert_eq!(streams.urgent_generation(), start);
        // Only the player's stream left: it has the read-ahead to itself.
        streams.streams.remove(&1);
        assert_eq!(ids(streams.iter_next_pieces(&lengths)), vec![10, 11, 10, 11, 12]);
    }

    // Watcher: a file is wanted while a stream reads it, or its edges or a span of it are.
    #[test]
    fn watcher_files_with_edges_or_spans_are_wanted() {
        let (streams, _) = streams_at(0);
        streams.set_edges(
            3,
            Some(Edges {
                file_abs_offset: 0,
                file_len: MIB,
                bytes: MIB,
            }),
        );
        streams.set_span(
            5,
            Some(Span {
                file_abs_offset: 0,
                start: 0,
                end: MIB,
            }),
        );
        assert_eq!(streams.wanted_file_ids(), vec![0, 3, 5]);
        streams.set_edges(3, None);
        streams.set_span(5, None);
        assert_eq!(streams.wanted_file_ids(), vec![0]);
    }
}
