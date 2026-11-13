//! Coordinates piece download state by wrapping ChunkTracker with inflight piece tracking.
//!
//! Changed for Watcher (see torrent/Cargo.toml): the pieces right at a stream's playhead
//! (`urgent_pieces`) are taken from a peer that would take longer to finish one than the asking
//! peer takes for a whole piece, before anything else is considered; and a peer part way through
//! a piece can take one on alongside it (`acquire_urgent_piece`). A piece being checked is never
//! handed out again as a priority piece.
//!
//! This module provides the [`PieceTracker`] type which encapsulates the relationship between
//! queued pieces (in ChunkTracker) and in-flight pieces (being downloaded by a peer).
//!
//! The key invariant maintained is: a piece is in exactly one state at any time:
//! - HAVE (completed)
//! - QUEUED (available to download)
//! - IN_FLIGHT (currently being downloaded)
//! - NOT_NEEDED (not selected for download)

use std::{
    collections::{HashMap, HashSet},
    time::{Duration, Instant},
};

use buffers::ByteBuf;
use librqbit_core::lengths::ValidPieceIndex;
use peer_binary_protocol::Piece;

use crate::{
    chunk_tracker::{ChunkMarkingResult, ChunkTracker},
    file_info::FileInfo,
    type_aliases::{FileInfos, FilePriorities, PeerHandle},
};

// Watcher: an urgent piece is never taken from a peer that has held it for less than this.
const URGENT_STEAL_FLOOR: Duration = Duration::from_millis(300);

/// Tracks a piece currently being downloaded.
#[derive(Debug, Clone)]
pub struct InflightPiece {
    pub peer: PeerHandle,
    pub started: Instant,
}

/// Result of attempting to acquire a piece.
#[derive(Debug)]
pub enum AcquireResult {
    /// A new piece was reserved from the queue.
    Reserved(ValidPieceIndex),
    /// A piece was stolen from a slower peer.
    Stolen {
        piece: ValidPieceIndex,
        from_peer: PeerHandle,
    },
    /// No pieces are available for this peer.
    NoneAvailable,
}

/// Parameters for acquiring a piece.
pub struct AcquireRequest<'a, I, P, S>
where
    I: Iterator<Item = ValidPieceIndex>,
    P: Fn(ValidPieceIndex) -> bool,
    S: Fn(ValidPieceIndex) -> bool,
{
    /// The peer requesting a piece.
    pub peer: PeerHandle,
    /// The peer's average piece download time (for steal calculations).
    pub peer_avg_time: Option<Duration>,
    /// Priority pieces to check first (e.g., for streaming).
    pub priority_pieces: I,
    /// Watcher: the pieces right at a stream's playhead, most urgent first. One held too long by
    /// another peer is taken over sooner than other pieces.
    pub urgent_pieces: &'a [ValidPieceIndex],
    /// Watcher: another peer's average piece download time, if known, to tell how long it would
    /// still take with an urgent piece it holds.
    pub holder_avg_time: &'a dyn Fn(PeerHandle) -> Option<Duration>,
    /// File download priority ordering.
    pub file_priorities: &'a FilePriorities,
    /// File metadata for iterating pieces.
    pub file_infos: &'a FileInfos,
    /// Returns true if the peer has the given piece.
    pub peer_has_piece: P,
    /// Returns true if the piece can be stolen (e.g., not locked for writing).
    pub can_steal: S,
}

/// Coordinates piece download state.
///
/// Wraps a [`ChunkTracker`] with tracking of which pieces are currently being downloaded
/// (in-flight) and by which peer. This ensures that:
///
/// - A piece is only assigned to one peer at a time (unless stolen)
/// - Pieces are properly requeued when a peer dies
/// - State transitions maintain invariants
pub struct PieceTracker {
    chunks: ChunkTracker,
    inflight: HashMap<ValidPieceIndex, InflightPiece>,
}

impl PieceTracker {
    // === CONSTRUCTION ===

    /// Create a new PieceTracker wrapping the given ChunkTracker.
    pub fn new(chunks: ChunkTracker) -> Self {
        Self {
            chunks,
            inflight: HashMap::new(),
        }
    }

    /// Read-only access to the underlying ChunkTracker.
    pub fn chunks(&self) -> &ChunkTracker {
        &self.chunks
    }

    /// Consume the PieceTracker, requeuing any in-flight pieces.
    ///
    /// This is used when pausing a torrent - any pieces that were being downloaded
    /// need to be put back in the queue so they can be re-downloaded on resume.
    pub fn into_chunks(mut self) -> ChunkTracker {
        // Requeue all in-flight pieces so they'll be re-downloaded on resume
        for piece in self.inflight.into_keys() {
            self.chunks.mark_piece_broken_if_not_have(piece);
        }
        self.chunks
    }

    // === PIECE ACQUISITION ===

