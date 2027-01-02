//! The selective forwarding unit (Phase 2 plan §6), Sans-IO: it never
//! touches a socket or a clock. The node feeds it packets and timeouts and
//! sends what it hands back. One str0m `Rtc` per participant, in RTP mode:
//! packets are forwarded, never decoded.
//!
//! Each participant sends its microphone on [`AUDIO_MID`] with the SSRC the
//! node gave it, unique in the channel. Every other participant receives it
//! on its own media, [`receive_mid`] of that SSRC, so a receiver tells
//! speakers apart by SSRC. A screen share's sound comes on
//! [`SCREEN_AUDIO_MID`] and goes only to those watching that share. Video
//! is in [`video`].

use std::collections::{HashMap, HashSet, VecDeque};
use std::net::SocketAddr;
use std::sync::Arc;
use std::time::{Duration, Instant};

use hmac::{Hmac, KeyInit, Mac};
use opencord_common::voice::{AUDIO_MID, SCREEN_AUDIO_MID, receive_mid, rtc_config};
use sha1::Sha1;
use str0m::bwe::{Bitrate, BweKind};
use str0m::config::{DtlsCert, Fingerprint};
use str0m::crypto::CryptoProvider;
use str0m::ice::{IceCreds, StunMessage};
use str0m::media::{MediaKind, Mid};
use str0m::net::{Protocol, Receive};
use str0m::rtp::{RtpPacket, Ssrc};
use str0m::{Candidate, Event, IceConnectionState, Input, Output, Rtc};

pub use opencord_common::video::VideoKind;
pub use video::{LayerSetup, TrackSetup, Want};

mod allocation;
mod audio;
mod meter;
mod music;
mod pause;
mod video;

pub use music::MusicPacket;

use meter::{RateMeter, TokenBucket};

/// A participant on this node.
pub type PeerId = u64;

/// What decides a participant's audio, from the main server.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct PeerState {
    pub self_mute: bool,
    pub self_deaf: bool,
    pub server_mute: bool,
    pub server_deaf: bool,
    /// No Speak permission, or the AFK channel.
    pub suppress: bool,
}

impl PeerState {
    /// Whether what they say is forwarded.
    pub fn speaks(self) -> bool {
        !(self.self_mute || self.server_mute || self.suppress)
    }

