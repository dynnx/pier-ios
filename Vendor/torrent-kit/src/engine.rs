//! The running part: one librqbit session, one local web server and what the
//! app has opened.

use std::collections::{HashMap, HashSet};
use std::net::SocketAddr;
use std::num::NonZeroU32;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU16, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError, RwLock};
use std::time::{Duration, Instant};

use librqbit::api::TorrentIdOrHash;
use librqbit::dht::PersistentDhtConfig;
use librqbit::limits::LimitsConfig;
use librqbit::{
    AddTorrent, AddTorrentOptions, AddTorrentResponse, ByteBufOwned, ManagedTorrent,
    PeerConnectionOptions, Session, SessionOptions, SessionPersistenceConfig, TorrentStatsState,
};
use serde::{Deserialize, Serialize};
use tokio::io::{AsyncReadExt, AsyncSeekExt};
use tokio_util::sync::CancellationToken;

use crate::cache::{self, Layout};
use crate::error::{Error, Result};
use crate::link::{info_hash, Link};
use crate::pick::{self, File, Wanted};
use crate::stream::{self, Server};

pub type Handle = Arc<ManagedTorrent>;

/// Looking for people who can say what is in the torrent.
const RESOLVE_TIMEOUT: Duration = Duration::from_secs(45);
/// Opening files and looking at what is there already.
const OPEN_TIMEOUT: Duration = Duration::from_secs(45);
const TRACKER_INTERVAL: Duration = Duration::from_secs(120);
/// Long enough for a player to come back after a seek or a hiccup.
const IN_USE: Duration = Duration::from_secs(120);
const HOUSEKEEPING: Duration = Duration::from_secs(30);
/// Players read the start and the index at the end before anything else.
const PRIME_HEAD: u64 = 8 * 1024 * 1024;
const PRIME_TAIL: u64 = 2 * 1024 * 1024;
const PRIME_TIMEOUT: Duration = Duration::from_secs(30);
const MOST_PEERS_KEPT: usize = 200;
/// Less upload than this and other people stop sending, too.
const LEAST_UPLOAD: u32 = 16 * 1024;

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Options {
    pub cache_dir: String,
    /// For all torrents together. One that plays keeps a window of at most this size.
    pub max_cache_bytes: u64,
    /// Bytes per second, 0 for no limit.
    pub upload_limit: u32,
    pub download_limit: u32,
    /// Connections per torrent.
    pub max_peers: usize,
    /// Find people without a tracker.
    pub dht: bool,
    /// Let other people connect to this device. Off: no open port, no router setup.
    pub allow_inbound: bool,
    /// Also connect to addresses in the home network. For tests.
    pub allow_local_peers: bool,
    /// A torrent that nobody reads stops using the network after this. 0 for never.
    pub idle_pause_seconds: u64,
}

