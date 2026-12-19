//! The whole way from a link to bytes over HTTP. All but the last test download
//! from a second engine on this computer and use no network.

use std::path::Path;
use std::sync::Arc;
use std::time::{Duration, Instant};

use librqbit::{AddTorrent, AddTorrentOptions, CreateTorrentOptions, Session, SessionOptions};
use reqwest::StatusCode;
use tempfile::TempDir;

use crate::cache::size_on_disk;
use crate::engine::{AddRequest, Engine, Options};

const MIB: usize = 1024 * 1024;
/// Some settings of the engine count for the whole process.
static ONE: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

struct Sharer {
    _dir: TempDir,
    _session: Arc<Session>,
    hash: String,
    magnet: String,
    files: Vec<(String, Vec<u8>)>,
}

fn noise(length: usize, mut seed: u64) -> Vec<u8> {
    let mut out = Vec::with_capacity(length + 8);
    while out.len() < length {
        seed ^= seed << 13;
        seed ^= seed >> 7;
        seed ^= seed << 17;
        out.extend_from_slice(&seed.to_le_bytes());
    }
    out.truncate(length);
    out
}

async fn share(files: &[(&str, usize)]) -> Sharer {
    librqbit::dht::set_allow_local_addrs(true);
    let dir = tempfile::tempdir().unwrap();
    let folder = dir.path().join("Show");
    std::fs::create_dir(&folder).unwrap();
    let seed = rand::random::<u64>() | 1;
    let files: Vec<_> = files
        .iter()
        .enumerate()
        .map(|(i, (name, length))| {
            let data = noise(*length, seed.wrapping_add(i as u64 * 977));
            std::fs::write(folder.join(name), &data).unwrap();
            (name.to_string(), data)
        })
        .collect();
    let torrent = librqbit::create_torrent(
        &folder,
        CreateTorrentOptions {
            name: None,
            piece_length: Some(MIB as u32),
        },
    )
    .await
    .unwrap();
    let session = Session::new_with_opts(
        dir.path().into(),
        SessionOptions {
            disable_dht: true,
            listen_port_range: Some(42100..42200),
            ..Default::default()
        },
    )
    .await
    .unwrap();
    let handle = session
        .add_torrent(
            AddTorrent::from_bytes(torrent.as_bytes().unwrap()),
            Some(AddTorrentOptions {
                overwrite: true,
                output_folder: Some(folder.to_string_lossy().into_owned()),
                ..Default::default()
            }),
        )
        .await
        .unwrap()
        .into_handle()
        .unwrap();
    handle.wait_until_completed().await.unwrap();
    let hash = torrent.info_hash().as_string();
    let port = session.tcp_listen_port().unwrap();
    Sharer {
        magnet: format!("magnet:?xt=urn:btih:{hash}&tr=http%3A%2F%2F127.0.0.1%3A9%2Fannounce&x.pe=127.0.0.1:{port}"),
        hash,
        files,
        _dir: dir,
        _session: session,
    }
}

impl Sharer {
    fn file(&self, name: &str) -> &[u8] {
        &self.files.iter().find(|(n, _)| n == name).unwrap().1
    }
}

fn options(dir: &Path) -> Options {
    Options {
        cache_dir: dir.to_string_lossy().into_owned(),
        dht: false,
        allow_local_peers: true,
        upload_limit: 0,
        ..Default::default()
    }
}

fn add(link: &str) -> AddRequest {
    AddRequest {
        link: link.into(),
        timeout_seconds: Some(20),
        ..Default::default()
    }
}

async fn get(url: &str, range: Option<String>) -> (StatusCode, Option<String>, Vec<u8>) {
    let mut request = reqwest::Client::new().get(url);
    if let Some(range) = range {
        request = request.header("Range", range);
    }
    let answer = request.send().await.unwrap();
    let range = answer
        .headers()
        .get("content-range")
        .map(|v| v.to_str().unwrap().to_owned());
    (answer.status(), range, answer.bytes().await.unwrap().into())
}

fn two_episodes() -> Vec<(&'static str, usize)> {
    vec![
        ("Show.S01E01.mkv", 24 * MIB + 5),
        ("Show.S01E02.mkv", 20 * MIB + 77),
        ("read me.txt", 100),
    ]
}

