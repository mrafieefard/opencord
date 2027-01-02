//! The voice transport (Phase 2 plan §7.1, §7.14): the voice gateway
//! WebSocket for signalling, and one str0m connection for media, in RTP
//! mode, over UDP and, with a node that takes it, over a media WebSocket
//! when UDP doesn't work (voice over TCP). It moves Opus packets and H.264
//! frames; encoding, decoding and mixing are the engines'.
//!
//! A dropped gateway is resumed while media keeps flowing; only a refused
//! resume or a close the node means ends the connection.

use std::net::SocketAddr;
use std::sync::Arc;
use std::time::{Duration, Instant};

use opencord_common::voice::OPUS_PAYLOAD_TYPE;
use opencord_proto::voice::v1 as voice;
use tokio::sync::{mpsc, oneshot};
use voice::envelope::Payload;

use driver::Driver;
use gateway::{GatewayUrl, Next, Socket};
use media::Media;
use transform::{FrameTransform, Identity};

mod assembler;
mod driver;
pub mod gateway;
mod h264;
#[cfg(any(test, feature = "testing"))]
pub mod impairment;
mod links;
mod media;
mod paths;
mod tcp;
pub mod transform;

pub use paths::{
    JOIN_TCP_AFTER, JOIN_UDP_CAP, LOST_AFTER, MEDIA_SILENT_FOR, MOVE_AFTER_SILENT, MediaPath,
    PathTimings, RETRY_UDP_EVERY, RETURN_AT_MOST_EVERY, SILENT_FOR, TCP_SILENT_FOR, UDP_PROVEN_FOR,
    local_candidate,
};

/// How long a dropped gateway is tried again, as long as the node keeps
/// the voice session.
const RESUME_FOR: Duration = Duration::from_secs(30);
const RESUME_PAUSE: Duration = Duration::from_millis(500);
/// How often the network is checked for a change (plan §7.14: back in
/// under 3 s after switching Wi-Fi).
const NETWORK_CHECK: Duration = Duration::from_secs(1);

/// Where to connect, from the main server's `VoiceServerUpdate`.
#[derive(Debug, Clone)]
pub struct VoiceTarget {
    /// The voice gateway, `wss://host:port/voice`.
    pub gateway_url: String,
    /// SHA-256 of the node's certificate, for `wss://`.
    pub certificate_fingerprint: Option<[u8; 32]>,
    /// Without a fingerprint, the certificate authorities that vouch for
    /// the gateway's name: behind a domain with an authority's certificate,
    /// a tunnel or a proxy (Phase 3 plan §7.5).
    pub authority: Option<Authority>,
    pub token: Vec<u8>,
    pub user_id: i64,
    pub session_id: String,
    pub channel_id: i64,
}

/// Certificate authorities to check a gateway's certificate with.
pub type Authority = Arc<dyn rustls::client::danger::ServerCertVerifier>;

/// How a connection treats frames and picks its path; the defaults suit
/// the app.
pub struct ConnectOptions {
    /// Every encoded frame passes through it both ways (plan §13); the
    /// identity when `None`.
    pub transform: Option<Box<dyn FrameTransform>>,
    /// "High quality voice connection": UDP when it works. Off, media
    /// goes over TCP only.
    pub high_quality: bool,
    /// Where UDP media goes instead of the node's candidate (a test's
    /// relay).
    #[cfg(any(test, feature = "testing"))]
    pub media_address: Option<SocketAddr>,
    /// When paths are opened, used and left; tests shorten them.
    #[cfg(any(test, feature = "testing"))]
    pub timings: PathTimings,
}

impl Default for ConnectOptions {
    fn default() -> Self {
        Self {
            transform: None,
            high_quality: true,
            #[cfg(any(test, feature = "testing"))]
            media_address: None,
            #[cfg(any(test, feature = "testing"))]
            timings: PathTimings::default(),
        }
    }
}

/// One Opus frame to send.
#[derive(Debug, Clone)]
pub struct AudioFrame {
    pub payload: Vec<u8>,
    /// The frame's first sample on the sender's 48 kHz capture clock. It
    /// keeps counting through silence, so the RTP timestamps show pauses.
    pub position: u64,
    /// The first frame of a talk spurt.
    pub marker: bool,
    /// -dBov: 0 is loudest, -127 silent.
    pub audio_level: i8,
    pub voice_activity: bool,
}

/// One Opus packet of screen share audio (Phase 2 plan §10.5).
#[derive(Debug, Clone)]
pub struct EncodedScreenAudio {
    pub payload: Vec<u8>,
    /// The frame's first sample on the sender's 48 kHz capture clock.
    pub position: u64,
    /// When that sample was captured: with the video's capture times, what
    /// receivers line sound and picture up by (sender reports).
    pub captured: Instant,
}

