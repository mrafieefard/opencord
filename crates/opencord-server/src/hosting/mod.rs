//! Settings of the server that the app can change, apart from `opencord.toml`.
//!
//! The order of a setting: the environment, then the value saved in the
//! database (`hosting.<key>` in `server_meta`), then the default. A server
//! updated from before keeps its file: the first start imports the file's
//! values once (`import`).

pub mod import;
pub mod registry;

use std::collections::BTreeMap;
use std::fs;
use std::path::Path;
use std::sync::{PoisonError, RwLock};

use sqlx::SqlitePool;

use crate::config::{Config, ConfigError};
use crate::db;
use registry::{HANDLED_ELSEWHERE, RETIRED, SETTINGS, SettingDef};

/// Saved settings are `hosting.<key>` in `server_meta`.
pub const SAVED_PREFIX: &str = "hosting.";

/// The file key a setting is read from; `voice.local` is the file's
/// `voice.mode`.
pub(crate) fn file_key(def: &SettingDef) -> &'static str {
    if def.key == "voice.local" {
        "voice.mode"
    } else {
        def.key
    }
}

/// What the file and the environment say, before the database is open.
#[derive(Debug, Clone)]
pub struct Sources {
    /// Startup keys from the file, and every environment variable applied.
    /// Moved keys the environment doesn't hold have their default.
    pub base: Config,
    /// Setting key -> the environment variable that holds it.
    pub held: BTreeMap<&'static str, &'static str>,
    /// Moved, handled-elsewhere and retired keys as the file has them.
    pub file: BTreeMap<String, toml::Value>,
    pub file_found: bool,
    /// Whether `OPENCORD_SERVER_NAME` named the server: a new server then
    /// takes that name rather than the file's.
    pub name_from_env: bool,
}

impl Sources {
    /// Reads `path` if it exists; a missing file is no error and is not
    /// created. Unknown keys and bad startup values stop the server; a bad
    /// value in a moved key doesn't.
    pub fn read(path: &Path, env: impl Fn(&str) -> Option<String>) -> Result<Self, ConfigError> {
        let file_found = path.exists();
        let mut table = if file_found {
            let text = fs::read_to_string(path).map_err(|source| ConfigError::Io {
                path: path.to_owned(),
                source,
            })?;
            toml::from_str::<toml::Table>(&text).map_err(|source| ConfigError::Parse {
                path: path.to_owned(),
                source: Box::new(source),
            })?
        } else {
            toml::Table::new()
        };
        let moved = SETTINGS
            .iter()
            .map(file_key)
            .chain(HANDLED_ELSEWHERE.iter().copied())
            .chain(RETIRED.iter().copied());
        let mut file = BTreeMap::new();
        for key in moved {
            let Some((section, field)) = key.split_once('.') else {
                continue;
            };
            if let Some(toml::Value::Table(section)) = table.get_mut(section)
                && let Some(value) = section.remove(field)
            {
                file.insert(key.to_owned(), value);
            }
        }
        let parsed: Config =
            toml::Value::Table(table)
                .try_into()
                .map_err(|source| ConfigError::Parse {
                    path: path.to_owned(),
                    source: Box::new(source),
                })?;
        let base_dir = path.parent().unwrap_or(Path::new(""));
        let base = parsed.with_env(&env)?.resolve_paths(base_dir);
        base.check_startup()?;

        let mut held = BTreeMap::new();
        for def in SETTINGS {
            if let Some(name) = def.env
                && env(name).is_some()
            {
                held.insert(def.key, name);
            }
        }
        // False in the environment locks these switches off; true only
        // allows them, and the owner's switch decides (plan decision 1).
        if env("OPENCORD_PRIVATE_ENABLED").is_some() && !base.private_messages.enabled {
            held.insert("private_messages.enabled", "OPENCORD_PRIVATE_ENABLED");
        }
        if env("OPENCORD_MUSIC_ENABLED").is_some() && !base.music.enabled {
            held.insert("music.enabled", "OPENCORD_MUSIC_ENABLED");
        }
        Ok(Self {
            base,
            held,
            file,
            file_found,
            name_from_env: env("OPENCORD_SERVER_NAME").is_some(),
        })
    }

    /// Only `config`: nothing held, no file.
    pub fn from_config(config: Config) -> Self {
        Self {
            base: config,
            held: BTreeMap::new(),
            file: BTreeMap::new(),
            file_found: false,
            name_from_env: false,
        }
    }