    /// Whether others' audio is sent to them.
    pub fn hears(self) -> bool {
        !(self.self_deaf || self.server_deaf)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PeerSetup {
    pub user_id: i64,
    pub channel_id: i64,
    /// Unique in the channel.
    pub audio_ssrc: u32,
    pub screen_audio_ssrc: u32,
    pub state: PeerState,
}

/// One side of the transport, exchanged over the voice gateway.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Transport {
    pub ice_ufrag: String,
    pub ice_pwd: String,
    /// SHA-256 of the DTLS certificate.
    pub dtls_fingerprint: Vec<u8>,
}

/// A datagram to send.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Transmit {
    pub destination: SocketAddr,
    pub contents: Vec<u8>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SfuEvent {
    /// ICE and DTLS are up: media flows.
    Connected(PeerId),
    /// The media connection was lost.
    Disconnected(PeerId),
    /// The layers of a track anyone needs; the sender stops encoding the
    /// rest (plan §6, `SenderLayerWants`).
    LayerWants {
        peer: PeerId,
        track_id: String,
        rids: Vec<String>,
    },
    /// The layers a track's sender is producing changed.
    LayersAvailable {
        peer: PeerId,
        track_id: String,
        rids: Vec<String>,
    },
    /// A track sent far over its ceiling for too long and was stopped
    /// (plan §6, quality enforcement).
    TrackStopped { peer: PeerId, track_id: String },
}

#[derive(Debug, thiserror::Error)]
pub enum SfuError {
    #[error("no such participant")]
    UnknownPeer,
    #[error("the participant already publishes a track with that id")]
    TrackExists,
    #[error("a track needs at least one layer")]
    NoLayers,
    #[error("the crypto backend could not make a DTLS certificate")]
    NoCertificate,
    #[error("the node's address cannot be an ICE candidate: {0}")]
    Candidate(String),
    #[error(transparent)]
    Rtc(#[from] str0m::RtcError),
}

pub struct Sfu {
    /// What str0m is told each packet arrived at, per address family: the
    /// node binds the unspecified address, and the kernel routes.
    candidate_v4: SocketAddr,
    candidate_v6: SocketAddr,
    crypto: Arc<CryptoProvider>,
    /// One certificate for every participant, so the node's fingerprint is
    /// the same for all.
    dtls_cert: DtlsCert,
    next_id: PeerId,
    peers: HashMap<PeerId, Peer>,
    by_source: HashMap<SocketAddr, PeerId>,
    /// Made-up sources, each one peer's media socket: their packets go to
    /// that peer only, never through the search of every peer.
    labels: HashMap<SocketAddr, PeerId>,
    channels: HashMap<i64, Channel>,
    transmits: VecDeque<Transmit>,
    events: VecDeque<SfuEvent>,
    /// Keyframe requests receivers sent, by the media they are for.
    keyframe_requests: Vec<(PeerId, Mid)>,
    /// When video layers are next chosen; far off without video.
    allocate_at: Instant,
    /// Who watches each screen share, by channel and streamer: screens go
    /// to them only (plan §6).
    stream_viewers: HashMap<(i64, i64), HashSet<i64>>,
    /// Channels' music streams (Phase 3 plan §13.3).
    music: HashMap<i64, music::Music>,
}

struct Peer {
    rtc: Rtc,
    setup: PeerSetup,
    /// Signs this peer's connectivity checks.
    ice_password: String,
    /// Where the client last nominated a path from; media goes there.
    address: Option<SocketAddr>,
    timeout: Instant,
    /// The time its `Rtc` last saw.
    clock: Instant,
    /// Running loudness in -dBov, 0 loudest.
    level: f32,
    /// Per sender: packets not sent to this peer since the last one was,
    /// and how far the sequence numbers it sees lag the sender's.
    forwards: HashMap<PeerId, Forward>,
    /// The same for each sender's screen share sound.
    stream_forwards: HashMap<PeerId, Forward>,
    /// And for the channel's music.
    music_forward: Forward,
    music_muted: bool,
    /// Video it publishes.
    tracks: Vec<video::Track>,
    /// Others' video it can receive.
    sending: Vec<video::Sending>,
    /// Its downlink, from the bandwidth estimator, in bits per second.
    estimate: u64,
    /// When its downlink last showed congestion (the estimate falling fast,
    /// or heavy loss reported), and when a probe was last asked for.
    congested: Option<Instant>,
    probed: Option<Instant>,
    /// Its tries of the lowest layers while it is sent no video.
    starved: video::StarvedTries,
    /// The worst video loss it reported since layers were last chosen, and
    /// its reports smoothed (half the last report, half before).
    reported_loss: Option<f32>,
    smoothed_loss: f32,
    /// What got through when it last reported heavy loss: its budget
    /// while the loss lasts (see [`video`]).
    loss_cap: Option<u64>,
    /// Audio sent to it.
    audio_out: RateMeter,
    /// Media it may send (plan §14).
    inbound: TokenBucket,
    /// Its video while its media socket can't keep up.
    pause: pause::Pause,
}

impl Peer {
    /// Brings its `Rtc` to `now`. str0m stamps what it sends with the time
    /// it last saw, and the bandwidth estimator needs true send times, so a
    /// packet written for it goes in at the right time (to within
    /// [`CLOCK_SLACK`]).
    fn advance(&mut self, now: Instant) {
        if now.saturating_duration_since(self.clock) < CLOCK_SLACK && self.timeout > now {
            return;
        }
        self.clock = now;
        if let Err(error) = self.rtc.handle_input(Input::Timeout(now)) {
            tracing::debug!(%error, "a timeout failed");
        }
    }
}

/// How stale a participant's clock may be when a packet is written for it.
const CLOCK_SLACK: Duration = Duration::from_millis(1);
/// An estimate below this share of the last one is acted on at once.
const ESTIMATE_DROP: f64 = 0.9;

#[derive(Debug, Default, Clone, Copy)]
struct Forward {
    skipped: u64,
    lag: u64,
    /// Taken off the sender's sequence numbers: the receiver's first packet
    /// has a rollover count of 0, as SRTP assumes of a new stream.
    base: Option<u64>,
}

impl Forward {
    /// What the receiver gets for the sender's sequence number `seq`: no
    /// gaps where packets were skipped, rollovers counted from its first.
    fn seq(&mut self, seq: u64) -> u64 {
        self.lag += std::mem::take(&mut self.skipped);
        let seq = seq.saturating_sub(self.lag);
        let base = *self.base.get_or_insert(seq - seq % ROLLOVER);
        seq.saturating_sub(base)
    }
}

/// RTP sequence numbers are 16 bits; SRTP counts their rollovers, and a
/// receiver takes a stream's first packet to have none.
pub(super) const ROLLOVER: u64 = 1 << 16;

#[derive(Default)]
struct Channel {
    peers: Vec<PeerId>,
    loudest: HashSet<PeerId>,
    loudest_at: Option<Instant>,
}

impl Sfu {
    pub fn new(candidate_v4: SocketAddr, candidate_v6: SocketAddr) -> Result<Self, SfuError> {
        let crypto = Arc::new(str0m::crypto::from_feature_flags());
        let dtls_cert = crypto
            .dtls_provider
            .generate_certificate()
            .ok_or(SfuError::NoCertificate)?;
        Ok(Self {
            candidate_v4,
            candidate_v6,
            crypto,
            dtls_cert,
            next_id: 1,
            peers: HashMap::new(),
            by_source: HashMap::new(),
            labels: HashMap::new(),
            channels: HashMap::new(),
            transmits: VecDeque::new(),
            events: VecDeque::new(),
            keyframe_requests: Vec::new(),
            allocate_at: far_future(Instant::now()),
            stream_viewers: HashMap::new(),
            music: HashMap::new(),
        })
    }

