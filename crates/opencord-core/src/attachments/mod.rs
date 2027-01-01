//! Files in messages (media uploads plan, milestone A4): sending them,
//! downloading them, the encrypted cache, photo metadata and the clipboard.

pub(crate) mod cache;
pub mod clipboard;
pub(crate) mod convert_song;
pub(crate) mod download;
pub mod exif;
pub mod range_reader;
pub(crate) mod song;
pub(crate) mod staged;
pub(crate) mod transfer;
pub(crate) mod upload;
pub(crate) mod view_upload;
