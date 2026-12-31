//! Starting and stopping the server.

use std::net::{IpAddr, SocketAddr};
use std::sync::Arc;
use std::time::{Duration, Instant};

use anyhow::Context as _;
use axum_server::Handle;
use axum_server::tls_rustls::{RustlsAcceptor, RustlsConfig};
use ed25519_dalek::VerifyingKey;
use opencord_common::address::{Fingerprint, InviteLink, ServerAddress};
use opencord_common::limits::SOUND_COOLDOWN_MAX_S;
use opencord_common::snowflake::SnowflakeGenerator;
use tokio::task::JoinHandle;

use crate::certs::store::{CertStore, certified_key};
use crate::certs::{self, Certificates};
use crate::cli::LogControl;
use crate::config::{Config, VoiceMode};
use crate::domains::{self, Domains};
use crate::gateway::session::CloseCode;
use crate::guild::Guild;
use crate::handshakes::WatchedAcceptor;
use crate::hosting::{self, Hosting, Sources};
use crate::network::main_port::MainAcceptor;
use crate::network::settings::NetworkSettings;
use crate::network::{Listening, Network};
use crate::secrets::Secrets;
use crate::state::{AppState, now_ms};
use crate::voice::nodes::VoiceNodes;
use crate::{bootstrap, db, http, music, tls, voice};
use opencord_voice::bridge::MusicBridge;
use opencord_voice::node::{NodeConfig, NodeEvent, VoiceNode};
use tokio::sync::mpsc::UnboundedReceiver;

const REAP_INTERVAL: Duration = Duration::from_secs(5);
const PRIVATE_SWEEP_INTERVAL: Duration = Duration::from_secs(3_600);
/// How often voice clients send a heartbeat.
pub(crate) const VOICE_HEARTBEAT: Duration = Duration::from_secs(5);
const SHUTDOWN_GRACE: Duration = Duration::from_secs(5);

/// A running server.
#[derive(Debug)]
pub struct ServerHandle {
    pub local_addr: SocketAddr,
    pub fingerprint: Fingerprint,
    /// Set while the server has no owner.
    pub claim_token: Option<String>,
    /// Permanent invite to share, once the server has an owner.
    pub invite_link: Option<InviteLink>,
    /// Checks voice tokens; voice nodes get it.
    pub voice_key: VerifyingKey,
    state: Arc<AppState>,
    handle: Handle<SocketAddr>,
    serve: JoinHandle<std::io::Result<()>>,
    reaper: JoinHandle<()>,
}

/// Opens the data directory (creating everything on first start) and starts
/// listening. Base = config, nothing held, no import: the saved settings
/// apply over it.
pub async fn start(config: Config) -> anyhow::Result<ServerHandle> {
    start_with(Sources::from_config(config), false, None).await
}

/// What `main` uses: the file and the environment, the file's moved values
/// imported on the first start after the update. `log` gets the saved
/// log filter once the database is open.
pub async fn start_from(sources: Sources, log: Option<LogControl>) -> anyhow::Result<ServerHandle> {
    start_with(sources, true, log).await
}