    /// Adds a participant; it still needs [`Self::start_peer`] with the
    /// client's half of the transport.
    pub fn add_peer(
        &mut self,
        now: Instant,
        setup: PeerSetup,
    ) -> Result<(PeerId, Transport), SfuError> {
        let credentials = IceCreds::new();
        let mut rtc = rtc_config()
            .set_ice_lite(true)
            .set_local_ice_credentials(credentials.clone())
            .set_crypto_provider(Arc::clone(&self.crypto))
            .set_dtls_cert(self.dtls_cert.clone())
            .enable_bwe(Some(Bitrate::bps(video::INITIAL_ESTIMATE)))
            .set_stats_interval(Some(video::STATS_EVERY))
            .build(now);
        for address in [self.candidate_v4, self.candidate_v6] {
            let candidate = Candidate::host(address, "udp")
                .map_err(|error| SfuError::Candidate(error.to_string()))?;
            rtc.add_local_candidate(candidate);
        }
        let others: Vec<PeerId> = self
            .channels
            .get(&setup.channel_id)
            .map(|channel| channel.peers.clone())
            .unwrap_or_default();
        let fingerprint = {
            let mut api = rtc.direct_api();
            api.enable_twcc_feedback();
            api.declare_media(AUDIO_MID.into(), MediaKind::Audio);
            api.expect_stream_rx(Ssrc::from(setup.audio_ssrc), None, AUDIO_MID.into(), None);
            api.declare_media(SCREEN_AUDIO_MID.into(), MediaKind::Audio);
            api.expect_stream_rx(
                Ssrc::from(setup.screen_audio_ssrc),
                None,
                SCREEN_AUDIO_MID.into(),
                None,
            );
            for other in &others {
                if let Some(peer) = self.peers.get(other) {
                    declare_receive(&mut api, peer.setup.audio_ssrc);
                    declare_receive(&mut api, peer.setup.screen_audio_ssrc);
                }
            }
            if let Some(music) = self.music.get(&setup.channel_id) {
                music::declare_music(&mut api, music.ssrc, music.rtx_ssrc);
            }
            api.local_dtls_fingerprint().bytes.clone()
        };
        let id = self.next_id;
        self.next_id += 1;
        self.peers.insert(
            id,
            Peer {
                rtc,
                setup,
                ice_password: credentials.pass.clone(),
                address: None,
                timeout: now,
                clock: now,
                level: audio::SILENT,
                forwards: HashMap::new(),
                stream_forwards: HashMap::new(),
                music_forward: Forward::default(),
                music_muted: false,
                tracks: Vec::new(),
                sending: Vec::new(),
                estimate: video::INITIAL_ESTIMATE,
                congested: None,
                probed: None,
                starved: video::StarvedTries::default(),
                reported_loss: None,
                smoothed_loss: 0.0,
                loss_cap: None,
                audio_out: RateMeter::default(),
                inbound: TokenBucket::new(now, video::inbound_cap(&[])),
                pause: pause::Pause::default(),
            },
        );
        for other in &others {
            let tracks: Vec<TrackSetup> = self
                .peers
                .get(other)
                .map(|peer| peer.tracks.iter().map(|t| t.setup.clone()).collect())
                .unwrap_or_default();
            for track in &tracks {
                self.declare_sending(id, *other, track);
            }
        }
        self.drain(id);
        for other in &others {
            if let Some(peer) = self.peers.get_mut(other) {
                let mut api = peer.rtc.direct_api();
                declare_receive(&mut api, setup.audio_ssrc);
                declare_receive(&mut api, setup.screen_audio_ssrc);
            }
            self.drain(*other);
        }
        self.channels
            .entry(setup.channel_id)
            .or_default()
            .peers
            .push(id);
        Ok((
            id,
            Transport {
                ice_ufrag: credentials.ufrag,
                ice_pwd: credentials.pass,
                dtls_fingerprint: fingerprint,
            },
        ))
    }

