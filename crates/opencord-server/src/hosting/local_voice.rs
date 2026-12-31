//! The local voice server (`voice.local`): the voice node inside this
//! server and the music bridge beside it, started and stopped while the
//! server runs. The server's own start uses the same [`start`].

use std::io;
use std::net::{IpAddr, Ipv4Addr};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError, Weak};

use opencord_proto::v1 as proto;
use opencord_voice::bridge::{self, BridgeConfig, BridgeEvent, MusicBridge, MusicFrame};
use opencord_voice::node::{NodeConfig, NodeError, NodeEvent, VoiceNode};
use tokio::sync::mpsc;
use tokio::task::{AbortHandle, JoinHandle};
use tokio_util::sync::CancellationToken;

use crate::config::Config;
use crate::network::Listening;
use crate::server::VOICE_HEARTBEAT;
use crate::state::AppState;
use crate::{music, voice};

/// What the last start left: its tasks, and why voice or music didn't start.
#[derive(Debug, Default)]
pub struct LocalVoice {
    inner: Mutex<Inner>,
}

#[derive(Debug, Default)]
struct Inner {
    /// Cancelled by [`stop`]: the running start's tasks end with it.
    token: Option<CancellationToken>,
    tasks: Vec<AbortHandle>,
    problem: String,
    /// Shown only while music is on in its settings.
    music_problem: String,
    /// The last IPv4 a lookup found. A lookup that finds none keeps it for
    /// the bridge. Lasts across starts in this process.
    last_detected_v4: Option<Ipv4Addr>,
}

impl LocalVoice {
    fn lock(&self) -> MutexGuard<'_, Inner> {
        self.inner.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Where Lavalink sends audio from outside: the detected IPv4, then the
    /// last one detected, then `voice.public_address` when it is an IP. At
    /// the start, on a detected change and on a changed setting alike.
    fn bridge_address(&self, detected: Option<Ipv4Addr>, config: &Config) -> Option<IpAddr> {
        let known = {
            let mut inner = self.lock();
            if detected.is_some() {
                inner.last_detected_v4 = detected;
            }
            inner.last_detected_v4
        };
        known
            .map(IpAddr::V4)
            .or_else(|| config.voice.public_address.parse().ok())
    }

    /// The running start's tasks. Intended for tests that check they end.
    pub fn tasks(&self) -> Vec<AbortHandle> {
        self.lock().tasks.clone()
    }
}

/// Starts local voice with the running configuration: at the server's
/// start. The error is what the owner reads.
pub async fn start(state: &Arc<AppState>) -> Result<(), String> {
    start_with(state, &state.config()).await
}

/// Starts the node on `config`'s port, then the bridge on its music port,
/// and puts both ports into the running configuration. A bridge that can't
/// start leaves voice running without it. Nothing happens if it runs.
pub async fn start_with(state: &Arc<AppState>, config: &Config) -> Result<(), String> {
    if state.voice_nodes.embedded().is_some() {
        return Ok(());
    }
    let port = config.voice.udp_port;
    let started = VoiceNode::start(NodeConfig {
        udp_port: port,
        public_address: node_address(config),
        verifying_key: Some(state.voice_key.verifying_key()),
        heartbeat_interval: VOICE_HEARTBEAT,
    })
    .await;
    let (node, node_events) = match started {
        Ok(started) => started,
        Err(error) => {
            let problem = match &error {
                NodeError::Udp { port, source } => reason("Voice", *port, source),
                NodeError::Sfu(error) => {
                    format!("Voice couldn't start on UDP port {port}: {error}")
                }
            };
            tracing::error!(port, %error, "local voice could not start");
            let mut inner = state.hosting.local.lock();
            inner.problem.clone_from(&problem);
            inner.music_problem.clear();
            return Err(problem);
        }
    };
    let mut music_problem = String::new();
    let bridge = if config.music.enabled {
        let music_port = config.music.audio_udp_port;
        let started = MusicBridge::start(BridgeConfig {
            udp_port: music_port,
            public_ip: state
                .hosting
                .local
                .bridge_address(state.network.current_public_ips().v4, config),
            heartbeat: bridge::HEARTBEAT,
        })
        .await;
        match started {
            Ok(started) => Some(started),
            Err(error) => {
                tracing::error!(port = music_port, %error, "music could not start");
                music_problem = reason("Music", music_port, &error);
                None
            }
        }
    } else {
        None
    };

    let token = state.shutdown.child_token();
    let generation = state.voice_nodes.install_embedded(
        node.clone(),
        bridge.as_ref().map(|(bridge, _, _)| bridge.clone()),
    );
    let mut tasks = vec![follow_node(state, generation, node_events, token.clone())];
    if let Some((bridge, frames, events)) = bridge {
        tasks.push(forward_frames(node.clone(), frames, token.clone()));
        tasks.push(follow_bridge(state, events, token.clone()));
        tasks.push(follow_public_address(state, bridge, token.clone()));
    }
    {
        let mut inner = state.hosting.local.lock();
        inner.token = Some(token);
        inner.tasks = tasks.iter().map(JoinHandle::abort_handle).collect();
        inner.problem.clear();
        inner.music_problem = music_problem;
    }
    let mut running = (*state.config()).clone();
    running.voice.udp_port = config.voice.udp_port;
    running.music.audio_udp_port = config.music.audio_udp_port;
    state.set_config(running);
    tracing::info!(port = node.udp_port(), generation, "local voice started");
    announce(state).await;
    Ok(())
}