#[tokio::test(flavor = "multi_thread")]
async fn from_a_link_to_bytes() {
    let _one = ONE.lock().await;
    let sharer = share(&two_episodes()).await;
    let cache = tempfile::tempdir().unwrap();
    let engine = Engine::start(options(cache.path())).await.unwrap();
    let request = AddRequest {
        season: Some(1),
        episode: Some(2),
        ..add(&sharer.magnet)
    };
    let added = engine.add(request.clone()).await.unwrap();
    assert_eq!(added.info_hash, sharer.hash);
    assert_eq!(added.name, "Show");
    assert_eq!(added.files.len(), 3);
    assert_eq!(added.files[added.file_idx].name, "Show.S01E02.mkv");
    assert!(added.stream_url.ends_with("/Show.S01E02.mkv"));
    let data = sharer.file("Show.S01E02.mkv");
    let len = data.len();

    // The very end first, as players do to read the index.
    let (status, range, body) =
        get(&added.stream_url, Some(format!("bytes={}-", len - 70_000))).await;
    assert_eq!(status, StatusCode::PARTIAL_CONTENT);
    assert_eq!(
        range.unwrap(),
        format!("bytes {}-{}/{len}", len - 70_000, len - 1)
    );
    assert!(body == data[len - 70_000..]);
    // Across pieces in the middle.
    let (status, _, body) = get(&added.stream_url, Some("bytes=9000000-13000000".into())).await;
    assert_eq!(status, StatusCode::PARTIAL_CONTENT);
    assert!(body == data[9_000_000..=13_000_000]);
    let (_, _, body) = get(&added.stream_url, Some("bytes=-5".into())).await;
    assert!(body == data[len - 5..]);
    let (status, range, _) = get(&added.stream_url, Some(format!("bytes={len}-"))).await;
    assert_eq!(status, StatusCode::RANGE_NOT_SATISFIABLE);
    assert_eq!(range.unwrap(), format!("bytes */{len}"));
    // Everything.
    let (status, range, body) = get(&added.stream_url, None).await;
    assert_eq!((status, range), (StatusCode::OK, None));
    assert!(body == data);

    let head = reqwest::Client::new()
        .head(&added.stream_url)
        .send()
        .await
        .unwrap();
    assert_eq!(head.headers()["content-length"], len.to_string().as_str());
    assert_eq!(head.headers()["accept-ranges"], "bytes");
    assert_eq!(head.headers()["content-type"], "video/x-matroska");

    let stats = engine.stats(&sharer.hash).unwrap();
    assert_eq!(stats.state, "finished");
    assert_eq!((stats.downloaded, stats.total), (len as u64, len as u64));
    assert_eq!(stats.progress, 1.0);

    // The other file of the same torrent, without another `add`.
    let first = added.files.iter().find(|f| f.name == "Show.S01E01.mkv");
    let other = engine.stream_url(&sharer.hash, first.map(|f| f.idx)).unwrap();
    let (_, _, body) = get(&other, None).await;
    assert!(body == sharer.file("Show.S01E01.mkv"));

    // Nothing without the token, and nothing that was never added.
    let token = engine.token();
    for url in [
        added.stream_url.replace(token, "0".repeat(32).as_str()),
        added.stream_url.replace(&format!("{token}/"), ""),
        added.stream_url.replace(&sharer.hash, &"a".repeat(40)),
        engine
            .stream_url(&sharer.hash, Some(0))
            .unwrap()
            .replace("/0/", "/17/"),
    ] {
        assert_eq!(get(&url, None).await.0, StatusCode::NOT_FOUND, "{url}");
    }
    // An episode that is not there is an error, and the bytes of a wrong one never come.
    let request = AddRequest {
        episode: Some(9),
        ..request
    };
    assert_eq!(
        engine.add(request).await.unwrap_err().code,
        "episode_not_found"
    );
    engine.stop().await;
    assert!(reqwest::get(&added.stream_url).await.is_err());
}

