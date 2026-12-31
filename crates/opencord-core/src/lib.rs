//! Opencord client core, exposed to the Flutter app through flutter_rust_bridge.

pub mod api;
mod artwork;
pub mod attachments;
mod avatars;

pub mod client;
mod commands;
mod connection;
mod convert;
mod ducking;
#[rustfmt::skip]
mod frb_generated;
mod hosting;
mod http;
pub mod identity;
mod lavalink;
pub mod log;
pub mod media;
pub mod media_player;
pub mod mirror;
mod music;
pub(crate) mod music_listening;
mod network;
pub(crate) mod now_playing;
// Cisco's OpenH264 is the fallback encoder only where the codec layer
// uses it (macOS has VideoToolbox).
#[cfg(any(target_os = "linux", windows))]
mod openh264;
pub(crate) mod output_sink;
pub mod private;
mod server_clock;
mod soundboard;
pub mod store;
pub mod tofu;
/// Background updates, on the desktop only: the phone apps update through
/// their stores.
#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub mod updates;
pub mod video;
pub mod views;
pub mod voice;
pub mod voice_message;