async fn start_with(
    sources: Sources,
    import: bool,
    log: Option<LogControl>,
) -> anyhow::Result<ServerHandle> {
    let data_dir = sources.base.server.data_dir.clone();
    std::fs::create_dir_all(&data_dir)
        .with_context(|| format!("could not create {}", data_dir.display()))?;
    let pool = db::connect(&data_dir.join(db::DATABASE_FILE))
        .await
        .context("could not open the database")?;
    let ids = SnowflakeGenerator::new(0)?;
    let bootstrap = bootstrap::initialize(&pool, &sources.first_name(), &ids, now_ms()).await?;
    // Before the certificate: the first one is made for the file's
    // public host.
    let imported_before = if import {
        Some(
            hosting::import::run(&pool, &sources.file)
                .await
                .context("could not import the settings from the config file")?,
        )
    } else {
        None
    };
    let hosting = Hosting::load(&pool, sources.base.clone(), sources.held.clone()).await?;
    let config = hosting.resolved();
    if let Some(log) = &log
        && let Err(error) = log.set(&config.log.filter)
    {
        tracing::warn!(filter = %config.log.filter, %error, "the saved log filter was not used");
    }
    if imported_before == Some(true) {
        let mut differing = hosting::import::differing(&sources.file, &sources.held, &config);
        let mut conn = pool.acquire().await?;
        let private_on = crate::private::OwnerSettings::load(&mut conn)
            .await?
            .enabled;
        let music =
            music::settings::MusicSettings::load(&mut conn, &config.music.bridge_domain).await?;
        drop(conn);
        differing.extend(hosting::import::differing_elsewhere(
            &sources.file,
            &sources.held,
            &hosting::import::InUse {
                name: &bootstrap.meta.name,
                private_on,
                music: &music,
            },
        ));
        if !differing.is_empty() {
            tracing::warn!(
                keys = ?differing,
                "the config file's values for these settings differ from the server's; \
                 the ones set in the app are used"
            );
        }
    }
    if sources
        .file
        .get("voice.max_egress_mbps")
        .and_then(toml::Value::as_integer)
        .is_some_and(|mbps| mbps != 0)
    {
        tracing::warn!("voice.max_egress_mbps in the config file has no effect");
    }
    let tls = tls::load_or_generate(&config.tls, &data_dir.join("tls"), &hostnames(&config))?;
    let voice_key = voice::keys::load_or_generate(&data_dir)?;
    let (embedded, node_events) = embedded_node(&config, &voice_key).await?;
    let (music_bridge, bridge_events) = music::start_bridge(&config, embedded.as_ref())
        .await?
        .unzip();
    let guild = Guild::load(&mut *pool.acquire().await?, bootstrap.meta).await?;
    let invite_code = bootstrap::startup_invite(&pool, now_ms()).await?;
    let secrets =
        Secrets::load_or_generate(&config.secrets_file(), !db::holds_sealed_data(&pool).await?)?;
    let store = Arc::new(CertStore::new(certified_key(
        tls.cert_chain.clone(),
        &tls.key,
    )?));
    let certificates = Certificates::new(Arc::clone(&store), secrets);
    certificates.load(&pool).await?;
    let rustls = RustlsConfig::from_config(Arc::new(tls::server_config_with(store)?));
    let network_settings = NetworkSettings::load(&mut *pool.acquire().await?).await?;
    let domains = load_domains(&pool).await?;
    let listener = bind_main_port(&config, network_settings.main_port)?;
    let voice_nodes = VoiceNodes::new(tls.fingerprint);
    if let Some(node) = embedded {
        voice_nodes.install_embedded(node, music_bridge);
    }
    let state = Arc::new(
        AppState::new(
            config.clone(),
            pool,
            ids,
            tls.fingerprint,
            guild,
            voice_key,
            voice_nodes,
        )
        .with_hosting(hosting)
        .with_log_control(log)
        .with_domains(domains)
        .with_certificates(certificates),
    );
    state
        .attachments
        .load(
            &mut *state.db.acquire().await?,
            state.certificates.secrets(),
        )
        .await?;
    state.private.load(&mut *state.db.acquire().await?).await?;
    state
        .certificates
        .serve(&state.domains.all(), crate::state::now_ms());
    state.network.restore(network_settings);
    watch_public_ip(&state);
    if let Some(events) = bridge_events {
        music::watch_bridge(&state, events);
    }
    music::start(&state).await?;
    state.commands.load(&mut *state.db.acquire().await?).await?;
    // Whatever was thinking when the server stopped will never answer.
    let swept = crate::db::messages::sweep_thinking(&mut *state.db.acquire().await?).await?;
    if swept > 0 {
        tracing::info!(swept, "commands left thinking became no answer");
    }
    crate::lavalink::start(&state).await?;
    crate::attachments::start(&state).await?;
    // Reviews live in memory, so their files can't outlive a restart.
    crate::plugins::review::remove_folder(&crate::plugins::review::folder(&state)).await;
    crate::plugins::start_all(&state).await;
    if let Some(mut events) = node_events {
        let state = Arc::clone(&state);
        tokio::spawn(async move {
            while let Some(event) = events.recv().await {
                voice::on_node_event(&state, event).await;
            }
        });
    }

    let handle = Handle::new();
    let app = http::router(Arc::clone(&state)).into_make_service_with_connect_info::<SocketAddr>();
    let bound = listener.local_addr()?;
    let acceptor = MainAcceptor::new(
        WatchedAcceptor::new(RustlsAcceptor::new(rustls), state.lavalink.refusals()),
        Arc::clone(&state),
    );
    if config.network.local_listener_bind.is_some() {
        tracing::warn!(
            "local_listener_bind is no longer used: tunnels and reverse proxies send plain \
             HTTP to the main port; plain_http_from names who else may (docs/domains.md)"
        );
    }
    let serve = tokio::spawn(
        axum_server::from_tcp(listener)?
            .acceptor(acceptor)
            .handle(handle.clone())
            .serve(app),
    );
    let local_addr = match handle.listening().await {
        Some(addr) => addr,
        None => {
            let res = serve.await;
            anyhow::bail!("could not listen on {bound}: serve result: {res:?}");
        }
    };
    let reaper = tokio::spawn(reap_sessions(Arc::clone(&state)));
    tokio::spawn(sweep_private_messages(Arc::clone(&state)));
    tokio::spawn(crate::plugins::review::sweep_reviews(Arc::clone(&state)));
    tokio::spawn(crate::plugins::assets::sweep_file_tokens(Arc::clone(
        &state,
    )));
    state.network.set_listening(
        local_addr.port(),
        Listening {
            voice: state
                .voice_nodes
                .embedded()
                .as_ref()
                .map(VoiceNode::udp_port),
            music: state
                .voice_nodes
                .music_bridge()
                .as_ref()
                .map(MusicBridge::udp_port),
        },
    );
    Network::start(&state);
    domains::start(&state);
    certs::start(&state);
    crate::tunnel::restore(&state).await;

    let public_port = match (config.server.bind.port(), config.server.public_port) {
        (0, _) => local_addr.port(),
        (_, Some(port)) => port,
        (_, None) => local_addr.port(),
    };
    let invite_link = invite_code.map(|code| InviteLink {
        address: ServerAddress {
            host: config.server.public_host.to_ascii_lowercase(),
            port: public_port,
        },
        code,
        fingerprint: Some(tls.fingerprint),
    });
    Ok(ServerHandle {
        local_addr,
        fingerprint: tls.fingerprint,
        claim_token: bootstrap.claim_token,
        invite_link,
        voice_key: state.voice_key.verifying_key(),
        state,
        handle,
        serve,
        reaper,
    })
}

