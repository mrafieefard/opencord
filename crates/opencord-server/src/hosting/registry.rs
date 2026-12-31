//! The settings that move from `opencord.toml` to the app: one table that
//! says what each one is called, what values it takes, who may change it and
//! whether a change needs a restart.

use crate::config::{Config, VoiceMode};
use opencord_common::upload::MAX_FILE_MB_RANGE;
use std::net::IpAddr;

/// What values a setting takes. Values travel as text.
pub enum Kind {
    Bool,
    Int {
        min: u64,
        max: u64,
    },
    /// Empty text means "not set".
    OptionalInt {
        min: u64,
        max: u64,
    },
    /// `check` returns what is wrong, without the label.
    Text {
        check: fn(&str) -> Result<(), String>,
    },
}

/// Who may change a setting.
pub enum Who {
    Owner,
    ManageServer,
}

/// When a change takes effect.
pub enum Apply {
    AtOnce,
    Restart,
}

pub struct SettingDef {
    pub key: &'static str,
    /// For error messages: "The voice port must be between 1 and 65535".
    pub label: &'static str,
    pub env: Option<&'static str>,
    pub kind: Kind,
    pub who: Who,
    pub apply: Apply,
    get: fn(&Config) -> String,
    set: fn(&mut Config, &str) -> Result<(), String>,
}

impl SettingDef {
    pub fn get(&self, config: &Config) -> String {
        (self.get)(config)
    }

    /// Checks the kind and limits, then sets it.
    pub fn set(&self, config: &mut Config, value: &str) -> Result<(), String> {
        match &self.kind {
            Kind::Bool => {
                if value != "true" && value != "false" {
                    return Err(format!("{} must be true or false", self.label));
                }
            }
            Kind::Int { min, max } => self.check_int(value, *min, *max)?,
            Kind::OptionalInt { min, max } => {
                if !value.is_empty() {
                    self.check_int(value, *min, *max)?;
                }
            }
            Kind::Text { check } => {
                check(value).map_err(|reason| format!("{} {reason}", self.label))?;
            }
        }
        (self.set)(config, value)
    }

    fn check_int(&self, value: &str, min: u64, max: u64) -> Result<(), String> {
        match value.parse::<u64>() {
            Ok(number) if (min..=max).contains(&number) => Ok(()),
            _ => Err(format!("{} must be between {min} and {max}", self.label)),
        }
    }
}

const NOT_A_HOST: &str =
    "must be a host name or an IP address, without a scheme, port, path or space";

/// An IP address (IPv6 without brackets too), or a host name of 1 to 253
/// characters with no `:`, `/` or whitespace.
fn check_host(value: &str) -> Result<(), String> {
    if value.parse::<IpAddr>().is_ok() {
        return Ok(());
    }
    let clean = !value.is_empty()
        && value.chars().count() <= 253
        && !value.contains([':', '/'])
        && !value.chars().any(char::is_whitespace);
    if clean {
        Ok(())
    } else {
        Err(NOT_A_HOST.to_owned())
    }
}

fn check_address(value: &str) -> Result<(), String> {
    if value.is_empty() || value == "auto" {
        return Ok(());
    }
    check_host(value)
}

fn check_log_filter(value: &str) -> Result<(), String> {
    if value.trim().is_empty() {
        return Err("must not be empty".to_owned());
    }
    tracing_subscriber::EnvFilter::try_new(value)
        .map(|_| ())
        .map_err(|error| format!("is not a log filter: {error}"))
}

macro_rules! int {
    ($key:literal, $label:literal, $env:expr, $min:literal..=$max:literal,
     $who:ident, $apply:ident, $($path:ident).+ as $ty:ty) => {
        SettingDef {
            key: $key,
            label: $label,
            env: $env,
            kind: Kind::Int { min: $min, max: $max },
            who: Who::$who,
            apply: Apply::$apply,
            get: |config| config.$($path).+.to_string(),
            set: |config, value| {
                config.$($path).+ = value.parse::<$ty>().map_err(|error| error.to_string())?;
                Ok(())
            },
        }
    };
}

