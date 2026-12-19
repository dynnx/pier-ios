use std::fmt;

/// Something the app can show (`message`) and something it can act on (`code`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Error {
    pub code: &'static str,
    pub message: String,
}

pub type Result<T> = std::result::Result<T, Error>;

impl Error {
    pub fn new(code: &'static str, message: impl Into<String>) -> Self {
        Self {
            code,
            message: message.into(),
        }
    }

    pub fn bad_request(detail: impl fmt::Display) -> Self {
        Self::new("bad_request", format!("The request is not valid: {detail}"))
    }
    pub fn bad_link() -> Self {
        Self::new("bad_link", "This torrent link is not valid.")
    }
    pub fn not_running() -> Self {
        Self::new("not_running", "Torrent streaming is not running.")
    }
    pub fn not_found() -> Self {
        Self::new("not_found", "This torrent is not open.")
    }
    pub fn no_peers() -> Self {
        Self::new("no_peers", "No one is sharing this right now.")
    }
    pub fn no_space() -> Self {
        Self::new("no_space", "There is not enough free space on this device.")
    }
    pub fn no_video() -> Self {
        Self::new("no_video", "There is no video in this torrent.")
    }
    pub fn episode_not_found() -> Self {
        Self::new("episode_not_found", "That episode is not in this torrent.")
    }
    pub fn cancelled() -> Self {
        Self::new("cancelled", "Cancelled.")
    }
    pub fn timed_out() -> Self {
        Self::new("timed_out", "This torrent took too long to open.")
    }
    pub fn failed(detail: impl fmt::Display) -> Self {
        let detail = detail.to_string();
        if is_full_disk(&detail) {
            return Self::no_space();
        }
        Self::new("failed", format!("Torrent streaming failed: {detail}"))
    }
}

/// The engine only hands errors over as text.
fn is_full_disk(text: &str) -> bool {
    text.contains("No space left on device") || text.contains("os error 28")
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.message)
    }
}

impl std::error::Error for Error {}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_full_disk_is_named_as_such() {
        assert_eq!(
            Error::failed("error writing: No space left on device (os error 28)").code,
            "no_space"
        );
        assert_eq!(Error::failed("other").code, "failed");
    }
}
