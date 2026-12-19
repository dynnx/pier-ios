//! The web address a player opens.

use std::io::SeekFrom;
use std::net::{Ipv4Addr, SocketAddr};
use std::sync::{Arc, Weak};
use std::time::{Duration, Instant};

use axum::body::{Body, Bytes};
use axum::extract::{Path, State};
use axum::http::{header, HeaderMap, HeaderName, HeaderValue, Method, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::Router;
use librqbit::TorrentStatsState;
use tokio::io::{AsyncRead, AsyncReadExt, AsyncSeekExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};
use tokio_util::sync::CancellationToken;

use crate::engine::{Engine, Handle, Reader};
use crate::error::{Error, Result};

/// A player waits minutes for an address that stays silent. This one says after
/// half a minute that nobody sends anything, so the next source gets a chance.
const FIRST_BYTE_WAIT: Duration = Duration::from_secs(30);
/// As long as something arrives, just not the right piece yet.
const FIRST_BYTE_WAIT_MOVING: Duration = Duration::from_secs(60);
/// How often a waiting read looks whether the torrent still runs.
const LOOK: Duration = Duration::from_secs(2);
const CHUNK: usize = 128 * 1024;
const ERROR_HEADER: HeaderName = HeaderName::from_static("x-pier-error");

pub struct Server {
    pub port: u16,
    cancel: CancellationToken,
    task: tokio::task::JoinHandle<()>,
}

impl Server {
    /// Only this device can reach it. `port` is tried first: it is the one in the
    /// addresses the app already has.
    pub async fn start(engine: &Arc<Engine>, port: Option<u16>) -> Result<Self> {
        let listener = bind(port.filter(|p| *p != 0))
            .await
            .map_err(Error::failed)?;
        let port = listener.local_addr().map_err(Error::failed)?.port();
        let cancel = CancellationToken::new();
        let token = engine.token();
        let app = App {
            engine: Arc::downgrade(engine),
            cancel: cancel.clone(),
        };
        let router = Router::new()
            .route(&format!("/{token}/health"), get(|| async { "ok" }))
            .route(&format!("/{token}/stream/{{hash}}/{{file}}"), get(short))
            .route(
                &format!("/{token}/stream/{{hash}}/{{file}}/{{name}}"),
                get(long),
            )
            .with_state(app);
        let stop = cancel.clone();
        let task = tokio::spawn(async move {
            tokio::select! {
                _ = async { axum::serve(listener, router).await } => {}
                _ = stop.cancelled() => {}
            }
        });
        Ok(Self { port, cancel, task })
    }

    pub fn stop(&self) {
        self.cancel.cancel();
        self.task.abort();
    }
}

async fn bind(port: Option<u16>) -> std::io::Result<TcpListener> {
    let local = |port| SocketAddr::from((Ipv4Addr::LOCALHOST, port));
    if let Some(port) = port {
        // The old listener needs a moment to go away.
        for _ in 0..10 {
            if let Ok(listener) = TcpListener::bind(local(port)).await {
                return Ok(listener);
            }
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
    }
    TcpListener::bind(local(0)).await
}

/// Really asks, because a listener that iOS killed looks fine from the inside.
pub async fn is_alive(port: u16, token: &str) -> bool {
    let ask = async {
        let mut socket = TcpStream::connect((Ipv4Addr::LOCALHOST, port)).await?;
        socket
            .write_all(
                format!(
                    "GET /{token}/health HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n"
                )
                .as_bytes(),
            )
            .await?;
        let mut answer = [0u8; 12];
        socket.read_exact(&mut answer).await?;
        std::io::Result::Ok(&answer == b"HTTP/1.1 200")
    };
    matches!(
        tokio::time::timeout(Duration::from_millis(1500), ask).await,
        Ok(Ok(true))
    )
}

#[derive(Clone)]
struct App {
    engine: Weak<Engine>,
    cancel: CancellationToken,
}

async fn short(
    State(app): State<App>,
    Path((hash, file)): Path<(String, usize)>,
    headers: HeaderMap,
    method: Method,
) -> Response {
    respond(app, &hash, file, &headers, method == Method::HEAD).await
}

async fn long(
    State(app): State<App>,
    Path((hash, file, _name)): Path<(String, usize, String)>,
    headers: HeaderMap,
    method: Method,
) -> Response {
    respond(app, &hash, file, &headers, method == Method::HEAD).await
}

fn failed(error: &Error) -> Response {
    let status = match error.code {
        "not_found" | "bad_link" => StatusCode::NOT_FOUND,
        "no_space" => StatusCode::INSUFFICIENT_STORAGE,
        _ => StatusCode::SERVICE_UNAVAILABLE,
    };
    let code = HeaderValue::from_static(error.code);
    (status, [(ERROR_HEADER, code)], error.message.clone()).into_response()
}

async fn respond(app: App, hash: &str, file: usize, headers: &HeaderMap, head: bool) -> Response {
    let Some(engine) = app.engine.upgrade() else {
        return failed(&Error::not_running());
    };
    match open(engine, app.cancel, hash, file, headers, head).await {
        Ok(response) => response,
        Err(error) => failed(&error),
    }
}

async fn open(
    engine: Arc<Engine>,
    cancel: CancellationToken,
    hash: &str,
    file: usize,
    headers: &HeaderMap,
    head: bool,
) -> Result<Response> {
    let (handle, reader) = engine.read(hash, file).await?;
    let kind = handle
        .with_metadata(|m| {
            m.file_infos
                .get(file)
                .map(|f| content_type(&f.relative_filename))
        })
        .ok()
        .flatten()
        .ok_or_else(Error::not_found)?;
    let mut stream = handle
        .clone()
        .stream(file)
        .map_err(|e| Error::failed(format!("{e:#}")))?;
    let length = stream.len();

    let asked = headers.get(header::RANGE).and_then(|v| v.to_str().ok());
    let (start, end, status) = match asked.map_or(Range::All, |r| parse_range(r, length)) {
        Range::All => (0, length, StatusCode::OK),
        Range::Part(start, end) => (start, end, StatusCode::PARTIAL_CONTENT),
        Range::Outside => {
            let total = format!("bytes */{length}");
            return Ok((
                StatusCode::RANGE_NOT_SATISFIABLE,
                [(header::CONTENT_RANGE, total)],
            )
                .into_response());
        }
    };
    let mut response = Response::builder()
        .status(status)
        .header(header::CONTENT_TYPE, kind)
        .header(header::ACCEPT_RANGES, "bytes")
        .header(header::CONTENT_LENGTH, end - start)
        .header(header::CACHE_CONTROL, "no-store");
    if status == StatusCode::PARTIAL_CONTENT {
        let range = format!("bytes {start}-{}/{length}", end - 1);
        response = response.header(header::CONTENT_RANGE, range);
    }
    if head || start == end {
        return response.body(Body::empty()).map_err(Error::failed);
    }

    if start > 0 {
        stream
            .seek(SeekFrom::Start(start))
            .await
            .map_err(Error::failed)?;
    }
    let mut source = Source {
        stream: Box::new(stream),
        handle,
        left: end - start,
        cancel,
        _reader: reader,
    };
    // The answer starts with the first bytes, so silence becomes an error the
    // player understands.
    let first = source.first().await?;
    let body = futures_util::stream::unfold(
        (Some(first), source, false),
        |(first, mut source, over)| async move {
            if over {
                return None;
            }
            if let Some(first) = first {
                return Some((Ok(first), (None, source, false)));
            }
            match source.next().await {
                Ok(Some(chunk)) => Some((Ok(chunk), (None, source, false))),
                Ok(None) => None,
                Err(error) => Some((Err(error), (None, source, true))),
            }
        },
    );
    response
        .body(Body::from_stream(body))
        .map_err(Error::failed)
}

/// A part of a file that is sent to a player.
struct Source {
    stream: Box<dyn AsyncRead + Send + Unpin>,
    handle: Handle,
    left: u64,
    cancel: CancellationToken,
    _reader: Reader,
}

impl Source {
    async fn first(&mut self) -> Result<Bytes> {
        let begun = Instant::now();
        let at_first = self.fetched();
        loop {
            match self.step().await.map_err(Error::failed)? {
                Step::Data(bytes) => return Ok(bytes),
                Step::End => return Err(Error::failed("the file ended early")),
                Step::Waiting => {}
            }
            let moving = self.fetched() > at_first;
            let limit = if moving {
                FIRST_BYTE_WAIT_MOVING
            } else {
                FIRST_BYTE_WAIT
            };
            if begun.elapsed() >= limit {
                return Err(if moving {
                    Error::timed_out()
                } else {
                    Error::no_peers()
                });
            }
        }
    }

    async fn next(&mut self) -> std::io::Result<Option<Bytes>> {
        loop {
            match self.step().await? {
                Step::Data(bytes) => return Ok(Some(bytes)),
                Step::End if self.left > 0 => return Err(std::io::ErrorKind::UnexpectedEof.into()),
                Step::End => return Ok(None),
                Step::Waiting => {}
            }
        }
    }

    /// One read, or a look at the torrent when there is nothing to read for a while:
    /// one that failed or was closed wakes nobody up.
    async fn step(&mut self) -> std::io::Result<Step> {
        if self.left == 0 {
            return Ok(Step::End);
        }
        let want = self.left.min(CHUNK as u64) as usize;
        let mut buffer = vec![0u8; want];
        let read = tokio::select! {
            read = tokio::time::timeout(LOOK, self.stream.read(&mut buffer)) => read,
            _ = self.cancel.cancelled() => {
                return Err(std::io::ErrorKind::ConnectionAborted.into());
            }
        };
        match read {
            Ok(Ok(0)) => Ok(Step::End),
            Ok(Ok(read)) => {
                self.left -= read as u64;
                buffer.truncate(read);
                Ok(Step::Data(buffer.into()))
            }
            Ok(Err(error)) => Err(error),
            Err(_) => {
                let stats = self.handle.stats();
                if matches!(stats.state, TorrentStatsState::Error) {
                    let error = stats
                        .error
                        .unwrap_or_else(|| "the torrent was closed".into());
                    return Err(std::io::Error::other(error));
                }
                Ok(Step::Waiting)
            }
        }
    }

    fn fetched(&self) -> u64 {
        let live = self.handle.live();
        live.map_or(0, |live| live.stats_snapshot().fetched_bytes)
    }
}

enum Step {
    Data(Bytes),
    Waiting,
    End,
}

#[derive(Debug, PartialEq, Eq)]
enum Range {
    All,
    /// From the first up to, not including, the second.
    Part(u64, u64),
    Outside,
}

/// As in RFC 9110: what cannot be understood is ignored, what lies outside the
/// file is an error.
fn parse_range(value: &str, length: u64) -> Range {
    let Some((unit, spec)) = value.split_once('=') else {
        return Range::All;
    };
    if !unit.trim().eq_ignore_ascii_case("bytes") || spec.contains(',') {
        return Range::All;
    }
    let Some((first, last)) = spec.split_once('-') else {
        return Range::All;
    };
    let number = |text: &str| {
        let text = text.trim();
        let digits = !text.is_empty() && text.bytes().all(|b| b.is_ascii_digit());
        // More digits than fit is still a number, just a very large one.
        digits.then(|| text.parse::<u64>().unwrap_or(u64::MAX))
    };
    match (
        first.trim().is_empty(),
        number(first),
        last.trim().is_empty(),
        number(last),
    ) {
        // The last so many bytes.
        (true, _, _, Some(count)) => {
            if count == 0 || length == 0 {
                Range::Outside
            } else {
                Range::Part(length - count.min(length), length)
            }
        }
        (_, Some(first), true, _) if first < length => Range::Part(first, length),
        (_, Some(first), _, Some(last)) if last < first => Range::All,
        (_, Some(first), _, Some(last)) if first < length => {
            Range::Part(first, last.saturating_add(1).min(length))
        }
        (_, Some(_), true, _) | (_, Some(_), _, Some(_)) => Range::Outside,
        _ => Range::All,
    }
}

fn content_type(path: &std::path::Path) -> &'static str {
    let ending = path
        .extension()
        .map(|e| e.to_string_lossy().to_lowercase())
        .unwrap_or_default();
    match ending.as_str() {
        "mp4" | "m4v" => "video/mp4",
        "mkv" => "video/x-matroska",
        "webm" => "video/webm",
        "avi" | "divx" => "video/x-msvideo",
        "mov" => "video/quicktime",
        "ts" | "m2ts" | "mts" => "video/mp2t",
        "mpg" | "mpeg" => "video/mpeg",
        "ogv" | "ogm" => "video/ogg",
        "wmv" => "video/x-ms-wmv",
        "flv" => "video/x-flv",
        "3gp" => "video/3gpp",
        "mp3" => "audio/mpeg",
        "m4a" | "m4b" => "audio/mp4",
        "flac" => "audio/flac",
        "ogg" | "opus" => "audio/ogg",
        "srt" => "application/x-subrip",
        "vtt" => "text/vtt",
        _ => "application/octet-stream",
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ranges() {
        for (value, expected) in [
            ("bytes=0-499", Range::Part(0, 500)),
            ("bytes=0-0", Range::Part(0, 1)),
            ("bytes=500-", Range::Part(500, 1000)),
            ("bytes=-500", Range::Part(500, 1000)),
            ("bytes=-1500", Range::Part(0, 1000)),
            ("bytes=900-2000", Range::Part(900, 1000)),
            ("bytes=999-", Range::Part(999, 1000)),
            ("Bytes= 0 - 1 ", Range::Part(0, 2)),
            ("bytes=0-18446744073709551615", Range::Part(0, 1000)),
            ("bytes=1000-", Range::Outside),
            ("bytes=1000-1001", Range::Outside),
            ("bytes=99999999999999999999999-", Range::Outside),
            ("bytes=-0", Range::Outside),
            // Not understood, so the whole file.
            ("bytes=10-9", Range::All),
            ("bytes=0-1,4-5", Range::All),
            ("bytes=abc", Range::All),
            ("bytes=-", Range::All),
            ("bytes=+1-2", Range::All),
            ("items=0-1", Range::All),
            ("", Range::All),
        ] {
            assert_eq!(parse_range(value, 1000), expected, "{value}");
        }
        assert_eq!(parse_range("bytes=0-", 0), Range::Outside);
        assert_eq!(parse_range("bytes=-5", 0), Range::Outside);
    }

    #[test]
    fn players_learn_what_kind_of_file_it_is() {
        assert_eq!(content_type("a/B.MKV".as_ref()), "video/x-matroska");
        assert_eq!(content_type("a".as_ref()), "application/octet-stream");
    }
}
