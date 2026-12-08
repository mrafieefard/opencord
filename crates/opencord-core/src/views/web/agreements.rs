//! This device's choices for plugin web apps (web apps design §7.3, §8):
//! the agreement to a plugin's websites, kept as a hash, whether its
//! dialogs are allowed, and which storages exist. One file,
//! `<data>/plugins/web-settings.json`, written whole and atomically.
//!
//! Entries leave: a plugin's entry when it holds neither an agreement nor
//! dialogs turned off (`forget`, `set_dialogs_allowed(true)`); a storage's
//! record on `forget_storage`. Both are bounded by the plugins this device
//! opened.

use std::path::{Path, PathBuf};
use std::sync::{Mutex, PoisonError};
use std::time::{SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::api::types::{CoreError, PluginSetting, WebStorage};

const FILE: &str = "web-settings.json";

/// The hash a device keeps of a domain list: lowercase hex SHA-256 of the
/// domains, sorted, joined by `\n`.
pub(crate) fn domains_hash(domains: &[String]) -> String {
    let mut sorted: Vec<&str> = domains.iter().map(String::as_str).collect();
    sorted.sort_unstable();
    sorted.dedup();
    hex::encode(Sha256::digest(sorted.join("\n").as_bytes()))
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
struct Settings {
    #[serde(default)]
    plugins: Vec<PluginEntry>,
    #[serde(default)]
    storages: Vec<StorageEntry>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct PluginEntry {
    server_key: String,
    plugin_id: String,
    plugin_name: String,
    server_name: String,
    /// `None` without an agreement.
    domains_hash: Option<String>,
    agreed_at: Option<i64>,
    dialogs_allowed: bool,
    /// An agreement was ever stored: the next question says the websites
    /// changed. Cleared by `forget`.
    #[serde(default)]
    agreed_before: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct StorageEntry {
    storage_id: String,
    server_key: String,
    server_name: String,
    plugin_id: String,
    plugin_name: String,
}

/// What the device holds for one plugin's websites.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum Agreed {
    /// The stored hash matches.
    Covered,
    /// Never agreed, or forgotten.
    Never,
    /// Agreed to another list.
    Changed,
}

/// The names shown in the settings rows.
#[derive(Debug, Clone)]
pub(crate) struct Names {
    pub plugin_name: String,
    pub server_name: String,
}

pub(crate) struct Agreements {
    path: PathBuf,
    /// Held for each read, change and write of the file.
    lock: Mutex<()>,
}

impl Agreements {
    pub(crate) fn new(plugins_dir: &Path) -> Self {
        Self {
            path: plugins_dir.join(FILE),
            lock: Mutex::new(()),
        }
    }

    /// Whether the agreement for `plugin_id` on `key` covers exactly
    /// `domains`. An empty list needs none.
    pub(crate) fn check(
        &self,
        key: &str,
        plugin_id: &str,
        domains: &[String],
    ) -> Result<Agreed, CoreError> {
        if domains.is_empty() {
            return Ok(Agreed::Covered);
        }
        let _guard = self.lock.lock().unwrap_or_else(PoisonError::into_inner);
        let settings = self.read()?;
        let hash = domains_hash(domains);
        Ok(
            match settings
                .plugins
                .iter()
                .find(|entry| entry.server_key == key && entry.plugin_id == plugin_id)
            {
                Some(entry) if entry.domains_hash.as_deref() == Some(hash.as_str()) => {
                    Agreed::Covered
                }
                Some(entry) if entry.agreed_before => Agreed::Changed,
                _ => Agreed::Never,
            },
        )
    }

    /// Agrees to `domains`: only their hash is kept.
    pub(crate) fn agree(
        &self,
        key: &str,
        plugin_id: &str,
        domains: &[String],
        names: Names,
    ) -> Result<(), CoreError> {
        let hash = domains_hash(domains);
        self.change(|settings| {
            let entry = entry_for(settings, key, plugin_id, &names);
            entry.domains_hash = Some(hash);
            entry.agreed_at = Some(now_ms());
            entry.agreed_before = true;
        })
    }

    /// Forgets the agreement; the dialog setting stays.
    pub(crate) fn forget(&self, key: &str, plugin_id: &str) -> Result<(), CoreError> {
        self.change(|settings| {
            if let Some(entry) = settings
                .plugins
                .iter_mut()
                .find(|entry| entry.server_key == key && entry.plugin_id == plugin_id)
            {
                entry.domains_hash = None;
                entry.agreed_at = None;
                entry.agreed_before = false;
            }
        })
    }

    pub(crate) fn set_dialogs_allowed(
        &self,
        key: &str,
        plugin_id: &str,
        allowed: bool,
        names: Names,
    ) -> Result<(), CoreError> {
        self.change(|settings| {
            entry_for(settings, key, plugin_id, &names).dialogs_allowed = allowed;
        })
    }

    pub(crate) fn plugin_settings(&self) -> Result<Vec<PluginSetting>, CoreError> {
        let _guard = self.lock.lock().unwrap_or_else(PoisonError::into_inner);
        Ok(self
            .read()?
            .plugins
            .into_iter()
            .map(|entry| PluginSetting {
                server_key: entry.server_key,
                server_name: entry.server_name,
                plugin_id: entry.plugin_id,
                plugin_name: entry.plugin_name,
                agreed: entry.domains_hash.is_some(),
                dialogs_allowed: entry.dialogs_allowed,
            })
            .collect())
    }

    /// Records a storage opened for `plugin_id` on `key`.
    pub(crate) fn record_storage(
        &self,
        storage_id: &str,
        key: &str,
        plugin_id: &str,
        names: Names,
    ) -> Result<(), CoreError> {
        self.change(|settings| {
            match settings
                .storages
                .iter_mut()
                .find(|entry| entry.storage_id == storage_id)
            {
                Some(entry) => {
                    entry.plugin_name = names.plugin_name.clone();
                    entry.server_name = names.server_name.clone();
                }
                None => settings.storages.push(StorageEntry {
                    storage_id: storage_id.to_owned(),
                    server_key: key.to_owned(),
                    server_name: names.server_name.clone(),
                    plugin_id: plugin_id.to_owned(),
                    plugin_name: names.plugin_name.clone(),
                }),
            }
        })
    }

    pub(crate) fn storages(&self) -> Result<Vec<WebStorage>, CoreError> {
        let _guard = self.lock.lock().unwrap_or_else(PoisonError::into_inner);
        Ok(self
            .read()?
            .storages
            .into_iter()
            .map(|entry| WebStorage {
                storage_id: entry.storage_id,
                server_key: entry.server_key,
                server_name: entry.server_name,
                plugin_id: entry.plugin_id,
                plugin_name: entry.plugin_name,
            })
            .collect())
    }

    pub(crate) fn forget_storage(&self, storage_id: &str) -> Result<(), CoreError> {
        self.change(|settings| {
            settings
                .storages
                .retain(|entry| entry.storage_id != storage_id)
        })
    }

    /// Reads, changes and writes the file under the lock. Entries left
    /// with nothing to keep go.
    fn change(&self, edit: impl FnOnce(&mut Settings)) -> Result<(), CoreError> {
        let _guard = self.lock.lock().unwrap_or_else(PoisonError::into_inner);
        let mut settings = self.read()?;
        edit(&mut settings);
        settings.plugins.retain(|entry| {
            entry.domains_hash.is_some() || !entry.dialogs_allowed || entry.agreed_before
        });
        self.write(&settings)
    }

    /// The file's settings; none when it doesn't exist. A file that can't
    /// be parsed is moved aside (logged) and the settings start empty, so
    /// every plugin with websites asks again rather than none opening.
    fn read(&self) -> Result<Settings, CoreError> {
        let bytes = match std::fs::read(&self.path) {
            Ok(bytes) => bytes,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                return Ok(Settings::default());
            }
            Err(error) => return Err(storage(error)),
        };
        match serde_json::from_slice(&bytes) {
            Ok(settings) => Ok(settings),
            Err(error) => {
                let aside = self
                    .path
                    .with_extension(format!("json.broken-{}", now_ms()));
                tracing::warn!(%error, "the plugin settings file is unreadable; moved aside, starting empty");
                std::fs::rename(&self.path, &aside).map_err(storage)?;
                Ok(Settings::default())
            }
        }
    }

    fn write(&self, settings: &Settings) -> Result<(), CoreError> {
        let json = serde_json::to_vec_pretty(settings).map_err(|error| CoreError::Storage {
            message: error.to_string(),
        })?;
        if let Some(dir) = self.path.parent() {
            std::fs::create_dir_all(dir).map_err(storage)?;
        }
        let aside = self
            .path
            .with_extension(format!("json.part{}", std::process::id()));
        std::fs::write(&aside, json).map_err(storage)?;
        std::fs::rename(&aside, &self.path).map_err(storage)
    }
}

fn entry_for<'a>(
    settings: &'a mut Settings,
    key: &str,
    plugin_id: &str,
    names: &Names,
) -> &'a mut PluginEntry {
    let at = settings
        .plugins
        .iter()
        .position(|entry| entry.server_key == key && entry.plugin_id == plugin_id);
    let at = match at {
        Some(at) => at,
        None => {
            settings.plugins.push(PluginEntry {
                server_key: key.to_owned(),
                plugin_id: plugin_id.to_owned(),
                plugin_name: names.plugin_name.clone(),
                server_name: names.server_name.clone(),
                domains_hash: None,
                agreed_at: None,
                dialogs_allowed: true,
                agreed_before: false,
            });
            settings.plugins.len() - 1
        }
    };
    let entry = &mut settings.plugins[at];
    if !names.plugin_name.is_empty() {
        entry.plugin_name = names.plugin_name.clone();
    }
    if !names.server_name.is_empty() {
        entry.server_name = names.server_name.clone();
    }
    entry
}

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |since| {
            i64::try_from(since.as_millis()).unwrap_or(i64::MAX)
        })
}

fn storage(error: std::io::Error) -> CoreError {
    CoreError::Storage {
        message: error.to_string(),
    }
}