    /// Starts ICE and DTLS with the client's half of the transport.
    pub fn start_peer(&mut self, id: PeerId, remote: Transport) -> Result<(), SfuError> {
        let peer = self.peers.get_mut(&id).ok_or(SfuError::UnknownPeer)?;
        {
            let mut api = peer.rtc.direct_api();
            api.set_remote_ice_credentials(IceCreds {
                ufrag: remote.ice_ufrag,
                pass: remote.ice_pwd,
            });
            api.set_remote_fingerprint(Fingerprint {
                hash_func: "sha-256".to_owned(),
                bytes: remote.dtls_fingerprint,
            });
            api.set_ice_controlling(false);
            api.start_dtls(false)?;
        }
        self.drain(id);
        Ok(())
    }

    /// The client nominated a path from a new address (a network change,
    /// or the first path): media goes there from now. str0m keeps sending
    /// on the first nominated path while it lives, so the old address is
    /// dropped; to make that possible, each followed address becomes a
    /// host candidate in place of the peer-reflexive one ICE made for it.
    fn follow(&mut self, now: Instant, id: PeerId, source: SocketAddr) {
        let Some(peer) = self.peers.get_mut(&id) else {
            return;
        };
        let Ok(followed) = Candidate::host(source, "udp") else {
            return;
        };
        peer.rtc.add_remote_candidate(followed);
        let Some(old) = peer.address.replace(source) else {
            return;
        };
        if let Ok(candidate) = Candidate::host(old, "udp") {
            peer.rtc.direct_api().invalidate_candidate(&candidate);
        }
        self.by_source.remove(&old);
        // Off a media socket: what it paused no longer applies.
        if old != source && self.labels.contains_key(&old) {
            self.leave_pause(now, id);
        }
    }