impl ServerHandle {
    /// The application state, for tests.
    pub fn state(&self) -> &Arc<AppState> {
        &self.state
    }

    /// The plugin reviews waiting, for tests that move their clock.
    pub fn plugin_reviews(&self) -> &crate::plugins::review::Reviews {
        &self.state.plugins.reviews
    }

    /// The dev tokens' clock, for tests that move it.
    pub fn plugin_dev_tokens(&self) -> &crate::plugins::dev::DevTokens {
        &self.state.plugins.dev_tokens
    }

    /// Closes every connection (1001), stops listening and closes the
    /// database.
    pub async fn shutdown(self) {
        // While the server still works, so `stop` handlers can use it.
        self.state.plugins.stop_all().await;
        if let Some(node) = self.state.voice_nodes.embedded() {
            node.stop().await;
        }
        self.state.music.save_all().await;
        if let Some(bridge) = self.state.voice_nodes.music_bridge() {
            bridge.stop().await;
        }
        self.state.shutdown.cancel();
        self.handle.graceful_shutdown(Some(SHUTDOWN_GRACE));
        let _ = self.serve.await;
        self.reaper.abort();
        self.state.db.close().await;
    }

    /// Drops every connection without ending the sessions, as a network
    /// failure would. Intended for tests of resuming.
    pub fn drop_connections(&self) {
        for session in self.state.sessions.all() {
            session.drop_connection(CloseCode::UNKNOWN, Instant::now());
        }
    }

