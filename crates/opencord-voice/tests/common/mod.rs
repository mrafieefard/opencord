//! A voice node on localhost with real clients (opencord-media's
//! transport), for the integration tests. Each test binary uses part of it.
#![allow(dead_code)]

use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::sync::Arc;
use std::sync::atomic::{AtomicU32, AtomicU64, Ordering};
use std::time::{Duration, Instant};

use axum::Router;
use axum::extract::{State, WebSocketUpgrade};
use axum::response::Response;
use axum::routing::get;
use axum::serve::ListenerExt;
use ed25519_dalek::SigningKey;
use futures_util::{SinkExt, StreamExt};
use opencord_common::low_delay::{SEND_BUFFER, limit_unsent};
use opencord_common::video::{FrameMarking, H264_PAYLOAD_TYPE};
use opencord_common::voice::{
    AUDIO_MID, OPUS_PAYLOAD_TYPE, SCREEN_AUDIO_MID, receive_mid, rtc_config,
};
use opencord_common::voice::{MAX_MEDIA_PACKET, MEDIA_PATH};
use opencord_media::transport::{ConnectOptions, VoiceConnection, VoiceEvent, VoiceTarget};
use opencord_proto::internal::v1::VoiceTokenClaims;
use opencord_proto::voice::v1 as voice;
use opencord_proto::voice::v1::Limits;
use opencord_proto::voice::v1::envelope::Payload;
use opencord_voice::node::{NodeConfig, NodeEvent, VoiceNode};
use opencord_voice::token;
use prost::Message as _;
use str0m::config::Fingerprint;
use str0m::ice::IceCreds;
use str0m::media::{MediaKind, Pt};
use str0m::net::{Protocol, Receive};
use str0m::rtp::{ExtensionValues, RtpWrite, Ssrc};
use str0m::{Candidate, Event, Input, Output, Rtc};
use tokio::sync::mpsc::{UnboundedReceiver, UnboundedSender, unbounded_channel};
use tokio::task::JoinHandle;
use tokio_tungstenite::tungstenite::Message;

pub mod publisher;
pub mod relay;

pub const CHANNEL: i64 = 5;
pub const WAIT: Duration = Duration::from_secs(10);
/// `CONNECT`.
pub const CONNECT: u64 = 1 << 16;

/// Tests that measure timing have the machine to themselves; the rest
/// share it.
static MACHINE: tokio::sync::RwLock<()> = tokio::sync::RwLock::const_new(());

pub async fn shared_machine() -> tokio::sync::RwLockReadGuard<'static, ()> {
    MACHINE.read().await
}

pub async fn whole_machine() -> tokio::sync::RwLockWriteGuard<'static, ()> {
    MACHINE.write().await
}

pub struct Node {
    pub node: VoiceNode,
    pub events: UnboundedReceiver<NodeEvent>,
    pub key: SigningKey,
    pub gateway: String,
    /// The media WebSocket's URL.
    pub media: String,
}

pub async fn node() -> Node {
    start_node(true).await
}

/// A node, told the main server's key or not.
pub async fn start_node(knows_key: bool) -> Node {
    start_node_on(knows_key, 0).await
}

/// A node with its media on `udp_port` (0 for any).
pub async fn start_node_on(knows_key: bool, udp_port: u16) -> Node {
    start_node_announcing(knows_key, udp_port, "127.0.0.1").await
}

