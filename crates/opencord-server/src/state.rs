//! State shared by every connection, and event fan-out.

use std::collections::HashSet;
use std::sync::{Arc, Mutex as StdMutex, PoisonError, RwLock, RwLockReadGuard, RwLockWriteGuard};
use std::time::{Instant, SystemTime, UNIX_EPOCH};

use ed25519_dalek::SigningKey;
use opencord_common::address::Fingerprint;
use opencord_common::snowflake::SnowflakeGenerator;
use opencord_proto::v1 as proto;
use sqlx::SqlitePool;
use tokio::sync::{Mutex, MutexGuard};
use tokio_util::sync::CancellationToken;

use crate::config::Config;
use crate::gateway::session::SessionRegistry;
use crate::guild::Guild;
use crate::presence::Presence;
use crate::rate_limit::RateLimits;
use crate::voice::nodes::VoiceNodes;
use crate::voice::states::VoiceStates;

/// Who receives an event.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Audience {
    Everyone,
    /// Sessions whose user can view the channel, and whose app shows its
    /// kind (`Session::sees_kind`).
    Channel(i64),
    /// Sessions whose user is connected to the voice channel. Never
    /// broadcast to it while holding the voice states.
    Voice(i64),
    User(i64),
    /// Sessions whose user holds these server-wide permissions.
    Holding(opencord_common::permissions::Permissions),
}

#[derive(Debug)]
pub struct AppState {
    /// Read it with `config()`; `set_config` swaps it.
    config: RwLock<Arc<Config>>,
    /// The settings the app can change: where `config` comes from.
    pub hosting: crate::hosting::Hosting,
    /// Changes the log filter when the setting changes; none in tests.
    pub log: Option<crate::cli::LogControl>,
    pub db: SqlitePool,
    pub ids: SnowflakeGenerator,
    pub fingerprint: Fingerprint,
    pub sessions: SessionRegistry,
    pub presence: Presence,
    pub rate_limits: RateLimits,
    /// Cancelled when the server shuts down.
    pub shutdown: CancellationToken,
    /// Signs voice and media tokens.
    pub voice_key: SigningKey,
    pub voice_nodes: VoiceNodes,
    /// Domains & network (Phase 3 plan §5).
    pub network: crate::network::Network,
    /// The domains attached (Phase 3 plan §6).
    pub domains: crate::domains::Domains,
    /// Their certificates (Phase 3 plan §7).
    pub certificates: crate::certs::Certificates,
    /// The Cloudflare Tunnel, when one runs (Phase 3 plan §9.2).
    pub tunnel: crate::tunnel::Tunnel,
    /// Where Lavalink plays into, when music is on (Phase 3 plan §13).
    pub music_bridge: Option<opencord_voice::bridge::MusicBridge>,
    /// The Lavalink nodes music plays on (Phase 3 plan §12).
    pub lavalink: crate::lavalink::Lavalink,
    /// Music in voice channels (Phase 3 plan §14).
    pub music: crate::music::Music,
    /// The chat commands' settings (Phase 3 plan §17).
    pub commands: crate::commands::Commands,
    /// Media attachments and storage backends (Phase 4).
    pub attachments: crate::attachments::Attachments,
    /// Private messages and friends (design 2026-10-22).
    pub private: crate::private::PrivateMessages,
    /// Running plugins (design 2026-11-07).
    pub plugins: crate::plugins::Plugins,
    guild: RwLock<Guild>,
    /// Lock after the guild, never before it.
    voice: StdMutex<VoiceStates>,
    writes: Mutex<()>,
}

impl AppState {
    pub fn new(
        config: Config,
        db: SqlitePool,
        ids: SnowflakeGenerator,
        fingerprint: Fingerprint,
        guild: Guild,
        voice_key: SigningKey,
        voice_nodes: VoiceNodes,
    ) -> Self {
        let rate_limits = RateLimits::with_identify_per_minute(config.gateway.identify_per_minute);
        let network = crate::network::Network::new(
            crate::network::settings::NetworkSettings::default(),
            crate::network::Lookup {
                v4: config.network.ip_lookup_v4.clone(),
                v6: config.network.ip_lookup_v6.clone(),
            },
            crate::tls::http_client().expect("the HTTPS client builds with the ring provider"),
            config.network.dns_name_server_port,
        );
        let attachments = crate::attachments::Attachments::new(
            &config,
            crate::tls::http_client().expect("the HTTPS client builds with the ring provider"),
        );
        let private = crate::private::PrivateMessages::new(config.private_messages.enabled);
        let hosting =
            crate::hosting::Hosting::new(config.clone(), Default::default(), Default::default());
        Self {
            config: RwLock::new(Arc::new(config)),
            hosting,
            log: None,
            db,
            ids,
            fingerprint,
            sessions: SessionRegistry::default(),
            presence: Presence::default(),
            rate_limits,
            shutdown: CancellationToken::new(),
            voice_key,
            voice_nodes,
            network,
            domains: crate::domains::Domains::default(),
            certificates: crate::certs::Certificates::throwaway(),
            tunnel: crate::tunnel::Tunnel::default(),
            music_bridge: None,
            lavalink: crate::lavalink::Lavalink::default(),
            music: crate::music::Music::default(),
            commands: crate::commands::Commands::default(),
            attachments,
            private,
            plugins: crate::plugins::Plugins::default(),
            guild: RwLock::new(guild),
            voice: StdMutex::new(VoiceStates::default()),
            writes: Mutex::new(()),
        }
    }

