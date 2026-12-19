//! What downloads leave on the device.
//!
//! ```text
//! <cache dir>/data/<info hash>/...        the files, with holes where nothing is yet
//! <cache dir>/state/<info hash>.meta      what is in it, so it opens again without anyone
//! <cache dir>/state/<info hash>.bitv      which pieces are there
//! <cache dir>/state/dht.json              people who help to find others
//! ```
//! Every torrent has its own folder, so clearing one never touches another.

use std::fs;
use std::path::{Path, PathBuf};
use std::time::SystemTime;

const MB: u64 = 1024 * 1024;
/// Never used: the system gets into trouble when this runs out.
pub const RESERVE: u64 = 500 * MB;
/// Below this a stream cannot buffer enough to play.
pub const LEAST: u64 = 128 * MB;

#[derive(Debug, Clone)]
pub struct Layout {
    pub data: PathBuf,
    pub state: PathBuf,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub hash: String,
    pub bytes: u64,
    pub used: SystemTime,
}

impl Layout {
    pub fn create(root: &Path) -> std::io::Result<Self> {
        let layout = Self {
            data: root.join("data"),
            state: root.join("state"),
        };
        fs::create_dir_all(&layout.data)?;
        fs::create_dir_all(&layout.state)?;
        Ok(layout)
    }

    /// Before every session: it would reopen everything the last one had open, and
    /// without the addresses that came with the link. Torrents open when they are
    /// asked for. (The list also holds full paths, and on iOS those change with every
    /// update of the app.)
    pub fn forget_session(&self) {
        for entry in fs::read_dir(&self.state).into_iter().flatten().flatten() {
            let path = entry.path();
            let stale = path
                .extension()
                .is_some_and(|e| e == "torrent" || e == "tmp");
            if stale || path.file_name().is_some_and(|n| n == "session.json") {
                let _ = fs::remove_file(path);
            }
        }
    }

    pub fn folder(&self, hash: &str) -> PathBuf {
        self.data.join(hash)
    }
    pub fn meta_file(&self, hash: &str) -> PathBuf {
        self.state.join(format!("{hash}.meta"))
    }
    fn pieces_file(&self, hash: &str) -> PathBuf {
        self.state.join(format!("{hash}.bitv"))
    }
    pub fn dht_file(&self) -> PathBuf {
        self.state.join("dht.json")
    }

    /// The files and the list of pieces only mean something together. The system may
    /// clear one of them, so before a torrent opens, half a cache becomes none.
    pub fn drop_halves(&self, hash: &str) {
        if !self.folder(hash).is_dir() || !self.pieces_file(hash).is_file() {
            let _ = fs::remove_dir_all(self.folder(hash));
            let _ = fs::remove_file(self.pieces_file(hash));
        }
    }

    pub fn remove(&self, hash: &str) {
        let _ = fs::remove_dir_all(self.folder(hash));
        let _ = fs::remove_file(self.pieces_file(hash));
        let _ = fs::remove_file(self.meta_file(hash));
    }

    /// Written next to the real one first, so it is never half there.
    pub fn save_meta(&self, hash: &str, bytes: &[u8]) -> std::io::Result<()> {
        let temporary = self.state.join(format!("{hash}.tmp"));
        fs::write(&temporary, bytes)?;
        fs::rename(temporary, self.meta_file(hash))
    }

    /// Marks a torrent as used now. The folder's own date is the record.
    pub fn touch(&self, hash: &str) {
        if let Ok(folder) = fs::File::open(self.folder(hash)) {
            let _ = folder.set_modified(SystemTime::now());
        }
    }

    /// Oldest first.
    pub fn entries(&self) -> Vec<Entry> {
        let mut entries: Vec<Entry> = fs::read_dir(&self.data)
            .into_iter()
            .flatten()
            .flatten()
            .filter_map(|entry| {
                let hash = entry.file_name().into_string().ok()?;
                Some(Entry {
                    used: entry.metadata().ok()?.modified().ok()?,
                    bytes: size_on_disk(&entry.path()),
                    hash,
                })
            })
            .collect();
        entries.sort_by(|a, b| a.used.cmp(&b.used).then_with(|| a.hash.cmp(&b.hash)));
        entries
    }
}

/// Which entries have to go so that the rest fits in `limit`, oldest first.
pub fn over_limit(entries: &[Entry], limit: u64, in_use: impl Fn(&str) -> bool) -> Vec<String> {
    let mut total: u64 = entries.iter().map(|e| e.bytes).sum();
    let mut out = Vec::new();
    for entry in entries {
        // Asked for nothing at all, empty folders go too.
        if total <= limit && limit > 0 {
            break;
        }
        if in_use(&entry.hash) {
            continue;
        }
        total -= entry.bytes;
        out.push(entry.hash.clone());
    }
    out
}