/// A node that tells clients to send UDP media to `public_address`.
pub async fn start_node_announcing(knows_key: bool, udp_port: u16, public_address: &str) -> Node {
    let key = SigningKey::from_bytes(&[9; 32]);
    let (node, events) = VoiceNode::start(NodeConfig {
        udp_port,
        public_address: Some(public_address.to_owned()),
        verifying_key: knows_key.then(|| key.verifying_key()),
        heartbeat_interval: Duration::from_secs(1),
    })
    .await
    .unwrap();
    let app = Router::new()
        .route("/voice", get(upgrade))
        .route(&format!("/voice{MEDIA_PATH}"), get(upgrade_media))
        .with_state(node.clone());
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = listener.local_addr().unwrap();
    // As the server's media sockets are: little unsent data, so the node's
    // queue, not the kernel, holds what waits.
    let listener = listener.tap_io(|tcp| {
        tcp.set_nodelay(true).unwrap();
        limit_unsent(socket2::SockRef::from(&*tcp), SEND_BUFFER.server).unwrap();
    });
    let gateway = format!("ws://{address}/voice");
    let media = format!("ws://{address}/voice{MEDIA_PATH}");
    tokio::spawn(async move { axum::serve(listener, app).await });
    Node {
        node,
        events,
        key,
        gateway,
        media,
    }
}

async fn upgrade(State(node): State<VoiceNode>, upgrade: WebSocketUpgrade) -> Response {
    upgrade.on_upgrade(move |socket| async move { node.serve(socket).await })
}

/// As the server's routes do it.
async fn upgrade_media(State(node): State<VoiceNode>, upgrade: WebSocketUpgrade) -> Response {
    upgrade
        .max_message_size(MAX_MEDIA_PACKET)
        .max_frame_size(MAX_MEDIA_PACKET)
        .on_upgrade(move |socket| async move { node.serve_media(socket).await })
}

static TOKEN_IDS: AtomicU32 = AtomicU32::new(1);

pub fn token_for(node: &Node, user_id: i64) -> Vec<u8> {
    token_with(node, user_id, CONNECT, None)
}

/// A token with these permissions and limits.
pub fn token_with(node: &Node, user_id: i64, permissions: u64, limits: Option<Limits>) -> Vec<u8> {
    let mut token_id = vec![0u8; 16];
    token_id[..4].copy_from_slice(&TOKEN_IDS.fetch_add(1, Ordering::Relaxed).to_be_bytes());
    token::issue(
        &node.key,
        &VoiceTokenClaims {
            token_id,
            user_id,
            channel_id: CHANNEL,
            session_id: format!("session-{user_id}"),
            permissions,
            limits,
            expires_at_ms: now_ms() + 60_000,
            ..Default::default()
        },
    )
}

pub fn target(node: &Node, user_id: i64, token: Vec<u8>) -> VoiceTarget {
    VoiceTarget {
        gateway_url: node.gateway.clone(),
        certificate_fingerprint: None,
        authority: None,
        token,
        user_id,
        session_id: format!("session-{user_id}"),
        channel_id: CHANNEL,
    }
}

pub async fn join(node: &Node, user_id: i64) -> (VoiceConnection, UnboundedReceiver<VoiceEvent>) {
    join_with(
        node,
        user_id,
        token_for(node, user_id),
        ConnectOptions::default(),
    )
    .await
}

/// Joins with a given token and options, and waits for media.
pub async fn join_with(
    node: &Node,
    user_id: i64,
    token: Vec<u8>,
    options: ConnectOptions,
) -> (VoiceConnection, UnboundedReceiver<VoiceEvent>) {
    let (connection, mut events) =
        VoiceConnection::connect_with(target(node, user_id, token), options)
            .await
            .unwrap();
    wait_for(&mut events, |event| {
        matches!(event, VoiceEvent::MediaConnected)
    })
    .await;
    (connection, events)
}

pub async fn wait_for(
    events: &mut UnboundedReceiver<VoiceEvent>,
    mut pick: impl FnMut(&VoiceEvent) -> bool,
) -> VoiceEvent {
    tokio::time::timeout(WAIT, async {
        loop {
            let event = events.recv().await.expect("the connection ended");
            if pick(&event) {
                return event;
            }
        }
    })
    .await
    .expect("timed out waiting for a voice event")
}

pub fn now_ms() -> i64 {
    i64::try_from(
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_millis(),
    )
    .unwrap()
}

// Raw clients: the voice gateway by hand, and media over the media
// WebSocket through a client str0m the test drives.

