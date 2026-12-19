//! The C functions. Text goes in and out as UTF-8 JSON; every answer is
//! `{"ok":true,"value":...}` or `{"ok":false,"code":"...","error":"..."}` and has
//! to be given back with `pier_torrent_free_string`.
//!
//! They wait until the work is done, so call them away from the main thread.

use std::ffi::{c_char, CStr, CString};
use std::future::Future;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::{Arc, Mutex, OnceLock};

use serde::{Deserialize, Serialize};
use tokio::runtime::Runtime;

use crate::engine::{lock, AddRequest, Engine, Options, Port};
use crate::error::{Error, Result};

static ENGINE: Mutex<Option<Arc<Engine>>> = Mutex::new(None);
/// One start or stop at a time.
static SWITCH: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

fn runtime() -> Result<&'static Runtime> {
    static RUNTIME: OnceLock<Runtime> = OnceLock::new();
    if let Some(runtime) = RUNTIME.get() {
        return Ok(runtime);
    }
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(4)
        .thread_name("pier-torrent")
        .enable_all()
        .build()
        .map_err(Error::failed)?;
    // Another thread may have been faster. Then that one counts.
    Ok(RUNTIME.get_or_init(|| runtime))
}

fn engine() -> Result<Arc<Engine>> {
    lock(&ENGINE).clone().ok_or_else(Error::not_running)
}

/// Runs the work on the engine's own threads: the stacks of an app's threads are small.
fn wait<T: Send + 'static>(work: impl Future<Output = Result<T>> + Send + 'static) -> Result<T> {
    let runtime = runtime()?;
    runtime
        .block_on(runtime.spawn(work))
        .unwrap_or_else(|_| Err(Error::failed("internal error")))
}

#[derive(Serialize)]
#[serde(untagged)]
enum Answer<T> {
    Good {
        ok: bool,
        value: T,
    },
    Bad {
        ok: bool,
        code: &'static str,
        error: String,
    },
}

