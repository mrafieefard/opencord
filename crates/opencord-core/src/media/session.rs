//! One call's voice connection (Phase 2 plan §7, §7.14): connects where the
//! server says, follows moves and voice node failovers, moves audio between
//! the node and the engine every call shares, reports how the connection is
//! doing and who speaks, and asks for a fresh token when a connection
//! cannot be saved.

use std::sync::Arc;
use std::time::Duration;

use opencord_common::voice::{close, speaking};
use opencord_media::audio::capture::EncodedFrame;
use opencord_media::audio::engine::{AudioEngine, CallSlot, EngineEvent};
use opencord_media::transport::{
    AudioFrame, ConnectionStats, TransportError, VoiceConnection, VoiceEvent, VoiceTarget,
};
use tokio::sync::mpsc;
use tokio::task::JoinHandle;
use tokio::time::Instant;

use crate::api::types::{MediaEvent, SpeakingChange, VoiceConnectionState, VoiceStats};
use crate::client::Client;
use crate::music_listening::{MusicDuck, MusicListening};
use crate::video::Video;
use crate::voice::VoiceServer;

use super::sleep_until;

/// Media not up by then: the UDP port is probably blocked.
const NO_ROUTE_AFTER: Duration = Duration::from_secs(10);
/// After the node closed, a new voice server update usually comes; if not
/// by then, ask.
const REFRESH_AFTER_SHUTDOWN: Duration = Duration::from_secs(5);
/// Asking again after a failed connection, doubling up to the maximum.
const RETRY_MIN: Duration = Duration::from_secs(1);
const RETRY_MAX: Duration = Duration::from_secs(30);
/// How often a camera is checked for having stopped by itself.
const CAMERA_CHECK: Duration = Duration::from_secs(1);

/// One server's call, from joining to leaving: its slot in the shared
/// engine, and the task that keeps its connection.
pub(super) struct MediaSession {
    pub slot: CallSlot,
    pub commands: mpsc::UnboundedSender<SessionCommand>,
}

impl Drop for MediaSession {
    fn drop(&mut self) {
        // The task has ended already if this fails.
        if self.commands.send(SessionCommand::Stop).is_err() {
            tracing::trace!(target: "opencord_core::voice", "a call's task had ended");
        }
    }
}

pub(super) enum SessionCommand {
    Connect(VoiceServer),
    Music(MusicListening),
    Stop,
}

/// A voice connection that is up.
struct Live {
    server: VoiceServer,
    connection: Arc<VoiceConnection>,
    events: mpsc::UnboundedReceiver<VoiceEvent>,
}

type Connecting =
    JoinHandle<Result<(VoiceConnection, mpsc::UnboundedReceiver<VoiceEvent>), TransportError>>;

/// Held by a session's task: however the session ends (left, moved to
/// another server, the task dropped), the update download's throttle
/// hears the call is over and goes back to full speed.
struct CallReadings;

impl Drop for CallReadings {
    fn drop(&mut self) {
        #[cfg(not(any(target_os = "android", target_os = "ios")))]
        crate::updates::publish_voice_reading(None);
    }
}

/// Keeps one session's connection: connects where the server says, moves
/// audio between it and the engine, reconnects, reports.
pub(super) struct SessionTask {
    pub client: Client,
    pub server_key: String,
    pub slot: CallSlot,
    pub engine: Arc<AudioEngine>,
    pub events: mpsc::UnboundedSender<MediaEvent>,
    pub video: Arc<Video>,
    pub music: MusicListening,
}

impl SessionTask {
    /// Applies the music's gain when lowering it started or ended.
    fn duck_music(&self, duck: &mut MusicDuck) {
        let (gain, changed) = duck.update(self.music, Instant::now());
        if changed {
            self.engine
                .set_music_volume(self.slot, gain, self.music.muted);
        }
    }