pub type RawSocket =
    tokio_tungstenite::WebSocketStream<tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>>;

/// What the client's str0m sees as the media socket's two ends (plan
/// Decision 10).
pub const CLIENT_LABEL: SocketAddr = SocketAddr::new(IpAddr::V4(Ipv4Addr::new(198, 51, 100, 1)), 1);
pub const NODE_LABEL: SocketAddr = SocketAddr::new(IpAddr::V4(Ipv4Addr::new(203, 0, 113, 1)), 443);

pub async fn send_payload(socket: &mut RawSocket, payload: Payload) {
    socket
        .send(Message::Binary(encode(payload).into()))
        .await
        .unwrap();
}

fn encode(payload: Payload) -> Vec<u8> {
    voice::Envelope {
        seq: 0,
        payload: Some(payload),
    }
    .encode_to_vec()
}

pub async fn next_payload(socket: &mut RawSocket) -> Payload {
    loop {
        let message = tokio::time::timeout(WAIT, socket.next())
            .await
            .expect("the node said nothing")
            .expect("the socket ended")
            .unwrap();
        if let Message::Binary(bytes) = message {
            return voice::Envelope::decode(bytes)
                .unwrap()
                .payload
                .expect("an empty envelope");
        }
    }
}

/// Joins by hand, as a client that only wants the node's `Ready`.
pub async fn ready_of(node: &Node, user_id: i64) -> (voice::Ready, RawSocket) {
    let (mut socket, _) = tokio_tungstenite::connect_async(node.gateway.as_str())
        .await
        .unwrap();
    assert!(matches!(next_payload(&mut socket).await, Payload::Hello(_)));
    send_payload(
        &mut socket,
        Payload::Identify(voice::Identify {
            token: token_for(node, user_id),
            user_id,
            session_id: format!("session-{user_id}"),
            channel_id: CHANNEL,
            client_caps: Some(voice::ClientCaps {
                codecs: vec![voice::CodecSupport {
                    codec: voice::Codec::Opus as i32,
                    hardware_encode: false,
                    hardware_decode: false,
                }],
                max_decode_height: 0,
                simulcast: false,
            }),
            max_e2ee_version: 0,
        }),
    )
    .await;
    let Payload::Ready(ready) = next_payload(&mut socket).await else {
        panic!("expected Ready");
    };
    socket.flush().await.unwrap();
    (ready, socket)
}

pub fn media_hello(voice_session_id: &str, media_secret: &[u8]) -> Vec<u8> {
    voice::MediaHello {
        voice_session_id: voice_session_id.to_owned(),
        media_secret: media_secret.to_vec(),
    }
    .encode_to_vec()
}

/// Where the node's media WebSocket listens.
pub fn media_address(node: &Node) -> SocketAddr {
    node.media["ws://".len()..]
        .split('/')
        .next()
        .unwrap()
        .parse()
        .unwrap()
}

/// Opens the media WebSocket and says hello; `receive_buffer` shrinks the
/// client's TCP receive buffer.
pub async fn open_media(
    node: &Node,
    voice_session_id: &str,
    media_secret: &[u8],
    receive_buffer: Option<u32>,
) -> RawSocket {
    open_media_at(
        node,
        media_address(node),
        voice_session_id,
        media_secret,
        receive_buffer,
    )
    .await
}

/// [`open_media`] through `address` (a relay) instead of the node's own.
pub async fn open_media_at(
    node: &Node,
    address: SocketAddr,
    voice_session_id: &str,
    media_secret: &[u8],
    receive_buffer: Option<u32>,
) -> RawSocket {
    let tcp = tokio::net::TcpSocket::new_v4().unwrap();
    if let Some(size) = receive_buffer {
        tcp.set_recv_buffer_size(size).unwrap();
    }
    let stream = tcp.connect(address).await.unwrap();
    let (mut socket, _) = tokio_tungstenite::client_async(
        node.media.as_str(),
        tokio_tungstenite::MaybeTlsStream::Plain(stream),
    )
    .await
    .unwrap();
    socket
        .send(Message::Binary(
            media_hello(voice_session_id, media_secret).into(),
        ))
        .await
        .unwrap();
    socket
}