/// Someone's Opus packet, as it arrived.
#[derive(Debug, Clone)]
pub struct ReceivedAudio {
    pub user_id: i64,
    pub ssrc: u32,
    pub seq: u64,
    pub timestamp: u32,
    /// The first packet of a talk spurt.
    pub marker: bool,
    pub payload: Arc<[u8]>,
    pub audio_level: Option<i8>,
    pub arrived: Instant,
}

/// What a video track shows.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TrackKind {
    Camera,
    Screen,
    ScreenAudio,
}

/// One simulcast layer of a video track.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Layer {
    /// "l", "m" or "h".
    pub rid: String,
    pub width: u32,
    pub height: u32,
    pub fps: u32,
    /// Bits per second.
    pub max_bitrate: u32,
}

/// A video track to publish.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TrackRequest {
    /// Unique in the channel; pick it at random.
    pub track_id: String,
    pub kind: TrackKind,
    pub layers: Vec<Layer>,
}

/// Why the node refused a track.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum TrackError {
    #[error("the voice gateway is not connected")]
    NotConnected,
    #[error("the node did not answer")]
    NoAnswer,
    /// `reason` is an `opencord.v1.ErrorCode`.
    #[error("the node refused the track: {message}")]
    Refused { reason: i32, message: String },
}

/// One encoded picture of one layer, as NAL units without start codes.
#[derive(Debug, Clone)]
pub struct VideoFrame {
    pub track_id: String,
    /// 0 for the lowest layer.
    pub layer: u8,
    pub keyframe: bool,
    pub width: u16,
    pub height: u16,
    /// When the picture was captured; every layer of it shares this.
    pub captured: Instant,
    pub nal_units: Vec<Vec<u8>>,
}

/// Someone's picture, put back together.
#[derive(Debug, Clone)]
pub struct ReceivedVideo {
    pub user_id: i64,
    pub track_id: String,
    pub layer: u8,
    pub keyframe: bool,
    /// Width and height, from a keyframe.
    pub size: Option<(u16, u16)>,
    /// 90 kHz.
    pub timestamp: u32,
    pub nal_units: Vec<Vec<u8>>,
    pub arrived: Instant,
}

/// Someone else's video track.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RemoteTrack {
    pub track_id: String,
    pub kind: TrackKind,
    pub layers: Vec<Layer>,
    /// The layers its sender produces now, once the node has said.
    pub available: Option<Vec<String>>,
}

/// The source key of the channel's music among received audio: never a
/// user's id (Phase 3 plan §13.3).
pub const MUSIC_SOURCE: i64 = 0;

/// A video this client wants, at the height of its tile (plan §6).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SinkWant {
    pub track_id: String,
    pub max_height: u32,
}

#[derive(Debug, Clone)]
pub enum VoiceEvent {
    /// The path media goes over now; first just before the first
    /// [`VoiceEvent::MediaConnected`], then whenever it changes.
    PathChanged(MediaPath),
    /// ICE and DTLS are up: audio can flow.
    MediaConnected,
    /// The media path broke; the gateway may still be up.
    MediaDisconnected,
    /// The switch went off in a call on a node that takes no TCP: the
    /// call's media ends (`Closed` follows).
    NoTcp,
    /// Joined, or already there when this connection began.
    ClientConnected {
        user_id: i64,
        audio_ssrc: u32,
    },
    ClientDisconnected {
        user_id: i64,
    },
    Audio(ReceivedAudio),
    /// The sound of someone's screen share, watched here (plan §10.5).
    StreamAudio(ReceivedAudio),
    /// The channel's music started or stopped (Phase 3 plan §18.4).
    Music {
        active: bool,
    },
    /// A packet of the channel's music; its `user_id` is [`MUSIC_SOURCE`].
    MusicAudio(ReceivedAudio),
    Speaking {
        user_id: i64,
        flags: u32,
    },
    /// Someone's track as it is now: just published, or its layers
    /// changed. On joining, one for each track already there.
    Track {
        user_id: i64,
        track: RemoteTrack,
    },
    TrackRemoved {
        user_id: i64,
        track_id: String,
    },
    Video(ReceivedVideo),
    /// The node stopped one of this client's tracks; `reason` is an
    /// `opencord.v1.ErrorCode`.
    TrackStopped {
        track_id: String,
        reason: i32,
        message: String,
    },
    /// What to encode of one of this client's tracks (plan §7.10): the
    /// layers anyone needs that the uplink can carry, each one's bitrate
    /// (in the same order), and how far a screen share's main layer comes
    /// down in frame rate and in pixels (shares, 1.0 for all of it). Comes
    /// again whenever any of it changes.
    Encode {
        track_id: String,
        layers: Vec<String>,
        bitrates: Vec<u32>,
        fps_scale: f32,
        size_scale: f32,
    },
    /// Someone lost a picture: make the next frame of that layer a
    /// keyframe.
    KeyframeRequested {
        track_id: String,
        layer: u8,
    },
    /// What the uplink can carry, in bits per second.
    UplinkEstimate(u64),
    /// How the connection to the node is doing, once a second.
    Stats(ConnectionStats),
    /// The gateway dropped and came back without losing anything.
    Resumed,
    /// Over for good. Join again through the main server for another one.
    Closed {
        code: Option<u16>,
    },
}