    /// Runs the AFK check as if it were `later` from now, so a test need
    /// not wait out the timeout. Intended for tests of AFK moves.
    pub async fn check_afk_after(&self, later: Duration) {
        let _writes = self.state.write_lock().await;
        voice::afk::move_idle(&self.state, Instant::now() + later);
    }

    /// When `user_id` last joined, moved or spoke in voice, and since when
    /// their device has had no input. Intended for tests of AFK moves.
    pub fn voice_activity(&self, user_id: i64) -> Option<(Instant, Option<Instant>)> {
        self.state
            .voice()
            .activity(user_id)
            .map(|activity| (activity.active_at, activity.input_idle_since))
    }

    /// The audio bridge, when music is on. Intended for tests that stand in
    /// for the music player.
    /// The Lavalink nodes, for tests of choosing between them.
    pub fn lavalink(&self) -> &crate::lavalink::Lavalink {
        &self.state.lavalink
    }

    pub fn music_bridge(&self) -> Option<MusicBridge> {
        self.state.voice_nodes.music_bridge()
    }

    /// Renews every certificate now, as if it were due. Intended for tests
    /// of renewal.
    pub async fn renew_certificates_now(&self) {
        crate::certs::renew_all_now(&self.state).await;
    }

    /// Ends the sessions that would have expired `later` from now, as the
    /// reaper does. Intended for tests of what a session's end closes.
    pub fn reap_sessions_after(&self, later: Duration) {
        end_expired_sessions(&self.state, Instant::now() + later);
    }

    /// Like [`Self::drop_connections`], for one user only.
    pub fn drop_user_connections(&self, user_id: i64) {
        for session in self.state.sessions.for_user(user_id) {
            session.drop_connection(CloseCode::UNKNOWN, Instant::now());
        }
    }

    /// Intended for tests.
    pub fn hold_processing(&self, hold: bool) {
        self.state.attachments.hold_processing(hold);
    }

    /// Intended for tests.
    pub async fn sweep_attachments(&self, now_ms: i64) {
        crate::attachments::gc::sweep(&self.state, now_ms).await;
    }

    /// Intended for tests.
    pub async fn drain_blob_deletions(&self, now_ms: i64) {
        crate::attachments::gc::drain_blobs(&self.state, now_ms).await;
    }

    /// The member's own privacy settings, as (allow friend requests, allow
    /// message requests, blocked ids sorted), if they sent any. Intended
    /// for tests.
    pub fn private_privacy(&self, user_id: i64) -> Option<(bool, bool, Vec<i64>)> {
        self.state.private.saved(user_id).map(|privacy| {
            let mut blocked: Vec<i64> = privacy.blocked.into_iter().collect();
            blocked.sort_unstable();
            (
                privacy.allow_friend_requests,
                privacy.allow_message_requests,
                blocked,
            )
        })
    }

    /// What the database holds for the member's private messages. Intended
    /// for tests.
    pub async fn private_counts(&self, user_id: i64) -> crate::private::PrivateCounts {
        let mut conn = self
            .state
            .db
            .acquire()
            .await
            .expect("a database connection");
        crate::db::private::counts(&mut conn, user_id)
            .await
            .expect("the private message counts")
    }

    /// Runs the private messages sweep as if it were `now_ms`. Intended for
    /// tests.
    pub async fn sweep_private(&self, now_ms: i64) {
        crate::private::sweep(&self.state, now_ms)
            .await
            .expect("the private messages sweep");
    }