macro_rules! flag {
    ($key:literal, $label:literal, $env:expr, $who:ident, $apply:ident, $($path:ident).+) => {
        SettingDef {
            key: $key,
            label: $label,
            env: $env,
            kind: Kind::Bool,
            who: Who::$who,
            apply: Apply::$apply,
            get: |config| config.$($path).+.to_string(),
            set: |config, value| {
                config.$($path).+ = value == "true";
                Ok(())
            },
        }
    };
}

pub static SETTINGS: &[SettingDef] = &[
    SettingDef {
        key: "server.public_host",
        label: "The public host",
        env: Some("OPENCORD_PUBLIC_HOST"),
        kind: Kind::Text { check: check_host },
        who: Who::Owner,
        apply: Apply::AtOnce,
        get: |config| config.server.public_host.clone(),
        set: |config, value| {
            config.server.public_host = value.to_owned();
            Ok(())
        },
    },
    SettingDef {
        key: "server.public_port",
        label: "The public port",
        env: Some("OPENCORD_PUBLIC_PORT"),
        kind: Kind::OptionalInt { min: 1, max: 65535 },
        who: Who::Owner,
        apply: Apply::AtOnce,
        get: |config| {
            config
                .server
                .public_port
                .map_or_else(String::new, |port| port.to_string())
        },
        set: |config, value| {
            config.server.public_port = if value.is_empty() {
                None
            } else {
                Some(value.parse::<u16>().map_err(|error| error.to_string())?)
            };
            Ok(())
        },
    },
    int!(
        "gateway.heartbeat_interval_ms",
        "The heartbeat interval",
        Some("OPENCORD_HEARTBEAT_INTERVAL_MS"),
        1000..=300_000,
        ManageServer,
        Restart,
        gateway.heartbeat_interval_ms as u32
    ),
    int!(
        "gateway.identify_per_minute",
        "The sign-ins per minute",
        Some("OPENCORD_IDENTIFY_PER_MINUTE"),
        1..=100_000,
        ManageServer,
        AtOnce,
        gateway.identify_per_minute as u32
    ),
    SettingDef {
        key: "log.filter",
        label: "The log filter",
        env: Some("OPENCORD_LOG"),
        kind: Kind::Text {
            check: check_log_filter,
        },
        who: Who::ManageServer,
        apply: Apply::AtOnce,
        get: |config| config.log.filter.clone(),
        set: |config, value| {
            config.log.filter = value.to_owned();
            Ok(())
        },
    },
    flag!(
        "voice.enabled",
        "Voice",
        Some("OPENCORD_VOICE_ENABLED"),
        ManageServer,
        Restart,
        voice.enabled
    ),
    SettingDef {
        key: "voice.local",
        label: "The local voice server",
        env: None,
        kind: Kind::Bool,
        who: Who::Owner,
        // Task 7 makes this AtOnce.
        apply: Apply::Restart,
        get: |config| (config.voice.mode == VoiceMode::Embedded).to_string(),
        set: |config, value| {
            config.voice.mode = if value == "true" {
                VoiceMode::Embedded
            } else {
                VoiceMode::External
            };
            Ok(())
        },
    },
    int!(
        "voice.udp_port",
        "The voice port",
        Some("OPENCORD_VOICE_UDP_PORT"),
        1..=65535,
        Owner,
        Restart,
        voice.udp_port as u16
    ),
    SettingDef {
        key: "voice.public_address",
        label: "The voice address",
        env: Some("OPENCORD_VOICE_PUBLIC_ADDRESS"),
        kind: Kind::Text {
            check: check_address,
        },
        who: Who::Owner,
        apply: Apply::AtOnce,
        get: |config| config.voice.public_address.clone(),
        set: |config, value| {
            config.voice.public_address = if value.is_empty() {
                "auto".to_owned()
            } else {
                value.to_owned()
            };
            Ok(())
        },
    },
    int!(
        "voice.max_participants_per_channel",
        "The voice channel size",
        None,
        1..=500,
        ManageServer,
        AtOnce,
        voice.max_participants_per_channel as u32
    ),
    int!(
        "music.audio_udp_port",
        "The music port",
        Some("OPENCORD_MUSIC_UDP_PORT"),
        1..=65535,
        Owner,
        Restart,
        music.audio_udp_port as u16
    ),
    SettingDef {
        key: "uploads.max_file_mb",
        label: "The largest upload",
        env: Some("OPENCORD_UPLOADS_MAX_FILE_MB"),
        kind: Kind::Int {
            min: *MAX_FILE_MB_RANGE.start(),
            max: *MAX_FILE_MB_RANGE.end(),
        },
        who: Who::ManageServer,
        apply: Apply::AtOnce,
        get: |config| config.uploads.max_file_mb.to_string(),
        set: |config, value| {
            config.uploads.max_file_mb = value.parse::<u64>().map_err(|error| error.to_string())?;
            Ok(())
        },
    },
    int!(
        "private_messages.undelivered_days",
        "The days to keep undelivered messages",
        Some("OPENCORD_PRIVATE_UNDELIVERED_DAYS"),
        1..=365,
        ManageServer,
        AtOnce,
        private_messages.undelivered_days as u32
    ),
    int!(
        "private_messages.max_pending_per_device",
        "The messages held per device",
        Some("OPENCORD_PRIVATE_MAX_PENDING_PER_DEVICE"),
        100..=100_000,
        ManageServer,
        AtOnce,
        private_messages.max_pending_per_device as u32
    ),
    int!(
        "private_messages.device_expiry_days",
        "The days before a device expires",
        Some("OPENCORD_PRIVATE_DEVICE_EXPIRY_DAYS"),
        7..=365,
        ManageServer,
        AtOnce,
        private_messages.device_expiry_days as u32
    ),
    flag!(
        "plugins.enabled",
        "Plugins",
        Some("OPENCORD_PLUGINS_ENABLED"),
        ManageServer,
        Restart,
        plugins.enabled
    ),
    int!(
        "plugins.max_plugins",
        "The number of plugins",
        None,
        1..=200,
        ManageServer,
        Restart,
        plugins.max_plugins as u32
    ),
    int!(
        "plugins.max_package_mb",
        "The plugin package size",
        None,
        1..=500,
        ManageServer,
        Restart,
        plugins.max_package_mb as u32
    ),
    int!(
        "plugins.memory_mb",
        "The plugin memory",
        None,
        16..=1024,
        ManageServer,
        Restart,
        plugins.memory_mb as u32
    ),
    int!(
        "plugins.handler_ms",
        "The plugin handler time",
        None,
        10..=5000,
        ManageServer,
        Restart,
        plugins.handler_ms as u32
    ),
    int!(
        "plugins.database_mb",
        "The plugin database size",
        None,
        16..=10_240,
        ManageServer,
        Restart,
        plugins.database_mb as u32
    ),
    int!(
        "plugins.files_mb",
        "The plugin files size",
        None,
        16..=102_400,
        ManageServer,
        Restart,
        plugins.files_mb as u32
    ),
    int!(
        "plugins.thinking_secs",
        "The plugin thinking time",
        None,
        10..=3600,
        ManageServer,
        Restart,
        plugins.thinking_secs as u32
    ),
];

