//! Building blocks shared by the Opencord server and client core.

pub mod address;
pub mod auth;
pub mod avatar;
pub mod blob;
pub mod channel;
pub mod limits;
pub mod low_delay;
pub mod media_queue;
pub mod mp4;
pub mod permissions;
pub mod private;
pub mod rate;
pub mod signed;
pub mod sniff;
pub mod snowflake;
pub mod sound;
pub mod upload;
pub mod validation;
pub mod video;
pub mod voice;
pub mod waveform;
pub mod words;

/// The header an app adds to an attachment download made for a plugin's
/// page, holding the plugin's id. The server then answers only what the
/// plugin itself could read.
pub const PLUGIN_PAGE_HEADER: &str = "opencord-plugin";

/// Version of the gateway protocol spoken by this build.
pub const PROTOCOL_VERSION: u32 = 1;