    /// Delivers these events to the device as a sender would. Intended for
    /// tests.
    pub async fn queue_private_events(
        &self,
        user_id: i64,
        device_id: [u8; 16],
        kinds: Vec<opencord_proto::v1::pending_event::Kind>,
    ) {
        let items = kinds
            .into_iter()
            .map(|kind| crate::private::Pending {
                user_id,
                device_id,
                kind,
                friend_request_id: None,
            })
            .collect();
        crate::private::deliver(&self.state, items)
            .await
            .expect("the events are stored");
    }

    /// Stores `event` again under its own id and pushes it, as a delivery
    /// whose acknowledgement was lost comes again. Intended for tests.
    pub async fn requeue_private_event(
        &self,
        user_id: i64,
        device_id: [u8; 16],
        event: opencord_proto::v1::PendingEvent,
    ) {
        use prost::Message as _;
        let mut conn = self
            .state
            .db
            .acquire()
            .await
            .expect("a database connection");
        crate::db::private::insert_pending(
            &mut conn,
            event.id,
            user_id,
            &device_id,
            &event.encode_to_vec(),
            None,
            now_ms(),
        )
        .await
        .expect("the event is stored");
        drop(conn);
        crate::private::push_pending(&self.state, &[(user_id, device_id, event)]);
    }

    /// Stores a device for the member without checking any signature, as a
    /// dishonest server could. Intended for tests.
    pub async fn insert_private_device_unchecked(
        &self,
        user_id: i64,
        keys: opencord_proto::v1::DeviceKeys,
        fallback: opencord_proto::v1::Prekey,
    ) {
        let device = crate::db::private::DeviceRow {
            device_id: keys.device_id,
            curve25519: keys.curve25519,
            ed25519: keys.ed25519,
            signature: keys.signature,
            chat_key: keys.chat_key,
            fallback_key: fallback.key,
            fallback_signature: fallback.signature,
        };
        let mut conn = self
            .state
            .db
            .acquire()
            .await
            .expect("a database connection");
        crate::db::private::upsert_device(&mut conn, user_id, &device, now_ms())
            .await
            .expect("the device is stored");
    }

    /// The member's devices as `FetchDevices` lists them. Intended for tests.
    pub async fn private_device_keys(&self, user_id: i64) -> Vec<opencord_proto::v1::DeviceKeys> {
        let mut conn = self
            .state
            .db
            .acquire()
            .await
            .expect("a database connection");
        crate::db::private::devices(&mut conn, user_id)
            .await
            .expect("the devices")
            .into_iter()
            .map(|device| opencord_proto::v1::DeviceKeys {
                device_id: device.device_id,
                curve25519: device.curve25519,
                ed25519: device.ed25519,
                signature: device.signature,
                chat_key: device.chat_key,
            })
            .collect()
    }

    /// The events waiting for the device, oldest first. Intended for tests.
    pub async fn private_pending_for(
        &self,
        user_id: i64,
        device_id: [u8; 16],
    ) -> Vec<opencord_proto::v1::PendingEvent> {
        let mut conn = self
            .state
            .db
            .acquire()
            .await
            .expect("a database connection");
        crate::db::private::pending_after(&mut conn, user_id, &device_id, 0, i64::MAX)
            .await
            .expect("the pending events")
            .iter()
            .map(|row| crate::private::decode_pending(&row.event).expect("a stored event"))
            .collect()
    }

    /// Intended for tests: how many uploads are in `state` ("uploading",
    /// "processing", "ready", "failed" or "sent").
    pub async fn uploads_in_state(&self, state: &str) -> Result<usize, sqlx::Error> {
        let mut conn = self.state.db.acquire().await?;
        Ok(crate::db::attachments::in_state(&mut conn, state)
            .await?
            .len())
    }
}