/// Stops the node and its bridge and ends the start's tasks. People in
/// its calls keep their voice states and go to another node, or wait.
pub async fn stop(state: &Arc<AppState>) {
    let removed = {
        let _writes = state.write_lock().await;
        state.voice_nodes.remove_embedded()
    };
    let token = {
        let mut inner = state.hosting.local.lock();
        inner.problem.clear();
        inner.music_problem.clear();
        inner.tasks.clear();
        inner.token.take()
    };
    if let Some(token) = token {
        token.cancel();
    }
    let Some((embedded, _freed)) = removed else {
        return;
    };
    embedded.node.stop().await;
    if let Some(bridge) = embedded.bridge {
        bridge.stop().await;
    }
    tracing::info!(generation = embedded.generation, "local voice stopped");
    announce(state).await;
}

/// Tells what changed: the ports listened on, whether music works, and
/// where each waiting call goes now.
async fn announce(state: &Arc<AppState>) {
    state
        .network
        .set_listening(state.network.main_port(), listening(state));
    music::announce_settings(state);
    voice::place_unassigned(state).await;
}

/// The UDP ports the local voice server listens on now.
pub fn listening(state: &AppState) -> Listening {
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
    }
}

/// Whether local voice runs, and why it or its music doesn't.
pub fn status(state: &AppState) -> proto::LocalVoice {
    let running = state.voice_nodes.embedded().is_some();
    let other_nodes_online = u32::try_from(state.voice_nodes.external_online()).unwrap_or(u32::MAX);
    let music_on = state.music.settings().enabled;
    let inner = state.hosting.local.lock();
    proto::LocalVoice {
        running,
        problem: inner.problem.clone(),
        music_problem: if music_on {
            inner.music_problem.clone()
        } else {
            String::new()
        },
        other_nodes_online,
    }
}

/// `voice.public_address` changed: the node and the bridge take it.
pub fn public_address_changed(state: &AppState, config: &Config) {
    if let Some(node) = state.voice_nodes.embedded() {
        node.set_public_address(node_address(config));
    }
    if let Some(bridge) = state.voice_nodes.music_bridge() {
        bridge.set_public_ip(
            state
                .hosting
                .local
                .bridge_address(state.network.current_public_ips().v4, config),
        );
    }
}

/// Where clients send media: `voice.public_address`, unless it is `auto`.
fn node_address(config: &Config) -> Option<String> {
    match config.voice.public_address.as_str() {
        "auto" | "" => None,
        address => Some(address.to_owned()),
    }
}

/// What the owner reads when a port can't be had.
fn reason(what: &str, port: u16, error: &io::Error) -> String {
    match error.kind() {
        io::ErrorKind::AddrInUse => format!("UDP port {port} is already in use on the server."),
        io::ErrorKind::PermissionDenied => {
            format!("The server isn't allowed to use UDP port {port}.")
        }
        _ => format!("{what} couldn't start on UDP port {port}: {error}"),
    }
}