#[tokio::test(flavor = "multi_thread")]
async fn pause_resume_remove_and_again_without_anyone() {
    let _one = ONE.lock().await;
    let sharer = share(&two_episodes()).await;
    let cache = tempfile::tempdir().unwrap();
    let engine = Engine::start(options(cache.path())).await.unwrap();
    let added = engine.add(add(&sharer.magnet)).await.unwrap();
    // The larger one. The order inside the torrent is up to the file system.
    assert_eq!(added.files[added.file_idx].name, "Show.S01E01.mkv");
    let data = sharer.file("Show.S01E01.mkv");

    engine.pause(&sharer.hash).await.unwrap();
    engine.pause(&sharer.hash).await.unwrap();
    assert_eq!(engine.stats(&sharer.hash).unwrap().state, "paused");
    engine.resume(&sharer.hash).await.unwrap();
    engine.resume(&sharer.hash).await.unwrap();
    assert_ne!(engine.stats(&sharer.hash).unwrap().state, "paused");
    engine.pause(&sharer.hash).await.unwrap();
    // A player that reads wakes it up. Several at once are fine.
    let reads = (0..8).map(|i| {
        let url = added.stream_url.clone();
        async move { get(&url, Some(format!("bytes={}-", i * 3_000_000))).await.2 }
    });
    for (i, body) in futures_util::future::join_all(reads)
        .await
        .into_iter()
        .enumerate()
    {
        assert!(body == data[i * 3_000_000..]);
    }

    // Closed but kept: it plays again at once, after a restart and with nobody there.
    engine.remove(&sharer.hash, false).await.unwrap();
    assert_eq!(engine.stats(&sharer.hash).unwrap_err().code, "not_found");
    assert_eq!(get(&added.stream_url, None).await.0, StatusCode::NOT_FOUND);
    engine.stop().await;
    let hash = sharer.hash.clone();
    let data = data.to_vec();
    drop(sharer);
    let engine = Engine::start(options(cache.path())).await.unwrap();
    let added = engine.add(add(&hash)).await.unwrap();
    let (_, _, body) = get(&added.stream_url, None).await;
    assert!(body == data);

    // Half of the cache gone, as when the system cleans up: no broken bytes.
    engine.remove(&hash, false).await.unwrap();
    std::fs::remove_dir_all(cache.path().join("data").join(&hash)).unwrap();
    let added = engine.add(add(&hash)).await.unwrap();
    assert_eq!(engine.stats(&hash).unwrap().downloaded, 0);
    assert_eq!(added.files[added.file_idx].name, "Show.S01E01.mkv");

    engine.remove(&hash, true).await.unwrap();
    assert_eq!(size_on_disk(&cache.path().join("data")), 0);
    let left: Vec<_> = std::fs::read_dir(cache.path().join("state"))
        .unwrap()
        .flatten()
        .filter(|e| e.file_name().to_string_lossy().contains(&hash))
        .collect();
    assert!(left.is_empty(), "{left:?}");
    engine.stop().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn comes_back_after_its_sockets_died() {
    let _one = ONE.lock().await;
    let sharer = share(&two_episodes()).await;
    let cache = tempfile::tempdir().unwrap();
    let engine = Engine::start(options(cache.path())).await.unwrap();
    let added = engine.add(add(&sharer.magnet)).await.unwrap();
    let data = sharer.file("Show.S01E01.mkv");
    let (_, _, body) = get(&added.stream_url, Some("bytes=0-99".into())).await;
    assert!(body == data[..100]);

    let same = engine.revive().await.unwrap();
    assert!(!same.restarted && !same.port_changed);

    engine.kill_server();
    tokio::time::sleep(Duration::from_millis(200)).await;
    assert!(reqwest::get(&added.stream_url).await.is_err());
    let revived = engine.revive().await.unwrap();
    assert!(revived.restarted && !revived.port_changed);
    assert_eq!(revived.port, engine.port());
    // The address from before still works, and what is there was kept.
    let (_, _, body) = get(&added.stream_url, None).await;
    assert!(body == data);

    // Somebody else took the port.
    engine.kill_server();
    tokio::time::sleep(Duration::from_millis(200)).await;
    let taken = std::net::TcpListener::bind(("127.0.0.1", revived.port)).unwrap();
    let moved = engine.revive().await.unwrap();
    assert!(moved.restarted && moved.port_changed);
    let url = engine.stream_url(&sharer.hash, None).unwrap();
    assert_ne!(url, added.stream_url);
    let (_, _, body) = get(&url, Some("bytes=-1000".into())).await;
    assert!(body == data[data.len() - 1000..]);
    drop(taken);
    engine.stop().await;
    assert_eq!(engine.revive().await.unwrap_err().code, "not_running");
}

#[tokio::test(flavor = "multi_thread")]
async fn nobody_there_and_cancelled() {
    let _one = ONE.lock().await;
    let cache = tempfile::tempdir().unwrap();
    let engine = Engine::start(options(cache.path())).await.unwrap();
    let link = format!(
        "magnet:?xt=urn:btih:{}&tr=http%3A%2F%2F127.0.0.1%3A9%2Fa",
        "b".repeat(40)
    );
    let begun = Instant::now();
    let request = AddRequest {
        timeout_seconds: Some(5),
        ..add(&link)
    };
    assert_eq!(engine.add(request).await.unwrap_err().code, "no_peers");
    assert!(begun.elapsed() < Duration::from_secs(8));

    let request = AddRequest {
        request_id: Some("one".into()),
        ..add(&link)
    };
    let waiting = tokio::spawn({
        let engine = engine.clone();
        async move { engine.add(request).await }
    });
    tokio::time::sleep(Duration::from_millis(500)).await;
    assert!(engine.cancel_add("one"));
    assert_eq!(waiting.await.unwrap().unwrap_err().code, "cancelled");
    assert!(!engine.cancel_add("one"));
    engine.stop().await;
}

/// A file larger than the cache plays to its end, and the device never holds more
/// than the limit (plus what is on its way).
#[tokio::test(flavor = "multi_thread")]
async fn a_file_larger_than_the_cache_plays() {
    use futures_util::TryStreamExt;
    let _one = ONE.lock().await;
    let sharer = share(&[("Film.mkv", 320 * MIB)]).await;
    let small = share(&[("Small.mkv", 12 * MIB)]).await;
    let cache = tempfile::tempdir().unwrap();
    let limit = 128 * MIB as u64;
    let engine = Engine::start(Options {
        max_cache_bytes: limit,
        ..options(cache.path())
    })
    .await
    .unwrap();
    // An older one that is done.
    let old = engine.add(add(&small.magnet)).await.unwrap();
    get(&old.stream_url, None).await;
    engine.pause(&small.hash).await.unwrap();

    let added = engine.add(add(&sharer.magnet)).await.unwrap();
    let data = sharer.file("Film.mkv");
    let answer = reqwest::get(&added.stream_url).await.unwrap();
    let mut stream = std::pin::pin!(futures_util::stream::try_unfold(answer, |mut a| async {
        Ok::<_, reqwest::Error>(a.chunk().await?.map(|c| (c, a)))
    }));
    let folder = cache.path().join("data").join(&sharer.hash);
    let (mut at, mut most, mut looked) = (0, 0, 0);
    while let Some(chunk) = stream.try_next().await.unwrap() {
        assert!(chunk == data[at..at + chunk.len()], "at {at}");
        at += chunk.len();
        if at > looked + 8 * MIB {
            looked = at;
            most = most.max(size_on_disk(&folder));
        }
    }
    assert_eq!(at, data.len());
    assert!(most <= limit + 16 * MIB as u64, "{} MiB", most / MIB as u64);
    eprintln!("most on disk: {} MiB", most / MIB as u64);

    // Too much for this limit: the old one goes, the one that was just read stays
    // even though it is larger than the limit by itself.
    let swept = engine.sweep(Some(32 * MIB as u64)).await;
    assert_eq!(swept.removed, 1, "{swept:?}");
    assert!(!cache.path().join("data").join(&small.hash).exists());
    assert!(folder.exists(), "{swept:?}");
    // Asked to clear everything, after the player is done.
    engine.pause(&sharer.hash).await.unwrap();
    let swept = engine.sweep(Some(0)).await;
    assert_eq!((swept.cache_bytes, swept.removed), (0, 1));
    assert!(!folder.exists());
    engine.stop().await;
}