/// What files really take up. They have holes, so their length says nothing.
pub fn size_on_disk(path: &Path) -> u64 {
    use std::os::unix::fs::MetadataExt;
    let Ok(meta) = fs::symlink_metadata(path) else {
        return 0;
    };
    if !meta.is_dir() {
        return meta.blocks() * 512;
    }
    fs::read_dir(path)
        .into_iter()
        .flatten()
        .flatten()
        .map(|entry| size_on_disk(&entry.path()))
        .sum()
}

pub fn free_bytes(dir: &Path) -> Option<u64> {
    use std::os::unix::ffi::OsStrExt;
    let name = std::ffi::CString::new(dir.as_os_str().as_bytes()).ok()?;
    let mut value = std::mem::MaybeUninit::<libc::statvfs>::uninit();
    // SAFETY: `name` ends with a zero byte and `value` is only read after success.
    let value = unsafe {
        if libc::statvfs(name.as_ptr(), value.as_mut_ptr()) != 0 {
            return None;
        }
        value.assume_init()
    };
    (value.f_bavail as u64).checked_mul(value.f_frsize as u64)
}

/// How much one torrent may keep. `available` is the free space plus what it holds
/// already. `None` when that is too little to play anything.
pub fn window(available: u64, most: u64) -> Option<u64> {
    let room = available.saturating_sub(RESERVE).min(most.max(LEAST));
    if room >= LEAST {
        return Some(room);
    }
    // Better to dip into the reserve than not to play.
    (available >= LEAST * 2).then_some(LEAST)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Duration;

    fn entry(hash: &str, bytes: u64, age: u64) -> Entry {
        Entry {
            hash: hash.into(),
            bytes,
            used: SystemTime::now() - Duration::from_secs(age),
        }
    }

    #[test]
    fn the_oldest_goes_first_and_the_playing_one_stays() {
        let entries = [
            entry("a", 50, 300),
            entry("b", 50, 200),
            entry("c", 50, 100),
        ];
        assert_eq!(over_limit(&entries, 200, |_| false), Vec::<String>::new());
        assert_eq!(over_limit(&entries, 100, |_| false), ["a"]);
        assert_eq!(over_limit(&entries, 100, |h| h == "a"), ["b"]);
        assert_eq!(over_limit(&entries, 10, |h| h == "a"), ["b", "c"]);
        assert_eq!(over_limit(&entries, 0, |_| false), ["a", "b", "c"]);
    }

    #[test]
    fn a_stream_keeps_what_fits() {
        assert_eq!(window(20_000 * MB, 1024 * MB), Some(1024 * MB));
        assert_eq!(window(1_000 * MB, 1024 * MB), Some(500 * MB));
        assert_eq!(window(400 * MB, 1024 * MB), Some(LEAST));
        assert_eq!(window(LEAST * 2 - 1, 1024 * MB), None);
        assert_eq!(window(20_000 * MB, 1), Some(LEAST));
    }

    #[test]
    fn half_a_cache_becomes_none() {
        let dir = tempfile::tempdir().unwrap();
        let layout = Layout::create(dir.path()).unwrap();
        fs::create_dir_all(layout.folder("aa")).unwrap();
        fs::write(layout.folder("aa").join("x.mkv"), b"x").unwrap();
        fs::write(layout.pieces_file("bb"), b"x").unwrap();
        fs::write(layout.meta_file("bb"), b"x").unwrap();
        layout.drop_halves("aa");
        layout.drop_halves("bb");
        assert!(!layout.folder("aa").exists());
        assert!(!layout.pieces_file("bb").exists());
        // Still good: it only says what is in the torrent.
        assert!(layout.meta_file("bb").exists());
    }

    #[test]
    fn using_a_torrent_makes_it_the_newest() {
        let dir = tempfile::tempdir().unwrap();
        let layout = Layout::create(dir.path()).unwrap();
        for hash in ["aa", "bb"] {
            fs::create_dir_all(layout.folder(hash)).unwrap();
            fs::write(layout.folder(hash).join("x.mkv"), vec![1u8; 100_000]).unwrap();
            let old = SystemTime::now() - Duration::from_secs(if hash == "aa" { 900 } else { 600 });
            fs::File::open(layout.folder(hash))
                .unwrap()
                .set_modified(old)
                .unwrap();
        }
        assert_eq!(layout.entries()[0].hash, "aa");
        assert!(layout.entries()[0].bytes >= 100_000);
        layout.touch("aa");
        assert_eq!(layout.entries()[0].hash, "bb");
    }

    #[test]
    fn holes_do_not_count() {
        let dir = tempfile::tempdir().unwrap();
        let file = fs::File::create(dir.path().join("x")).unwrap();
        file.set_len(5 * 1024 * MB).unwrap();
        assert!(size_on_disk(dir.path()) < MB);
        assert!(free_bytes(dir.path()).unwrap() > 0);
    }
}