/// The voice node inside this server, unless voice is off or on external
/// nodes only.
/// Tells the audio bridge, if there is one, the server's public IPv4 address
/// as it changes. The task ends with the state.
fn watch_public_ip(state: &Arc<AppState>) -> Option<JoinHandle<()>> {
    let bridge = state.voice_nodes.music_bridge()?;
    let mut public = state.network.public_ips();
    bridge.set_public_ip(public.borrow().v4.map(IpAddr::V4).or(bridge.public_ip()));
    // Weak: `public`'s sender lives in the state, so a strong hold would
    // keep both alive and this task waiting forever.
    let state = Arc::downgrade(state);
    Some(tokio::spawn(async move {
        while public.changed().await.is_ok() {
            let Some(state) = state.upgrade() else {
                return;
            };
            let v4 = public.borrow().v4;
            if let (Some(v4), Some(bridge)) = (v4, state.voice_nodes.music_bridge()) {
                bridge.set_public_ip(Some(IpAddr::V4(v4)));
            }
        }
    }))
}

async fn embedded_node(
    config: &Config,
    voice_key: &ed25519_dalek::SigningKey,
) -> anyhow::Result<(Option<VoiceNode>, Option<UnboundedReceiver<NodeEvent>>)> {
    if !config.voice.enabled || config.voice.mode != VoiceMode::Embedded {
        return Ok((None, None));
    }
    let public_address = match config.voice.public_address.as_str() {
        "auto" | "" => None,
        address => Some(address.to_owned()),
    };
    let (node, events) = VoiceNode::start(NodeConfig {
        udp_port: config.voice.udp_port,
        public_address,
        verifying_key: Some(voice_key.verifying_key()),
        heartbeat_interval: VOICE_HEARTBEAT,
    })
    .await
    .with_context(|| {
        format!(
            "could not start voice on UDP port {}",
            config.voice.udp_port
        )
    })?;
    Ok((Some(node), Some(events)))
}

/// The saved domains, and the token their HTTP checks look for, made on
/// first start.
async fn load_domains(pool: &sqlx::SqlitePool) -> anyhow::Result<Domains> {
    const VERIFY_TOKEN: &str = "domains.verify_token";
    let mut conn = pool.acquire().await?;
    let rows = db::domains::list(&mut conn).await?;
    let saved = db::meta::load_prefixed(&mut conn, VERIFY_TOKEN).await?;
    let token = match saved.get(VERIFY_TOKEN) {
        Some(token) => token.clone(),
        None => {
            let token = crate::random::code(32);
            db::meta::put(&mut conn, VERIFY_TOKEN, Some(&token)).await?;
            token
        }
    };
    Ok(Domains::load(rows, token))
}

fn bind_listener(addr: SocketAddr) -> std::io::Result<std::net::TcpListener> {
    let domain = if addr.is_ipv6() {
        socket2::Domain::IPV6
    } else {
        socket2::Domain::IPV4
    };
    let socket = socket2::Socket::new(domain, socket2::Type::STREAM, None)?;
    socket.set_reuse_address(true)?;
    #[cfg(all(unix, not(target_os = "solaris"), not(target_os = "illumos")))]
    socket.set_reuse_port(true)?;
    socket.bind(&addr.into())?;
    socket.listen(1024)?;
    Ok(socket.into())
}

/// The main port: the owner's choice from the app when there is one,
/// else the configured one. A port that cannot be had falls back to the
/// configured one, so a bad choice never locks the owner out.
fn bind_main_port(config: &Config, chosen: Option<u16>) -> anyhow::Result<std::net::TcpListener> {
    let configured = config.server.bind;
    let wanted = match chosen {
        // Tests and anything asking for a free port keep doing so.
        Some(port) if configured.port() != 0 => SocketAddr::new(configured.ip(), port),
        _ => configured,
    };
    let listener = match bind_listener(wanted) {
        Ok(listener) => listener,
        Err(error) if wanted != configured => {
            tracing::error!(
                %error,
                port = wanted.port(),
                "could not listen on the main port chosen in the app; using {configured}"
            );
            bind_listener(configured)
                .with_context(|| format!("could not listen on {configured}"))?
        }
        Err(error) => {
            return Err(error).with_context(|| format!("could not listen on {configured}"));
        }
    };
    listener.set_nonblocking(true)?;
    Ok(listener)
}