/// The close code a socket gets next, packets skipped; `None` if it ends
/// without one.
pub async fn close_code(socket: &mut RawSocket) -> Option<u16> {
    tokio::time::timeout(WAIT, async {
        loop {
            match socket.next().await {
                Some(Ok(Message::Close(frame))) => return frame.map(|frame| u16::from(frame.code)),
                Some(Ok(_)) => {}
                Some(Err(_)) | None => return None,
            }
        }
    })
    .await
    .expect("the socket stayed open")
}

/// Whether the socket is still open after `within`, packets skipped.
pub async fn stays_open(socket: &mut RawSocket, within: Duration) -> bool {
    let end = tokio::time::Instant::now() + within;
    loop {
        match tokio::time::timeout_at(end, socket.next()).await {
            Err(_) => return true,
            Ok(Some(Ok(Message::Close(_)) | Err(_)) | None) => return false,
            Ok(Some(Ok(_))) => {}
        }
    }
}

#[derive(Debug)]
pub enum MediaEvent {
    Connected,
    Audio {
        ssrc: u32,
        payload: Vec<u8>,
        at: Instant,
    },
    Video {
        ssrc: u32,
        seq: u64,
        marking: Option<FrameMarking>,
        at: Instant,
    },
    /// The media socket closed, with the node's code if it sent one.
    Closed(Option<u16>),
}

enum Drive {
    Talk(Vec<u8>),
    Hear(u32),
    /// Ready to receive a track on these SSRCs (main, retransmissions).
    Watch(u32, u32),
    /// Carry on over this media socket.
    Socket(Box<RawSocket>),
    /// Read nothing from the media socket for this long.
    PauseReading(Duration),
}

/// A client whose media goes over the media WebSocket alone: the voice
/// gateway by hand, and a str0m `Rtc` as the app builds it, on one path
/// between [`CLIENT_LABEL`] and [`NODE_LABEL`].
pub struct TcpClient {
    pub user_id: i64,
    pub ready: voice::Ready,
    /// Its own half of the transport.
    pub ice_ufrag: String,
    gateway: JoinHandle<()>,
    /// Sends on the voice gateway.
    say: UnboundedSender<Payload>,
    last_seq: Arc<AtomicU64>,
    drive: UnboundedSender<Drive>,
    /// Where its media socket connects: the node, or a relay.
    media_at: SocketAddr,
    pub media: UnboundedReceiver<MediaEvent>,
}

impl Drop for TcpClient {
    fn drop(&mut self) {
        self.gateway.abort();
    }
}

impl TcpClient {
    /// Joins, opens the media socket and starts ICE over it; doesn't wait
    /// for media.
    pub async fn join(node: &Node, user_id: i64) -> Self {
        Self::join_with(node, user_id, None).await
    }

    pub async fn join_with(node: &Node, user_id: i64, receive_buffer: Option<u32>) -> Self {
        Self::start(node, user_id, receive_buffer, media_address(node)).await
    }

    /// Joins with its media socket through `media_at`, a relay.
    pub async fn join_through(node: &Node, user_id: i64, media_at: SocketAddr) -> Self {
        Self::start(node, user_id, None, media_at).await
    }