    /// Whether media for `peer` goes to `address` now.
    pub fn sends_to(&self, peer: PeerId, address: SocketAddr) -> bool {
        self.peers
            .get(&peer)
            .is_some_and(|peer| peer.address == Some(address))
    }

    /// Packets from `source` come from `peer` alone: the node made the
    /// address up for one of its media sockets.
    pub fn bind_source(&mut self, source: SocketAddr, peer: PeerId) {
        self.labels.insert(source, peer);
    }

    /// `source` is no longer anyone's.
    pub fn unbind_source(&mut self, source: SocketAddr) {
        self.labels.remove(&source);
    }

    /// Removes a participant; the others stop receiving its media.
    pub fn remove_peer(&mut self, id: PeerId) {
        let track_ids: Vec<String> = self
            .peers
            .get(&id)
            .map(|peer| {
                peer.tracks
                    .iter()
                    .map(|track| track.setup.track_id.clone())
                    .collect()
            })
            .unwrap_or_default();
        for track_id in track_ids {
            self.unpublish_track(id, &track_id);
        }
        let Some(mut peer) = self.peers.remove(&id) else {
            return;
        };
        peer.rtc.disconnect();
        self.by_source.retain(|_, peer_id| *peer_id != id);
        self.labels.retain(|_, peer_id| *peer_id != id);
        let channel_id = peer.setup.channel_id;
        let others = match self.channels.get_mut(&channel_id) {
            Some(channel) => {
                channel.peers.retain(|peer_id| *peer_id != id);
                channel.loudest.remove(&id);
                channel.peers.clone()
            }
            None => Vec::new(),
        };
        if others.is_empty() {
            self.channels.remove(&channel_id);
        }
        let mids = [
            receive_mid(peer.setup.audio_ssrc),
            receive_mid(peer.setup.screen_audio_ssrc),
        ];
        for other in others {
            if let Some(receiver) = self.peers.get_mut(&other) {
                receiver.forwards.remove(&id);
                receiver.stream_forwards.remove(&id);
                let mut api = receiver.rtc.direct_api();
                for mid in &mids {
                    api.remove_media(mid.as_str().into());
                }
            }
            self.drain(other);
        }
    }

    pub fn set_state(&mut self, id: PeerId, state: PeerState) {
        if let Some(peer) = self.peers.get_mut(&id) {
            peer.setup.state = state;
        }
    }

    pub fn setup(&self, id: PeerId) -> Option<PeerSetup> {
        self.peers.get(&id).map(|peer| peer.setup)
    }

    /// Whether anyone in the channel sends on `ssrc`, audio or video, or
    /// its music does.
    pub fn ssrc_in_use(&self, channel_id: i64, ssrc: u32) -> bool {
        if self.music_ssrc(channel_id) == Some(ssrc)
            || self.music_rtx_ssrc(channel_id) == Some(ssrc)
        {
            return true;
        }
        let Some(channel) = self.channels.get(&channel_id) else {
            return false;
        };
        channel
            .peers
            .iter()
            .filter_map(|id| self.peers.get(id))
            .any(|peer| {
                peer.setup.audio_ssrc == ssrc
                    || peer.setup.screen_audio_ssrc == ssrc
                    || video::uses_ssrc(&peer.tracks, ssrc)
            })
    }

