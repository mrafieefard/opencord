//! The functions JavaScript calls (design §5.2). Call `core_init` first,
//! then `events_attach` and `identity_load`.

pub mod admin;
pub mod chat;
pub mod commands;
pub mod files;
pub mod identity;
pub mod invites;
pub mod music;
pub mod permissions;
pub mod plugins;
pub mod plugins_admin;
pub mod private;
pub mod servers;
pub mod setup;
pub mod soundboard;
pub mod video;
pub mod voice;
pub mod voice_messages;