    /// With the certificate store the TLS listener serves from.
    #[must_use]
    pub fn with_certificates(mut self, certificates: crate::certs::Certificates) -> Self {
        self.certificates = certificates;
        self
    }

    /// With the settings the config was resolved from.
    #[must_use]
    pub fn with_hosting(mut self, hosting: crate::hosting::Hosting) -> Self {
        self.hosting = hosting;
        self
    }

    /// With what changes the log filter.
    #[must_use]
    pub fn with_log_control(mut self, log: Option<crate::cli::LogControl>) -> Self {
        self.log = log;
        self
    }

    /// With the domains saved.
    #[must_use]
    pub fn with_domains(mut self, domains: crate::domains::Domains) -> Self {
        self.domains = domains;
        self
    }

    /// With the audio bridge music plays into.
    #[must_use]
    pub fn with_music_bridge(
        mut self,
        bridge: Option<opencord_voice::bridge::MusicBridge>,
    ) -> Self {
        self.music_bridge = bridge;
        self
    }

    /// The configuration as it is now. Don't keep it across an `.await`
    /// that can take long: read it again.
    #[must_use]
    pub fn config(&self) -> Arc<Config> {
        Arc::clone(&self.config.read().unwrap_or_else(PoisonError::into_inner))
    }

    /// Replaces the configuration; readers that ask afterwards see it.
    pub fn set_config(&self, config: Config) {
        *self.config.write().unwrap_or_else(PoisonError::into_inner) = Arc::new(config);
    }

    pub fn guild(&self) -> RwLockReadGuard<'_, Guild> {
        self.guild.read().unwrap_or_else(PoisonError::into_inner)
    }

    pub fn guild_mut(&self) -> RwLockWriteGuard<'_, Guild> {
        self.guild.write().unwrap_or_else(PoisonError::into_inner)
    }

    /// Voice states. Never lock the guild while holding this.
    pub fn voice(&self) -> std::sync::MutexGuard<'_, VoiceStates> {
        self.voice.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Serializes changes to roles, channels, members, voice and settings,
    /// so the database, the cache and the events sent stay in step.
    pub async fn write_lock(&self) -> MutexGuard<'_, ()> {
        self.writes.lock().await
    }

    pub fn broadcast(&self, kind: proto::event::Kind, audience: Audience) {
        let event = proto::Event { kind: Some(kind) };
        let now = Instant::now();
        let guild = self.guild();
        let in_voice: HashSet<i64> = match audience {
            Audience::Voice(channel_id) => self
                .voice()
                .in_channel(channel_id)
                .map(|state| state.user_id)
                .collect(),
            _ => HashSet::new(),
        };
        let channel_kind = match audience {
            Audience::Channel(channel_id) => guild.channels.get(&channel_id).map(|c| c.kind),
            _ => None,
        };
        for session in self.sessions.all() {
            let receives = match audience {
                Audience::Everyone => true,
                Audience::Channel(channel_id) => {
                    guild.can_view(session.user_id, channel_id)
                        && channel_kind.is_some_and(|kind| session.sees_kind(kind))
                }
                Audience::Voice(_) => in_voice.contains(&session.user_id),
                Audience::User(user_id) => session.user_id == user_id,
                Audience::Holding(needed) => {
                    guild.base_permissions(session.user_id).contains(needed)
                }
            };
            if receives {
                session.push_event(&event, now);
            }
        }
        if let Some(kind) = &event.kind {
            self.plugins.observe(&guild, kind, audience);
        }
    }

    /// What other members see for this user.
    pub fn presence_of(&self, user_id: i64) -> proto::PresenceStatus {
        if self.sessions.has_user(user_id) {
            self.presence.chosen(user_id)
        } else {
            proto::PresenceStatus::Offline
        }
    }

    /// Every member who does not appear offline.
    pub fn presences(&self) -> Vec<proto::Presence> {
        let member_ids: Vec<i64> = self.guild().members.keys().copied().collect();
        member_ids
            .into_iter()
            .map(|user_id| proto::Presence {
                user_id,
                status: self.presence_of(user_id) as i32,
            })
            .filter(|presence| presence.status != proto::PresenceStatus::Offline as i32)
            .collect()
    }

    pub fn broadcast_presence(&self, user_id: i64) {
        let presence = proto::Presence {
            user_id,
            status: self.presence_of(user_id) as i32,
        };
        self.broadcast(
            proto::event::Kind::PresenceUpdate(proto::PresenceUpdate {
                presence: Some(presence),
            }),
            Audience::Everyone,
        );
    }
}

pub fn now_ms() -> i64 {
    let since_epoch = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default();
    i64::try_from(since_epoch.as_millis()).unwrap_or(i64::MAX)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db::test_pool;
    use crate::guild::tests::sample_guild;

    #[tokio::test]
    async fn a_changed_config_is_seen_by_the_next_reader() {
        let (pool, _dir) = test_pool().await;
        let state = AppState::new(
            Config::default(),
            pool,
            SnowflakeGenerator::new(0).unwrap(),
            [0; 32],
            sample_guild().await,
            SigningKey::from_bytes(&[1; 32]),
            crate::voice::nodes::VoiceNodes::new(None, [0; 32]),
        );
        let before = state.config();
        assert_ne!(before.voice.max_participants_per_channel, 3);

        let mut changed = Config::default();
        changed.voice.max_participants_per_channel = 3;
        state.set_config(changed);

        assert_eq!(crate::voice::config(&state).max_participants_per_channel, 3);
        // A snapshot taken earlier keeps its own values.
        assert_ne!(before.voice.max_participants_per_channel, 3);
    }
}