impl Default for Options {
    fn default() -> Self {
        Self {
            cache_dir: String::new(),
            max_cache_bytes: 1024 * 1024 * 1024,
            upload_limit: 256 * 1024,
            download_limit: 0,
            max_peers: 70,
            dht: true,
            allow_inbound: false,
            allow_local_peers: false,
            idle_pause_seconds: 300,
        }
    }
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct AddRequest {
    /// A magnet link or an info hash.
    pub link: String,
    pub trackers: Vec<String>,
    pub file_idx: Option<usize>,
    pub filename: Option<String>,
    pub season: Option<u32>,
    pub episode: Option<u32>,
    pub timeout_seconds: Option<u64>,
    /// Any text of the app's choice, for `cancel_add`.
    pub request_id: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
pub struct FileInfo {
    pub idx: usize,
    pub name: String,
    pub length: u64,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Added {
    pub info_hash: String,
    pub name: String,
    pub files: Vec<FileInfo>,
    pub file_idx: usize,
    pub stream_url: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Stats {
    pub info_hash: String,
    /// starting, live, finished, paused or error
    pub state: &'static str,
    pub error: Option<String>,
    pub peers: usize,
    pub seeders: usize,
    /// Addresses known, connected or not.
    pub peers_known: usize,
    /// Bytes per second.
    pub download_speed: u64,
    pub upload_speed: u64,
    /// The file that plays: bytes of it on this device, and how many there are.
    pub file_idx: Option<usize>,
    pub downloaded: u64,
    pub total: u64,
    /// `downloaded / total`, 0 to 1.
    pub progress: f64,
    pub fetched: u64,
    pub readers: usize,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Port {
    pub port: u16,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Revived {
    pub port: u16,
    /// Addresses from before no longer work: ask for new ones.
    pub port_changed: bool,
    /// Connections were cut, so a player has to open its address again.
    pub restarted: bool,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Swept {
    pub cache_bytes: u64,
    pub freed_bytes: u64,
    pub removed: usize,
}

/// What the app and the player do with one torrent.
pub struct Slot {
    hash: String,
    /// Held while the torrent is opened, paused or removed.
    work: tokio::sync::Mutex<()>,
    resolving: tokio::sync::Mutex<()>,
    /// Removed: whoever still holds this one must not bring it back.
    closed: AtomicBool,
    readers: AtomicUsize,
    file_idx: Mutex<Option<usize>>,
    used: Mutex<Option<Instant>>,
    sources: Mutex<Sources>,
}

#[derive(Debug, Clone, Default)]
struct Sources {
    trackers: Vec<String>,
    peers: Vec<SocketAddr>,
}

impl Slot {
    fn new(hash: &str) -> Self {
        Self {
            hash: hash.to_string(),
            work: Default::default(),
            resolving: Default::default(),
            closed: AtomicBool::new(false),
            readers: AtomicUsize::new(0),
            file_idx: Mutex::new(None),
            used: Mutex::new(None),
            sources: Default::default(),
        }
    }

    fn touch(&self) {
        *lock(&self.used) = Some(Instant::now());
    }

    fn unused_for(&self) -> Option<Duration> {
        lock(&self.used).map(|at| at.elapsed())
    }

    fn in_use(&self) -> bool {
        self.readers.load(Ordering::Relaxed) > 0 || self.unused_for().is_some_and(|t| t < IN_USE)
    }
}

/// Counts a player that reads, for as long as it exists.
pub struct Reader(Arc<Slot>);

impl Reader {
    fn new(slot: Arc<Slot>) -> Self {
        slot.readers.fetch_add(1, Ordering::Relaxed);
        Self(slot)
    }
}

impl Drop for Reader {
    fn drop(&mut self) {
        self.0.touch();
        self.0.readers.fetch_sub(1, Ordering::Relaxed);
    }
}

pub struct Engine {
    options: Options,
    layout: Layout,
    /// Part of every address, so other apps on the device cannot guess one.
    token: String,
    session: RwLock<Arc<Session>>,
    server: Mutex<Option<Server>>,
    /// Kept when the server is gone, to come back with the same addresses.
    port: AtomicU16,
    slots: Mutex<HashMap<String, Arc<Slot>>>,
    adds: Mutex<HashMap<String, CancellationToken>>,
    /// One start, stop or revive at a time.
    transition: tokio::sync::Mutex<()>,
    stopped: CancellationToken,
}

/// A panic elsewhere must not make the engine unusable.
pub fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

impl Engine {
    pub async fn start(options: Options) -> Result<Arc<Self>> {
        if options.cache_dir.is_empty() {
            return Err(Error::bad_request("cacheDir is missing"));
        }
        raise_file_limit();
        librqbit::set_peer_limit(options.max_peers.clamp(5, 500));
        librqbit::dht::set_allow_local_addrs(options.allow_local_peers);
        // Never 0: that would download whole files. Each torrent that opens sets it anew.
        librqbit::set_storage_budget(options.max_cache_bytes.max(cache::LEAST));

        let layout = Layout::create(&PathBuf::from(&options.cache_dir)).map_err(Error::failed)?;
        let session = open_session(&options, &layout).await?;
        let engine = Arc::new(Self {
            options,
            layout,
            token: format!("{:032x}", rand::random::<u128>()),
            session: RwLock::new(session),
            server: Mutex::new(None),
            port: AtomicU16::new(0),
            slots: Default::default(),
            adds: Default::default(),
            transition: Default::default(),
            stopped: CancellationToken::new(),
        });
        match Server::start(&engine, None).await {
            Ok(server) => engine.use_server(server),
            Err(error) => {
                engine.session().cancellation_token().cancel();
                return Err(error);
            }
        }
        tokio::spawn(housekeeping(
            Arc::downgrade(&engine),
            engine.stopped.clone(),
        ));
        Ok(engine)
    }

    pub async fn stop(&self) {
        let _one = self.transition.lock().await;
        self.stopped.cancel();
        for (_, add) in lock(&self.adds).drain() {
            add.cancel();
        }
        if let Some(server) = lock(&self.server).take() {
            server.stop();
        }
        let session = self.session();
        session.stop().await;
    }

    pub fn port(&self) -> u16 {
        self.port.load(Ordering::Relaxed)
    }

    fn use_server(&self, server: Server) {
        self.port.store(server.port, Ordering::Relaxed);
        *lock(&self.server) = Some(server);
    }

    pub fn token(&self) -> &str {
        &self.token
    }

    pub fn session(&self) -> Arc<Session> {
        self.session
            .read()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()
    }

    pub fn handle(&self, hash: &str) -> Option<Handle> {
        self.session().get(TorrentIdOrHash::parse(hash).ok()?)
    }

    fn slot(&self, hash: &str) -> Arc<Slot> {
        lock(&self.slots)
            .entry(hash.to_string())
            .or_insert_with(|| Arc::new(Slot::new(hash)))
            .clone()
    }

    fn known_slot(&self, hash: &str) -> Result<Arc<Slot>> {
        let hash = info_hash(hash).ok_or_else(Error::bad_link)?;
        lock(&self.slots)
            .get(&hash)
            .cloned()
            .ok_or_else(Error::not_found)
    }

    // ---- add ----------------------------------------------------------------

    pub async fn add(self: &Arc<Self>, request: AddRequest) -> Result<Added> {
        let link = Link::parse(&request.link, &request.trackers)?;
        let cancel = self.stopped.child_token();
        let id = request.request_id.clone();
        if let Some(id) = &id {
            lock(&self.adds).insert(id.clone(), cancel.clone());
        }
        let mut result = self.add_inner(&link, &request, &cancel).await;
        if matches!(&result, Err(error) if error.code == "not_found") {
            // Removed at the same moment. This request came later, so it counts.
            result = self.add_inner(&link, &request, &cancel).await;
        }
        if let Some(id) = &id {
            lock(&self.adds).remove(id);
        }
        result
    }

    pub fn cancel_add(&self, request_id: &str) -> bool {
        match lock(&self.adds).get(request_id) {
            Some(cancel) => {
                cancel.cancel();
                true
            }
            None => false,
        }
    }

    async fn add_inner(
        self: &Arc<Self>,
        link: &Link,
        request: &AddRequest,
        cancel: &CancellationToken,
    ) -> Result<Added> {
        let wait = request
            .timeout_seconds
            .map_or(RESOLVE_TIMEOUT, |s| Duration::from_secs(s.clamp(5, 300)));
        let slot = self.slot(&link.hash);
        {
            let mut sources = lock(&slot.sources);
            for tracker in &link.trackers {
                if !sources.trackers.contains(tracker) {
                    sources.trackers.push(tracker.clone());
                }
            }
            sources.peers.extend(link.peers.iter().copied());
        }
        let meta = tokio::select! {
            meta = self.resolve(&slot, link, wait) => meta?,
            _ = cancel.cancelled() => return Err(Error::cancelled()),
        };
        let wanted = Wanted {
            file_idx: request.file_idx,
            filename: request.filename.clone().filter(|n| !n.trim().is_empty()),
            episode: request.season.zip(request.episode),
        };
        let file_idx = pick::pick(&meta.files, &wanted)?;
        // From here on it runs to its end, so nothing is left half open.
        let handle = self.open(&slot, file_idx).await?;
        if cancel.is_cancelled() {
            let _ = self.pause_slot(&slot).await;
            return Err(Error::cancelled());
        }
        self.prime(&slot, handle, file_idx);
        Ok(Added {
            stream_url: self.address(&link.hash, file_idx, &meta.files),
            info_hash: link.hash.clone(),
            name: meta.name,
            files: meta
                .files
                .into_iter()
                .map(|f| FileInfo {
                    idx: f.idx,
                    name: f.path,
                    length: f.length,
                })
                .collect(),
            file_idx,
        })
    }

    /// What is in the torrent: from last time, or from people who have it.
    async fn resolve(&self, slot: &Slot, link: &Link, wait: Duration) -> Result<Meta> {
        let _one = slot.resolving.lock().await;
        if let Some(meta) = self.saved_meta(&link.hash) {
            return Ok(meta);
        }
        let ask = async {
            loop {
                let session = self.session();
                let options = AddTorrentOptions {
                    list_only: true,
                    initial_peers: (!link.peers.is_empty()).then(|| link.peers.clone()),
                    peer_opts: Some(peer_options()),
                    force_tracker_interval: Some(TRACKER_INTERVAL),
                    ..Default::default()
                };
                let asked = session.add_torrent(AddTorrent::from_url(link.magnet()), Some(options));
                tokio::select! {
                    answer = asked => return answer,
                    // The engine was exchanged by `revive`. The new one goes on.
                    _ = session.cancellation_token().cancelled() => {
                        tokio::time::sleep(Duration::from_millis(250)).await;
                    }
                }
            }
        };
        let listed = match tokio::time::timeout(wait, ask).await {
            Ok(Ok(AddTorrentResponse::ListOnly(listed))) => listed,
            Ok(Ok(_)) => return Err(Error::failed("unexpected answer")),
            Ok(Err(error)) => return Err(resolve_error(&format!("{error:#}"))),
            Err(_) => return Err(Error::no_peers()),
        };
        let meta = Meta::parse(&listed.torrent_bytes)?;
        self.layout
            .save_meta(&link.hash, &listed.torrent_bytes)
            .map_err(Error::failed)?;
        let mut sources = lock(&slot.sources);
        sources.peers.extend(listed.seen_peers);
        let mut seen = HashSet::new();
        sources.peers.retain(|p| seen.insert(*p));
        sources.peers.truncate(MOST_PEERS_KEPT);
        Ok(meta)
    }

    fn saved_meta(&self, hash: &str) -> Option<Meta> {
        let bytes = std::fs::read(self.layout.meta_file(hash)).ok()?;
        let meta = Meta::parse(&bytes).ok().filter(|meta| meta.hash == hash);
        if meta.is_none() {
            let _ = std::fs::remove_file(self.layout.meta_file(hash));
        }
        meta
    }

    /// Makes the torrent ready to read `file_idx`, whatever state it is in.
    async fn open(self: &Arc<Self>, slot: &Arc<Slot>, file_idx: usize) -> Result<Handle> {
        let (engine, slot) = (self.clone(), slot.clone());
        // On its own task: when a player hangs up, the request it made is dropped at
        // whatever point it has reached.
        tokio::spawn(async move { engine.open_inner(&slot, file_idx).await })
            .await
            .map_err(Error::failed)?
    }

    async fn open_inner(&self, slot: &Arc<Slot>, file_idx: usize) -> Result<Handle> {
        let _work = slot.work.lock().await;
        if self.stopped.is_cancelled() {
            return Err(Error::not_running());
        }
        if slot.closed.load(Ordering::Relaxed) {
            return Err(Error::not_found());
        }
        slot.touch();
        let session = self.session();
        let mut handle = self.handle(&slot.hash);
        if let Some(broken) = &handle {
            if matches!(broken.stats().state, TorrentStatsState::Error) {
                // What broke it (a full disk, a cache the system cleared) may be over.
                let id = TorrentIdOrHash::Hash(broken.info_hash());
                session.delete(id, false).await.map_err(Error::failed)?;
                handle = None;
            }
        }
        if handle.is_none() || self.options.max_cache_bytes > 0 {
            self.make_room(&slot.hash).await?;
        }
        let handle = match handle {
            Some(handle) => {
                let exists = handle.with_metadata(|m| file_idx < m.file_infos.len());
                if !exists.unwrap_or(false) {
                    return Err(Error::not_found());
                }
                let selected = handle.only_files().unwrap_or_default();
                if !selected.contains(&file_idx) {
                    let mut files = HashSet::from([file_idx]);
                    if slot.readers.load(Ordering::Relaxed) > 0 {
                        files.extend(selected);
                    }
                    wait_until_open(&handle).await?;
                    session
                        .update_only_files(&handle, &files)
                        .await
                        .map_err(|e| Error::failed(format!("{e:#}")))?;
                }
                handle
            }
            None => {
                let bytes = std::fs::read(self.layout.meta_file(&slot.hash))
                    .map_err(|_| Error::not_found())?;
                let files = Meta::parse(&bytes)?.files;
                if !files.iter().any(|f| f.idx == file_idx) {
                    return Err(Error::not_found());
                }
                self.layout.drop_halves(&slot.hash);
                let sources = lock(&slot.sources).clone();
                let options = AddTorrentOptions {
                    only_files: Some(vec![file_idx]),
                    overwrite: true,
                    // Nothing but this engine writes here, and whether the list of
                    // pieces is right gets checked with samples.
                    skip_initial_check: true,
                    output_folder: Some(
                        self.layout
                            .folder(&slot.hash)
                            .to_string_lossy()
                            .into_owned(),
                    ),
                    peer_opts: Some(peer_options()),
                    force_tracker_interval: Some(TRACKER_INTERVAL),
                    initial_peers: (!sources.peers.is_empty()).then_some(sources.peers),
                    trackers: Some(sources.trackers),
                    ..Default::default()
                };
                session
                    .add_torrent(AddTorrent::from_bytes(bytes), Some(options))
                    .await
                    .map_err(|e| Error::failed(format!("{e:#}")))?
                    .into_handle()
                    .ok_or_else(|| Error::failed("unexpected answer"))?
            }
        };
        wait_until_open(&handle).await?;
        if handle.is_paused() {
            session
                .unpause(&handle)
                .await
                .map_err(|e| Error::failed(format!("{e:#}")))?;
        }
        *lock(&slot.file_idx) = Some(file_idx);
        self.layout.touch(&slot.hash);
        slot.touch();
        Ok(handle)
    }

    /// Asks for what every player reads first, so it is on its way already.
    fn prime(&self, slot: &Arc<Slot>, handle: Handle, file_idx: usize) {
        let slot = slot.clone();
        let stopped = self.session().cancellation_token().clone();
        tokio::spawn(async move {
            let read = |from_end: bool| {
                let handle = handle.clone();
                async move {
                    let mut file = handle.stream(file_idx).ok()?;
                    let mut left = PRIME_HEAD.min(file.len());
                    if from_end {
                        left = PRIME_TAIL.min(file.len());
                        let start = file.len() - left;
                        file.seek(std::io::SeekFrom::Start(start)).await.ok()?;
                    }
                    let mut buffer = vec![0u8; 64 * 1024];
                    while left > 0 {
                        let read = file.read(&mut buffer).await.ok().filter(|n| *n > 0)?;
                        left = left.saturating_sub(read as u64);
                    }
                    Some(())
                }
            };
            let both = async { tokio::join!(read(false), read(true)) };
            tokio::select! {
                _ = tokio::time::timeout(PRIME_TIMEOUT, both) => {}
                _ = stopped.cancelled() => {}
            }
            drop(slot);
        });
    }

    // ---- addresses ----------------------------------------------------------

    fn address(&self, hash: &str, file_idx: usize, files: &[File]) -> String {
        let name = files
            .iter()
            .find(|f| f.idx == file_idx)
            .map_or("video", |f| f.path.rsplit('/').next().unwrap_or("video"));
        // The name is only there for players that look at the ending.
        let name: String = url::form_urlencoded::byte_serialize(name.as_bytes()).collect();
        let name = name.replace('+', "%20");
        format!(
            "http://127.0.0.1:{}/{}/stream/{hash}/{file_idx}/{name}",
            self.port(),
            self.token
        )
    }

    pub fn stream_url(&self, hash: &str, file_idx: Option<usize>) -> Result<String> {
        let slot = self.known_slot(hash)?;
        let meta = self.saved_meta(&slot.hash).ok_or_else(Error::not_found)?;
        let file_idx = file_idx
            .or(*lock(&slot.file_idx))
            .filter(|idx| meta.files.iter().any(|f| f.idx == *idx))
            .ok_or_else(Error::not_found)?;
        Ok(self.address(&slot.hash, file_idx, &meta.files))
    }

    /// For the web server: a player wants to read.
    pub async fn read(self: &Arc<Self>, hash: &str, file_idx: usize) -> Result<(Handle, Reader)> {
        let slot = self.known_slot(hash)?;
        let reader = Reader::new(slot.clone());
        let handle = self.open(&slot, file_idx).await?;
        Ok((handle, reader))
    }

    // ---- the rest -----------------------------------------------------------

    pub fn stats(&self, hash: &str) -> Result<Stats> {
        let slot = self.known_slot(hash)?;
        let file_idx = *lock(&slot.file_idx);
        let readers = slot.readers.load(Ordering::Relaxed);
        let Some(handle) = self.handle(&slot.hash) else {
            // Between two engines, or still looking for what is in it.
            return Ok(Stats {
                info_hash: slot.hash.clone(),
                state: "starting",
                error: None,
                peers: 0,
                seeders: 0,
                peers_known: 0,
                download_speed: 0,
                upload_speed: 0,
                file_idx,
                downloaded: 0,
                total: 0,
                progress: 0.0,
                fetched: 0,
                readers,
            });
        };
        let stats = handle.stats();
        let total = file_idx
            .and_then(|idx| {
                handle
                    .with_metadata(|m| m.file_infos.get(idx).map(|f| f.len))
                    .ok()?
            })
            .unwrap_or(stats.total_bytes);
        let downloaded = file_idx
            .and_then(|idx| stats.file_progress.get(idx).copied())
            .unwrap_or(0);
        let live = stats.live.as_ref();
        let peers = live.map(|l| &l.snapshot.peer_stats);
        let bytes = |mib: f64| (mib * 1024.0 * 1024.0).max(0.0) as u64;
        Ok(Stats {
            info_hash: slot.hash.clone(),
            state: match stats.state {
                TorrentStatsState::Initializing => "starting",
                TorrentStatsState::Live if total > 0 && downloaded >= total => "finished",
                TorrentStatsState::Live => "live",
                TorrentStatsState::Paused => "paused",
                TorrentStatsState::Error => "error",
            },
            error: stats.error.map(|e| Error::failed(e).message),
            peers: peers.map_or(0, |p| p.live),
            seeders: peers.map_or(0, |p| p.seeders),
            peers_known: peers.map_or(0, |p| p.seen),
            download_speed: live.map_or(0, |l| bytes(l.download_speed.mbps)),
            upload_speed: live.map_or(0, |l| bytes(l.upload_speed.mbps)),
            file_idx,
            downloaded,
            total,
            progress: if total == 0 {
                0.0
            } else {
                (downloaded as f64 / total as f64).min(1.0)
            },
            fetched: live.map_or(0, |l| l.snapshot.fetched_bytes),
            readers,
        })
    }

    pub async fn pause(&self, hash: &str) -> Result<()> {
        let slot = self.known_slot(hash)?;
        self.pause_slot(&slot).await
    }

    async fn pause_slot(&self, slot: &Slot) -> Result<()> {
        let _work = slot.work.lock().await;
        self.pause_locked(slot).await?;
        // Done with it, so the cache may have the space.
        *lock(&slot.used) = None;
        Ok(())
    }

    async fn pause_locked(&self, slot: &Slot) -> Result<()> {
        if let Some(handle) = self.handle(&slot.hash) {
            let _ = wait_until_open(&handle).await;
            if matches!(handle.stats().state, TorrentStatsState::Live) {
                self.session()
                    .pause(&handle)
                    .await
                    .map_err(|e| Error::failed(format!("{e:#}")))?;
            }
        }
        Ok(())
    }

    pub async fn resume(self: &Arc<Self>, hash: &str) -> Result<()> {
        let slot = self.known_slot(hash)?;
        let file_idx = (*lock(&slot.file_idx)).ok_or_else(Error::not_found)?;
        self.open(&slot, file_idx).await.map(|_| ())
    }

    /// Closes the torrent. Kept files make it start at once next time.
    pub async fn remove(&self, hash: &str, delete_files: bool) -> Result<()> {
        let hash = info_hash(hash).ok_or_else(Error::bad_link)?;
        let slot = self.slot(&hash);
        let _work = slot.work.lock().await;
        self.remove_locked(&slot, delete_files).await
    }

    async fn remove_locked(&self, slot: &Slot, delete_files: bool) -> Result<()> {
        let closed = match self.handle(&slot.hash) {
            Some(handle) => {
                let id = TorrentIdOrHash::Hash(handle.info_hash());
                self.session().delete(id, false).await
            }
            None => Ok(()),
        };
        if delete_files {
            self.layout.remove(&slot.hash);
        }
        slot.closed.store(true, Ordering::Relaxed);
        lock(&self.slots).remove(&slot.hash);
        closed.map_err(|e| Error::failed(format!("{e:#}")))
    }

    /// Frees space until `limit` is met, oldest first. What plays stays.
    pub async fn sweep(&self, limit: Option<u64>) -> Swept {
        let limit = limit.unwrap_or(self.options.max_cache_bytes);
        let entries = self.entries().await;
        let before: u64 = entries.iter().map(|e| e.bytes).sum();
        let busy = |hash: &str| {
            lock(&self.slots)
                .get(hash)
                .is_some_and(|slot| slot.in_use())
        };
        let (mut freed, mut removed) = (0, 0);
        for hash in cache::over_limit(&entries, limit, busy) {
            let bytes = entries
                .iter()
                .find(|e| e.hash == hash)
                .map_or(0, |e| e.bytes);
            if info_hash(&hash).is_none() {
                // Not one of ours, but it is in our folder.
                let _ = std::fs::remove_dir_all(self.layout.folder(&hash));
            } else {
                let slot = self.slot(&hash);
                // Being opened right now, so in use after all.
                let Ok(_work) = slot.work.try_lock() else {
                    continue;
                };
                if slot.in_use() || self.remove_locked(&slot, true).await.is_err() {
                    continue;
                }
            }
            freed += bytes;
            removed += 1;
        }
        Swept {
            cache_bytes: before.saturating_sub(freed),
            freed_bytes: freed,
            removed,
        }
    }

    async fn entries(&self) -> Vec<cache::Entry> {
        let layout = self.layout.clone();
        tokio::task::spawn_blocking(move || layout.entries())
            .await
            .unwrap_or_default()
    }

    /// Decides how much of a file may be on the device at once.
    async fn make_room(&self, hash: &str) -> Result<()> {
        let window = || {
            let free = cache::free_bytes(&self.layout.data)?;
            let held = cache::size_on_disk(&self.layout.folder(hash));
            cache::window(free + held, self.options.max_cache_bytes)
        };
        // An unknown amount of free space is no reason not to play.
        let unknown = cache::free_bytes(&self.layout.data).is_none();
        let wanted = self.options.max_cache_bytes.max(cache::LEAST);
        let mut room = if unknown { Some(wanted) } else { window() };
        if room.is_none_or(|room| room < wanted) {
            self.sweep(Some(0)).await;
            room = if unknown { Some(wanted) } else { window() };
        }
        librqbit::set_storage_budget(room.ok_or_else(Error::no_space)?);
        Ok(())
    }

    /// After the app was in the background: iOS may have killed every connection,
    /// the local web server's included, without telling anyone.
    pub async fn revive(self: &Arc<Self>) -> Result<Revived> {
        let _one = self.transition.lock().await;
        if self.stopped.is_cancelled() {
            return Err(Error::not_running());
        }
        let port = self.port();
        let session = self.session();
        let dht_dead = session
            .get_dht()
            .is_some_and(|dht| dht.cancellation_token().is_cancelled());
        if !dht_dead && stream::is_alive(port, &self.token).await {
            return Ok(Revived {
                port,
                port_changed: false,
                restarted: false,
            });
        }
        let slots: Vec<Arc<Slot>> = lock(&self.slots).values().cloned().collect();
        // Nothing may be halfway open while the engine below is exchanged.
        let mut held = Vec::new();
        for slot in &slots {
            held.push(slot.work.lock().await);
        }
        let playing: Vec<(Arc<Slot>, usize)> = slots
            .iter()
            .filter(|slot| {
                self.handle(&slot.hash)
                    .is_some_and(|h| matches!(h.stats().state, TorrentStatsState::Live))
            })
            .filter_map(|slot| Some((slot.clone(), (*lock(&slot.file_idx))?)))
            .collect();
        if let Some(server) = lock(&self.server).take() {
            server.stop();
        }
        session.stop().await;
        let fresh = open_session(&self.options, &self.layout).await?;
        *self.session.write().unwrap_or_else(PoisonError::into_inner) = fresh;
        drop(session);
        drop(held);

        let server = Server::start(self, Some(port)).await?;
        let new_port = server.port;
        self.use_server(server);
        for (slot, file_idx) in playing {
            let engine = self.clone();
            tokio::spawn(async move { engine.open(&slot, file_idx).await.map(|_| ()) });
        }
        Ok(Revived {
            port: new_port,
            port_changed: new_port != port,
            restarted: true,
        })
    }

    #[cfg(test)]
    pub fn kill_server(&self) {
        if let Some(server) = lock(&self.server).as_ref() {
            server.stop();
        }
    }
}

async fn housekeeping(engine: std::sync::Weak<Engine>, stopped: CancellationToken) {
    loop {
        tokio::select! {
            _ = tokio::time::sleep(HOUSEKEEPING) => {}
            _ = stopped.cancelled() => return,
        }
        let Some(engine) = engine.upgrade() else {
            return;
        };
        let slots: Vec<Arc<Slot>> = lock(&engine.slots).values().cloned().collect();
        let idle = Duration::from_secs(engine.options.idle_pause_seconds);
        for slot in slots {
            if slot.readers.load(Ordering::Relaxed) > 0 {
                engine.layout.touch(&slot.hash);
                // Other apps use the same disk, so what fits changes while it plays.
                if let Ok(_work) = slot.work.try_lock() {
                    let _ = engine.make_room(&slot.hash).await;
                }
            } else if !idle.is_zero() && slot.unused_for().is_none_or(|t| t > idle) {
                if let Ok(_work) = slot.work.try_lock() {
                    let _ = engine.pause_locked(&slot).await;
                }
            }
        }
        engine.sweep(None).await;
    }
}

struct Meta {
    hash: String,
    name: String,
    files: Vec<File>,
}

impl Meta {
    fn parse(bytes: &[u8]) -> Result<Self> {
        let torrent = librqbit::torrent_from_bytes::<ByteBufOwned>(bytes)
            .map_err(|e| Error::failed(format!("{e:#}")))?;
        let mut files = Vec::new();
        for (idx, file) in torrent
            .info
            .iter_file_details()
            .map_err(|e| Error::failed(format!("{e:#}")))?
            .enumerate()
        {
            if file.attrs().padding {
                continue;
            }
            files.push(File {
                idx,
                path: file
                    .filename
                    .to_string()
                    .map_err(|e| Error::failed(format!("{e:#}")))?,
                length: file.len,
            });
        }
        let name = torrent
            .info
            .name
            .as_ref()
            .map(|n| String::from_utf8_lossy(n.as_ref()).into_owned());
        Ok(Self {
            hash: torrent.info_hash.as_string(),
            name: name.unwrap_or_default(),
            files,
        })
    }
}

async fn open_session(options: &Options, layout: &Layout) -> Result<Arc<Session>> {
    layout.forget_session();
    let make = |dht: bool, remembered: bool, inbound: bool| {
        let limit = |bytes: u32, least: u32| {
            NonZeroU32::new(bytes).map(|b| b.max(NonZeroU32::new(least).unwrap_or(NonZeroU32::MIN)))
        };
        SessionOptions {
            disable_dht: !dht,
            disable_dht_persistence: !remembered,
            dht_config: Some(PersistentDhtConfig {
                dump_interval: Some(Duration::from_secs(20)),
                config_filename: Some(layout.dht_file()),
            }),
            fastresume: true,
            persistence: Some(SessionPersistenceConfig::Json {
                folder: Some(layout.state.clone()),
            }),
            peer_opts: Some(peer_options()),
            listen_port_range: inbound.then_some(42000..42020),
            enable_upnp_port_forwarding: inbound,
            ratelimits: LimitsConfig {
                upload_bps: limit(options.upload_limit, LEAST_UPLOAD),
                download_bps: limit(options.download_limit, LEAST_UPLOAD),
            },
            ..Default::default()
        }
    };
    // With fewer and fewer parts, so one broken file or taken port is not the end.
    let mut last = None;
    for (dht, remembered, inbound) in [
        (options.dht, true, options.allow_inbound),
        (options.dht, false, false),
        (false, false, false),
    ] {
        match Session::new_with_opts(layout.data.clone(), make(dht, remembered, inbound)).await {
            Ok(session) => return Ok(session),
            Err(error) => last = Some(format!("{error:#}")),
        }
        let _ = std::fs::remove_file(layout.dht_file());
    }
    Err(Error::failed(last.unwrap_or_default()))
}

fn peer_options() -> PeerConnectionOptions {
    PeerConnectionOptions {
        connect_timeout: Some(Duration::from_secs(4)),
        read_write_timeout: Some(Duration::from_secs(10)),
        keep_alive_interval: None,
    }
}

async fn wait_until_open(handle: &Handle) -> Result<()> {
    match tokio::time::timeout(OPEN_TIMEOUT, handle.wait_until_initialized()).await {
        Ok(Ok(())) => Ok(()),
        Ok(Err(error)) => Err(Error::failed(format!("{error:#}"))),
        Err(_) => Err(Error::timed_out()),
    }
}

fn resolve_error(text: &str) -> Error {
    if text.contains("no known way to resolve peers") || text.contains("exhausted") {
        return Error::no_peers();
    }
    Error::failed(text)
}

/// Apple allows an app 256 open files at first. Every person and every file of a
/// torrent needs one.
fn raise_file_limit() {
    let mut limit = libc::rlimit {
        rlim_cur: 0,
        rlim_max: 0,
    };
    // SAFETY: both calls only read or write the struct passed in.
    unsafe {
        if libc::getrlimit(libc::RLIMIT_NOFILE, &mut limit) != 0 {
            return;
        }
        for wanted in [8192, 4096, 2048, 1024] {
            if limit.rlim_cur >= wanted {
                return;
            }
            let new = libc::rlimit {
                rlim_cur: wanted.min(limit.rlim_max),
                rlim_max: limit.rlim_max,
            };
            if libc::setrlimit(libc::RLIMIT_NOFILE, &new) == 0 {
                return;
            }
        }
    }
}
