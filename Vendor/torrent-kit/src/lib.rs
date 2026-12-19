//! Plays torrents for apps that use a normal video player.
//!
//! The app hands over a torrent and gets back a web address on this device. The
//! player opens it like any other video, and the pieces it asks for are
//! downloaded first. The C functions in `ffi` are the whole interface; see
//! `include/PierTorrent/pier_torrent.h`.

mod cache;
mod engine;
mod error;
pub mod ffi;
mod link;
mod pick;
mod stream;

#[cfg(test)]
mod e2e_tests;

pub use engine::{AddRequest, Engine, Options};
pub use error::Error;