    /// Attempt to acquire a piece for the requesting peer.
    ///
    /// The acquisition strategy is:
    /// 1. Try to steal a piece from a peer that's 10x slower
    /// 2. Try to reserve a piece from the queue (priority pieces first)
    /// 3. Try to steal a piece from a peer that's 3x slower
    ///
    /// If `Stolen` is returned, the caller MUST call `peers.on_steal()` to notify
    /// the old peer and update counters.
    pub fn acquire_piece<I, P, S>(&mut self, mut req: AcquireRequest<I, P, S>) -> AcquireResult
    where
        I: Iterator<Item = ValidPieceIndex>,
        P: Fn(ValidPieceIndex) -> bool,
        S: Fn(ValidPieceIndex) -> bool,
    {
        // 0. Watcher: a piece the player waits on, held by a peer that is slow with it.
        if let Some(result) = self.try_steal_urgent(&req) {
            return result;
        }

        // 1. Try steal with 10x threshold (very slow peer)
        if let Some(result) = self.try_steal(&req, 10.0) {
            return result;
        }

        // 2. Try reserve from priority_pieces then queued pieces
        // First check priority pieces that aren't already downloaded or in-flight
        // Watcher: nor being checked (every chunk here, no longer in flight), which would ask
        // for it a second time.
        for piece in &mut req.priority_pieces {
            if !self.chunks.is_piece_have(piece)
                && !self.inflight.contains_key(&piece)
                && self.chunks.missing_fraction(piece) > 0.0
                && (req.peer_has_piece)(piece)
            {
                return self.reserve_piece(piece, req.peer);
            }
        }

        // Then check naturally ordered queued pieces
        // Note: iter_queued_pieces only returns pieces in queue_pieces (not in-flight)
        let queued: Vec<_> = self
            .chunks
            .iter_queued_pieces(req.file_priorities, req.file_infos)
            .collect();

        for piece in queued {
            if (req.peer_has_piece)(piece) {
                return self.reserve_piece(piece, req.peer);
            }
        }

        // 3. Try steal with 3x threshold (moderately slow peer)
        if let Some(result) = self.try_steal(&req, 3.0) {
            return result;
        }

        AcquireResult::NoneAvailable
    }

    /// Reserve a piece: remove from queue, add to inflight.
    fn reserve_piece(&mut self, piece: ValidPieceIndex, peer: PeerHandle) -> AcquireResult {
        self.chunks.reserve_needed_piece(piece);
        self.inflight.insert(
            piece,
            InflightPiece {
                peer,
                started: Instant::now(),
            },
        );
        AcquireResult::Reserved(piece)
    }

    /// Watcher: how long the peer holding an in-flight piece would still take with it: the part
    /// of it still to arrive, times its average piece time. One that has already held the piece
    /// for longer than that average (stalled, or slower than it was), or has no average yet, is
    /// judged by how long it has held it instead.
    fn holder_time_left(
        &self,
        piece: ValidPieceIndex,
        info: &InflightPiece,
        holder_avg: Option<Duration>,
    ) -> Duration {
        let held = info.started.elapsed();
        let per_piece = holder_avg.map_or(held, |avg| avg.max(held));
        per_piece.mul_f64(self.chunks.missing_fraction(piece))
    }

    /// Watcher: take over the first urgent piece another peer has held for at least
    /// URGENT_STEAL_FLOOR, when this peer would fetch a whole piece sooner than that peer would
    /// finish it (`holder_time_left`), if this peer has it.
    fn try_steal_urgent<I, P, S>(&mut self, req: &AcquireRequest<I, P, S>) -> Option<AcquireResult>
    where
        I: Iterator<Item = ValidPieceIndex>,
        P: Fn(ValidPieceIndex) -> bool,
        S: Fn(ValidPieceIndex) -> bool,
    {
        req.peer_avg_time?;
        let piece = req.urgent_pieces.iter().copied().find(|p| {
            self.inflight
                .get(p)
                .is_some_and(|info| self.urgent_steal_allowed(*p, info, req))
                && (req.peer_has_piece)(*p)
                && (req.can_steal)(*p)
        })?;
        self.steal(piece, req.peer)
    }

    /// Watcher: whether the asking peer may take over an urgent piece another peer holds: held
    /// for at least URGENT_STEAL_FLOOR, by a peer that would finish it later than the asking peer
    /// fetches a whole piece.
    fn urgent_steal_allowed<I, P, S>(
        &self,
        piece: ValidPieceIndex,
        info: &InflightPiece,
        req: &AcquireRequest<I, P, S>,
    ) -> bool
    where
        I: Iterator<Item = ValidPieceIndex>,
        P: Fn(ValidPieceIndex) -> bool,
        S: Fn(ValidPieceIndex) -> bool,
    {
        req.peer_avg_time.is_some_and(|my_avg| {
            info.peer != req.peer
                && info.started.elapsed() >= URGENT_STEAL_FLOOR
                && my_avg < self.holder_time_left(piece, info, (req.holder_avg_time)(info.peer))
        })
    }

    /// Watcher: hand an in-flight piece over to `to`.
    fn steal(&mut self, piece: ValidPieceIndex, to: PeerHandle) -> Option<AcquireResult> {
        let info = self.inflight.get_mut(&piece)?;
        let old_peer = info.peer;
        info.peer = to;
        info.started = Instant::now();
        Some(AcquireResult::Stolen {
            piece,
            from_peer: old_peer,
        })
    }

    /// Watcher: for a peer part way through a piece, the first of `urgent_pieces` (most urgent
    /// first) it has that is neither here, in flight nor being checked, which it reserves, or that
    /// another peer holds and would finish later than this one fetches a whole piece (the rule of
    /// `try_steal_urgent`), which it takes over. The peer keeps the piece it was on as well: a
    /// peer may hold several. Nothing else is looked at (`priority_pieces` is not used).
    pub fn acquire_urgent_piece<I, P, S>(&mut self, req: AcquireRequest<I, P, S>) -> AcquireResult
    where
        I: Iterator<Item = ValidPieceIndex>,
        P: Fn(ValidPieceIndex) -> bool,
        S: Fn(ValidPieceIndex) -> bool,
    {
        let Some(piece) = self.find_urgent_piece(&req) else {
            return AcquireResult::NoneAvailable;
        };
        if self.inflight.contains_key(&piece) {
            self.steal(piece, req.peer)
                .unwrap_or(AcquireResult::NoneAvailable)
        } else {
            self.reserve_piece(piece, req.peer)
        }
    }