pub fn find(key: &str) -> Option<&'static SettingDef> {
    SETTINGS.iter().find(|setting| setting.key == key)
}

/// Keys in the file that have a home elsewhere or no effect.
pub const HANDLED_ELSEWHERE: &[&str] = &[
    "server.name",
    "music.enabled",
    "music.bridge_domain",
    "private_messages.enabled",
];

/// Keys in the file that no longer do anything. They have no field in
/// [`Config`]: they are taken out of the file before it is parsed, so it
/// still loads.
pub const RETIRED: &[&str] = &["voice.max_egress_mbps"];

#[cfg(test)]
mod tests {
    use super::*;
    use crate::config::{
        GatewaySection, LogSection, MusicSection, PluginsSection, PrivateMessagesSection,
        ServerSection, UploadsSection, VoiceSection,
    };

    /// A valid value that is not the default, for every setting.
    const SAMPLES: &[(&str, &str)] = &[
        ("server.public_host", "chat.example.org"),
        ("server.public_port", "8443"),
        ("gateway.heartbeat_interval_ms", "45000"),
        ("gateway.identify_per_minute", "77"),
        ("log.filter", "warn,opencord_server=debug"),
        ("voice.enabled", "false"),
        ("voice.local", "false"),
        ("voice.udp_port", "7799"),
        ("voice.public_address", "203.0.113.9"),
        ("voice.max_participants_per_channel", "12"),
        ("music.audio_udp_port", "7798"),
        ("uploads.max_file_mb", "321"),
        ("private_messages.undelivered_days", "11"),
        ("private_messages.max_pending_per_device", "1234"),
        ("private_messages.device_expiry_days", "21"),
        ("plugins.enabled", "false"),
        ("plugins.max_plugins", "7"),
        ("plugins.max_package_mb", "9"),
        ("plugins.memory_mb", "64"),
        ("plugins.handler_ms", "250"),
        ("plugins.database_mb", "512"),
        ("plugins.files_mb", "2048"),
        ("plugins.thinking_secs", "90"),
    ];