    /// The name a new server starts with: the environment's, then the
    /// file's, then the default.
    pub fn first_name(&self) -> String {
        if !self.name_from_env
            && let Some(name) = self.file.get("server.name").and_then(toml::Value::as_str)
        {
            return name.to_owned();
        }
        self.base.server.name.clone()
    }
}

/// The settings in force: the base from [`Sources`], and what the app saved.
#[derive(Debug)]
pub struct Hosting {
    base: Config,
    held: BTreeMap<&'static str, &'static str>,
    saved: RwLock<BTreeMap<&'static str, String>>,
    /// Serializes changes from the app (Task 4).
    #[expect(dead_code, reason = "Task 4's `Hosting::update` takes it")]
    change: tokio::sync::Mutex<()>,
}

impl Hosting {
    /// `saved` is by setting key. A value that is no setting or doesn't
    /// check out is dropped with a log line, so its default is used.
    pub fn new(
        base: Config,
        held: BTreeMap<&'static str, &'static str>,
        saved: BTreeMap<String, String>,
    ) -> Self {
        let mut kept = BTreeMap::new();
        for (key, value) in saved {
            let Some(def) = registry::find(&key) else {
                tracing::warn!(key = %key, "a saved server setting is unknown; ignored");
                continue;
            };
            let mut scratch = Config::default();
            match def.set(&mut scratch, &value) {
                Ok(()) => {
                    kept.insert(def.key, value);
                }
                Err(error) => tracing::warn!(
                    key = def.key,
                    %error,
                    "a saved server setting is not valid; using its default"
                ),
            }
        }
        Self {
            base,
            held,
            saved: RwLock::new(kept),
            change: tokio::sync::Mutex::new(()),
        }
    }

    /// With what the database holds.
    pub async fn load(
        pool: &SqlitePool,
        base: Config,
        held: BTreeMap<&'static str, &'static str>,
    ) -> Result<Self, sqlx::Error> {
        let saved = load_saved(&mut *pool.acquire().await?).await?;
        Ok(Self::new(base, held, saved))
    }

    /// The environment, then the saved value, then the base.
    pub fn resolved(&self) -> Config {
        let mut config = self.base.clone();
        let saved = self.saved.read().unwrap_or_else(PoisonError::into_inner);
        for (key, value) in saved.iter() {
            if self.held.contains_key(key) {
                continue;
            }
            let Some(def) = registry::find(key) else {
                continue;
            };
            if let Err(error) = def.set(&mut config, value) {
                // `new` checked it; a setter can still refuse what it
                // can't store.
                tracing::warn!(key = def.key, %error, "a saved server setting was not applied");
            }
        }
        config
    }

    pub fn held_by(&self, key: &str) -> Option<&'static str> {
        self.held.get(key).copied()
    }

    /// What the setting is without a saved value.
    pub fn default_of(&self, def: &SettingDef) -> String {
        def.get(&self.base)
    }
}

/// The saved settings by setting key, without the import's marker.
pub(crate) async fn load_saved(
    conn: &mut sqlx::SqliteConnection,
) -> Result<BTreeMap<String, String>, sqlx::Error> {
    Ok(db::meta::load_prefixed(conn, SAVED_PREFIX)
        .await?
        .into_iter()
        .filter_map(|(key, value)| {
            let key = key.strip_prefix(SAVED_PREFIX)?.to_owned();
            (key != import::MARKER_KEY).then_some((key, value))
        })
        .collect())
}

/// For commands that run without the server: also before the first start,
/// without creating a database.
pub async fn resolve_offline(sources: Sources) -> anyhow::Result<Config> {
    let path = sources.base.server.data_dir.join(db::DATABASE_FILE);
    let (mut saved, imported) = if path.exists() {
        let pool = db::connect(&path).await?;
        let read = async {
            let mut conn = pool.acquire().await?;
            let saved = load_saved(&mut conn).await?;
            let imported = import::is_imported(&mut conn).await?;
            Ok::<_, sqlx::Error>((saved, imported))
        }
        .await;
        pool.close().await;
        read?
    } else {
        (BTreeMap::new(), false)
    };
    if !imported {
        // Updated but not started yet: the file's values, as the import
        // will take them.
        let plan = import::plan(&sources.file, &saved);
        for (key, value) in plan.settings {
            saved.insert(key.to_owned(), value);
        }
    }
    Ok(Hosting::new(sources.base, sources.held, saved).resolved())
}