    async fn start(
        node: &Node,
        user_id: i64,
        receive_buffer: Option<u32>,
        media_at: SocketAddr,
    ) -> Self {
        let (ready, mut gateway) = ready_of(node, user_id).await;
        let credentials = IceCreds::new();
        let mut rtc = rtc_config()
            .set_local_ice_credentials(credentials.clone())
            .build(Instant::now());
        rtc.add_local_candidate(Candidate::host(CLIENT_LABEL, "udp").unwrap())
            .unwrap();
        rtc.add_remote_candidate(Candidate::host(NODE_LABEL, "udp").unwrap());
        let fingerprint = {
            let mut api = rtc.direct_api();
            api.set_remote_ice_credentials(IceCreds {
                ufrag: ready.ice_ufrag.clone(),
                pass: ready.ice_pwd.clone(),
            });
            api.set_remote_fingerprint(Fingerprint {
                hash_func: "sha-256".to_owned(),
                bytes: ready.dtls_fingerprint.clone(),
            });
            api.set_ice_controlling(true);
            api.enable_twcc_feedback();
            api.declare_media(AUDIO_MID.into(), MediaKind::Audio);
            api.declare_stream_tx(Ssrc::from(ready.audio_ssrc), None, AUDIO_MID.into(), None);
            api.declare_media(SCREEN_AUDIO_MID.into(), MediaKind::Audio);
            api.declare_stream_tx(
                Ssrc::from(ready.screen_audio_ssrc),
                None,
                SCREEN_AUDIO_MID.into(),
                None,
            );
            api.start_dtls(true).unwrap();
            api.local_dtls_fingerprint().bytes.clone()
        };
        for participant in &ready.participants {
            hear(&mut rtc, participant.audio_ssrc);
            for track in &participant.tracks {
                watch(&mut rtc, track.ssrc, track.rtx_ssrc);
            }
        }
        send_payload(
            &mut gateway,
            Payload::TransportInfo(voice::TransportInfo {
                ice_ufrag: credentials.ufrag.clone(),
                ice_pwd: credentials.pass,
                dtls_fingerprint: fingerprint,
            }),
        )
        .await;
        let socket = open_media_at(
            node,
            media_at,
            &ready.voice_session_id,
            &ready.media_secret,
            receive_buffer,
        )
        .await;
        let (drive, commands) = unbounded_channel();
        let (events, media) = unbounded_channel();
        let (say, said) = unbounded_channel();
        let last_seq = Arc::new(AtomicU64::new(0));
        let gateway = tokio::spawn(run_gateway(
            gateway,
            said,
            drive.clone(),
            Arc::clone(&last_seq),
        ));
        tokio::spawn(run_media(rtc, socket, ready.audio_ssrc, commands, events));
        Self {
            user_id,
            ready,
            ice_ufrag: credentials.ufrag,
            gateway,
            say,
            last_seq,
            drive,
            media_at,
            media,
        }
    }

    /// Waits for ICE and DTLS over the media socket.
    pub async fn connected(&mut self) {
        self.next_event(|event| matches!(event, MediaEvent::Connected))
            .await;
    }

    /// The next event `pick` takes, within [`WAIT`].
    pub async fn next_event(&mut self, mut pick: impl FnMut(&MediaEvent) -> bool) -> MediaEvent {
        tokio::time::timeout(WAIT, async {
            loop {
                let event = self.media.recv().await.expect("the client stopped");
                if pick(&event) {
                    return event;
                }
            }
        })
        .await
        .expect("timed out waiting for a media event")
    }

    /// Audio that arrives within `within`, and whether the socket closed.
    pub async fn heard(&mut self, within: Duration) -> (Vec<(u32, Vec<u8>, Instant)>, bool) {
        let mut heard = Vec::new();
        let mut closed = false;
        let end = tokio::time::Instant::now() + within;
        while let Ok(Some(event)) = tokio::time::timeout_at(end, self.media.recv()).await {
            match event {
                MediaEvent::Audio { ssrc, payload, at } => heard.push((ssrc, payload, at)),
                MediaEvent::Closed(_) => closed = true,
                MediaEvent::Connected | MediaEvent::Video { .. } => {}
            }
        }
        (heard, closed)
    }

    /// Sends one frame of sound.
    pub fn talk(&self, payload: Vec<u8>) {
        self.drive.send(Drive::Talk(payload)).unwrap();
    }

    pub fn hear(&self, ssrc: u32) {
        self.drive.send(Drive::Hear(ssrc)).unwrap();
    }

