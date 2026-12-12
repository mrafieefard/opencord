//! Plugin views (web apps design §6–§8): a plugin's web app, shown by the
//! app's native web area in a private origin, with the core answering its
//! requests and carrying its messages to and from the server script.
//! Nothing of a plugin runs in the core.

pub mod client;
pub mod web;

/// Where this device shows plugin views: what the server's
/// `view.platform` says.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum ViewPlatform {
    #[default]
    Desktop,
    Phone,
}

impl ViewPlatform {
    pub fn as_str(self) -> &'static str {
        match self {
            ViewPlatform::Desktop => "desktop",
            ViewPlatform::Phone => "phone",
        }
    }
}