fn hostnames(config: &Config) -> Vec<String> {
    let mut names = vec![config.server.public_host.clone()];
    for fallback in ["localhost", "127.0.0.1", "::1"] {
        if !names.iter().any(|name| name == fallback) {
            names.push(fallback.to_owned());
        }
    }
    names
}

/// Forgets sessions that can no longer resume, and announces users going
/// offline.
async fn reap_sessions(state: Arc<AppState>) {
    let mut interval = tokio::time::interval(REAP_INTERVAL);
    loop {
        interval.tick().await;
        end_expired_sessions(&state, Instant::now());
        {
            let _writes = state.write_lock().await;
            voice::expire_detached(&state, Instant::now());
            voice::afk::move_idle(&state, Instant::now());
        }
        state.rate_limits.prune();
        let longest_cooldown = Duration::from_secs(u64::from(SOUND_COOLDOWN_MAX_S));
        state.voice().sounds.prune(Instant::now(), longest_cooldown);
    }
}

/// Forgets the sessions that can no longer resume at `now`, announcing
/// users going offline, and closes the views of every ended session.
fn end_expired_sessions(state: &AppState, now: Instant) {
    for session in state.sessions.remove_expired(now) {
        if !state.sessions.has_user(session.user_id) {
            state.presence.clear(session.user_id);
            state.broadcast_presence(session.user_id);
        }
    }
    crate::plugins::views::sessions_ended(state);
}

/// Drops undelivered private events, unseen devices and old send ids,
/// at start and then hourly, until shutdown.
async fn sweep_private_messages(state: Arc<AppState>) {
    let mut interval = tokio::time::interval(PRIVATE_SWEEP_INTERVAL);
    loop {
        tokio::select! {
            _ = interval.tick() => {
                if let Err(error) = crate::private::sweep(&state, now_ms()).await {
                    tracing::warn!(%error, "could not sweep private messages");
                }
            }
            () = state.shutdown.cancelled() => return,
        }
    }
}

#[cfg(test)]
mod tests {
    use ed25519_dalek::SigningKey;
    use opencord_voice::bridge::BridgeConfig;

    use super::*;
    use crate::db::test_pool;
    use crate::guild::tests::sample_guild;

    #[tokio::test]
    async fn the_public_address_watcher_ends_with_the_state() {
        let (pool, _dir) = test_pool().await;
        let state = Arc::new(AppState::new(
            Config::default(),
            pool,
            SnowflakeGenerator::new(0).unwrap(),
            [0; 32],
            sample_guild().await,
            SigningKey::from_bytes(&[1; 32]),
            VoiceNodes::new([0; 32]),
        ));
        let (node, _events) = VoiceNode::start(NodeConfig {
            udp_port: 0,
            public_address: None,
            verifying_key: None,
            heartbeat_interval: VOICE_HEARTBEAT,
        })
        .await
        .unwrap();
        let (bridge, _frames, _bridge_events) = MusicBridge::start(BridgeConfig {
            udp_port: 0,
            public_ip: None,
            heartbeat: opencord_voice::bridge::HEARTBEAT,
        })
        .await
        .unwrap();
        state
            .voice_nodes
            .install_embedded(node.clone(), Some(bridge.clone()));
        let watcher = watch_public_ip(&state).expect("a bridge to watch for");

        drop(state);

        tokio::time::timeout(Duration::from_secs(5), watcher)
            .await
            .expect("the watcher ended with the state")
            .unwrap();
        node.stop().await;
        bridge.stop().await;
    }
}
