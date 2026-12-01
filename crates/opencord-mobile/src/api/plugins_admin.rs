//! Managing a server's plugins (phone P6; plugins design §6–§9): the
//! calls the desktop's Plugins page makes. Each needs Manage plugins; the
//! server decides, and a refusal comes back as the error. Changes made
//! anywhere arrive as `PluginUpserted`, `PluginRemoved`,
//! `PluginReviewUpserted` and `PluginReviewRemoved`; a watched log's lines
//! as `PluginLogAppended`.
//!
//! Config values are never logged here: a `Secret`'s is the plugin's key
//! to something.

use std::collections::HashMap;
use std::io::Read;
use std::sync::{Mutex, PoisonError};
use std::time::{Duration, Instant};

use crate::MobileError;
use crate::convert;
use crate::files::storage;
use crate::ids::parse_id;
use crate::mobile::{mobile, on_runtime};
use crate::types::{
    ChannelRecord, PluginConfigValueRecord, PluginLogLineRecord, PluginRecord, PluginReviewRecord,
};

/// Each server's package limit in MB, once a refusal has said it, and when.
/// Nothing else tells the phone `max_package_mb`.
static PACKAGE_LIMITS: Mutex<Option<HashMap<String, (u32, Instant)>>> = Mutex::new(None);

/// How long a learned limit is believed. An admin can raise it, and a phone
/// that refuses locally never asks the server again, so it asks afresh now and then.
const LIMIT_TTL: Duration = Duration::from_secs(10 * 60);

/// The most any server's `max_package_mb` can be (`config.rs` caps it); the
/// ceiling for a file while the server's own limit isn't known, so a huge
/// file is never read whole into memory.
const MAX_PACKAGE_MB: u32 = 500;

fn known_limit(server_key: &str) -> Option<u32> {
    known_limit_at(server_key, Instant::now())
}

fn known_limit_at(server_key: &str, now: Instant) -> Option<u32> {
    PACKAGE_LIMITS
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .as_ref()
        .and_then(|limits| limits.get(server_key).copied())
        .filter(|(_, learned)| now.saturating_duration_since(*learned) < LIMIT_TTL)
        .map(|(mb, _)| mb)
}

fn learn_limit(server_key: &str, mb: u32) {
    PACKAGE_LIMITS
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .get_or_insert_with(HashMap::new)
        .insert(server_key.to_owned(), (mb, Instant::now()));
}

/// The limit a file is checked against before it is read: what a refusal
/// taught, else the most a server allows.
fn limit_for(server_key: &str) -> u32 {
    known_limit(server_key).unwrap_or(MAX_PACKAGE_MB)
}

fn over_limit(mb: u32) -> String {
    format!("This package is over the server's limit of {mb} MB.")
}

/// The limit in the server's refusal of a big package
/// (`the zip is larger than 50 MB`).
fn limit_from_refusal(message: &str) -> Option<u32> {
    message
        .strip_prefix("the zip is larger than ")?
        .strip_suffix(" MB")?
        .parse()
        .ok()
}

/// The upload's error, with a too-big refusal in the phone's words and its
/// limit remembered for the next pick.
fn refusal_with_limit(server_key: &str, error: MobileError) -> MobileError {
    match error {
        MobileError::Server {
            code,
            message,
            retry_after_ms,
        } => match limit_from_refusal(&message) {
            Some(mb) => {
                learn_limit(server_key, mb);
                MobileError::Server {
                    code,
                    message: over_limit(mb),
                    retry_after_ms,
                }
            }
            None => MobileError::Server {
                code,
                message,
                retry_after_ms,
            },
        },
        other => other,
    }
}

/// The package at `path`, refused from its size alone when it is over
/// `limit_mb` (MB of 2^20 bytes, as the server counts).
fn read_package(path: &str, limit_mb: u32) -> Result<Vec<u8>, MobileError> {
    let file = std::fs::File::open(path).map_err(|error| storage(&error))?;
    let size = file.metadata().map_err(|error| storage(&error))?.len();
    if size > u64::from(limit_mb) << 20 {
        return Err(MobileError::InvalidInput {
            message: over_limit(limit_mb),
        });
    }
    let mut bytes = Vec::with_capacity(usize::try_from(size).unwrap_or(0));
    file.take(size)
        .read_to_end(&mut bytes)
        .map_err(|error| storage(&error))?;
    Ok(bytes)
}

/// Every plugin installed on the server.
#[uniffi::export]
pub async fn fetch_plugins(server_key: String) -> Result<Vec<PluginRecord>, MobileError> {
    on_runtime(move |client| async move {
        let plugins = client.fetch_plugins(&server_key).await?;
        Ok(plugins.into_iter().map(convert::plugin).collect())
    })
    .await
}

/// The packages waiting in review, a killed app's too.
#[uniffi::export]
pub async fn fetch_plugin_reviews(
    server_key: String,
) -> Result<Vec<PluginReviewRecord>, MobileError> {
    on_runtime(move |client| async move {
        let reviews = client.fetch_plugin_reviews(&server_key).await?;
        Ok(reviews.into_iter().map(convert::plugin_review).collect())
    })
    .await
}