fn answer<T: Serialize>(work: impl FnOnce() -> Result<T>) -> *mut c_char {
    let result = catch_unwind(AssertUnwindSafe(work))
        .unwrap_or_else(|_| Err(Error::failed("internal error")));
    let text = catch_unwind(AssertUnwindSafe(|| {
        serde_json::to_string(&match result {
            Ok(value) => Answer::Good { ok: true, value },
            Err(Error { code, message }) => Answer::Bad {
                ok: false,
                code,
                error: message,
            },
        })
        .ok()
    }))
    .ok()
    .flatten()
    .unwrap_or_else(|| r#"{"ok":false,"code":"failed","error":"Internal error."}"#.into());
    // JSON writes a zero byte as \u0000, so this cannot fail.
    CString::new(text).unwrap_or_default().into_raw()
}

/// # Safety
/// `text` is null or ends with a zero byte.
unsafe fn read(text: *const c_char) -> Result<String> {
    if text.is_null() {
        return Err(Error::bad_request("nothing was passed"));
    }
    // SAFETY: promised by the caller.
    unsafe { CStr::from_ptr(text) }
        .to_str()
        .map(str::to_owned)
        .map_err(|_| Error::bad_request("the text is not UTF-8"))
}

fn json<'a, T: Deserialize<'a>>(text: &'a str) -> Result<T> {
    serde_json::from_str(text).map_err(Error::bad_request)
}

/// # Safety
/// `options` is null or ends with a zero byte.
#[no_mangle]
pub unsafe extern "C" fn pier_torrent_start(options: *const c_char) -> *mut c_char {
    answer(|| {
        // SAFETY: promised by the caller.
        let text = unsafe { read(options) }?;
        let options: Options = json(&text)?;
        wait(async move {
            let _one = SWITCH.lock().await;
            if let Ok(engine) = engine() {
                return Ok(Port {
                    port: engine.port(),
                });
            }
            let engine = Engine::start(options).await?;
            let port = engine.port();
            *lock(&ENGINE) = Some(engine);
            Ok(Port { port })
        })
    })
}

#[no_mangle]
pub extern "C" fn pier_torrent_stop() -> *mut c_char {
    answer(|| {
        wait(async {
            let _one = SWITCH.lock().await;
            let engine = lock(&ENGINE).take();
            if let Some(engine) = engine {
                engine.stop().await;
            }
            Ok(())
        })
    })
}

#[no_mangle]
pub extern "C" fn pier_torrent_is_running() -> bool {
    catch_unwind(|| lock(&ENGINE).is_some()).unwrap_or(false)
}

#[no_mangle]
pub extern "C" fn pier_torrent_revive() -> *mut c_char {
    answer(|| {
        wait(async {
            let _one = SWITCH.lock().await;
            engine()?.revive().await
        })
    })
}

/// # Safety
/// `request` is null or ends with a zero byte.
#[no_mangle]
pub unsafe extern "C" fn pier_torrent_add(request: *const c_char) -> *mut c_char {
    answer(|| {
        // SAFETY: promised by the caller.
        let text = unsafe { read(request) }?;
        let request: AddRequest = json(&text)?;
        let engine = engine()?;
        wait(async move { engine.add(request).await })
    })
}

/// # Safety
/// `request_id` is null or ends with a zero byte.
#[no_mangle]
pub unsafe extern "C" fn pier_torrent_cancel_add(request_id: *const c_char) -> *mut c_char {
    answer(|| {
        // SAFETY: promised by the caller.
        let id = unsafe { read(request_id) }?;
        Ok(engine()?.cancel_add(&id))
    })
}

/// # Safety
/// `info_hash` is null or ends with a zero byte.
#[no_mangle]
pub unsafe extern "C" fn pier_torrent_stats(info_hash: *const c_char) -> *mut c_char {
    answer(|| {
        // SAFETY: promised by the caller.
        let hash = unsafe { read(info_hash) }?;
        engine()?.stats(&hash)
    })
}

/// # Safety
/// `info_hash` is null or ends with a zero byte.
#[no_mangle]
pub unsafe extern "C" fn pier_torrent_stream_url(
    info_hash: *const c_char,
    file_idx: i64,
) -> *mut c_char {
    answer(|| {
        // SAFETY: promised by the caller.
        let hash = unsafe { read(info_hash) }?;
        engine()?.stream_url(&hash, usize::try_from(file_idx).ok())
    })
}

/// # Safety
/// `info_hash` is null or ends with a zero byte.
#[no_mangle]
pub unsafe extern "C" fn pier_torrent_pause(info_hash: *const c_char) -> *mut c_char {
    answer(|| {
        // SAFETY: promised by the caller.
        let hash = unsafe { read(info_hash) }?;
        let engine = engine()?;
        wait(async move { engine.pause(&hash).await })
    })
}

/// # Safety
/// `info_hash` is null or ends with a zero byte.
#[no_mangle]
pub unsafe extern "C" fn pier_torrent_resume(info_hash: *const c_char) -> *mut c_char {
    answer(|| {
        // SAFETY: promised by the caller.
        let hash = unsafe { read(info_hash) }?;
        let engine = engine()?;
        wait(async move { engine.resume(&hash).await })
    })
}

/// # Safety
/// `info_hash` is null or ends with a zero byte.
#[no_mangle]
pub unsafe extern "C" fn pier_torrent_remove(
    info_hash: *const c_char,
    delete_files: bool,
) -> *mut c_char {
    answer(|| {
        // SAFETY: promised by the caller.
        let hash = unsafe { read(info_hash) }?;
        let engine = engine()?;
        wait(async move { engine.remove(&hash, delete_files).await })
    })
}

#[no_mangle]
pub extern "C" fn pier_torrent_sweep(max_bytes: i64) -> *mut c_char {
    answer(|| {
        let engine = engine()?;
        wait(async move { Ok(engine.sweep(u64::try_from(max_bytes).ok()).await) })
    })
}

#[no_mangle]
pub extern "C" fn pier_torrent_version() -> *mut c_char {
    answer(|| Ok(env!("CARGO_PKG_VERSION")))
}

/// # Safety
/// `text` is null or came from one of the functions here, and is not used again.
#[no_mangle]
pub unsafe extern "C" fn pier_torrent_free_string(text: *mut c_char) {
    if !text.is_null() {
        // SAFETY: promised by the caller.
        drop(unsafe { CString::from_raw(text) });
    }
}

/// For scripts/check-panics.sh: proves that a panic stays inside the library in the
/// form in which it ships.
#[cfg(feature = "panic-check")]
#[no_mangle]
pub extern "C" fn pier_torrent_panic_check(on_a_task: bool) -> *mut c_char {
    answer(|| {
        if on_a_task {
            return wait(async { panic!("on purpose") });
        }
        panic!("on purpose");
        #[allow(unreachable_code)]
        Ok(())
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn take(text: *mut c_char) -> serde_json::Value {
        let value =
            serde_json::from_str(unsafe { CStr::from_ptr(text) }.to_str().unwrap()).unwrap();
        unsafe { pier_torrent_free_string(text) };
        value
    }

    #[test]
    fn panics_and_nonsense_become_answers() {
        let panicked = take(answer::<()>(|| panic!("on purpose")));
        assert_eq!(panicked["ok"], false);
        assert_eq!(panicked["code"], "failed");
        let panicked = take(answer::<()>(|| wait(async { panic!("on purpose") })));
        assert_eq!(panicked["code"], "failed");

        assert_eq!(
            take(unsafe { pier_torrent_start(std::ptr::null()) })["code"],
            "bad_request"
        );
        assert_eq!(
            take(unsafe { pier_torrent_start(c"{".as_ptr()) })["code"],
            "bad_request"
        );
        assert_eq!(
            take(unsafe { pier_torrent_start(c"\xff".as_ptr()) })["code"],
            "bad_request"
        );
        assert_eq!(
            take(unsafe { pier_torrent_start(c"{}".as_ptr()) })["code"],
            "bad_request"
        );
        assert_eq!(
            take(unsafe { pier_torrent_add(c"{}".as_ptr()) })["code"],
            "not_running"
        );
        assert_eq!(take(pier_torrent_revive())["code"], "not_running");
        assert_eq!(take(pier_torrent_stop())["ok"], true);
        assert!(!pier_torrent_is_running());
        assert_eq!(
            take(pier_torrent_version())["value"],
            env!("CARGO_PKG_VERSION")
        );
        unsafe { pier_torrent_free_string(std::ptr::null_mut()) };
    }
}