    /// Wants `track_id` at a tile `max_height` pixels tall.
    pub fn want(&self, track_id: &str, max_height: u32) {
        let wants = voice::MediaSinkWants {
            wants: vec![voice::SinkWant {
                track_id: track_id.to_owned(),
                max_height,
                ..Default::default()
            }],
            music_muted: false,
        };
        self.say.send(Payload::MediaSinkWants(wants)).unwrap();
    }

    /// Carries on over `socket`, a media socket opened since.
    pub fn switch(&self, socket: RawSocket) {
        self.drive.send(Drive::Socket(Box::new(socket))).unwrap();
    }

    pub fn pause_reading(&self, pause: Duration) {
        self.drive.send(Drive::PauseReading(pause)).unwrap();
    }

    /// Another media socket for this session, opened with its secret.
    pub async fn open_media(&self, node: &Node) -> RawSocket {
        open_media_at(
            node,
            self.media_at,
            &self.ready.voice_session_id,
            &self.ready.media_secret,
            None,
        )
        .await
    }

    /// The voice gateway's connection breaks, without a close.
    pub fn drop_gateway(&self) {
        self.gateway.abort();
    }

    /// Resumes the voice session on a new gateway connection.
    pub async fn resume(&mut self, node: &Node) {
        let (mut socket, _) = tokio_tungstenite::connect_async(node.gateway.as_str())
            .await
            .unwrap();
        assert!(matches!(next_payload(&mut socket).await, Payload::Hello(_)));
        send_payload(
            &mut socket,
            Payload::Resume(voice::Resume {
                voice_session_id: self.ready.voice_session_id.clone(),
                resume_token: self.ready.resume_token.clone(),
                last_seq: self.last_seq.load(Ordering::Relaxed),
            }),
        )
        .await;
        loop {
            match next_payload(&mut socket).await {
                Payload::Resumed(_) => break,
                Payload::ClientConnect(connect) => self.hear(connect.audio_ssrc),
                _ => {}
            }
        }
        self.gateway.abort();
        let (say, said) = unbounded_channel();
        self.say = say;
        self.gateway = tokio::spawn(run_gateway(
            socket,
            said,
            self.drive.clone(),
            Arc::clone(&self.last_seq),
        ));
    }
}

fn hear(rtc: &mut Rtc, ssrc: u32) {
    let mid = receive_mid(ssrc);
    let mut api = rtc.direct_api();
    api.declare_media(mid.as_str().into(), MediaKind::Audio);
    api.expect_stream_rx(Ssrc::from(ssrc), None, mid.as_str().into(), None);
}

/// Receiving a track on `ssrc`, as a TrackUpdate would set up.
fn watch(rtc: &mut Rtc, ssrc: u32, rtx_ssrc: u32) {
    let mid = receive_mid(ssrc);
    let mut api = rtc.direct_api();
    // A track's later updates (its layers) name it again.
    if api.stream_rx(&Ssrc::from(ssrc)).is_some() {
        return;
    }
    api.declare_media(mid.as_str().into(), MediaKind::Video);
    let rtx = (rtx_ssrc != 0).then(|| Ssrc::from(rtx_ssrc));
    api.expect_stream_rx(Ssrc::from(ssrc), rtx, mid.as_str().into(), None);
}