    pub async fn run(
        mut self,
        mut commands: mpsc::UnboundedReceiver<SessionCommand>,
        mut frames: mpsc::UnboundedReceiver<EncodedFrame>,
        mut engine_events: mpsc::UnboundedReceiver<EngineEvent>,
    ) {
        let _readings = CallReadings;
        let mut live: Option<Live> = None;
        let mut connecting: Option<(VoiceServer, Connecting)> = None;
        let mut refresh_at: Option<Instant> = None;
        let mut retry_pause = RETRY_MIN;
        let mut no_route_at: Option<Instant> = None;
        // This device talking in this call, and as the priority speaker.
        let mut talking = (false, false);
        let mut music_duck = MusicDuck::default();
        let mut camera_check = tokio::time::interval(CAMERA_CHECK);
        loop {
            tokio::select! {
                command = commands.recv() => match command {
                    Some(SessionCommand::Connect(server)) => {
                        live = None;
                        self.video.disconnected(&self.server_key);
                        if let Some((_, handle)) = connecting.take() {
                            tracing::info!(target: "opencord_core::voice", "a newer voice server replaces a connection still being made");
                            handle.abort();
                        }
                        refresh_at = None;
                        self.report(server.channel_id, VoiceConnectionState::Authenticating);
                        let target = voice_target(&server);
                        connecting = Some((server, tokio::spawn(VoiceConnection::connect(target))));
                    }
                    Some(SessionCommand::Music(music)) => {
                        self.music = music;
                        let (gain, _) = music_duck.update(music, Instant::now());
                        self.engine.set_music_volume(self.slot, gain, music.muted);
                        if let Some(live) = &live {
                            live.connection.set_music_muted(music.muted);
                        }
                    }
                    Some(SessionCommand::Stop) | None => {
                        if let Some((_, handle)) = connecting.take() {
                            handle.abort();
                        }
                        // Leaving the call turns its camera off, and ends its
                        // screen share (the server ends its stream).
                        self.video.stop_camera_in(&self.server_key);
                        self.video.stop_screen_in(&self.server_key);
                        self.video.call_ended(&self.server_key);
                        self.engine.remove_call(self.slot);
                        return;
                    }
                },
                result = finished(&mut connecting) => {
                    let (server, result) = result;
                    match result {
                        Ok((connection, events)) => {
                            if let Some(bitrate) = connection.voice_bitrate() {
                                self.engine.set_bitrate(bitrate);
                            }
                            retry_pause = RETRY_MIN;
                            no_route_at = Some(Instant::now() + NO_ROUTE_AFTER);
                            self.report(server.channel_id, VoiceConnectionState::RtcConnecting);
                            let connection = Arc::new(connection);
                            self.video.connected(
                                &self.server_key,
                                server.channel_id,
                                Arc::clone(&connection),
                            );
                            connection.set_music_muted(self.music.muted);
                            live = Some(Live { server, connection, events });
                        }
                        Err(error) => {
                            self.report(
                                server.channel_id,
                                VoiceConnectionState::Disconnected { reason: error.to_string() },
                            );
                            refresh_at = Some(Instant::now() + retry_pause);
                            retry_pause = (retry_pause * 2).min(RETRY_MAX);
                        }
                    }
                }
                Some(frame) = frames.recv() => {
                    if let Some(live) = &live {
                        live.connection.send_audio(audio_frame(frame));
                    }
                }
                event = next_event(&mut live) => {
                    let channel_id = live.as_ref().map_or(0, |live| live.server.channel_id);
                    match event {
                        VoiceEvent::MediaConnected => {
                            no_route_at = None;
                            refresh_at = None;
                            retry_pause = RETRY_MIN;
                            self.report(channel_id, VoiceConnectionState::Connected);
                            if let Some(live) = &live {
                                live.connection.set_speaking(speaking_flags(talking.0, talking.1));
                            }
                        }
                        VoiceEvent::MediaDisconnected => {
                            self.report(channel_id, VoiceConnectionState::Reconnecting);
                            if refresh_at.is_none() {
                                refresh_at = Some(Instant::now() + Duration::from_secs(5));
                            }
                        }
                        VoiceEvent::Audio(audio) => self.engine.receive(
                            self.slot,
                            audio.user_id,
                            audio.timestamp,
                            audio.marker,
                            audio.payload,
                            audio.arrived,
                        ),
                        VoiceEvent::StreamAudio(audio) => self.engine.receive_stream(
                            self.slot,
                            audio.user_id,
                            audio.timestamp,
                            audio.marker,
                            audio.payload,
                            audio.arrived,
                        ),
                        VoiceEvent::MusicAudio(audio) => self.engine.receive_music(
                            self.slot,
                            audio.timestamp,
                            audio.marker,
                            audio.payload,
                            audio.arrived,
                        ),
                        VoiceEvent::Music { active: false } => self.engine.remove_music(self.slot),
                        VoiceEvent::ClientDisconnected { user_id } => {
                            tracing::info!(target: "opencord_core::voice", user = %crate::log::alias::user(user_id), "left the call");
                            self.engine.remove_user(self.slot, user_id);
                        }
                        VoiceEvent::Closed { code } => {
                            tracing::info!(target: "opencord_core::voice", ?code, "the voice connection closed");
                            live = None;
                            music_duck.clear();
                            self.duck_music(&mut music_duck);
                            self.video.disconnected(&self.server_key);
                            no_route_at = None;
                            match code {
                                // Moved, left or replaced: the main server
                                // already has news on the way.
                                Some(close::DISCONNECTED | close::SESSION_REPLACED) => {}
                                Some(close::NODE_SHUTDOWN) => {
                                    self.report(channel_id, VoiceConnectionState::AwaitingEndpoint);
                                    refresh_at = Some(Instant::now() + REFRESH_AFTER_SHUTDOWN);
                                }
                                _ => {
                                    self.report(channel_id, VoiceConnectionState::Reconnecting);
                                    refresh_at = Some(Instant::now());
                                }
                            }
                        }
                        VoiceEvent::Speaking { user_id, flags } => {
                            self.engine.set_priority(self.slot, user_id, flags & speaking::PRIORITY != 0);
                        }
                        VoiceEvent::Stats(stats) => {
                            if let Some(live) = &live {
                                self.stats(&live.server, &stats);
                            }
                        }
                        VoiceEvent::ClientConnected { user_id, .. } => {
                            tracing::info!(target: "opencord_core::voice", user = %crate::log::alias::user(user_id), "joined the call");
                        }
                        VoiceEvent::Resumed
                        | VoiceEvent::UplinkEstimate(_) => {}
                        VoiceEvent::TrackStopped { .. } => {
                            let camera_on = self.video.camera_on_in(&self.server_key);
                            self.video.on_event(&self.server_key, &event);
                            if camera_on && !self.video.camera_on_in(&self.server_key) {
                                self.client.set_voice_video_in(&self.server_key, false);
                            }
                        }
                        video => {
                            self.video.on_event(&self.server_key, &video);
                        }
                    }
                }
                Some(event) = engine_events.recv() => match event {
                    // Only while this call has the microphone; the call it
                    // moved from is told this device stopped.
                    EngineEvent::Talking { talking: now, priority } => {
                        talking = (now, priority);
                        music_duck.talking(now);
                        self.duck_music(&mut music_duck);
                        if let Some(live) = &live {
                            live.connection.set_speaking(speaking_flags(now, priority));
                            self.speaking(&live.server, vec![SpeakingChange {
                                user_id: live.server.user_id,
                                speaking: now,
                            }]);
                        }
                    }
                    EngineEvent::Speaking(changes) => {
                        for &(_, user_id, speaking) in &changes {
                            music_duck.speaking(user_id, speaking);
                        }
                        self.duck_music(&mut music_duck);
                        if let Some(live) = &live {
                            let changes = changes
                                .into_iter()
                                .map(|(_, user_id, speaking)| SpeakingChange { user_id, speaking })
                                .collect();
                            self.speaking(&live.server, changes);
                        }
                    }
                    EngineEvent::StreamDelay { user_id, delay, .. } => {
                        self.video.set_stream_delay(&self.server_key, user_id, delay);
                    }
                    // The engine task has the rest.
                    _ => {}
                },
                _ = camera_check.tick() => {
                    if let Some((server_key, stream_key)) = self.video.screen_ended_in(&self.server_key) {
                        let client = self.client.clone();
                        tokio::spawn(async move {
                            client.delete_stream(&server_key, &stream_key).await;
                        });
                    }
                    if self.video.camera_ended_in(&self.server_key) {
                        self.video.stop_camera_in(&self.server_key);
                        self.client.set_voice_video_in(&self.server_key, false);
                        let _ = self.events.send(MediaEvent::CameraStopped {
                            server_key: self.server_key.clone(),
                            message: "the camera stopped".to_owned(),
                        });
                    }
                }
                () = sleep_until(refresh_at) => {
                    refresh_at = None;
                    let client = self.client.clone();
                    let key = self.server_key.clone();
                    tokio::spawn(async move { client.refresh_voice_server(&key).await });
                }
                () = sleep_until(music_duck.release_at()) => {
                    self.duck_music(&mut music_duck);
                }
                () = sleep_until(no_route_at) => {
                    no_route_at = None;
                    let channel_id = live.as_ref().map_or(0, |live| live.server.channel_id);
                    self.report(channel_id, VoiceConnectionState::NoRoute);
                    refresh_at = Some(Instant::now() + retry_pause);
                    retry_pause = (retry_pause * 2).min(RETRY_MAX);
                }
            }
        }
    }