#[derive(Debug, Clone, thiserror::Error)]
pub enum TransportError {
    #[error("not a voice gateway URL: {0}")]
    Url(String),
    #[error("a secure voice gateway needs its certificate fingerprint")]
    NoFingerprint,
    #[error("could not connect: {0}")]
    Connect(String),
    #[error("the voice node did not answer in time")]
    Timeout,
    #[error("the voice node refused to connect (close {0:?})")]
    Refused(Option<u16>),
    #[error("the voice node's answer was not usable: {0}")]
    Protocol(String),
    #[error("This server doesn't support TCP voice yet.")]
    NoTcp,
}

enum Command {
    Audio(AudioFrame),
    MusicMuted(bool),
    ScreenAudio(EncodedScreenAudio),
    Video(VideoFrame),
    Speaking(u32),
    Publish {
        request: TrackRequest,
        reply: oneshot::Sender<Result<(), TrackError>>,
    },
    Unpublish(String),
    SinkWants(Vec<SinkWant>),
    Keyframe(String),
    #[cfg(any(test, feature = "testing"))]
    Impair {
        inbound: impairment::Impairment,
        outbound: impairment::Impairment,
    },
    HighQuality(bool),
    DropGateway,
    Rebind,
    Close,
}

/// A connected voice session. Dropping it closes it.
pub struct VoiceConnection {
    commands: mpsc::UnboundedSender<Command>,
    audio_ssrc: u32,
    limits: Option<voice::Limits>,
}

impl VoiceConnection {
    /// Identifies with the voice node and starts media. Returns once the
    /// node is ready; [`VoiceEvent::MediaConnected`] follows.
    pub async fn connect(
        target: VoiceTarget,
    ) -> Result<(Self, mpsc::UnboundedReceiver<VoiceEvent>), TransportError> {
        Self::connect_with(target, ConnectOptions::default()).await
    }

    pub async fn connect_with(
        target: VoiceTarget,
        options: ConnectOptions,
    ) -> Result<(Self, mpsc::UnboundedReceiver<VoiceEvent>), TransportError> {
        let url = GatewayUrl::parse(&target.gateway_url)?;
        let mut socket = gateway::open(
            &url,
            target.certificate_fingerprint,
            target.authority.clone(),
        )
        .await?;
        let heartbeat = hello(&mut socket).await?;
        let support = |codec: voice::Codec| voice::CodecSupport {
            codec: codec as i32,
            hardware_encode: false,
            hardware_decode: false,
        };
        gateway::send(
            &mut socket,
            Payload::Identify(voice::Identify {
                token: target.token.clone(),
                user_id: target.user_id,
                session_id: target.session_id.clone(),
                channel_id: target.channel_id,
                client_caps: Some(voice::ClientCaps {
                    codecs: vec![support(voice::Codec::Opus), support(voice::Codec::H264)],
                    max_decode_height: 0,
                    simulcast: true,
                }),
                max_e2ee_version: 0,
            }),
        )
        .await?;
        let ready = ready(&mut socket).await?;
        if !opus_offered(&ready) {
            return Err(TransportError::Protocol(
                "the node offers no Opus this client understands".to_owned(),
            ));
        }
        let transform = options.transform.unwrap_or_else(|| Box::new(Identity));
        let paths = links::PathOptions {
            high_quality: options.high_quality,
            #[cfg(any(test, feature = "testing"))]
            media_address: options.media_address,
            #[cfg(not(any(test, feature = "testing")))]
            media_address: None::<SocketAddr>,
            #[cfg(any(test, feature = "testing"))]
            timings: options.timings,
            #[cfg(not(any(test, feature = "testing")))]
            timings: PathTimings::default(),
        };
        let media = Media::start(
            &url,
            target.certificate_fingerprint,
            target.authority.clone(),
            &ready,
            transform,
            paths,
        )
        .await?;
        gateway::send(
            &mut socket,
            Payload::TransportInfo(voice::TransportInfo {
                ice_ufrag: media.local.ufrag.clone(),
                ice_pwd: media.local.pass.clone(),
                dtls_fingerprint: media.fingerprint.clone(),
            }),
        )
        .await?;
        let (events, receiver) = mpsc::unbounded_channel();
        for participant in &ready.participants {
            let _ = events.send(VoiceEvent::ClientConnected {
                user_id: participant.user_id,
                audio_ssrc: participant.audio_ssrc,
            });
            for track in &participant.tracks {
                if let Some(track) = media::remote_track(track, None) {
                    let _ = events.send(VoiceEvent::Track {
                        user_id: participant.user_id,
                        track,
                    });
                }
            }
        }
        if ready.music.is_some_and(|music| music.active) {
            let _ = events.send(VoiceEvent::Music { active: true });
        }
        let (commands, command_receiver) = mpsc::unbounded_channel();
        let audio_ssrc = ready.audio_ssrc;
        let limits = ready.limits;
        let driver = Driver::new(
            url,
            target.certificate_fingerprint,
            target.authority.clone(),
            &ready,
            heartbeat,
            media,
            events,
        );
        tokio::spawn(driver.run(socket, command_receiver));
        Ok((
            Self {
                commands,
                audio_ssrc,
                limits,
            },
            receiver,
        ))
    }