/// Heartbeats the voice gateway, sends what the test says, and has the
/// client hear whoever joins and receive what they publish.
async fn run_gateway(
    mut socket: RawSocket,
    mut said: UnboundedReceiver<Payload>,
    drive: UnboundedSender<Drive>,
    last_seq: Arc<AtomicU64>,
) {
    let mut beat = tokio::time::interval(Duration::from_millis(400));
    let mut nonce = 0;
    loop {
        tokio::select! {
            _ = beat.tick() => {
                nonce += 1;
                let beat = encode(Payload::Heartbeat(voice::Heartbeat {
                    nonce,
                    ..Default::default()
                }));
                if socket.send(Message::Binary(beat.into())).await.is_err() {
                    return;
                }
            }
            Some(payload) = said.recv() => {
                if socket.send(Message::Binary(encode(payload).into())).await.is_err() {
                    return;
                }
            }
            message = socket.next() => {
                let Some(Ok(message)) = message else { return };
                let Message::Binary(bytes) = message else { continue };
                let envelope = voice::Envelope::decode(bytes).unwrap();
                last_seq.fetch_max(envelope.seq, Ordering::Relaxed);
                let next = match envelope.payload {
                    Some(Payload::ClientConnect(connect)) => Drive::Hear(connect.audio_ssrc),
                    Some(Payload::TrackUpdate(voice::TrackUpdate {
                        track: Some(track), ..
                    })) => Drive::Watch(track.ssrc, track.rtx_ssrc),
                    _ => continue,
                };
                if drive.send(next).is_err() {
                    return;
                }
            }
        }
    }
}

/// Moves the client's `Rtc` along over its media socket.
async fn run_media(
    mut rtc: Rtc,
    socket: RawSocket,
    ssrc: u32,
    mut commands: UnboundedReceiver<Drive>,
    events: UnboundedSender<MediaEvent>,
) {
    let mut socket = Some(socket);
    let mut seq: u64 = 1;
    let mut paused_until: Option<tokio::time::Instant> = None;
    loop {
        let timeout = loop {
            match rtc.poll_output().unwrap() {
                Output::Timeout(at) => break at,
                Output::Transmit(transmit) => {
                    if let Some(open) = socket.as_mut() {
                        let packet = Message::Binary(transmit.contents.to_vec().into());
                        if open.send(packet).await.is_err() {
                            socket = None;
                            let _ = events.send(MediaEvent::Closed(None));
                        }
                    }
                }
                Output::Event(Event::Connected) => {
                    let _ = events.send(MediaEvent::Connected);
                }
                Output::Event(Event::RtpPacket(packet))
                    if *packet.header.payload_type == H264_PAYLOAD_TYPE =>
                {
                    let _ = events.send(MediaEvent::Video {
                        ssrc: *packet.header.ssrc,
                        seq: *packet.seq_no,
                        marking: packet.header.ext_vals.user_values.get().copied(),
                        at: Instant::now(),
                    });
                }
                Output::Event(Event::RtpPacket(packet)) => {
                    let _ = events.send(MediaEvent::Audio {
                        ssrc: *packet.header.ssrc,
                        payload: packet.payload.to_vec(),
                        at: Instant::now(),
                    });
                }
                Output::Event(_) => {}
            }
        };
        let reading = paused_until.is_none();
        tokio::select! {
            () = tokio::time::sleep_until(tokio::time::Instant::from_std(timeout)) => {
                rtc.handle_input(Input::Timeout(Instant::now())).unwrap();
            }
            () = sleep_until_maybe(paused_until) => paused_until = None,
            message = next_message(&mut socket), if reading => match message {
                Some(Ok(Message::Binary(data))) => {
                    let input = Input::Receive(
                        Instant::now(),
                        Receive {
                            proto: Protocol::Udp,
                            source: NODE_LABEL,
                            destination: CLIENT_LABEL,
                            contents: data.as_ref().try_into().unwrap(),
                        },
                    );
                    if rtc.accepts(&input) {
                        rtc.handle_input(input).unwrap();
                    }
                }
                Some(Ok(Message::Close(frame))) => {
                    socket = None;
                    let _ = events.send(MediaEvent::Closed(frame.map(|f| u16::from(f.code))));
                }
                Some(Ok(_)) => {}
                Some(Err(_)) | None => {
                    socket = None;
                    let _ = events.send(MediaEvent::Closed(None));
                }
            },
            command = commands.recv() => match command {
                None => return,
                Some(Drive::Talk(payload)) => {
                    let now = Instant::now();
                    let mut api = rtc.direct_api();
                    let stream = api.stream_tx(&Ssrc::from(ssrc)).unwrap();
                    stream
                        .write_rtp(
                            RtpWrite::new(
                                Pt::from(OPUS_PAYLOAD_TYPE),
                                seq.into(),
                                u32::try_from(seq * 960 % (1 << 32)).unwrap(),
                                now,
                                payload,
                            )
                            .ext_vals(ExtensionValues {
                                audio_level: Some(-30),
                                voice_activity: Some(true),
                                ..Default::default()
                            }),
                        );
                    seq += 1;
                }
                Some(Drive::Hear(ssrc)) => hear(&mut rtc, ssrc),
                Some(Drive::Watch(ssrc, rtx_ssrc)) => watch(&mut rtc, ssrc, rtx_ssrc),
                Some(Drive::Socket(new)) => socket = Some(*new),
                Some(Drive::PauseReading(pause)) => {
                    paused_until = Some(tokio::time::Instant::now() + pause);
                }
            },
        }
    }
}