    fn stats(&self, server: &VoiceServer, stats: &ConnectionStats) {
        let (camera_encoder, screen_encoder) = self.video.encoders();
        let percent = |loss: Option<f32>| loss.map(|loss| loss * 100.0);
        let ping_ms = stats
            .rtt
            .map(|rtt| u32::try_from(rtt.as_millis()).unwrap_or(u32::MAX));
        let loss_in_percent = percent(stats.loss_in);
        // The update download slows down when it hurts the call.
        #[cfg(not(any(target_os = "android", target_os = "ios")))]
        crate::updates::publish_voice_reading(Some(crate::updates::VoiceReading {
            ping_ms,
            loss_in_percent,
        }));
        let _ = self.events.send(MediaEvent::ConnectionStats {
            server_key: server.server_key.clone(),
            channel_id: server.channel_id,
            stats: VoiceStats {
                ping_ms,
                jitter_ms: stats.jitter.map(|jitter| jitter.as_secs_f32() * 1000.0),
                loss_in_percent,
                loss_out_percent: percent(stats.loss_out),
                bitrate_in: stats.bitrate_in,
                bitrate_out: stats.bitrate_out,
                voice_node: voice_node(server),
                camera_encoder,
                screen_encoder,
            },
        });
    }

    fn speaking(&self, server: &VoiceServer, changes: Vec<SpeakingChange>) {
        let _ = self.events.send(MediaEvent::Speaking {
            server_key: server.server_key.clone(),
            channel_id: server.channel_id,
            changes,
        });
    }