#[cfg(test)]
mod tests {
    use std::collections::HashMap;
    use std::fs;

    use super::*;
    use crate::config::{ExternalNode, VoiceMode};

    fn no_env(_: &str) -> Option<String> {
        None
    }

    #[test]
    fn a_missing_file_is_not_created_and_data_is_beside_it() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("opencord.toml");

        let sources = Sources::read(&path, no_env).unwrap();

        assert!(!sources.file_found);
        assert!(!path.exists());
        assert_eq!(sources.base.server.data_dir, dir.path().join("data"));
        assert!(sources.file.is_empty());
        assert!(sources.held.is_empty());
    }

    #[test]
    fn reads_an_existing_file() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("opencord.toml");
        // Absolute on every system (`/srv/…` has no drive on Windows); a
        // TOML literal string keeps Windows' backslashes.
        let data_dir = dir.path().join("srv").join("opencord");
        fs::write(
            &path,
            format!(
                "[server]\nbind = \"127.0.0.1:9000\"\ndata_dir = '{}'\n",
                data_dir.display()
            ),
        )
        .unwrap();

        let sources = Sources::read(&path, no_env).unwrap();

        assert!(sources.file_found);
        assert_eq!(sources.base.server.bind, "127.0.0.1:9000".parse().unwrap());
        assert_eq!(sources.base.server.data_dir, data_dir);
        assert_eq!(sources.base.server.name, "Opencord");
    }

    #[test]
    fn moved_keys_wait_in_file_and_the_base_has_their_default() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("opencord.toml");
        fs::write(
            &path,
            "[server]\nname = \"Friends\"\npublic_host = \"chat.example\"\n\n\
             [voice]\nmode = \"external\"\nmax_egress_mbps = 20\n",
        )
        .unwrap();

        let sources = Sources::read(&path, no_env).unwrap();

        assert_eq!(sources.base.server.public_host, "localhost");
        assert_eq!(sources.base.voice.mode, VoiceMode::Embedded);
        assert_eq!(sources.base.server.name, "Opencord");
        assert_eq!(sources.first_name(), "Friends");
        assert_eq!(
            sources.file.get("server.public_host"),
            Some(&toml::Value::from("chat.example"))
        );
        assert_eq!(
            sources.file.get("voice.mode"),
            Some(&toml::Value::from("external"))
        );
        assert_eq!(
            sources.file.get("voice.max_egress_mbps"),
            Some(&toml::Value::from(20))
        );
    }

    #[test]
    fn environment_overrides_the_file() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("opencord.toml");
        // Absolute on every system (`/certs/…` has no drive on Windows).
        let cert = dir.path().join("certs").join("full.pem");
        let key = dir.path().join("certs").join("key.pem");
        let (cert_text, key_text) = (cert.display().to_string(), key.display().to_string());
        let env: HashMap<&str, &str> = HashMap::from([
            ("OPENCORD_BIND", "127.0.0.1:7000"),
            ("OPENCORD_PUBLIC_HOST", "chat.example.com"),
            ("OPENCORD_PUBLIC_PORT", "443"),
            ("OPENCORD_DATA_DIR", "state"),
            ("OPENCORD_SERVER_NAME", "Friends"),
            ("OPENCORD_TLS_CERT", cert_text.as_str()),
            ("OPENCORD_TLS_KEY", key_text.as_str()),
            ("OPENCORD_HEARTBEAT_INTERVAL_MS", "5000"),
            ("OPENCORD_IDENTIFY_PER_MINUTE", "200"),
            ("OPENCORD_LOG", "debug"),
            ("OPENCORD_VOICE_ENABLED", "false"),
            ("OPENCORD_VOICE_UDP_PORT", "17711"),
            ("OPENCORD_VOICE_PUBLIC_ADDRESS", "203.0.113.7"),
            ("OPENCORD_PLAIN_HTTP_FROM", "10.0.0.0/8, fd00::/8"),
            ("OPENCORD_PRIVATE_ENABLED", "false"),
            ("OPENCORD_PRIVATE_UNDELIVERED_DAYS", "45"),
            ("OPENCORD_PRIVATE_MAX_PENDING_PER_DEVICE", "2500"),
            ("OPENCORD_PRIVATE_DEVICE_EXPIRY_DAYS", "90"),
            ("OPENCORD_PLUGINS_ENABLED", "false"),
        ]);

        let sources = Sources::read(&path, |name| env.get(name).map(|v| (*v).to_owned())).unwrap();
        let config = &sources.base;

        assert_eq!(config.server.bind, "127.0.0.1:7000".parse().unwrap());
        assert_eq!(config.server.public_host, "chat.example.com");
        assert_eq!(config.public_port(), 443);
        assert_eq!(config.server.data_dir, dir.path().join("state"));
        assert_eq!(config.server.name, "Friends");
        assert!(sources.name_from_env);
        assert_eq!(config.tls.cert, Some(cert));
        assert_eq!(config.tls.key, Some(key));
        assert_eq!(config.gateway.heartbeat_interval_ms, 5000);
        assert_eq!(config.gateway.identify_per_minute, 200);
        assert_eq!(config.log.filter, "debug");
        assert!(!config.voice.enabled);
        assert_eq!(config.voice.udp_port, 17711);
        assert_eq!(config.voice.public_address, "203.0.113.7");
        assert_eq!(config.network.plain_http_from, ["10.0.0.0/8", "fd00::/8"]);
        assert!(!config.private_messages.enabled);
        assert_eq!(config.private_messages.undelivered_days, 45);
        assert_eq!(config.private_messages.max_pending_per_device, 2500);
        assert_eq!(config.private_messages.device_expiry_days, 90);
        assert!(!config.plugins.enabled);
        // Every registry setting with a variable set is held by it.
        for def in SETTINGS {
            if let Some(name) = def.env {
                assert_eq!(
                    sources.held.get(def.key).copied(),
                    env.contains_key(name).then_some(name),
                    "{}",
                    def.key
                );
            }
        }
        assert_eq!(
            sources.held.get("private_messages.enabled"),
            Some(&"OPENCORD_PRIVATE_ENABLED")
        );
    }

    #[test]
    fn reads_external_voice_nodes_with_secrets_beside_the_file() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("opencord.toml");
        fs::write(
            &path,
            "[voice]\nmode = \"external\"\n\n[[voice.external_nodes]]\n\
             endpoint = \"wss://voice1.example.com:7712\"\nsecret_file = \"voice1.secret\"\n",
        )
        .unwrap();

        let sources = Sources::read(&path, no_env).unwrap();

        assert_eq!(
            sources.base.voice.external_nodes,
            [ExternalNode {
                endpoint: "wss://voice1.example.com:7712".to_owned(),
                secret_file: dir.path().join("voice1.secret"),
            }]
        );
        let plan = import::plan(&sources.file, &BTreeMap::new());
        assert_eq!(plan.settings, [("voice.local", "false".to_owned())]);
    }

    #[test]
    fn rejects_invalid_environment_values() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("opencord.toml");

        let result = Sources::read(&path, |name| {
            (name == "OPENCORD_PUBLIC_PORT").then(|| "lots".to_owned())
        });

        assert!(matches!(
            result,
            Err(ConfigError::InvalidEnv {
                name: "OPENCORD_PUBLIC_PORT",
                ..
            })
        ));
    }

    #[test]
    fn rejects_unknown_keys() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("opencord.toml");
        fs::write(&path, "[server]\nbnid = \"0.0.0.0:1\"\n").unwrap();

        assert!(matches!(
            Sources::read(&path, no_env),
            Err(ConfigError::Parse { .. })
        ));
    }

    #[test]
    fn uploads_defaults_and_env() {
        use opencord_common::upload::MIB;

        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("opencord.toml");

        let sources = Sources::read(&path, no_env).unwrap();
        assert_eq!(sources.base.max_file_bytes(), 4096 * MIB);
        assert_eq!(
            sources.base.attachments_dir(),
            dir.path().join("data").join("attachments")
        );

        let env_map = [
            ("OPENCORD_UPLOADS_MAX_FILE_MB", "10".to_string()),
            ("OPENCORD_SECRETS_FILE", "keys/s.key".to_string()),
        ];
        let get_env = |k: &str| {
            env_map
                .iter()
                .find(|(name, _)| *name == k)
                .map(|(_, v)| v.clone())
        };
        let sources = Sources::read(&path, get_env).unwrap();
        assert_eq!(sources.base.max_file_bytes(), 10 * MIB);
        assert_eq!(sources.base.secrets_file(), dir.path().join("keys/s.key"));
    }

    #[test]
    fn plain_http_from_takes_addresses_and_ranges_only() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("opencord.toml");
        let env = |value: &'static str| {
            move |name: &str| (name == "OPENCORD_PLAIN_HTTP_FROM").then(|| value.to_owned())
        };

        let sources = Sources::read(&path, env("172.16.0.0/12,::1")).unwrap();
        assert_eq!(
            sources.base.network.plain_http_from,
            ["172.16.0.0/12", "::1"]
        );
        assert!(matches!(
            Sources::read(&path, env("everyone")),
            Err(ConfigError::Invalid {
                key: "network.plain_http_from",
                ..
            })
        ));
    }

    #[test]
    fn a_file_from_before_the_main_port_took_plain_http_still_loads() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("opencord.toml");
        fs::write(&path, "[network]\nlocal_listener_bind = \"0.0.0.0\"\n").unwrap();

        let config = Sources::read(&path, no_env).unwrap().base;

        assert_eq!(
            config.network.local_listener_bind.as_deref(),
            Some("0.0.0.0")
        );
        assert!(config.network.plain_http_from.is_empty());
    }

    #[test]
    fn max_file_mb_from_the_environment_out_of_range_is_refused() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("opencord.toml");

        for bad in ["0", "102401"] {
            let get_env = |k: &str| (k == "OPENCORD_UPLOADS_MAX_FILE_MB").then(|| bad.to_string());
            match Sources::read(&path, get_env) {
                Err(ConfigError::Invalid { key, .. }) => {
                    assert_eq!(key, "uploads.max_file_mb");
                }
                other => panic!("expected ConfigError::Invalid, got {other:?}"),
            }
        }
    }

    #[test]
    fn private_message_limits_from_the_environment_out_of_range_are_refused() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("opencord.toml");

        let cases = [
            (
                "OPENCORD_PRIVATE_UNDELIVERED_DAYS",
                "0",
                "private_messages.undelivered_days",
            ),
            (
                "OPENCORD_PRIVATE_UNDELIVERED_DAYS",
                "366",
                "private_messages.undelivered_days",
            ),
            (
                "OPENCORD_PRIVATE_MAX_PENDING_PER_DEVICE",
                "99",
                "private_messages.max_pending_per_device",
            ),
            (
                "OPENCORD_PRIVATE_MAX_PENDING_PER_DEVICE",
                "100001",
                "private_messages.max_pending_per_device",
            ),
            (
                "OPENCORD_PRIVATE_DEVICE_EXPIRY_DAYS",
                "6",
                "private_messages.device_expiry_days",
            ),
            (
                "OPENCORD_PRIVATE_DEVICE_EXPIRY_DAYS",
                "366",
                "private_messages.device_expiry_days",
            ),
        ];

        for (var, bad, expected_key) in cases {
            let get_env = |k: &str| (k == var).then(|| bad.to_string());
            match Sources::read(&path, get_env) {
                Err(ConfigError::Invalid { key, .. }) => {
                    assert_eq!(key, expected_key);
                }
                other => panic!(
                    "for {var}={bad}, expected ConfigError::Invalid with key {expected_key}, got {other:?}"
                ),
            }
        }
    }

    #[test]
    fn a_bad_saved_value_is_dropped_and_held_keys_keep_the_environments() {
        let mut base = Config::default();
        base.uploads.max_file_mb = 20;
        let held = BTreeMap::from([("uploads.max_file_mb", "OPENCORD_UPLOADS_MAX_FILE_MB")]);
        let saved = BTreeMap::from([
            ("uploads.max_file_mb".to_owned(), "10".to_owned()),
            ("voice.udp_port".to_owned(), "x".to_owned()),
            ("gateway.identify_per_minute".to_owned(), "9".to_owned()),
            ("no.such_key".to_owned(), "1".to_owned()),
        ]);

        let hosting = Hosting::new(base, held, saved);
        let config = hosting.resolved();

        assert_eq!(config.uploads.max_file_mb, 20);
        assert_eq!(config.voice.udp_port, 7711);
        assert_eq!(config.gateway.identify_per_minute, 9);
        let upload = registry::find("uploads.max_file_mb").unwrap();
        assert_eq!(hosting.default_of(upload), "20");
        assert_eq!(
            hosting.held_by("uploads.max_file_mb"),
            Some("OPENCORD_UPLOADS_MAX_FILE_MB")
        );
    }
}
