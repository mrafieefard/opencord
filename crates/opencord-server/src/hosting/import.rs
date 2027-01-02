//! The first start after the update takes the file's moved values into the
//! database, once; `hosting.imported` records that it ran.

use std::collections::BTreeMap;

use sqlx::{SqliteConnection, SqlitePool};

use super::registry::{Kind, SETTINGS, SettingDef};
use super::{SAVED_PREFIX, file_key};
use crate::config::Config;
use crate::db;
use crate::music::settings::MusicSettings;
use crate::private::OwnerSettings;

/// `hosting.imported`, the marker.
pub const MARKER_KEY: &str = "imported";
const MUSIC_SETTINGS_KEY: &str = "music_settings";

/// What the import saves.
#[derive(Debug, Default, PartialEq, Eq)]
pub struct Plan {
    /// Setting key and value, for settings in the registry.
    pub settings: Vec<(&'static str, String)>,
    /// `[private_messages] enabled = false`: the owner's switch goes off.
    pub private_off: bool,
    /// `[music] enabled = false`: the music settings' switch goes off.
    pub music_off: bool,
    /// `[music] bridge_domain`, when not the default.
    pub bridge_domain: Option<String>,
}

/// The file's value of a setting, as the registry takes it.
enum FileValue {
    /// The text to save; `clamped_from` is the file's number when it was
    /// outside the limits.
    Take {
        text: String,
        clamped_from: Option<i64>,
    },
    /// Port 0, any free port (for tests): never a setting to keep.
    PortZero,
}

/// The file's value of `def`, or what is wrong with it. Logs nothing: the
/// import logs, the comparison on later starts doesn't.
fn file_value(def: &SettingDef, value: &toml::Value) -> Result<FileValue, String> {
    const WRONG_TYPE: &str = "is not the right type";
    let mut clamped_from = None;
    let text = if def.key == "voice.local" {
        match value.as_str() {
            Some("embedded") => "true".to_owned(),
            Some("external") => "false".to_owned(),
            _ => return Err("is not \"embedded\" or \"external\"".to_owned()),
        }
    } else {
        match &def.kind {
            Kind::Bool => value.as_bool().ok_or(WRONG_TYPE)?.to_string(),
            Kind::Int { min, max } | Kind::OptionalInt { min, max } => {
                let number = value.as_integer().ok_or(WRONG_TYPE)?;
                if number == 0 && def.key.ends_with("port") {
                    return Ok(FileValue::PortZero);
                }
                let nearest = u64::try_from(number).unwrap_or(0).clamp(*min, *max);
                if i128::from(nearest) != i128::from(number) {
                    clamped_from = Some(number);
                }
                nearest.to_string()
            }
            Kind::Text { .. } => value.as_str().ok_or(WRONG_TYPE)?.to_owned(),
        }
    };
    // Through the registry, so the value is checked and stored the way the
    // app stores it ("" for the voice address becomes "auto").
    let mut scratch = Config::default();
    def.set(&mut scratch, &text)?;
    Ok(FileValue::Take {
        text: def.get(&scratch),
        clamped_from,
    })
}

/// What the import would save, given the file's moved keys and the settings
/// already saved (by setting key). Skips defaults and saved keys.
pub fn plan(file: &BTreeMap<String, toml::Value>, saved: &BTreeMap<String, String>) -> Plan {
    let defaults = Config::default();
    let mut plan = Plan::default();
    for def in SETTINGS {
        let Some(value) = file.get(file_key(def)) else {
            continue;
        };
        if saved.contains_key(def.key) {
            continue;
        }
        match file_value(def, value) {
            Ok(FileValue::Take { text, clamped_from }) => {
                if let Some(from) = clamped_from {
                    tracing::warn!(
                        key = def.key,
                        from,
                        to = %text,
                        "a value in opencord.toml is outside its limits; the nearest allowed one is imported"
                    );
                }
                if text != def.get(&defaults) {
                    plan.settings.push((def.key, text));
                }
            }
            Ok(FileValue::PortZero) => {
                tracing::info!(key = def.key, "port 0 in opencord.toml is not imported");
            }
            Err(error) => tracing::warn!(
                key = file_key(def),
                %error,
                "a value in opencord.toml is not imported"
            ),
        }
    }
    let switch_off = |key: &str| match file.get(key) {
        None => false,
        Some(toml::Value::Boolean(on)) => !on,
        Some(_) => {
            tracing::warn!(
                key,
                "a value in opencord.toml is not true or false; not imported"
            );
            false
        }
    };
    plan.private_off = switch_off("private_messages.enabled");
    plan.music_off = switch_off("music.enabled");
    match file.get("music.bridge_domain") {
        None => {}
        Some(toml::Value::String(domain)) => {
            if *domain != defaults.music.bridge_domain {
                plan.bridge_domain = Some(domain.clone());
            }
        }
        Some(_) => tracing::warn!(
            key = "music.bridge_domain",
            "a value in opencord.toml is not text; not imported"
        ),
    }
    plan
}

pub async fn is_imported(conn: &mut SqliteConnection) -> Result<bool, sqlx::Error> {
    let marker = format!("{SAVED_PREFIX}{MARKER_KEY}");
    Ok(db::meta::load_prefixed(conn, &marker)
        .await?
        .contains_key(&marker))
}

/// Imports the file's values unless the marker says it ran. Returns whether
/// it had run before.
pub async fn run(
    pool: &SqlitePool,
    file: &BTreeMap<String, toml::Value>,
) -> Result<bool, sqlx::Error> {
    // Reads first, on a plain connection; the transaction only writes.
    let mut conn = pool.acquire().await?;
    if is_imported(&mut conn).await? {
        return Ok(true);
    }
    let saved = super::load_saved(&mut conn).await?;
    let plan = plan(file, &saved);
    let owner = if plan.private_off {
        Some(OwnerSettings {
            enabled: false,
            ..OwnerSettings::load(&mut conn).await?
        })
    } else {
        None
    };
    let music_saved = db::meta::load_prefixed(&mut conn, MUSIC_SETTINGS_KEY)
        .await?
        .contains_key(MUSIC_SETTINGS_KEY);
    let music = if plan.music_off || (plan.bridge_domain.is_some() && !music_saved) {
        let mut music = if music_saved {
            MusicSettings::load(&mut conn, &Config::default().music.bridge_domain).await?
        } else {
            MusicSettings {
                bridge_domain: plan
                    .bridge_domain
                    .clone()
                    .unwrap_or_else(|| Config::default().music.bridge_domain),
                ..MusicSettings::default()
            }
        };
        if plan.music_off {
            music.enabled = false;
        }
        Some(music)
    } else {
        None
    };
    drop(conn);

    let mut tx = pool.begin().await?;
    for (key, value) in &plan.settings {
        db::meta::put(&mut tx, &format!("{SAVED_PREFIX}{key}"), Some(value)).await?;
    }
    if let Some(owner) = owner {
        owner.save(&mut tx).await?;
    }
    if let Some(music) = music {
        music.save(&mut tx).await?;
    }
    db::meta::put(
        &mut tx,
        &format!("{SAVED_PREFIX}{MARKER_KEY}"),
        Some("true"),
    )
    .await?;
    tx.commit().await?;
    let keys: Vec<&str> = plan.settings.iter().map(|(key, _)| *key).collect();
    tracing::info!(
        settings = ?keys,
        private_off = plan.private_off,
        music_off = plan.music_off,
        bridge_domain = plan.bridge_domain.is_some(),
        "imported the server's settings from opencord.toml"
    );
    Ok(false)
}

/// The file's keys whose values differ from `config`'s, the environment's
/// own left out. Values that wouldn't import are left out too.
pub fn differing(
    file: &BTreeMap<String, toml::Value>,
    held: &BTreeMap<&'static str, &'static str>,
    config: &Config,
) -> Vec<&'static str> {
    SETTINGS
        .iter()
        .filter(|def| !held.contains_key(def.key))
        .filter_map(|def| {
            let value = file.get(file_key(def))?;
            let FileValue::Take { text, .. } = file_value(def, value).ok()? else {
                return None;
            };
            (text != def.get(config)).then_some(file_key(def))
        })
        .collect()
}

