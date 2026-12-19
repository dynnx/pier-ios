//! Harbor: streaming on a device that cannot hold the whole file.
//!
//! With a budget set, a torrent only downloads the part of a file that lies
//! ahead of whoever is reading it, and gives back the disk space of pieces that
//! are no longer near any reader. Without one (the default) nothing changes.

use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};

static BUDGET: AtomicU64 = AtomicU64::new(0);
static CANNOT_DISCARD: AtomicBool = AtomicBool::new(false);

/// How many bytes each live torrent may keep on disk. 0 means no limit.
pub fn set_storage_budget(bytes: u64) {
    BUDGET.store(bytes, Ordering::Relaxed);
}

pub fn storage_budget() -> u64 {
    BUDGET.load(Ordering::Relaxed)
}

/// Where a file's index usually is. Players come back to both ends on a seek.
pub(crate) const KEEP_HEAD: u64 = 8 * 1024 * 1024;
pub(crate) const KEEP_TAIL: u64 = 2 * 1024 * 1024;

/// How far ahead of a reader to download, and how much to keep behind it so a
/// short rewind needs no download. Together with both ends they fit the budget.
pub(crate) fn window(budget: u64) -> (u64, u64) {
    let ahead = budget / 10 * 7;
    let behind = budget / 10 * 2;
    (ahead, behind)
}

pub(crate) fn can_discard() -> bool {
    !CANNOT_DISCARD.load(Ordering::Relaxed)
}

pub(crate) fn discard_failed() {
    CANNOT_DISCARD.store(true, Ordering::Relaxed);
}