    /// Watcher: the piece `acquire_urgent_piece` would take, without taking it (for a look under
    /// a read lock first).
    pub fn find_urgent_piece<I, P, S>(
        &self,
        req: &AcquireRequest<I, P, S>,
    ) -> Option<ValidPieceIndex>
    where
        I: Iterator<Item = ValidPieceIndex>,
        P: Fn(ValidPieceIndex) -> bool,
        S: Fn(ValidPieceIndex) -> bool,
    {
        req.urgent_pieces.iter().copied().find(|&piece| {
            if self.chunks.is_piece_have(piece) || !(req.peer_has_piece)(piece) {
                return false;
            }
            match self.inflight.get(&piece) {
                // One whose chunks have all arrived is being checked, not wanted again.
                None => self.chunks.missing_fraction(piece) > 0.0,
                Some(info) => self.urgent_steal_allowed(piece, info, req) && (req.can_steal)(piece),
            }
        })
    }

    /// Try to steal a piece from a slower peer.
    fn try_steal<I, P, S>(
        &mut self,
        req: &AcquireRequest<I, P, S>,
        threshold: f64,
    ) -> Option<AcquireResult>
    where
        I: Iterator<Item = ValidPieceIndex>,
        P: Fn(ValidPieceIndex) -> bool,
        S: Fn(ValidPieceIndex) -> bool,
    {
        let my_avg = req.peer_avg_time?;
        let min_elapsed = Duration::from_secs_f64(my_avg.as_secs_f64() * threshold);

        // Find the slowest piece from another peer that exceeds threshold
        // and that the stealing peer actually has (can download)
        let (piece, old_peer, _) = self
            .inflight
            .iter()
            .filter(|(_, info)| info.peer != req.peer)
            .filter(|(p, _)| (req.peer_has_piece)(**p))
            .map(|(p, info)| (*p, info.peer, info.started.elapsed()))
            .filter(|(_, _, elapsed)| *elapsed >= min_elapsed)
            .max_by_key(|(_, _, elapsed)| *elapsed)?;

        // Check can_steal (e.g., per_piece_lock)
        if !(req.can_steal)(piece) {
            return None;
        }

        // Update ownership (piece stays in inflight, just changes owner)
        let info = self.inflight.get_mut(&piece)?;
        info.peer = req.peer;
        info.started = Instant::now();

        Some(AcquireResult::Stolen {
            piece,
            from_peer: old_peer,
        })
    }

    // === PIECE COMPLETION ===

    /// Remove piece from inflight tracking (e.g., after all chunks received).
    ///
    /// Returns download duration if piece was in-flight.
    /// Note: Does NOT mark the piece as downloaded - caller should do hash check
    /// and then call `mark_piece_hash_ok` or `mark_piece_hash_failed`.
    pub fn take_inflight(&mut self, piece: ValidPieceIndex) -> Option<Duration> {
        let inflight = self.inflight.remove(&piece)?;
        Some(inflight.started.elapsed())
    }

    /// Mark piece as downloaded after successful hash verification.
    pub fn mark_piece_hash_ok(&mut self, piece: ValidPieceIndex) {
        self.chunks.mark_piece_downloaded(piece);
    }

    /// Mark piece as failed after hash verification failure - requeues the piece.
    pub fn mark_piece_hash_failed(&mut self, piece: ValidPieceIndex) {
        self.chunks.mark_piece_broken_if_not_have(piece);
    }

    /// Release all pieces owned by a peer (on peer death).
    ///
    /// Moves all pieces owned by the peer from IN_FLIGHT back to QUEUED.
    /// Returns the number of pieces released.
    pub fn release_pieces_owned_by(&mut self, peer: PeerHandle) -> usize {
        // Collect pieces to release (can't modify while iterating)
        let pieces_to_release: Vec<_> = self
            .inflight
            .iter()
            .filter(|(_, info)| info.peer == peer)
            .map(|(p, _)| *p)
            .collect();

        let count = pieces_to_release.len();
        for piece in pieces_to_release {
            self.inflight.remove(&piece);
            self.chunks.mark_piece_broken_if_not_have(piece);
        }
        count
    }

    // === QUERIES ===

    /// Get the inflight info for a piece, if it's currently being downloaded.
    pub fn get_inflight(&self, piece: ValidPieceIndex) -> Option<&InflightPiece> {
        self.inflight.get(&piece)
    }

    /// Check if a piece is currently in-flight.
    #[allow(dead_code)]
    pub fn is_inflight(&self, piece: ValidPieceIndex) -> bool {
        self.inflight.contains_key(&piece)
    }

    /// Get the number of pieces currently in-flight.
    #[allow(dead_code)]
    pub fn inflight_count(&self) -> usize {
        self.inflight.len()
    }

    // === PASS-THROUGH METHODS ===

    /// Mark a chunk as downloaded. Returns the result indicating if the piece is complete.
    pub fn mark_chunk_downloaded(
        &mut self,
        piece: &Piece<ByteBuf<'_>>,
    ) -> Option<ChunkMarkingResult> {
        self.chunks.mark_chunk_downloaded(piece)
    }

    /// Update which files are selected for download.
    pub fn update_only_files(
        &mut self,
        file_infos: &FileInfos,
        new_only_files: &HashSet<usize>,
    ) -> anyhow::Result<crate::chunk_tracker::HaveNeededSelected> {
        self.chunks.update_only_files(file_infos, new_only_files)
    }

    /// Update per-file have bytes when a piece completes. Returns remaining bytes for the file.
    pub fn update_file_have_on_piece_completed(
        &mut self,
        piece_id: ValidPieceIndex,
        file_id: usize,
        file_info: &FileInfo,
    ) -> u64 {
        self.chunks
            .update_file_have_on_piece_completed(piece_id, file_id, file_info)
    }