/// What the app holds for the keys handled elsewhere, to compare the file
/// with on later starts.
pub struct InUse<'a> {
    pub name: &'a str,
    pub private_on: bool,
    pub music: &'a MusicSettings,
}

/// The file's handled-elsewhere keys whose values differ from what is in
/// use, the environment's own left out.
pub fn differing_elsewhere(
    file: &BTreeMap<String, toml::Value>,
    held: &BTreeMap<&'static str, &'static str>,
    in_use: &InUse<'_>,
) -> Vec<&'static str> {
    let mut keys = Vec::new();
    let text_differs = |key: &str, used: &str| {
        file.get(key)
            .and_then(toml::Value::as_str)
            .is_some_and(|text| text != used)
    };
    let flag_differs = |key: &str, used: bool| {
        !held.contains_key(key)
            && file
                .get(key)
                .and_then(toml::Value::as_bool)
                .is_some_and(|on| on != used)
    };
    if text_differs("server.name", in_use.name) {
        keys.push("server.name");
    }
    if flag_differs("private_messages.enabled", in_use.private_on) {
        keys.push("private_messages.enabled");
    }
    if flag_differs("music.enabled", in_use.music.enabled) {
        keys.push("music.enabled");
    }
    if text_differs("music.bridge_domain", &in_use.music.bridge_domain) {
        keys.push("music.bridge_domain");
    }
    keys
}