    /// A datagram that arrived from `source`.
    pub fn handle_receive(&mut self, now: Instant, source: SocketAddr, data: &[u8]) {
        let destination = if source.is_ipv4() {
            self.candidate_v4
        } else {
            self.candidate_v6
        };
        let Ok(contents) = data.try_into() else {
            return;
        };
        let input = Input::Receive(
            now,
            Receive {
                proto: Protocol::Udp,
                source,
                destination,
                contents,
            },
        );
        let accepts = |id: &PeerId| self.peers.get(id).is_some_and(|p| p.rtc.accepts(&input));
        let id = if let Some(bound) = self.labels.get(&source).copied() {
            // A media socket speaks for its own peer or for nobody.
            let Some(id) = Some(bound).filter(accepts) else {
                return;
            };
            id
        } else if let Some(id) = self.by_source.get(&source).copied().filter(accepts) {
            id
        } else {
            let Some(id) = self
                .peers
                .iter()
                .find(|(_, peer)| peer.rtc.accepts(&input))
                .map(|(id, _)| *id)
            else {
                return;
            };
            self.by_source.insert(source, id);
            id
        };
        let moved = self.peers.get(&id).is_some_and(|peer| {
            peer.address != Some(source) && signed_nomination(data, &peer.ice_password)
        });
        let handled = self.peers.get_mut(&id).map(|peer| {
            peer.clock = now;
            peer.rtc.handle_input(input)
        });
        if let Some(Err(error)) = handled {
            tracing::debug!(%error, peer = id, "a packet was refused");
        }
        if moved {
            self.follow(now, id, source);
        }
        let packets = self.drain(id);
        for packet in packets {
            self.forward(now, id, &packet);
        }
        self.answer_keyframe_requests(now);
    }

    /// Lets every participant whose timer is due move on.
    pub fn handle_timeout(&mut self, now: Instant) {
        let due: Vec<PeerId> = self
            .peers
            .iter()
            .filter(|(_, peer)| peer.timeout <= now)
            .map(|(id, _)| *id)
            .collect();
        for id in due {
            if let Some(peer) = self.peers.get_mut(&id) {
                peer.advance(now);
            }
            self.drain(id);
        }
        if self.allocate_at <= now {
            self.video_tick(now);
        }
        self.answer_keyframe_requests(now);
    }

    /// When [`Self::handle_timeout`] is next needed.
    pub fn next_timeout(&self) -> Option<Instant> {
        self.peers
            .values()
            .map(|peer| peer.timeout)
            .min()
            .map(|at| at.min(self.allocate_at))
    }

    pub fn poll_transmit(&mut self) -> Option<Transmit> {
        self.transmits.pop_front()
    }

    pub fn poll_event(&mut self) -> Option<SfuEvent> {
        self.events.pop_front()
    }

