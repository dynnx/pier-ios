//! Pier: how many people one torrent talks to at the same time.

use std::sync::atomic::{AtomicUsize, Ordering};

static LIMIT: AtomicUsize = AtomicUsize::new(128);

/// Counts for torrents started after this call.
pub fn set_peer_limit(peers: usize) {
    LIMIT.store(peers.clamp(1, 1024), Ordering::Relaxed);
}

pub fn peer_limit() -> usize {
    LIMIT.load(Ordering::Relaxed)
}