/// The node's events, marked with its generation, until the start ends.
fn follow_node(
    state: &Arc<AppState>,
    generation: u64,
    mut events: mpsc::UnboundedReceiver<NodeEvent>,
    token: CancellationToken,
) -> JoinHandle<()> {
    let state = Arc::downgrade(state);
    tokio::spawn(async move {
        loop {
            let event = tokio::select! {
                () = token.cancelled() => return,
                event = events.recv() => event,
            };
            let (Some(event), Some(state)) = (event, state.upgrade()) else {
                return;
            };
            voice::on_node_event(&state, Some(generation), event).await;
        }
    })
}

/// The bridge's music frames, to the node, until the start ends.
fn forward_frames(
    node: VoiceNode,
    mut frames: mpsc::Receiver<MusicFrame>,
    token: CancellationToken,
) -> JoinHandle<()> {
    tokio::spawn(async move {
        loop {
            let frame = tokio::select! {
                () = token.cancelled() => return,
                frame = frames.recv() => frame,
            };
            let Some(frame) = frame else {
                return;
            };
            node.music_frame(frame.channel_id, frame.packet);
        }
    })
}

/// What the bridge reports, until the start ends.
fn follow_bridge(
    state: &Arc<AppState>,
    mut events: mpsc::UnboundedReceiver<BridgeEvent>,
    token: CancellationToken,
) -> JoinHandle<()> {
    let state = Arc::downgrade(state);
    tokio::spawn(async move {
        loop {
            let event = tokio::select! {
                () = token.cancelled() => return,
                event = events.recv() => event,
            };
            let (Some(event), Some(state)) = (event, state.upgrade()) else {
                return;
            };
            music::bridge_event(&state, event);
        }
    })
}

/// Tells the bridge the server's public address as it changes, until the
/// start or the state ends. Weak: the changes' sender lives in the state,
/// so a strong hold would keep both alive and this task waiting forever.
fn follow_public_address(
    state: &Arc<AppState>,
    bridge: MusicBridge,
    token: CancellationToken,
) -> JoinHandle<()> {
    let mut public = state.network.public_ips();
    let state: Weak<AppState> = Arc::downgrade(state);
    tokio::spawn(async move {
        loop {
            tokio::select! {
                () = token.cancelled() => return,
                changed = public.changed() => {
                    if changed.is_err() {
                        return;
                    }
                }
            }
            let Some(state) = state.upgrade() else {
                return;
            };
            let detected = public.borrow().v4;
            let address = state
                .hosting
                .local
                .bridge_address(detected, &state.config());
            bridge.set_public_ip(address);
        }
    })
}

#[cfg(test)]
mod tests {
    use std::time::Duration;

    use ed25519_dalek::SigningKey;
    use opencord_common::snowflake::SnowflakeGenerator;

    use super::*;
    use crate::db::test_pool;
    use crate::guild::tests::sample_guild;
    use crate::voice::nodes::VoiceNodes;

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
        let (bridge, _frames, _events) = MusicBridge::start(BridgeConfig {
            udp_port: 0,
            public_ip: None,
            heartbeat: bridge::HEARTBEAT,
        })
        .await
        .unwrap();
        // Never cancelled: only the state's end can end it.
        let token = CancellationToken::new();
        let watcher = follow_public_address(&state, bridge.clone(), token);

        drop(state);

        tokio::time::timeout(Duration::from_secs(5), watcher)
            .await
            .expect("the watcher ended with the state")
            .unwrap();
        bridge.stop().await;
    }

    #[test]
    fn a_port_problem_says_what_the_owner_can_do() {
        let in_use = io::Error::from(io::ErrorKind::AddrInUse);
        let denied = io::Error::from(io::ErrorKind::PermissionDenied);
        let other = io::Error::other("no network");

        assert_eq!(
            reason("Voice", 7711, &in_use),
            "UDP port 7711 is already in use on the server."
        );
        assert_eq!(
            reason("Voice", 80, &denied),
            "The server isn't allowed to use UDP port 80."
        );
        assert_eq!(
            reason("Voice", 7711, &other),
            "Voice couldn't start on UDP port 7711: no network"
        );
    }
}