    /// Everything the participant's `Rtc` wants to do now; returns the RTP
    /// packets it received, to forward.
    fn drain(&mut self, id: PeerId) -> Vec<RtpPacket> {
        let Self {
            peers,
            transmits,
            events,
            keyframe_requests,
            allocate_at,
            ..
        } = self;
        let Some(peer) = peers.get_mut(&id) else {
            return Vec::new();
        };
        let mut packets = Vec::new();
        loop {
            match peer.rtc.poll_output() {
                Ok(Output::Timeout(at)) => {
                    peer.timeout = at;
                    break;
                }
                Ok(Output::Transmit(transmit)) => {
                    if !peer.pause.drops(&transmit.contents) {
                        transmits.push_back(Transmit {
                            destination: transmit.destination,
                            contents: transmit.contents.to_vec(),
                        });
                    }
                }
                Ok(Output::Event(Event::Connected)) => events.push_back(SfuEvent::Connected(id)),
                Ok(Output::Event(Event::IceConnectionStateChange(
                    IceConnectionState::Disconnected,
                ))) => events.push_back(SfuEvent::Disconnected(id)),
                Ok(Output::Event(Event::RtpPacket(packet))) => packets.push(packet),
                Ok(Output::Event(Event::KeyframeRequest(request))) => {
                    keyframe_requests.push((id, request.mid));
                }
                Ok(Output::Event(Event::EgressBitrateEstimate(BweKind::Twcc {
                    estimate, ..
                }))) => {
                    let estimate = estimate.as_u64();
                    // A falling downlink gets its layers chosen again at once.
                    if (estimate as f64) < peer.estimate as f64 * ESTIMATE_DROP {
                        *allocate_at = (*allocate_at).min(peer.clock);
                        peer.congested = Some(peer.clock);
                    }
                    peer.estimate = estimate;
                }
                Ok(Output::Event(Event::MediaEgressStats(stats))) => {
                    let loss = peer
                        .sending
                        .iter_mut()
                        .find(|sending| sending.receives_on(&stats.mid))
                        .zip(stats.remote.as_ref())
                        .and_then(|(sending, remote)| {
                            sending.loss_since_last_report(
                                *remote.maximum_sequence_number,
                                remote.packets_lost,
                            )
                        });
                    if let Some(loss) = loss {
                        peer.starved.reported(loss);
                        // One report covers a second of packets at most;
                        // alone it is noisy.
                        peer.smoothed_loss = (peer.smoothed_loss + loss) / 2.0;
                        if peer.smoothed_loss >= video::LOSSY {
                            let worst = peer.reported_loss.map_or(loss, |seen| seen.max(loss));
                            peer.reported_loss = Some(worst);
                            *allocate_at = (*allocate_at).min(peer.clock);
                            peer.congested = Some(peer.clock);
                        }
                    }
                }
                Ok(Output::Event(_)) => {}
                Err(error) => {
                    tracing::debug!(%error, peer = id, "the connection failed");
                    peer.timeout = far_future(peer.timeout);
                    events.push_back(SfuEvent::Disconnected(id));
                    break;
                }
            }
        }
        packets
    }

    /// Sends what a participant sent on to everyone who should get it.
    fn forward(&mut self, now: Instant, sender: PeerId, packet: &RtpPacket) {
        let Some(from) = self.peers.get_mut(&sender) else {
            return;
        };
        let ssrc = *packet.header.ssrc;
        if ssrc == from.setup.audio_ssrc {
            if from.inbound.take(now, packet.payload.len()) {
                self.forward_audio(now, sender, packet);
            }
            return;
        }
        if ssrc == from.setup.screen_audio_ssrc {
            if from.inbound.take(now, packet.payload.len()) {
                self.forward_screen_audio(now, sender, packet);
            }
            return;
        }
        self.forward_video(now, sender, packet);
    }
}

/// Media to receive `ssrc`'s audio on.
fn declare_receive(api: &mut str0m::change::DirectApi<'_>, ssrc: u32) {
    let mid = receive_mid(ssrc);
    api.declare_media(mid.as_str().into(), MediaKind::Audio);
    api.declare_stream_tx(Ssrc::from(ssrc), None, mid.as_str().into(), None);
}

/// A broken connection waits for removal instead of spinning.
fn far_future(now: Instant) -> Instant {
    now + Duration::from_secs(3600)
}

/// Whether `data` is a binding request nominating a path, signed with the
/// peer's ICE password: proof the client itself chose that path. Anyone
/// can send a packet from any address; only the client can sign it.
fn signed_nomination(data: &[u8], password: &str) -> bool {
    // STUN messages start with two zero bits; media and DTLS never do.
    if data.first().is_none_or(|first| *first > 1) {
        return false;
    }
    let Ok(message) = StunMessage::parse(data) else {
        return false;
    };
    message.is_binding_request()
        && message.use_candidate()
        && message.verify(password.as_bytes(), hmac_sha1)
}

fn hmac_sha1(key: &[u8], parts: &[&[u8]]) -> [u8; 20] {
    let mut mac = Hmac::<Sha1>::new_from_slice(key).expect("HMAC takes keys of any length");
    for part in parts {
        mac.update(part);
    }
    mac.finalize().into_bytes().into()
}

#[cfg(test)]
mod tests;