    fn report(&self, channel_id: i64, state: VoiceConnectionState) {
        let _ = self.events.send(MediaEvent::ConnectionState {
            server_key: self.server_key.clone(),
            channel_id,
            state,
        });
    }
}

/// The voice gateway's speaking flags while this device talks, or not.
pub(super) fn speaking_flags(talking: bool, priority: bool) -> u32 {
    match (talking, priority) {
        (false, _) => 0,
        (true, false) => speaking::MICROPHONE,
        (true, true) => speaking::MICROPHONE | speaking::PRIORITY,
    }
}

fn voice_target(server: &VoiceServer) -> VoiceTarget {
    VoiceTarget {
        gateway_url: server.gateway_url(),
        certificate_fingerprint: server.certificate_fingerprint.as_slice().try_into().ok(),
        // Without a fingerprint, the node's name is vouched for by an
        // authority: a domain's certificate, a tunnel's or a proxy's.
        authority: Some(crate::tofu::authority()),
        token: server.token.clone(),
        user_id: server.user_id,
        session_id: server.session_id.clone(),
        channel_id: server.channel_id,
    }
}

fn audio_frame(frame: EncodedFrame) -> AudioFrame {
    AudioFrame {
        payload: frame.payload,
        position: frame.position,
        marker: frame.marker,
        audio_level: frame.audio_level,
        voice_activity: true,
    }
}

/// The connection being made, once it is made or fails.
async fn finished(
    connecting: &mut Option<(VoiceServer, Connecting)>,
) -> (
    VoiceServer,
    Result<(VoiceConnection, mpsc::UnboundedReceiver<VoiceEvent>), TransportError>,
) {
    let Some((_, handle)) = connecting.as_mut() else {
        return std::future::pending().await;
    };
    let result = match handle.await {
        Ok(result) => result,
        Err(error) => Err(TransportError::Connect(error.to_string())),
    };
    let (server, _) = connecting.take().expect("a connection was being made");
    (server, result)
}

/// The live connection's next event; a connection whose events ended is
/// closed.
async fn next_event(live: &mut Option<Live>) -> VoiceEvent {
    match live.as_mut() {
        Some(live) => live
            .events
            .recv()
            .await
            .unwrap_or(VoiceEvent::Closed { code: None }),
        None => std::future::pending().await,
    }
}

/// The voice node's host and port, for diagnostics: the endpoint's, or the
/// main server's own.
fn voice_node(server: &VoiceServer) -> String {
    let url = server.gateway_url();
    let rest = url.split_once("://").map_or(url.as_str(), |(_, rest)| rest);
    rest.split('/').next().unwrap_or(rest).to_owned()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_voice_node_is_named_by_its_host_and_port() {
        let server = |endpoint: &str| VoiceServer {
            server_key: "chat.example:7710".to_owned(),
            user_id: 1,
            session_id: String::new(),
            channel_id: 2,
            endpoint: endpoint.to_owned(),
            certificate_fingerprint: Vec::new(),
            token: Vec::new(),
        };
        assert_eq!(voice_node(&server("")), "chat.example:7710");
        assert_eq!(
            voice_node(&server("wss://node-2.example:7711/voice")),
            "node-2.example:7711"
        );
    }

    #[test]
    fn talking_with_the_priority_key_says_so() {
        assert_eq!(speaking_flags(false, false), 0);
        assert_eq!(speaking_flags(false, true), 0);
        assert_eq!(speaking_flags(true, false), speaking::MICROPHONE);
        assert_eq!(
            speaking_flags(true, true),
            speaking::MICROPHONE | speaking::PRIORITY
        );
    }
}