    /// Flush the have pieces bitfield to disk.
    pub fn flush_have_pieces(&mut self, flush_async: bool) -> anyhow::Result<()> {
        self.chunks.get_have_pieces_mut().flush(flush_async)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{bitv::BitV as BitVTrait, type_aliases::BF};
    use librqbit_core::lengths::Lengths;
    use std::net::{IpAddr, Ipv4Addr, SocketAddr};

    fn peer(id: u8) -> PeerHandle {
        SocketAddr::new(IpAddr::V4(Ipv4Addr::new(127, 0, 0, id)), 6881)
    }

    /// Create a simple ChunkTracker for testing.
    /// Creates a torrent with the specified number of pieces, all selected.
    fn make_test_chunk_tracker(num_pieces: u32) -> ChunkTracker {
        // Create a simple single-file torrent
        let piece_length = 16384u32; // 16KB pieces
        let total_length = piece_length as u64 * num_pieces as u64;

        let lengths = Lengths::new(total_length, piece_length).unwrap();

        let bf_len = lengths.piece_bitfield_bytes();

        // No pieces downloaded yet (empty have)
        let have = BF::from_boxed_slice(vec![0u8; bf_len].into_boxed_slice());

        // All pieces selected
        let mut selected = BF::from_boxed_slice(vec![0u8; bf_len].into_boxed_slice());
        for i in 0..num_pieces as usize {
            selected.set(i, true);
        }

        // Single file spanning all pieces
        let file_infos = vec![crate::file_info::FileInfo {
            relative_filename: "test.dat".into(),
            offset_in_torrent: 0,
            len: total_length,
            piece_range: 0..num_pieces,
            attrs: Default::default(),
        }];

        ChunkTracker::new(have.into_dyn(), selected, lengths, &file_infos).unwrap()
    }

    fn make_test_file_infos(num_pieces: u32) -> FileInfos {
        let piece_length = 16384u64;
        vec![crate::file_info::FileInfo {
            relative_filename: "test.dat".into(),
            offset_in_torrent: 0,
            len: piece_length * num_pieces as u64,
            piece_range: 0..num_pieces,
            attrs: Default::default(),
        }]
    }

    fn make_default_file_priorities(file_infos: &FileInfos) -> FilePriorities {
        (0..file_infos.len()).collect()
    }

    #[test]
    fn test_new_piece_tracker() {
        let chunks = make_test_chunk_tracker(10);
        let tracker = PieceTracker::new(chunks);
        assert_eq!(tracker.inflight_count(), 0);
    }

    #[test]
    fn test_reserve_piece_from_queue() {
        let chunks = make_test_chunk_tracker(5);
        let mut tracker = PieceTracker::new(chunks);

        let file_infos = make_test_file_infos(5);
        let file_priorities = make_default_file_priorities(&file_infos);

        let result = tracker.acquire_piece(AcquireRequest {
            peer: peer(1),
            peer_avg_time: None,
            urgent_pieces: &[],
            holder_avg_time: &|_| None,
            priority_pieces: std::iter::empty(),
            file_priorities: &file_priorities,
            file_infos: &file_infos,
            peer_has_piece: |_| true, // Peer has all pieces
            can_steal: |_| true,
        });

        // Should reserve piece 0 (first in queue)
        match result {
            AcquireResult::Reserved(piece) => {
                assert_eq!(piece.get(), 0);
                assert!(tracker.is_inflight(piece));
                assert_eq!(tracker.inflight_count(), 1);
            }
            _ => panic!("Expected Reserved, got {:?}", result),
        }
    }

    #[test]
    fn test_reserve_filters_by_peer_has_piece() {
        let chunks = make_test_chunk_tracker(5);
        let mut tracker = PieceTracker::new(chunks);

        let file_infos = make_test_file_infos(5);
        let file_priorities = make_default_file_priorities(&file_infos);

        // Peer only has piece 2 and later
        // Note: iter_queued_pieces iterates in order: first, last, middle
        // So for 0..5: 0, 4, 1, 2, 3
        // With filter >= 2, we get 4 first (skips 0, takes 4)
        let result = tracker.acquire_piece(AcquireRequest {
            peer: peer(1),
            peer_avg_time: None,
            urgent_pieces: &[],
            holder_avg_time: &|_| None,
            priority_pieces: std::iter::empty(),
            file_priorities: &file_priorities,
            file_infos: &file_infos,
            peer_has_piece: |p| p.get() >= 2,
            can_steal: |_| true,
        });

        match result {
            AcquireResult::Reserved(piece) => {
                // Got piece 4 (first one peer has in iteration order)
                assert!(piece.get() >= 2, "Should have gotten a piece >= 2");
            }
            _ => panic!("Expected Reserved, got {:?}", result),
        }
    }

    #[test]
    fn test_complete_piece() {
        let chunks = make_test_chunk_tracker(5);
        let mut tracker = PieceTracker::new(chunks);

        let file_infos = make_test_file_infos(5);
        let file_priorities = make_default_file_priorities(&file_infos);

        // Reserve a piece first
        let result = tracker.acquire_piece(AcquireRequest {
            peer: peer(1),
            peer_avg_time: None,
            urgent_pieces: &[],
            holder_avg_time: &|_| None,
            priority_pieces: std::iter::empty(),
            file_priorities: &file_priorities,
            file_infos: &file_infos,
            peer_has_piece: |_| true,
            can_steal: |_| true,
        });

        let piece = match result {
            AcquireResult::Reserved(p) => p,
            _ => panic!("Expected Reserved"),
        };

        // Complete the piece (take_inflight + hash check + mark_piece_hash_ok)
        let duration = tracker.take_inflight(piece);
        assert!(duration.is_some());
        assert!(!tracker.is_inflight(piece));
        // Simulate successful hash check
        tracker.mark_piece_hash_ok(piece);
        assert!(tracker.chunks().is_piece_have(piece));
    }

    #[test]
    fn test_fail_piece_requeues() {
        let chunks = make_test_chunk_tracker(5);
        let mut tracker = PieceTracker::new(chunks);

        let file_infos = make_test_file_infos(5);
        let file_priorities = make_default_file_priorities(&file_infos);

        // Reserve piece 0
        let result = tracker.acquire_piece(AcquireRequest {
            peer: peer(1),
            peer_avg_time: None,
            urgent_pieces: &[],
            holder_avg_time: &|_| None,
            priority_pieces: std::iter::empty(),
            file_priorities: &file_priorities,
            file_infos: &file_infos,
            peer_has_piece: |_| true,
            can_steal: |_| true,
        });

        let piece = match result {
            AcquireResult::Reserved(p) => p,
            _ => panic!("Expected Reserved"),
        };

        assert!(tracker.is_inflight(piece));

        // Fail the piece (take_inflight + hash check fails + mark_piece_hash_failed)
        let duration = tracker.take_inflight(piece);
        assert!(duration.is_some());
        // Simulate failed hash check
        tracker.mark_piece_hash_failed(piece);

        // Should no longer be in-flight
        assert!(!tracker.is_inflight(piece));
        // Should not be in have
        assert!(!tracker.chunks().is_piece_have(piece));
        // Should be back in queue - verify by trying to reserve it again
        let result2 = tracker.acquire_piece(AcquireRequest {
            peer: peer(2),
            peer_avg_time: None,
            urgent_pieces: &[],
            holder_avg_time: &|_| None,
            priority_pieces: std::iter::empty(),
            file_priorities: &file_priorities,
            file_infos: &file_infos,
            peer_has_piece: |p| p == piece, // Only has the failed piece
            can_steal: |_| true,
        });

        match result2 {
            AcquireResult::Reserved(p) => assert_eq!(p, piece),
            _ => panic!("Expected piece to be re-reservable after fail"),
        }
    }

    #[test]
    fn test_release_pieces_owned_by_peer() {
        let chunks = make_test_chunk_tracker(5);
        let mut tracker = PieceTracker::new(chunks);

        let file_infos = make_test_file_infos(5);
        let file_priorities = make_default_file_priorities(&file_infos);

        let peer_a = peer(1);
        let peer_b = peer(2);

        // Peer A reserves first two pieces (order: 0, 4, 1, 2, 3)
        // So peer A gets pieces 0 and 4
        let piece_a1 = match tracker.acquire_piece(AcquireRequest {
            peer: peer_a,
            peer_avg_time: None,
            urgent_pieces: &[],
            holder_avg_time: &|_| None,
            priority_pieces: std::iter::empty(),
            file_priorities: &file_priorities,
            file_infos: &file_infos,
            peer_has_piece: |_| true,
            can_steal: |_| true,
        }) {
            AcquireResult::Reserved(p) => p,
            _ => panic!("Expected Reserved"),
        };
        let piece_a2 = match tracker.acquire_piece(AcquireRequest {
            peer: peer_a,
            peer_avg_time: None,
            urgent_pieces: &[],
            holder_avg_time: &|_| None,
            priority_pieces: std::iter::empty(),
            file_priorities: &file_priorities,
            file_infos: &file_infos,
            peer_has_piece: |_| true,
            can_steal: |_| true,
        }) {
            AcquireResult::Reserved(p) => p,
            _ => panic!("Expected Reserved"),
        };

        // Peer B reserves next piece
        let piece_b = match tracker.acquire_piece(AcquireRequest {
            peer: peer_b,
            peer_avg_time: None,
            urgent_pieces: &[],
            holder_avg_time: &|_| None,
            priority_pieces: std::iter::empty(),
            file_priorities: &file_priorities,
            file_infos: &file_infos,
            peer_has_piece: |_| true,
            can_steal: |_| true,
        }) {
            AcquireResult::Reserved(p) => p,
            _ => panic!("Expected Reserved"),
        };

        assert_eq!(tracker.inflight_count(), 3);
        assert!(tracker.is_inflight(piece_a1));
        assert!(tracker.is_inflight(piece_a2));
        assert!(tracker.is_inflight(piece_b));

        // Peer A dies
        let released = tracker.release_pieces_owned_by(peer_a);
        assert_eq!(released, 2);
        assert_eq!(tracker.inflight_count(), 1); // Only peer B's piece remains

        // Verify peer B's piece is still in-flight
        assert!(tracker.is_inflight(piece_b));
        // Verify peer A's pieces are no longer in-flight
        assert!(!tracker.is_inflight(piece_a1));
        assert!(!tracker.is_inflight(piece_a2));
    }

    #[test]
    fn test_into_chunks_requeues_inflight() {
        let chunks = make_test_chunk_tracker(5);
        let mut tracker = PieceTracker::new(chunks);

        let file_infos = make_test_file_infos(5);
        let file_priorities = make_default_file_priorities(&file_infos);

        // Reserve pieces 0 and 1
        tracker.acquire_piece(AcquireRequest {
            peer: peer(1),
            peer_avg_time: None,
            urgent_pieces: &[],
            holder_avg_time: &|_| None,
            priority_pieces: std::iter::empty(),
            file_priorities: &file_priorities,
            file_infos: &file_infos,
            peer_has_piece: |_| true,
            can_steal: |_| true,
        });
        tracker.acquire_piece(AcquireRequest {
            peer: peer(1),
            peer_avg_time: None,
            urgent_pieces: &[],
            holder_avg_time: &|_| None,
            priority_pieces: std::iter::empty(),
            file_priorities: &file_priorities,
            file_infos: &file_infos,
            peer_has_piece: |_| true,
            can_steal: |_| true,
        });

        assert_eq!(tracker.inflight_count(), 2);

        // Convert back to chunks (simulates pause)
        let chunks = tracker.into_chunks();

        // Create a new tracker and verify pieces are back in queue
        let mut new_tracker = PieceTracker::new(chunks);
        let result = new_tracker.acquire_piece(AcquireRequest {
            peer: peer(2),
            peer_avg_time: None,
            urgent_pieces: &[],
            holder_avg_time: &|_| None,
            priority_pieces: std::iter::empty(),
            file_priorities: &file_priorities,
            file_infos: &file_infos,
            peer_has_piece: |_| true,
            can_steal: |_| true,
        });

        // Should get piece 0 again (was requeued)
        match result {
            AcquireResult::Reserved(p) => assert_eq!(p.get(), 0),
            _ => panic!("Expected to reserve piece 0 after into_chunks"),
        }
    }

    #[test]
    fn test_priority_pieces_checked_first() {
        let chunks = make_test_chunk_tracker(5);
        let mut tracker = PieceTracker::new(chunks);

        let file_infos = make_test_file_infos(5);
        let file_priorities = make_default_file_priorities(&file_infos);

        // Priority pieces: piece 3, then piece 2
        let piece3 = tracker
            .chunks()
            .get_lengths()
            .validate_piece_index(3)
            .unwrap();
        let piece2 = tracker
            .chunks()
            .get_lengths()
            .validate_piece_index(2)
            .unwrap();
        let priority = vec![piece3, piece2];

        let result = tracker.acquire_piece(AcquireRequest {
            peer: peer(1),
            peer_avg_time: None,
            urgent_pieces: &[],
            holder_avg_time: &|_| None,
            priority_pieces: priority.into_iter(),
            file_priorities: &file_priorities,
            file_infos: &file_infos,
            peer_has_piece: |_| true,
            can_steal: |_| true,
        });

        // Should get piece 3 (first priority piece)
        match result {
            AcquireResult::Reserved(p) => assert_eq!(p.get(), 3),
            _ => panic!("Expected Reserved(3), got {:?}", result),
        }
    }

    #[test]
    fn test_none_available_when_no_pieces() {
        let chunks = make_test_chunk_tracker(5);
        let mut tracker = PieceTracker::new(chunks);

        let file_infos = make_test_file_infos(5);
        let file_priorities = make_default_file_priorities(&file_infos);

        // Peer has no pieces
        let result = tracker.acquire_piece(AcquireRequest {
            peer: peer(1),
            peer_avg_time: None,
            urgent_pieces: &[],
            holder_avg_time: &|_| None,
            priority_pieces: std::iter::empty(),
            file_priorities: &file_priorities,
            file_infos: &file_infos,
            peer_has_piece: |_| false, // Peer has nothing
            can_steal: |_| true,
        });

        match result {
            AcquireResult::NoneAvailable => {}
            _ => panic!("Expected NoneAvailable, got {:?}", result),
        }
    }

    #[test]
    fn test_take_inflight_nonexistent_piece_returns_none() {
        let chunks = make_test_chunk_tracker(5);
        let mut tracker = PieceTracker::new(chunks);
        let piece = tracker
            .chunks()
            .get_lengths()
            .validate_piece_index(0)
            .unwrap();

        // Try to take a piece that's not in-flight
        let result = tracker.take_inflight(piece);
        assert!(result.is_none());
    }

    #[test]
    fn test_steal_only_pieces_peer_has() {
        // This test verifies the fix for a bug where try_steal didn't check
        // if the stealing peer actually has the piece in their bitfield.
        // Without this check, a peer could "steal" a piece they can't download,
        // leaving it stuck in inflight forever.

        let chunks = make_test_chunk_tracker(5);
        let mut tracker = PieceTracker::new(chunks);

        let file_infos = make_test_file_infos(5);
        let file_priorities = make_default_file_priorities(&file_infos);

        let peer_a = peer(1);
        let peer_b = peer(2);

        // Peer A reserves pieces 0 and 4 (first two in iteration order)
        let piece_0 = match tracker.acquire_piece(AcquireRequest {
            peer: peer_a,
            peer_avg_time: None,
            urgent_pieces: &[],
            holder_avg_time: &|_| None,
            priority_pieces: std::iter::empty(),
            file_priorities: &file_priorities,
            file_infos: &file_infos,
            peer_has_piece: |_| true,
            can_steal: |_| true,
        }) {
            AcquireResult::Reserved(p) => {
                assert_eq!(p.get(), 0);
                p
            }
            _ => panic!("Expected Reserved"),
        };

        let piece_4 = match tracker.acquire_piece(AcquireRequest {
            peer: peer_a,
            peer_avg_time: None,
            urgent_pieces: &[],
            holder_avg_time: &|_| None,
            priority_pieces: std::iter::empty(),
            file_priorities: &file_priorities,
            file_infos: &file_infos,
            peer_has_piece: |_| true,
            can_steal: |_| true,
        }) {
            AcquireResult::Reserved(p) => {
                assert_eq!(p.get(), 4);
                p
            }
            _ => panic!("Expected Reserved"),
        };

        // Sleep briefly so pieces become stealable
        std::thread::sleep(Duration::from_millis(5));

        // Peer B tries to acquire with:
        // - Very short avg_time (1ms) so 3x threshold = 3ms < 5ms elapsed
        // - peer_has_piece returns true ONLY for piece 4, NOT piece 0
        let result = tracker.acquire_piece(AcquireRequest {
            peer: peer_b,
            peer_avg_time: Some(Duration::from_millis(1)),
            urgent_pieces: &[],
            holder_avg_time: &|_| None,
            priority_pieces: std::iter::empty(),
            file_priorities: &file_priorities,
            file_infos: &file_infos,
            peer_has_piece: |p| p.get() == 4, // Peer B only has piece 4
            can_steal: |_| true,
        });

        // Should steal piece 4 (which peer B has), NOT piece 0 (which peer B doesn't have)
        match result {
            AcquireResult::Stolen { piece, from_peer } => {
                assert_eq!(piece, piece_4, "Should steal piece 4 (the one peer B has)");
                assert_eq!(from_peer, peer_a);
                // Verify piece 0 is still owned by peer A (wasn't stolen)
                assert_eq!(tracker.get_inflight(piece_0).unwrap().peer, peer_a);
            }
            _ => panic!("Expected Stolen, got {:?}", result),
        }
    }

    // Watcher: a tracker of one file in pieces of four 16 KiB chunks.
    fn four_chunk_pieces(num_pieces: u32) -> (PieceTracker, FileInfos, Lengths) {
        let piece_length = 4 * 16384u32;
        let total_length = piece_length as u64 * num_pieces as u64;
        let lengths = Lengths::new(total_length, piece_length).unwrap();
        let bf_len = lengths.piece_bitfield_bytes();
        let have = BF::from_boxed_slice(vec![0u8; bf_len].into_boxed_slice());
        let mut selected = BF::from_boxed_slice(vec![0u8; bf_len].into_boxed_slice());
        for i in 0..num_pieces as usize {
            selected.set(i, true);
        }
        let file_infos = vec![crate::file_info::FileInfo {
            relative_filename: "film.mkv".into(),
            offset_in_torrent: 0,
            len: total_length,
            piece_range: 0..num_pieces,
            attrs: Default::default(),
        }];
        let chunks = ChunkTracker::new(have.into_dyn(), selected, lengths, &file_infos).unwrap();
        (PieceTracker::new(chunks), file_infos, lengths)
    }

    // Watcher: a piece at the playhead is taken from a peer that has held it for at least 300 ms,
    // only by a peer that would fetch a whole piece sooner than the holder would finish it: the
    // part still to arrive times the holder's average piece time (or how long it has held it, when
    // that's longer, or when it has no average yet).
    #[test]
    fn watcher_urgent_piece_is_taken_only_by_a_peer_that_would_finish_it_sooner() {
        let (mut tracker, file_infos, lengths) = four_chunk_pieces(5);
        let file_priorities = make_default_file_priorities(&file_infos);
        let p0 = lengths.validate_piece_index(0).unwrap();
        let urgent = [p0];
        let ask = |tracker: &mut PieceTracker, who: u8, avg: Duration, holder: Option<Duration>| {
            tracker.acquire_piece(AcquireRequest {
                peer: peer(who),
                peer_avg_time: Some(avg),
                urgent_pieces: &urgent,
                holder_avg_time: &move |_| holder,
                priority_pieces: std::iter::empty(),
                file_priorities: &file_priorities,
                file_infos: &file_infos,
                peer_has_piece: |_| true,
                can_steal: |_| true,
            })
        };
        let stolen = |r: &AcquireResult| matches!(r, AcquireResult::Stolen { piece, .. } if *piece == p0);
        let hold = |tracker: &mut PieceTracker, ms: u64| {
            tracker.inflight.get_mut(&p0).unwrap().started = Instant::now() - Duration::from_millis(ms);
        };
        let fast = Duration::from_millis(100);
        let holder_avg = Some(Duration::from_secs(2));

        assert!(matches!(ask(&mut tracker, 1, fast, None), AcquireResult::Reserved(p) if p == p0));
        // Under 300 ms: kept, however fast the other peer is.
        hold(&mut tracker, 200);
        assert!(!stolen(&ask(&mut tracker, 2, fast, holder_avg)));
        // Nothing of it here yet, a holder taking 2 s a piece: a peer taking 1 s takes it over.
        hold(&mut tracker, 500);
        assert!(stolen(&ask(&mut tracker, 3, Duration::from_secs(1), holder_avg)));
        assert_eq!(tracker.get_inflight(p0).unwrap().peer, peer(3));

        // Three of its four chunks arrive from peer 3: a quarter of 2 s is left.
        for begin in [0u32, 16384, 32768] {
            let data = vec![0u8; 16384];
            let marked = tracker.mark_chunk_downloaded(&Piece::from_data(0, begin, &data));
            assert!(matches!(marked, Some(ChunkMarkingResult::NotCompleted)));
        }
        assert_eq!(tracker.chunks().missing_fraction(p0), 0.25);
        hold(&mut tracker, 500);
        assert!(!stolen(&ask(&mut tracker, 4, Duration::from_secs(1), holder_avg)), "1 s > 0.5 s left");
        assert!(stolen(&ask(&mut tracker, 4, Duration::from_millis(400), holder_avg)), "0.4 s < 0.5 s left");

        // A holder that has stalled for 10 s with a quarter to go: 2.5 s left, by how long it has
        // held it rather than its 2 s average.
        hold(&mut tracker, 10_000);
        assert!(stolen(&ask(&mut tracker, 5, Duration::from_secs(2), holder_avg)));

        // A holder with no average yet is judged by how long it has held the piece.
        hold(&mut tracker, 1_000);
        assert!(!stolen(&ask(&mut tracker, 6, Duration::from_millis(300), None)), "0.3 s > 0.25 s left");
        hold(&mut tracker, 2_000);
        assert!(stolen(&ask(&mut tracker, 6, Duration::from_millis(300), None)), "0.3 s < 0.5 s left");
    }

    // Watcher: a piece a stream wants first whose chunks have all arrived, and which is being
    // checked, isn't handed to another peer to fetch again.
    #[test]
    fn watcher_a_piece_being_checked_is_not_asked_for_twice() {
        let (mut tracker, file_infos, lengths) = four_chunk_pieces(4);
        let file_priorities = make_default_file_priorities(&file_infos);
        let p = |i| lengths.validate_piece_index(i).unwrap();
        let ask = |tracker: &mut PieceTracker, who: u8, first: Vec<ValidPieceIndex>| {
            tracker.acquire_piece(AcquireRequest {
                peer: peer(who),
                peer_avg_time: None,
                urgent_pieces: &[],
                holder_avg_time: &|_| None,
                priority_pieces: first.into_iter(),
                file_priorities: &file_priorities,
                file_infos: &file_infos,
                peer_has_piece: |_| true,
                can_steal: |_| true,
            })
        };
        assert!(matches!(ask(&mut tracker, 1, vec![p(2)]), AcquireResult::Reserved(r) if r == p(2)));
        let data = vec![0u8; 16384];
        for c in 0..4u32 {
            tracker.mark_chunk_downloaded(&Piece::from_data(2, c * 16384, &data));
        }
        assert!(tracker.take_inflight(p(2)).is_some(), "all here: being checked");
        assert!(matches!(ask(&mut tracker, 2, vec![p(2), p(3)]), AcquireResult::Reserved(r) if r == p(3)));
    }

    // Watcher: the chunks of a piece already here are known, so the peer that takes it over asks
    // only for the rest.
    #[test]
    fn watcher_chunks_already_here_are_known() {
        let (mut tracker, _, lengths) = four_chunk_pieces(2);
        let p1 = lengths.validate_piece_index(1).unwrap();
        assert_eq!(tracker.chunks().missing_fraction(p1), 1.0);
        let data = vec![0u8; 16384];
        tracker.mark_chunk_downloaded(&Piece::from_data(1, 16384, &data));
        let received: Vec<bool> = lengths
            .iter_chunk_infos(p1)
            .map(|c| tracker.chunks().chunk_received(&c))
            .collect();
        assert_eq!(received, vec![false, true, false, false]);
        assert_eq!(tracker.chunks().missing_fraction(p1), 0.75);
        // A piece that fails its check starts again from nothing.
        tracker.mark_piece_hash_failed(p1);
        assert_eq!(tracker.chunks().missing_fraction(p1), 1.0);
    }

    // Watcher: a peer part way through a piece takes on a piece at a playhead as well (it then
    // holds both), skipping ones that are here, being checked, its own already, or that it lacks.
    #[test]
    fn watcher_a_peer_part_way_through_a_piece_takes_on_an_urgent_one_too() {
        let (mut tracker, file_infos, lengths) = four_chunk_pieces(8);
        let file_priorities = make_default_file_priorities(&file_infos);
        let p = |i| lengths.validate_piece_index(i).unwrap();
        let urgent_for = |tracker: &mut PieceTracker, who: u8, urgent: &[ValidPieceIndex]| {
            tracker.acquire_urgent_piece(AcquireRequest {
                peer: peer(who),
                peer_avg_time: Some(Duration::from_secs(1)),
                urgent_pieces: urgent,
                holder_avg_time: &|_| Some(Duration::from_secs(2)),
                priority_pieces: std::iter::empty(),
                file_priorities: &file_priorities,
                file_infos: &file_infos,
                peer_has_piece: |piece| piece.get() != 7,
                can_steal: |_| true,
            })
        };

        // Peer 1 is on piece 0.
        assert!(matches!(
            tracker.acquire_piece(AcquireRequest {
                peer: peer(1),
                peer_avg_time: None,
                urgent_pieces: &[],
                holder_avg_time: &|_| None,
                priority_pieces: std::iter::empty(),
                file_priorities: &file_priorities,
                file_infos: &file_infos,
                peer_has_piece: |_| true,
                can_steal: |_| true,
            }),
            AcquireResult::Reserved(r) if r == p(0)
        ));

        // Piece 5 is here, piece 6 has all its chunks and is being checked, peer 1 lacks piece 7.
        let data = vec![0u8; 16384];
        for (piece, chunks) in [(5u32, 4u32), (6, 4)] {
            for c in 0..chunks {
                tracker.mark_chunk_downloaded(&Piece::from_data(piece, c * 16384, &data));
            }
        }
        tracker.mark_piece_hash_ok(p(5));
        let urgent = [p(5), p(6), p(7), p(3), p(4)];

        // It takes 3, then 4, keeping 0: one peer, three pieces.
        assert!(matches!(urgent_for(&mut tracker, 1, &urgent), AcquireResult::Reserved(r) if r == p(3)));
        assert!(matches!(urgent_for(&mut tracker, 1, &urgent), AcquireResult::Reserved(r) if r == p(4)));
        assert!(matches!(urgent_for(&mut tracker, 1, &urgent), AcquireResult::NoneAvailable));
        for i in [0, 3, 4] {
            assert_eq!(tracker.get_inflight(p(i)).unwrap().peer, peer(1));
        }
        assert!(!tracker.is_inflight(p(6)), "being checked, not taken");

        // Peer 2 is faster with them, but peer 1 has held them under 300 ms: kept.
        assert!(matches!(urgent_for(&mut tracker, 2, &urgent), AcquireResult::NoneAvailable));
        // Held 500 ms, nothing of them here, 2 s a piece: peer 2 (1 s) takes the most urgent, 3.
        for i in [3, 4] {
            tracker.inflight.get_mut(&p(i)).unwrap().started =
                Instant::now() - Duration::from_millis(500);
        }
        assert!(matches!(
            urgent_for(&mut tracker, 2, &urgent),
            AcquireResult::Stolen { piece, from_peer } if piece == p(3) && from_peer == peer(1)
        ));

        // A free one more urgent than one it could take over comes first.
        let urgent = [p(1), p(4)];
        assert!(matches!(urgent_for(&mut tracker, 2, &urgent), AcquireResult::Reserved(r) if r == p(1)));

        // Peer 1 dies: both pieces it still held go back to the queue.
        assert_eq!(tracker.release_pieces_owned_by(peer(1)), 2);
        assert!(!tracker.is_inflight(p(0)) && !tracker.is_inflight(p(4)));
    }
}