    /// The SSRC this connection's audio goes out with.
    pub fn audio_ssrc(&self) -> u32 {
        self.audio_ssrc
    }

    /// The channel's voice bitrate in bits per second, as the node said.
    pub fn voice_bitrate(&self) -> Option<u32> {
        self.limits
            .map(|limits| limits.voice_bitrate)
            .filter(|bitrate| *bitrate > 0)
    }

    /// The limits the node gave: camera cap, screen share maximum.
    pub fn limits(&self) -> Option<voice::Limits> {
        self.limits
    }

    pub fn send_audio(&self, frame: AudioFrame) {
        let _ = self.commands.send(Command::Audio(frame));
    }

    pub fn send_screen_audio(&self, frame: EncodedScreenAudio) {
        let _ = self.commands.send(Command::ScreenAudio(frame));
    }

    /// `flags` from [`opencord_common::voice::speaking`].
    pub fn set_speaking(&self, flags: u32) {
        let _ = self.commands.send(Command::Speaking(flags));
    }

    /// Publishes a video track; resolves once the node accepts or refuses
    /// it. Frames go out with [`Self::send_video`] after that.
    pub async fn publish_track(&self, request: TrackRequest) -> Result<(), TrackError> {
        let (reply, answer) = oneshot::channel();
        self.commands
            .send(Command::Publish { request, reply })
            .map_err(|_| TrackError::NotConnected)?;
        answer.await.map_err(|_| TrackError::NoAnswer)?
    }

    pub fn unpublish_track(&self, track_id: &str) {
        let _ = self.commands.send(Command::Unpublish(track_id.to_owned()));
    }

    pub fn send_video(&self, frame: VideoFrame) {
        let _ = self.commands.send(Command::Video(frame));
    }

    /// Whether the channel's music is sent to this client (Phase 3 plan
    /// §18.4): a client that muted it does not receive it.
    pub fn set_music_muted(&self, muted: bool) {
        let _ = self.commands.send(Command::MusicMuted(muted));
    }

    /// The videos this client wants and at what size; the rest are not
    /// sent to it (plan §6).
    pub fn set_sink_wants(&self, wants: Vec<SinkWant>) {
        let _ = self.commands.send(Command::SinkWants(wants));
    }

    /// Asks for a keyframe of a track this client receives: its pictures
    /// could not be decoded, or came before anything was there to decode
    /// them. Paced as the transport's own requests are.
    pub fn request_keyframe(&self, track_id: &str) {
        let _ = self.commands.send(Command::Keyframe(track_id.to_owned()));
    }

    /// Impairs this connection's packets, for tests (plan §15).
    #[cfg(any(test, feature = "testing"))]
    pub fn set_impairment(
        &self,
        inbound: impairment::Impairment,
        outbound: impairment::Impairment,
    ) {
        let _ = self.commands.send(Command::Impair { inbound, outbound });
    }