async fn next_message(
    socket: &mut Option<RawSocket>,
) -> Option<Result<Message, tokio_tungstenite::tungstenite::Error>> {
    match socket {
        Some(socket) => socket.next().await,
        None => std::future::pending().await,
    }
}

async fn sleep_until_maybe(at: Option<tokio::time::Instant>) {
    match at {
        Some(at) => tokio::time::sleep_until(at).await,
        None => std::future::pending().await,
    }
}

/// A voice gateway in front of `node` that leaves the media secret out of
/// `Ready`, as a node from before voice over TCP: its URL, and how many
/// media sockets the app asked it for (each is refused).
pub async fn old_gateway(node: &Node) -> (String, Arc<AtomicU32>) {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = listener.local_addr().unwrap();
    let upstream = node.gateway.clone();
    let media = Arc::new(AtomicU32::new(0));
    let counted = Arc::clone(&media);
    tokio::spawn(async move {
        loop {
            let Ok((app, _)) = listener.accept().await else {
                return;
            };
            tokio::spawn(forget_the_secret(
                app,
                upstream.clone(),
                Arc::clone(&counted),
            ));
        }
    });
    (format!("ws://{address}/voice"), media)
}

async fn forget_the_secret(app: tokio::net::TcpStream, upstream: String, media: Arc<AtomicU32>) {
    let mut asked_for_media = false;
    #[expect(
        clippy::result_large_err,
        reason = "tungstenite's handshake callback returns its error response"
    )]
    let see_path = |request: &tokio_tungstenite::tungstenite::handshake::server::Request,
                    response| {
        asked_for_media = request.uri().path().ends_with(MEDIA_PATH);
        Ok(response)
    };
    let Ok(app) = tokio_tungstenite::accept_hdr_async(app, see_path).await else {
        return;
    };
    if asked_for_media {
        media.fetch_add(1, Ordering::SeqCst);
        return;
    }
    let (node, _) = tokio_tungstenite::connect_async(upstream.as_str())
        .await
        .unwrap();
    let (mut to_app, mut from_app) = app.split();
    let (mut to_node, mut from_node) = node.split();
    let up = async {
        while let Some(Ok(message)) = from_app.next().await {
            if to_node.send(message).await.is_err() {
                return;
            }
        }
    };
    let down = async {
        while let Some(Ok(message)) = from_node.next().await {
            let message = match message {
                Message::Binary(bytes) => match voice::Envelope::decode(bytes.clone()) {
                    Ok(mut envelope) => {
                        if let Some(Payload::Ready(ready)) = envelope.payload.as_mut() {
                            ready.media_secret.clear();
                        }
                        Message::Binary(envelope.encode_to_vec().into())
                    }
                    Err(_) => Message::Binary(bytes),
                },
                other => other,
            };
            if to_app.send(message).await.is_err() {
                return;
            }
        }
    };
    // Either side ending ends it.
    tokio::select! {
        () = up => {}
        () = down => {}
    }
}
