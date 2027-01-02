//! `opencord.toml`, with `OPENCORD_*` environment overrides. The settings
//! the app can change are read from it by [`crate::hosting::Sources`].

use std::fs;
use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::str::FromStr;

use opencord_common::limits::IDENTIFY_RATE;
use opencord_plugins::limits::COMMAND_THINKING_TIME;
use serde::Deserialize;
use serde::de::DeserializeOwned;

#[derive(Debug, Clone, Default, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct Config {
    pub server: ServerSection,
    pub tls: TlsSection,
    pub gateway: GatewaySection,
    pub log: LogSection,
    pub voice: VoiceSection,
    pub music: MusicSection,
    pub network: NetworkSection,
    pub uploads: UploadsSection,
    pub acme: AcmeSection,
    pub tunnel: TunnelSection,
    pub private_messages: PrivateMessagesSection,
    pub plugins: PluginsSection,
}

/// Plugins: server scripts, custom channels and activities (design 2026-11-07).
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct PluginsSection {
    pub enabled: bool,
    pub max_plugins: u32,
    pub max_package_mb: u32,
    pub memory_mb: u32,
    pub handler_ms: u32,
    pub database_mb: u32,
    pub files_mb: u32,
    /// How long a deferred command has to reply.
    pub thinking_secs: u32,
}

impl Default for PluginsSection {
    fn default() -> Self {
        Self {
            enabled: true,
            max_plugins: 50,
            max_package_mb: 50,
            memory_mb: 128,
            handler_ms: 100,
            database_mb: 1024,
            files_mb: 5120,
            thinking_secs: COMMAND_THINKING_TIME.as_secs() as u32,
        }
    }
}

/// Private messages, friends and offline delivery (design 2026-10-22).
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct PrivateMessagesSection {
    pub enabled: bool,
    pub undelivered_days: u32,
    pub max_pending_per_device: u32,
    pub device_expiry_days: u32,
}

impl Default for PrivateMessagesSection {
    fn default() -> Self {
        Self {
            enabled: true,
            undelivered_days: 30,
            max_pending_per_device: 5000,
            device_expiry_days: 60,
        }
    }
}

/// Media uploads (design 2026-10-18).
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct UploadsSection {
    pub max_file_mb: u64,
    pub local_dir: Option<PathBuf>,
}

impl Default for UploadsSection {
    fn default() -> Self {
        Self {
            max_file_mb: 4096,
            local_dir: None,
        }
    }
}

/// Cloudflare Tunnel (Phase 3 plan §9.2).
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct TunnelSection {
    /// The cloudflared to run; empty: the one downloaded into the data
    /// directory, else the one on the PATH.
    pub cloudflared: Option<PathBuf>,
    /// Where cloudflared's latest release is described, for downloading it.
    pub releases_api: String,
}