    fn sample(key: &str) -> &'static str {
        SAMPLES
            .iter()
            .find(|(name, _)| *name == key)
            .unwrap_or_else(|| panic!("no sample value for {key}"))
            .1
    }

    #[test]
    fn every_setting_reads_back_what_it_set() {
        // Fails if one `set` writes another setting's field, or if a
        // setting's `get` reads a different field than its `set` writes.
        let defaults = Config::default();
        for setting in SETTINGS {
            let value = sample(setting.key);
            assert_ne!(
                setting.get(&defaults),
                value,
                "{}: the sample is the default",
                setting.key
            );
            let mut config = Config::default();
            setting
                .set(&mut config, value)
                .unwrap_or_else(|error| panic!("{}: {error}", setting.key));
            assert_eq!(setting.get(&config), value, "{}", setting.key);
            for other in SETTINGS.iter().filter(|other| other.key != setting.key) {
                assert_eq!(
                    other.get(&config),
                    other.get(&defaults),
                    "setting {} changed {}",
                    setting.key,
                    other.key
                );
            }
        }
    }

    #[test]
    fn empty_text_unsets_or_falls_back() {
        let mut config = Config::default();
        let port = find("server.public_port").unwrap();
        port.set(&mut config, "8443").unwrap();
        port.set(&mut config, "").unwrap();
        assert_eq!(config.server.public_port, None);
        assert_eq!(port.get(&config), "");

        let address = find("voice.public_address").unwrap();
        address.set(&mut config, "203.0.113.9").unwrap();
        address.set(&mut config, "").unwrap();
        assert_eq!(config.voice.public_address, "auto");
    }

    #[test]
    fn values_outside_the_limits_are_refused() {
        // Fails if `SettingDef::set` stops checking `Kind::Int` limits, or a
        // text `check` accepts the value.
        let cases = [
            ("voice.udp_port", "0"),
            ("voice.udp_port", "65536"),
            ("plugins.memory_mb", "15"),
            ("plugins.memory_mb", "1025"),
            ("server.public_host", "https://a.example"),
            ("server.public_host", "a b"),
            ("server.public_host", "a.example:80"),
            ("server.public_host", "a.example/x"),
            ("server.public_host", ""),
            ("log.filter", "a=b=c"),
            ("log.filter", ""),
            ("voice.enabled", "yes"),
            ("server.public_port", "0"),
        ];
        for (key, value) in cases {
            let setting = find(key).unwrap();
            let mut config = Config::default();
            let error = setting
                .set(&mut config, value)
                .expect_err(&format!("{key} accepted {value:?}"));
            assert!(error.starts_with(setting.label), "{key} {value:?}: {error}");
            assert_eq!(
                config,
                Config::default(),
                "{key} {value:?} changed the config"
            );
        }
    }

    #[test]
    fn hosts_and_addresses_follow_the_ruling() {
        let host = find("server.public_host").unwrap();
        let address = find("voice.public_address").unwrap();
        let mut config = Config::default();
        for value in ["a.example", "192.0.2.1", "2001:db8::1", "localhost"] {
            host.set(&mut config, value).unwrap();
            address.set(&mut config, value).unwrap();
        }
        address.set(&mut config, "auto").unwrap();
        assert!(host.set(&mut config, &"a".repeat(254)).is_err());
        assert!(host.set(&mut config, &"a".repeat(253)).is_ok());
    }

    #[test]
    fn every_moved_field_is_accounted_for() {
        // Destructuring without `..` makes a new config field fail to compile
        // here until it is put in the table, `HANDLED_ELSEWHERE`, `RETIRED` or
        // `STARTUP`.
        macro_rules! fields {
            ($ty:ident, $section:literal, [$($field:ident),* $(,)?]) => {{
                let $ty { $($field: _),* } = $ty::default();
                [$(concat!($section, ".", stringify!($field))),*]
            }};
        }
        let mut fields: Vec<&str> = Vec::new();
        fields.extend(fields!(
            ServerSection,
            "server",
            [bind, public_host, public_port, data_dir, name, secrets_file]
        ));
        fields.extend(fields!(
            GatewaySection,
            "gateway",
            [heartbeat_interval_ms, identify_per_minute]
        ));
        fields.extend(fields!(LogSection, "log", [filter]));
        fields.extend(fields!(
            VoiceSection,
            "voice",
            [
                enabled,
                mode,
                udp_port,
                public_address,
                max_participants_per_channel,
                external_nodes
            ]
        ));
        fields.extend(fields!(
            MusicSection,
            "music",
            [enabled, audio_udp_port, bridge_domain, allow_unsafe_sources]
        ));
        fields.extend(fields!(UploadsSection, "uploads", [max_file_mb, local_dir]));
        fields.extend(fields!(
            PrivateMessagesSection,
            "private_messages",
            [
                enabled,
                undelivered_days,
                max_pending_per_device,
                device_expiry_days
            ]
        ));
        fields.extend(fields!(
            PluginsSection,
            "plugins",
            [
                enabled,
                max_plugins,
                max_package_mb,
                memory_mb,
                handler_ms,
                database_mb,
                files_mb,
                thinking_secs
            ]
        ));
        // The mode field is the registry's `voice.local`.
        let fields: Vec<&str> = fields
            .into_iter()
            .map(|key| {
                if key == "voice.mode" {
                    "voice.local"
                } else {
                    key
                }
            })
            .collect();

        /// Stay in the file and take effect at start.
        const STARTUP: &[&str] = &[
            "server.bind",
            "server.data_dir",
            "server.secrets_file",
            "uploads.local_dir",
            "music.allow_unsafe_sources",
            "voice.external_nodes",
        ];
        for key in &fields {
            assert!(
                find(key).is_some()
                    || HANDLED_ELSEWHERE.contains(key)
                    || RETIRED.contains(key)
                    || STARTUP.contains(key),
                "{key} is in the config but nowhere in the registry"
            );
        }
        // A key in the table must be a real field, and appear once.
        for (index, setting) in SETTINGS.iter().enumerate() {
            assert!(
                fields.contains(&setting.key),
                "{} is no config field",
                setting.key
            );
            assert!(
                SETTINGS[..index]
                    .iter()
                    .all(|earlier| earlier.key != setting.key),
                "{} appears twice",
                setting.key
            );
        }
    }
}