/// Uploads the plugin package (a zip) at `path`, a plain path, not a
/// `file://` URI; the review it now waits in. The file is read here, so
/// its bytes never cross to JavaScript. One over the server's limit is
/// refused before it is read once the limit is known, and the server's own
/// refusal says it: either way `This package is over the server's limit of
/// <N> MB.`
#[uniffi::export]
pub async fn upload_plugin_package_file(
    server_key: String,
    path: String,
) -> Result<PluginReviewRecord, MobileError> {
    let mobile = mobile()?;
    let limit = limit_for(&server_key);
    let bytes = mobile.blocking(move || read_package(&path, limit)).await?;
    let key = server_key.clone();
    let uploaded =
        on_runtime(
            move |client| async move { Ok(client.upload_plugin_package(&key, bytes).await?) },
        )
        .await;
    match uploaded {
        Ok(review) => Ok(convert::plugin_review(review)),
        Err(error) => Err(refusal_with_limit(&server_key, error)),
    }
}

/// Installs the reviewed package: `granted` are the permission names given,
/// `config` the first settings, and `accept_license` must be true when the
/// review's `license_needs_acceptance` is.
#[uniffi::export]
pub async fn confirm_plugin_review(
    server_key: String,
    review_id: String,
    granted: Vec<String>,
    config: Vec<PluginConfigValueRecord>,
    accept_license: bool,
) -> Result<PluginRecord, MobileError> {
    let config = config
        .into_iter()
        .map(convert::core_plugin_config_value)
        .collect();
    on_runtime(move |client| async move {
        let plugin = client
            .confirm_plugin_review(&server_key, review_id, granted, config, accept_license)
            .await?;
        Ok(convert::plugin(plugin))
    })
    .await
}

/// Throws the review away without installing, as closing the desktop's
/// review does.
#[uniffi::export]
pub async fn discard_plugin_review(
    server_key: String,
    review_id: String,
) -> Result<(), MobileError> {
    on_runtime(move |client| async move {
        Ok(client.discard_plugin_review(&server_key, review_id).await?)
    })
    .await
}

/// The permissions the plugin has from now on, by name.
#[uniffi::export]
pub async fn set_plugin_permissions(
    server_key: String,
    plugin_id: String,
    granted: Vec<String>,
) -> Result<PluginRecord, MobileError> {
    on_runtime(move |client| async move {
        let plugin = client
            .set_plugin_permissions(&server_key, plugin_id, granted)
            .await?;
        Ok(convert::plugin(plugin))
    })
    .await
}

/// Saves settings. An empty value clears a setting, except a `Secret`'s:
/// sent empty, the stored secret is kept, so a secret nobody retyped is
/// sent as `""` and never resent.
#[uniffi::export]
pub async fn set_plugin_config(
    server_key: String,
    plugin_id: String,
    config: Vec<PluginConfigValueRecord>,
) -> Result<PluginRecord, MobileError> {
    let config = config
        .into_iter()
        .map(convert::core_plugin_config_value)
        .collect();
    on_runtime(move |client| async move {
        let plugin = client
            .set_plugin_config(&server_key, plugin_id, config)
            .await?;
        Ok(convert::plugin(plugin))
    })
    .await
}

/// Starts the plugin, or stops it.
#[uniffi::export]
pub async fn set_plugin_running(
    server_key: String,
    plugin_id: String,
    running: bool,
) -> Result<PluginRecord, MobileError> {
    on_runtime(move |client| async move {
        let plugin = client
            .set_plugin_running(&server_key, plugin_id, running)
            .await?;
        Ok(convert::plugin(plugin))
    })
    .await
}

#[uniffi::export]
pub async fn restart_plugin(
    server_key: String,
    plugin_id: String,
) -> Result<PluginRecord, MobileError> {
    on_runtime(move |client| async move {
        Ok(convert::plugin(
            client.restart_plugin(&server_key, plugin_id).await?,
        ))
    })
    .await
}

/// Removes the plugin; `delete_data` deletes its database and files too.
#[uniffi::export]
pub async fn uninstall_plugin(
    server_key: String,
    plugin_id: String,
    delete_data: bool,
) -> Result<(), MobileError> {
    on_runtime(move |client| async move {
        Ok(client
            .uninstall_plugin(&server_key, plugin_id, delete_data)
            .await?)
    })
    .await
}

/// Up to `limit` log lines, oldest first: the newest, or those before the
/// line whose `seq` is `before`.
#[uniffi::export]
pub async fn fetch_plugin_log(
    server_key: String,
    plugin_id: String,
    before: Option<f64>,
    limit: u32,
) -> Result<Vec<PluginLogLineRecord>, MobileError> {
    let before = convert::plugin_log_seq(before)?;
    on_runtime(move |client| async move {
        let lines = client
            .fetch_plugin_log(&server_key, plugin_id, before, limit)
            .await?;
        Ok(lines.into_iter().map(convert::plugin_log_line).collect())
    })
    .await
}