impl Default for TunnelSection {
    fn default() -> Self {
        Self {
            cloudflared: None,
            releases_api: "https://api.github.com/repos/cloudflare/cloudflared/releases/latest"
                .to_owned(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct ServerSection {
    pub bind: SocketAddr,
    pub public_host: String,
    pub public_port: Option<u16>,
    pub data_dir: PathBuf,
    pub name: String,
    pub secrets_file: Option<PathBuf>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct TlsSection {
    pub cert: Option<PathBuf>,
    pub key: Option<PathBuf>,
}

#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct GatewaySection {
    pub heartbeat_interval_ms: u32,
    pub identify_per_minute: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct LogSection {
    pub filter: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct VoiceSection {
    pub enabled: bool,
    pub mode: VoiceMode,
    pub udp_port: u16,
    /// A host or IP, or "auto": the host clients reached this server with.
    pub public_address: String,
    pub max_participants_per_channel: u32,
    pub external_nodes: Vec<ExternalNode>,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum VoiceMode {
    #[default]
    Embedded,
    External,
}

#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ExternalNode {
    pub endpoint: String,
    pub secret_file: PathBuf,
}

impl Default for ServerSection {
    fn default() -> Self {
        Self {
            bind: SocketAddr::from(([0, 0, 0, 0], opencord_common::address::DEFAULT_PORT)),
            public_host: "localhost".to_owned(),
            public_port: None,
            data_dir: PathBuf::from("data"),
            name: "Opencord".to_owned(),
            secrets_file: None,
        }
    }
}

impl TlsSection {
    pub fn resolve_paths(self, base_dir: &Path) -> Self {
        Self {
            cert: self.cert.map(|cert| base_dir.join(cert)),
            key: self.key.map(|key| base_dir.join(key)),
        }
    }
}

impl Default for GatewaySection {
    fn default() -> Self {
        Self {
            heartbeat_interval_ms: 30_000,
            identify_per_minute: IDENTIFY_RATE.burst,
        }
    }
}

impl Default for VoiceSection {
    fn default() -> Self {
        Self {
            enabled: true,
            mode: VoiceMode::Embedded,
            udp_port: 7711,
            public_address: "auto".to_owned(),
            max_participants_per_channel: 99,
            external_nodes: Vec::new(),
        }
    }
}

/// Music in voice channels (Phase 3 plan §13.5).
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct MusicSection {
    pub enabled: bool,
    pub audio_udp_port: u16,
    pub bridge_domain: String,
    /// Tracks from Lavalink's `http` and `local` sources (plan §15.2).
    pub allow_unsafe_sources: bool,
}

impl Default for MusicSection {
    fn default() -> Self {
        Self {
            enabled: true,
            audio_udp_port: 7712,
            bridge_domain: "primary".to_owned(),
            allow_unsafe_sources: false,
        }
    }
}

/// Where certificates come from (Phase 3 plan §7). Let's Encrypt unless
/// changed; not in the default file: private ACME servers (step-ca, for
/// one) and tests change it.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct AcmeSection {
    pub directory: String,
    /// Used when the owner turns on the test environment.
    pub test_directory: String,
    /// A PEM file of the ACME server's own root, when not a public one.
    pub root: Option<PathBuf>,
    /// The ports the ACME server checks HTTP-01 and TLS-ALPN-01 on.
    pub http_port: u16,
    pub tls_alpn_port: u16,
    /// How long a DNS-01 record may take to appear, at most, in seconds.
    pub dns_propagation_s: u32,
    /// The DNS providers' APIs.
    pub cloudflare_api: String,
    pub duckdns_api: String,
    pub desec_api: String,
}

impl Default for AcmeSection {
    fn default() -> Self {
        Self {
            directory: "https://acme-v02.api.letsencrypt.org/directory".to_owned(),
            test_directory: "https://acme-staging-v02.api.letsencrypt.org/directory".to_owned(),
            root: None,
            http_port: 80,
            tls_alpn_port: 443,
            dns_propagation_s: 120,
            cloudflare_api: "https://api.cloudflare.com/client/v4".to_owned(),
            duckdns_api: "https://www.duckdns.org".to_owned(),
            desec_api: "https://desec.io/api/v1".to_owned(),
        }
    }
}

/// How the server finds its public address (Phase 3 plan §5.1).
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct NetworkSection {
    pub ip_lookup_v4: String,
    pub ip_lookup_v6: String,
    /// Addresses or ranges besides this machine and the trusted proxies
    /// that may send the main port plain HTTP (D69).
    pub plain_http_from: Vec<String>,
    /// From before the main port took plain HTTP (D69): read so older
    /// files still load, and otherwise ignored.
    pub local_listener_bind: Option<String>,
    /// The port domain checks ask name servers on. Not in the default
    /// file: only tests change it.
    pub dns_name_server_port: u16,
}

impl Default for NetworkSection {
    fn default() -> Self {
        Self {
            ip_lookup_v4: "https://api.ipify.org".to_owned(),
            ip_lookup_v6: "https://api6.ipify.org".to_owned(),
            plain_http_from: Vec::new(),
            local_listener_bind: None,
            dns_name_server_port: 53,
        }
    }
}

impl Default for LogSection {
    fn default() -> Self {
        Self {
            filter: "info".to_owned(),
        }
    }
}

#[derive(Debug, thiserror::Error)]
pub enum ConfigError {
    #[error("could not read or write {path}: {source}")]
    Io {
        path: PathBuf,
        source: std::io::Error,
    },
    #[error("{path} is not valid: {source}")]
    Parse {
        path: PathBuf,
        source: Box<toml::de::Error>,
    },
    #[error("environment variable {name} has an invalid value: {value:?}")]
    InvalidEnv { name: &'static str, value: String },
    #[error("invalid configuration for {key}: {message}")]
    Invalid { key: &'static str, message: String },
}

/// A loaded config, and whether the file had to be created. The voice node
/// program's own file; the server's is never written.
#[derive(Debug)]
pub struct Loaded<T> {
    pub config: T,
    pub created: bool,
}

/// Reads a TOML config file, first writing `default_toml` there if it does
/// not exist.
pub fn read_or_create<T: DeserializeOwned>(
    path: &Path,
    default_toml: &str,
) -> Result<Loaded<T>, ConfigError> {
    let io_error = |source| ConfigError::Io {
        path: path.to_owned(),
        source,
    };
    let created = !path.exists();
    if created {
        if let Some(parent) = path.parent().filter(|p| !p.as_os_str().is_empty()) {
            fs::create_dir_all(parent).map_err(io_error)?;
        }
        fs::write(path, default_toml).map_err(io_error)?;
    }
    let text = fs::read_to_string(path).map_err(io_error)?;
    let config = toml::from_str(&text).map_err(|source| ConfigError::Parse {
        path: path.to_owned(),
        source: Box::new(source),
    })?;
    Ok(Loaded { config, created })
}

impl Config {
    /// Refuses what no setting may hold at startup: `plain_http_from`
    /// entries that are no address or range.
    pub(crate) fn check_startup(&self) -> Result<(), ConfigError> {
        if let Some(bad) = self
            .network
            .plain_http_from
            .iter()
            .find(|item| crate::network::settings::IpRange::parse(item).is_none())
        {
            return Err(ConfigError::Invalid {
                key: "network.plain_http_from",
                message: format!("{bad} is not an address or a range like 10.0.0.0/8"),
            });
        }
        Ok(())
    }

    /// Port that clients connect to.
    pub fn public_port(&self) -> u16 {
        self.server.public_port.unwrap_or(self.server.bind.port())
    }

    pub fn secrets_file(&self) -> PathBuf {
        self.server
            .secrets_file
            .clone()
            .unwrap_or_else(|| self.server.data_dir.join(crate::secrets::SECRETS_FILE))
    }

    pub fn attachments_dir(&self) -> PathBuf {
        self.uploads
            .local_dir
            .clone()
            .unwrap_or_else(|| self.server.data_dir.join("attachments"))
    }

    pub fn uploads_temp_dir(&self) -> PathBuf {
        self.server.data_dir.join("uploads")
    }

    pub fn max_file_bytes(&self) -> u64 {
        self.uploads.max_file_mb * opencord_common::upload::MIB
    }

    pub fn plugins_dir(&self) -> PathBuf {
        self.server.data_dir.join("plugins")
    }

    /// Applies the `OPENCORD_*` variables, with the limits they have always
    /// had: the registry's newer limits don't apply to them.
    pub(crate) fn with_env(
        self,
        env: &impl Fn(&str) -> Option<String>,
    ) -> Result<Self, ConfigError> {
        let mut config = self;
        if let Some(value) = env("OPENCORD_BIND") {
            config.server.bind = parse_env("OPENCORD_BIND", value)?;
        }
        if let Some(value) = env("OPENCORD_PUBLIC_HOST") {
            config.server.public_host = value;
        }
        if let Some(value) = env("OPENCORD_PUBLIC_PORT") {
            config.server.public_port = Some(parse_env("OPENCORD_PUBLIC_PORT", value)?);
        }
        if let Some(value) = env("OPENCORD_DATA_DIR") {
            config.server.data_dir = PathBuf::from(value);
        }
        if let Some(value) = env("OPENCORD_SERVER_NAME") {
            config.server.name = value;
        }
        if let Some(value) = env("OPENCORD_SECRETS_FILE") {
            config.server.secrets_file = Some(PathBuf::from(value));
        }
        if let Some(value) = env("OPENCORD_TLS_CERT") {
            config.tls.cert = Some(PathBuf::from(value));
        }
        if let Some(value) = env("OPENCORD_TLS_KEY") {
            config.tls.key = Some(PathBuf::from(value));
        }
        if let Some(value) = env("OPENCORD_HEARTBEAT_INTERVAL_MS") {
            config.gateway.heartbeat_interval_ms =
                parse_env("OPENCORD_HEARTBEAT_INTERVAL_MS", value)?;
        }
        if let Some(value) = env("OPENCORD_IDENTIFY_PER_MINUTE") {
            config.gateway.identify_per_minute = parse_env("OPENCORD_IDENTIFY_PER_MINUTE", value)?;
        }
        if let Some(value) = env("OPENCORD_LOG") {
            config.log.filter = value;
        }
        if let Some(value) = env("OPENCORD_VOICE_ENABLED") {
            config.voice.enabled = parse_env("OPENCORD_VOICE_ENABLED", value)?;
        }
        if let Some(value) = env("OPENCORD_VOICE_UDP_PORT") {
            config.voice.udp_port = parse_env("OPENCORD_VOICE_UDP_PORT", value)?;
        }
        if let Some(value) = env("OPENCORD_MUSIC_ENABLED") {
            config.music.enabled = parse_env("OPENCORD_MUSIC_ENABLED", value)?;
        }
        if let Some(value) = env("OPENCORD_MUSIC_UDP_PORT") {
            config.music.audio_udp_port = parse_env("OPENCORD_MUSIC_UDP_PORT", value)?;
        }
        if let Some(value) = env("OPENCORD_IP_LOOKUP_V4") {
            config.network.ip_lookup_v4 = value;
        }
        if let Some(value) = env("OPENCORD_IP_LOOKUP_V6") {
            config.network.ip_lookup_v6 = value;
        }
        if let Some(value) = env("OPENCORD_PLAIN_HTTP_FROM") {
            config.network.plain_http_from = value
                .split(',')
                .map(str::trim)
                .filter(|item| !item.is_empty())
                .map(str::to_owned)
                .collect();
        }
        if let Some(value) = env("OPENCORD_LOCAL_LISTENER_BIND") {
            config.network.local_listener_bind = Some(value);
        }
        if let Some(value) = env("OPENCORD_VOICE_PUBLIC_ADDRESS") {
            config.voice.public_address = value;
        }
        if let Some(value) = env("OPENCORD_UPLOADS_MAX_FILE_MB") {
            config.uploads.max_file_mb = in_range(
                "uploads.max_file_mb",
                parse_env("OPENCORD_UPLOADS_MAX_FILE_MB", value)?,
                opencord_common::upload::MAX_FILE_MB_RANGE,
            )?;
        }
        if let Some(value) = env("OPENCORD_UPLOADS_LOCAL_DIR") {
            config.uploads.local_dir = Some(PathBuf::from(value));
        }
        if let Some(value) = env("OPENCORD_PRIVATE_ENABLED") {
            config.private_messages.enabled = parse_env("OPENCORD_PRIVATE_ENABLED", value)?;
        }
        if let Some(value) = env("OPENCORD_PRIVATE_UNDELIVERED_DAYS") {
            config.private_messages.undelivered_days = in_range(
                "private_messages.undelivered_days",
                parse_env("OPENCORD_PRIVATE_UNDELIVERED_DAYS", value)?,
                1..=365,
            )?;
        }
        if let Some(value) = env("OPENCORD_PRIVATE_MAX_PENDING_PER_DEVICE") {
            config.private_messages.max_pending_per_device = in_range(
                "private_messages.max_pending_per_device",
                parse_env("OPENCORD_PRIVATE_MAX_PENDING_PER_DEVICE", value)?,
                100..=100_000,
            )?;
        }
        if let Some(value) = env("OPENCORD_PRIVATE_DEVICE_EXPIRY_DAYS") {
            config.private_messages.device_expiry_days = in_range(
                "private_messages.device_expiry_days",
                parse_env("OPENCORD_PRIVATE_DEVICE_EXPIRY_DAYS", value)?,
                7..=365,
            )?;
        }
        if let Some(value) = env("OPENCORD_PLUGINS_ENABLED") {
            config.plugins.enabled = parse_env("OPENCORD_PLUGINS_ENABLED", value)?;
        }
        Ok(config)
    }

    pub(crate) fn resolve_paths(self, base_dir: &Path) -> Self {
        Self {
            server: ServerSection {
                data_dir: base_dir.join(&self.server.data_dir),
                secrets_file: self.server.secrets_file.map(|p| base_dir.join(p)),
                ..self.server
            },
            uploads: UploadsSection {
                local_dir: self.uploads.local_dir.map(|p| base_dir.join(p)),
                ..self.uploads
            },
            tls: self.tls.resolve_paths(base_dir),
            voice: VoiceSection {
                external_nodes: self
                    .voice
                    .external_nodes
                    .into_iter()
                    .map(|node| ExternalNode {
                        secret_file: base_dir.join(node.secret_file),
                        ..node
                    })
                    .collect(),
                ..self.voice
            },
            acme: AcmeSection {
                root: self.acme.root.map(|root| base_dir.join(root)),
                ..self.acme
            },
            tunnel: TunnelSection {
                cloudflared: self.tunnel.cloudflared.map(|path| {
                    if path.components().count() > 1 {
                        base_dir.join(path)
                    } else {
                        path
                    }
                }),
                ..self.tunnel
            },
            ..self
        }
    }
}

fn in_range<T: PartialOrd + std::fmt::Display>(
    key: &'static str,
    value: T,
    range: std::ops::RangeInclusive<T>,
) -> Result<T, ConfigError> {
    if range.contains(&value) {
        Ok(value)
    } else {
        Err(ConfigError::Invalid {
            key,
            message: format!("must be between {} and {}", range.start(), range.end()),
        })
    }
}

fn parse_env<T: FromStr>(name: &'static str, value: String) -> Result<T, ConfigError> {
    value
        .parse()
        .map_err(|_| ConfigError::InvalidEnv { name, value })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn voice_is_embedded_on_udp_7711_by_default() {
        let voice = Config::default().voice;

        assert!(voice.enabled);
        assert_eq!(voice.mode, VoiceMode::Embedded);
        assert_eq!(voice.udp_port, 7711);
        assert_eq!(voice.public_address, "auto");
        assert_eq!(voice.max_participants_per_channel, 99);
        assert!(voice.external_nodes.is_empty());
    }

    #[test]
    fn public_port_defaults_to_the_bind_port() {
        let config = Config::default();

        assert_eq!(config.public_port(), 7710);
    }
}