    /// Turns "High quality voice connection" on or off during the call.
    /// Off, UDP carries on until TCP answers (3 s at most) and then stops;
    /// on, UDP is tried at once. On a node that takes no TCP, turning it
    /// off ends the call's media with [`VoiceEvent::NoTcp`].
    pub fn set_high_quality(&self, on: bool) {
        let _ = self.commands.send(Command::HighQuality(on));
    }

    /// Drops the gateway as a network failure would, to exercise resuming.
    #[doc(hidden)]
    pub fn drop_gateway(&self) {
        let _ = self.commands.send(Command::DropGateway);
    }

    /// Moves media to a new socket as a network change would, to exercise
    /// recovering from one.
    #[doc(hidden)]
    pub fn simulate_network_change(&self) {
        let _ = self.commands.send(Command::Rebind);
    }

    pub fn close(&self) {
        let _ = self.commands.send(Command::Close);
    }

    /// A connection to no voice node, for other crates' tests. Every
    /// track it is asked to publish gets `answer`; each publish and
    /// unpublish is reported on the receiver. Needs a Tokio runtime.
    #[doc(hidden)]
    pub fn stand_in(
        answer: Result<(), TrackError>,
    ) -> (Self, mpsc::UnboundedReceiver<StandInCall>) {
        let (commands, mut received) = mpsc::unbounded_channel();
        let (calls, heard) = mpsc::unbounded_channel();
        tokio::spawn(async move {
            while let Some(command) = received.recv().await {
                let call = match command {
                    Command::Publish { request, reply } => {
                        let _ = reply.send(answer.clone());
                        StandInCall::Published(request.track_id)
                    }
                    Command::Unpublish(track_id) => StandInCall::Unpublished(track_id),
                    _ => continue,
                };
                let _ = calls.send(call);
            }
        });
        let connection = Self {
            commands,
            audio_ssrc: 0,
            limits: None,
        };
        (connection, heard)
    }
}

/// What a [`VoiceConnection::stand_in`] was asked to do, by track id.
#[doc(hidden)]
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum StandInCall {
    Published(String),
    Unpublished(String),
}

impl Drop for VoiceConnection {
    fn drop(&mut self) {
        let _ = self.commands.send(Command::Close);
    }
}

async fn hello(socket: &mut Socket) -> Result<Duration, TransportError> {
    match tokio::time::timeout(gateway::CONNECT_TIMEOUT, gateway::next(socket)).await {
        Ok(Next::Envelope(envelope)) => match envelope.payload {
            Some(Payload::Hello(hello)) => Ok(Duration::from_millis(u64::from(
                hello.heartbeat_interval_ms.max(1_000),
            ))),
            _ => Err(TransportError::Protocol("expected Hello".to_owned())),
        },
        Ok(Next::Closed(code)) => Err(TransportError::Refused(code)),
        Err(_) => Err(TransportError::Timeout),
    }
}

async fn ready(socket: &mut Socket) -> Result<voice::Ready, TransportError> {
    match tokio::time::timeout(gateway::CONNECT_TIMEOUT, gateway::next(socket)).await {
        Ok(Next::Envelope(envelope)) => match envelope.payload {
            Some(Payload::Ready(ready)) => Ok(ready),
            _ => Err(TransportError::Protocol("expected Ready".to_owned())),
        },
        Ok(Next::Closed(code)) => Err(TransportError::Refused(code)),
        Err(_) => Err(TransportError::Timeout),
    }
}

/// Whether the node's Opus is the one this client speaks.
fn opus_offered(ready: &voice::Ready) -> bool {
    ready.codecs.iter().any(|codec| {
        codec.codec == voice::Codec::Opus as i32
            && codec.payload_type == u32::from(OPUS_PAYLOAD_TYPE)
    })
}

fn random<const N: usize>() -> [u8; N] {
    let mut bytes = [0; N];
    getrandom::fill(&mut bytes).expect("the operating system's random source is unavailable");
    bytes
}

fn unix_ms() -> i64 {
    let since = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap_or_default();
    i64::try_from(since.as_millis()).unwrap_or(i64::MAX)
}

/// How the connection to the voice node is doing (Phase 2 §12, connection
/// diagnostics), over the last second.
#[derive(Debug, Clone, Copy, PartialEq, Default)]
pub struct ConnectionStats {
    /// Round trip to the node.
    pub rtt: Option<Duration>,
    /// The largest interarrival jitter among the voices received.
    pub jitter: Option<Duration>,
    /// Share of packets lost on the way here, and on the way out (0–1).
    pub loss_in: Option<f32>,
    pub loss_out: Option<f32>,
    /// Bits per second received and sent, everything included.
    pub bitrate_in: u64,
    pub bitrate_out: u64,
}