/// While `watch` is true, new lines arrive as `PluginLogAppended`. Stop
/// watching when the log closes.
#[uniffi::export]
pub async fn watch_plugin_log(
    server_key: String,
    plugin_id: String,
    watch: bool,
) -> Result<(), MobileError> {
    on_runtime(move |client| async move {
        Ok(client
            .watch_plugin_log(&server_key, plugin_id, watch)
            .await?)
    })
    .await
}

/// A channel of the type `type_key` the running plugin `plugin_id`
/// registered (`PluginChannelTypesUpdated`). Needs Manage channels.
#[uniffi::export]
pub async fn create_plugin_channel(
    server_key: String,
    plugin_id: String,
    type_key: String,
    name: String,
    topic: Option<String>,
    parent_id: Option<String>,
) -> Result<ChannelRecord, MobileError> {
    let parent_id = parent_id.as_deref().map(parse_id).transpose()?;
    on_runtime(move |client| async move {
        let channel = client
            .create_plugin_channel(&server_key, plugin_id, type_key, name, topic, parent_id)
            .await?;
        convert::channel(channel).ok_or_else(|| MobileError::InvalidInput {
            message: "the server made a kind of channel this app doesn't know".to_owned(),
        })
    })
    .await
}

#[cfg(test)]
mod tests {
    use super::*;

    // Fails if a picked package isn't read whole from its path, if one over
    // the server's known limit is read at all, or if the refusal's words
    // change.
    #[test]
    fn a_package_is_read_from_its_path() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("tickets.zip");
        std::fs::write(&path, b"PK\x03\x04zip").unwrap();
        let text = path.to_string_lossy().into_owned();
        assert_eq!(
            read_package(&text, MAX_PACKAGE_MB).unwrap(),
            b"PK\x03\x04zip"
        );
        assert_eq!(read_package(&text, 1).unwrap(), b"PK\x03\x04zip");

        // Sparse: 1 MB and one byte, refused from its size alone.
        let big = dir.path().join("big.zip");
        std::fs::File::create(&big)
            .unwrap()
            .set_len((1 << 20) + 1)
            .unwrap();
        let big = big.to_string_lossy().into_owned();
        assert_eq!(
            read_package(&big, 1),
            Err(MobileError::InvalidInput {
                message: "This package is over the server's limit of 1 MB.".to_owned(),
            })
        );
        // Exactly at the limit is allowed, as the server allows it.
        let exact = dir.path().join("exact.zip");
        std::fs::File::create(&exact)
            .unwrap()
            .set_len(1 << 20)
            .unwrap();
        let exact = exact.to_string_lossy().into_owned();
        assert_eq!(read_package(&exact, 1).unwrap().len(), 1 << 20);

        let missing = dir.path().join("gone.zip").to_string_lossy().into_owned();
        assert!(matches!(
            read_package(&missing, MAX_PACKAGE_MB),
            Err(MobileError::Storage { .. })
        ));
    }

    // Fails if the server's refusal of a big package isn't recognised: the
    // phone would show the server's English and never learn the limit.
    #[test]
    fn the_limit_is_learned_from_the_refusal() {
        assert_eq!(limit_from_refusal("the zip is larger than 50 MB"), Some(50));
        assert_eq!(
            limit_from_refusal("the zip is larger than 500 MB"),
            Some(500)
        );
        assert_eq!(limit_from_refusal("manifest.lua is missing"), None);
        assert_eq!(limit_from_refusal("the zip is larger than lots MB"), None);

        let refused = refusal_with_limit(
            "limit.test:1",
            MobileError::Server {
                code: "unknown".to_owned(),
                message: "the zip is larger than 7 MB".to_owned(),
                retry_after_ms: None,
            },
        );
        assert_eq!(
            refused,
            MobileError::Server {
                code: "unknown".to_owned(),
                message: "This package is over the server's limit of 7 MB.".to_owned(),
                retry_after_ms: None,
            }
        );
        assert_eq!(known_limit("limit.test:1"), Some(7));
        assert_eq!(known_limit("limit.test:2"), None);

        let other = MobileError::Server {
            code: "unknown".to_owned(),
            message: "manifest.lua is missing".to_owned(),
            retry_after_ms: None,
        };
        assert_eq!(refusal_with_limit("limit.test:3", other.clone()), other);
        assert_eq!(known_limit("limit.test:3"), None);
    }

    // Fails if the limit a file is checked against isn't what a refusal taught
    // (or the 500 MB ceiling while nothing is known), or a learned one is
    // believed for ever so a raised limit is never noticed.
    #[test]
    fn the_limit_a_file_is_checked_against() {
        assert_eq!(limit_for("limit.test:4"), MAX_PACKAGE_MB);
        learn_limit("limit.test:4", 7);
        assert_eq!(limit_for("limit.test:4"), 7);
        let later = Instant::now() + LIMIT_TTL + Duration::from_secs(1);
        assert_eq!(known_limit_at("limit.test:4", later), None);
        // Learned afresh (the server's answer to a bigger file once the admin raised it).
        learn_limit("limit.test:4", 100);
        assert_eq!(limit_for("limit.test:4"), 100);
    }
}