#[cfg(test)]
mod tests {
    use super::*;

    fn file(text: &str) -> BTreeMap<String, toml::Value> {
        let table: toml::Table = toml::from_str(text).unwrap();
        let mut file = BTreeMap::new();
        for (section, fields) in table {
            for (field, value) in fields.as_table().unwrap() {
                file.insert(format!("{section}.{field}"), value.clone());
            }
        }
        file
    }

    #[test]
    fn plugin_limits_out_of_range_become_the_nearest_allowed() {
        let cases = [
            ("max_plugins", "0", "plugins.max_plugins", "1"),
            ("max_plugins", "201", "plugins.max_plugins", "200"),
            ("max_package_mb", "0", "plugins.max_package_mb", "1"),
            ("max_package_mb", "501", "plugins.max_package_mb", "500"),
            ("memory_mb", "15", "plugins.memory_mb", "16"),
            ("memory_mb", "1025", "plugins.memory_mb", "1024"),
            ("handler_ms", "9", "plugins.handler_ms", "10"),
            ("handler_ms", "5001", "plugins.handler_ms", "5000"),
            ("database_mb", "15", "plugins.database_mb", "16"),
            ("database_mb", "10241", "plugins.database_mb", "10240"),
            ("files_mb", "15", "plugins.files_mb", "16"),
            ("files_mb", "102401", "plugins.files_mb", "102400"),
            ("thinking_secs", "-5", "plugins.thinking_secs", "10"),
        ];
        for (field, bad, key, nearest) in cases {
            let plan = plan(
                &file(&format!("[plugins]\n{field} = {bad}\n")),
                &BTreeMap::new(),
            );
            assert_eq!(
                plan.settings,
                [(key, nearest.to_owned())],
                "{field} = {bad}"
            );
        }
    }

    #[test]
    fn defaults_saved_keys_port_zero_and_wrong_types_are_skipped() {
        let file = file(
            "[voice]\nudp_port = 0\nmode = \"embedded\"\npublic_address = 3\n\n\
             [music]\naudio_udp_port = 7712\n\n[uploads]\nmax_file_mb = 10\n\n\
             [server]\npublic_port = 0\n\n[log]\nfilter = \"a=b=c\"\n",
        );
        let saved = BTreeMap::from([("uploads.max_file_mb".to_owned(), "77".to_owned())]);

        assert_eq!(plan(&file, &saved), Plan::default());
    }

    #[test]
    fn switches_and_the_bridge_domain() {
        let plan = plan(
            &file(
                "[music]\nenabled = false\nbridge_domain = \"music.example\"\n\n\
                 [private_messages]\nenabled = false\n",
            ),
            &BTreeMap::new(),
        );

        assert!(plan.private_off);
        assert!(plan.music_off);
        assert_eq!(plan.bridge_domain.as_deref(), Some("music.example"));
        assert!(plan.settings.is_empty());
    }

    #[test]
    fn differing_names_file_keys_that_differ_and_leaves_held_ones_out() {
        let file =
            file("[voice]\nmode = \"external\"\nudp_port = 7800\n\n[uploads]\nmax_file_mb = 10\n");
        let mut config = Config::default();
        config.voice.udp_port = 7800;
        let held = BTreeMap::from([("uploads.max_file_mb", "OPENCORD_UPLOADS_MAX_FILE_MB")]);

        assert_eq!(differing(&file, &held, &config), ["voice.mode"]);
    }

    #[test]
    fn differing_elsewhere_names_switches_turned_back_on_and_a_renamed_server() {
        let file = file(
            "[server]\nname = \"Friends\"\n\n[music]\nenabled = false\n\
             bridge_domain = \"music.example\"\n\n[private_messages]\nenabled = false\n",
        );
        let music = MusicSettings {
            bridge_domain: "music.example".to_owned(),
            ..MusicSettings::default()
        };
        let in_use = InUse {
            name: "Renamed",
            private_on: true,
            music: &music,
        };
        let held = BTreeMap::from([("private_messages.enabled", "OPENCORD_PRIVATE_ENABLED")]);

        assert_eq!(
            differing_elsewhere(&file, &held, &in_use),
            ["server.name", "music.enabled"]
        );
    }
}
