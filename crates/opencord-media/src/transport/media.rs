//! The client's str0m connection and its UDP socket: Opus packets and
//! H.264 frames out, the same back in, encoded frames passing through the
//! frame transform both ways (plan §13).

use std::collections::HashMap;
use std::time::{Duration, Instant};

use opencord_common::rate::RateMeter;
use opencord_common::video::{FrameMarking, H264_PAYLOAD_TYPE, video_mid};
use opencord_common::voice::{
    AUDIO_MID, OPUS_PAYLOAD_TYPE, SCREEN_AUDIO_MID, receive_mid, rtc_config,
};
use opencord_proto::voice::v1 as voice;
use str0m::bwe::{Bitrate, BweKind};
use str0m::config::Fingerprint;
use str0m::ice::IceCreds;
use str0m::media::{KeyframeRequestKind, MediaKind, Mid, Pt};
use str0m::net::{Protocol, Receive};
use str0m::rtp::{ExtensionValues, RtpPacket, RtpWrite, Ssrc};
use str0m::{Event, IceConnectionState, Input, Output, Rtc};
use tokio::sync::mpsc;

use super::assembler::{Assembled, FrameAssembler, VideoPacket};
use super::gateway::GatewayUrl;
use super::h264::packetize;
#[cfg(any(test, feature = "testing"))]
use super::links::Routed;
use super::links::{Links, PathOptions, TcpTarget};
use super::paths::{MediaPath, PathId};
use super::tcp::VideoGate;
use super::transform::FrameTransform;
use super::{
    AudioFrame, ConnectionStats, EncodedScreenAudio, Layer, MUSIC_SOURCE, ReceivedAudio,
    ReceivedVideo, RemoteTrack, TrackKind, TrackRequest, TransportError, VideoFrame, VoiceEvent,
    random,
};
use crate::video::priorities::{Planner, Sending, TrackPlan};

/// The most payload bytes in a video packet: room, under str0m's
/// 1150-byte datagram target, for the RTP header, its extensions, SRTP's
/// tag and a retransmission's sequence number.
const MAX_VIDEO_PAYLOAD: usize = 1080;
/// Five seconds of 20 ms audio packets.
const UNKNOWN_AUDIO_TOLD_AFTER: u32 = 250;
/// Where the uplink estimate starts.
const INITIAL_UPLINK: u64 = 1_000_000;
/// A stream still waiting for a keyframe asks again this often.
const KEYFRAME_AGAIN: Duration = Duration::from_secs(1);
/// Voice when the node gave no bitrate.
const VOICE_BITRATE: u64 = 64_000;
/// An uplink that wants more than its estimate gets probed this often,
/// once its estimate has not fallen fast for [`CALM`]: str0m keeps its
/// estimate at 1.5 times what is sent and seldom probes on its own.
const PROBE_EVERY: Duration = Duration::from_secs(5);
const CALM: Duration = Duration::from_secs(2);
/// While a screen is shared, an uplink with no congestion for this long is
/// taken to have room for what is wanted: its estimate starts again above
/// that ([`TRUST_MARGIN`]). A still screen sends almost nothing, so the
/// estimate would otherwise grow only a quarter a second, and the share
/// started at a third of its frame rate. If the room is not there, the
/// estimate falls and the plan cuts, and it is not trusted again for this
/// long. The plan keeps a still screen on what it sends meanwhile.
const TRUST_AFTER: Duration = Duration::from_secs(30);
const TRUST_MARGIN: f64 = 1.5;
/// An estimate below this share of the last one means congestion.
const ESTIMATE_DROP: f64 = 0.9;
/// Room for voice is kept for someone who sent audio this recently: a
/// talker's voice is never starved, and a silent participant's video does
/// not give way to voice that is not there.
const TALKING: Duration = Duration::from_secs(10);
/// How often the connection's statistics are reported.
const STATS_EVERY: Duration = Duration::from_secs(1);
/// With a node that takes TCP, ICE checks the path in use every second
/// (Decision 6) and gives up as late as with str0m's defaults (Task 1).
const STUN_RTO: Duration = Duration::from_secs(1);
const STUN_RETRANSMITS: usize = 22;

/// The client's str0m connection and its paths.
pub(super) struct Media {
    pub rtc: Rtc,
    /// Its UDP socket and media socket.
    pub links: Links,
    pub local: IceCreds,
    pub fingerprint: Vec<u8>,
    audio_ssrc: u32,
    next_seq: u64,
    /// The RTP timestamp of capture position 0.
    timestamp_base: u32,
    /// This client's screen share sound: its own stream, sequence and
    /// clock.
    screen_audio_ssrc: u32,
    screen_next_seq: u64,
    screen_timestamp_base: u32,
    users_by_ssrc: HashMap<u32, i64>,
    /// Packets from audio sources nobody in the call sends on: a moment of
    /// it is someone joining; seconds of it, someone nobody hears.
    unknown_ssrcs: HashMap<u32, u32>,
    /// Whose screen share sound arrives on each SSRC.
    streams_by_ssrc: HashMap<u32, i64>,
    /// The channel's music, while it has a stream (Phase 3 plan §18.4).
    music_ssrc: Option<u32>,
    pub timeout: Instant,
    transform: Box<dyn FrameTransform>,
    /// Tracks this client publishes.
    outgoing: Vec<Outgoing>,
    /// Others' tracks, by the SSRC they arrive on.
    incoming: HashMap<u32, Incoming>,
    /// The 90 kHz video clock: its value when the connection started.
    video_base: u32,
    video_start: Instant,
    uplink: Uplink,
    planner: Planner,
    stats: StatsWindow,
    #[cfg(any(test, feature = "testing"))]
    shims: Option<Shims>,
}

/// What the connection's statistics are made from between two reports.
#[derive(Default)]
struct StatsWindow {
    /// The last report's time and byte counts, received and sent.
    last: Option<(Instant, u64, u64)>,
    /// Each received voice's interarrival jitter, by SSRC.
    jitter: HashMap<u32, Jitter>,
}

/// RFC 3550's interarrival jitter (§6.4.1, A.8) of one stream of 48 kHz
/// RTP: how much its packets' spacing on arrival differs from their spacing
/// when sent, smoothed over 16 packets.
#[derive(Debug, Default, Clone, Copy)]
struct Jitter {
    /// The previous packet's arrival and RTP timestamp.
    last: Option<(Instant, u32)>,
    /// In seconds.
    value: f64,
}

impl Jitter {
    fn arrived(&mut self, at: Instant, timestamp: u32) {
        if let Some((last_at, last_timestamp)) = self.last {
            let arrival = at.saturating_duration_since(last_at).as_secs_f64();
            let sent = f64::from(timestamp.wrapping_sub(last_timestamp) as i32) / 48_000.0;
            self.value += ((arrival - sent).abs() - self.value) / 16.0;
        }
        self.last = Some((at, timestamp));
    }
}

struct Outgoing {
    track_id: String,
    kind: TrackKind,
    mid: String,
    /// In the node's order: lowest first.
    layers: Vec<OutLayer>,
    /// The layers as asked for, in the same order.
    specs: Vec<Layer>,
    /// What the publisher was last told to encode.
    plan: Option<TrackPlan>,
}

struct OutLayer {
    rid: String,
    ssrc: u32,
    next_seq: u64,
    /// The node says someone needs it.
    wanted: bool,
    /// What it sends, for the planner (encoders send under their targets).
    sent: RateMeter,
    /// Frames skipped while the media socket holds old video.
    gate: VideoGate,
}

/// What the uplink estimator knows and was asked for.
struct Uplink {
    estimate: u64,
    /// Voice and the video the node wants.
    desired: u64,
    voice: u64,
    /// When audio last went out.
    talked: Option<Instant>,
    congested: Option<Instant>,
    probed: Option<Instant>,
}

struct Incoming {
    user_id: i64,
    track_id: String,
    assembler: FrameAssembler,
    keyframe_asked: Option<Instant>,
}

/// Packets held back both ways, each with the path it came or goes on.
#[cfg(any(test, feature = "testing"))]
struct Shims {
    inbound: super::impairment::Shim<Routed>,
    outbound: super::impairment::Shim<Routed>,
}

/// A track as the node describes it, if this client can show it.
pub(super) fn remote_track(
    track: &voice::Track,
    available: Option<Vec<String>>,
) -> Option<RemoteTrack> {
    let kind = match voice::TrackKind::try_from(track.kind) {
        Ok(voice::TrackKind::Camera) => TrackKind::Camera,
        Ok(voice::TrackKind::Screen) => TrackKind::Screen,
        Ok(voice::TrackKind::ScreenAudio) => TrackKind::ScreenAudio,
        _ => return None,
    };
    Some(RemoteTrack {
        track_id: track.track_id.clone(),
        kind,
        layers: track
            .layers
            .iter()
            .map(|layer| Layer {
                rid: layer.rid.clone(),
                width: layer.width,
                height: layer.height,
                fps: layer.fps,
                max_bitrate: layer.max_bitrate,
            })
            .collect(),
        available,
    })
}

impl Media {
    /// Media goes to the node's candidate, or to the gateway's host when
    /// the candidate leaves its address empty ("the host you reached the
    /// voice gateway with"). A node that sends a media secret takes media
    /// over the media socket too, at the gateway's host.
    pub async fn start(
        gateway: &GatewayUrl,
        fingerprint: Option<[u8; 32]>,
        authority: Option<super::Authority>,
        ready: &voice::Ready,
        transform: Box<dyn FrameTransform>,
        options: PathOptions,
    ) -> Result<Self, TransportError> {
        let takes_tcp = !ready.media_secret.is_empty();
        if !takes_tcp && !options.high_quality {
            return Err(TransportError::Protocol(
                "the node takes no media over TCP".to_owned(),
            ));
        }
        let udp_host = match ready.candidates.first() {
            Some(candidate) => {
                let host = if candidate.ip.is_empty() {
                    gateway.address.host.clone()
                } else {
                    candidate.ip.clone()
                };
                let port = u16::try_from(candidate.port)
                    .map_err(|_| TransportError::Protocol("a media port out of range".to_owned()));
                match port {
                    Ok(port) => Some((host, port)),
                    Err(error) if !takes_tcp => return Err(error),
                    Err(error) => {
                        tracing::warn!(%error, "voice media has no UDP address");
                        None
                    }
                }
            }
            None if !takes_tcp => {
                return Err(TransportError::Protocol("no media address".to_owned()));
            }
            None => None,
        };

        let now = Instant::now();
        let local = IceCreds::new();
        let mut config = rtc_config()
            .set_local_ice_credentials(local.clone())
            .enable_bwe(Some(Bitrate::bps(INITIAL_UPLINK)))
            .set_stats_interval(Some(STATS_EVERY));
        if takes_tcp {
            config.set_max_stun_rto(STUN_RTO);
            config.set_max_stun_retransmits(STUN_RETRANSMITS);
        }
        let mut rtc = config.build(now);
        let target = TcpTarget {
            url: gateway.clone(),
            fingerprint,
            authority,
            session_id: ready.voice_session_id.clone(),
            secret: ready.media_secret.clone(),
        };
        let links = Links::start(
            &mut rtc,
            takes_tcp,
            udp_host,
            target,
            options,
            INITIAL_UPLINK,
        )
        .await?;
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
            for participant in &ready.participants {
                hear(&mut api, participant.audio_ssrc);
                if participant.screen_audio_ssrc != 0 {
                    hear(&mut api, participant.screen_audio_ssrc);
                }
            }
            if let Some(music) = ready.music.filter(|music| music.active) {
                hear_music(&mut api, music.ssrc, music.rtx_ssrc);
            }
            api.start_dtls(true)
                .map_err(|error| TransportError::Connect(error.to_string()))?;
            api.local_dtls_fingerprint().bytes.clone()
        };
        let mut media = Self {
            rtc,
            links,
            local,
            fingerprint,
            audio_ssrc: ready.audio_ssrc,
            next_seq: u64::from(u16::from_ne_bytes(random::<2>())),
            timestamp_base: u32::from_ne_bytes(random::<4>()),
            screen_audio_ssrc: ready.screen_audio_ssrc,
            screen_next_seq: u64::from(u16::from_ne_bytes(random::<2>())),
            screen_timestamp_base: u32::from_ne_bytes(random::<4>()),
            unknown_ssrcs: HashMap::new(),
            users_by_ssrc: ready
                .participants
                .iter()
                .map(|p| (p.audio_ssrc, p.user_id))
                .collect(),
            streams_by_ssrc: ready
                .participants
                .iter()
                .filter(|p| p.screen_audio_ssrc != 0)
                .map(|p| (p.screen_audio_ssrc, p.user_id))
                .collect(),
            music_ssrc: ready
                .music
                .filter(|music| music.active)
                .map(|music| music.ssrc),
            timeout: now,
            transform,
            outgoing: Vec::new(),
            incoming: HashMap::new(),
            video_base: u32::from_ne_bytes(random::<4>()),
            video_start: now,
            uplink: Uplink {
                estimate: INITIAL_UPLINK,
                desired: 0,
                voice: ready
                    .limits
                    .map(|limits| u64::from(limits.voice_bitrate))
                    .filter(|bitrate| *bitrate > 0)
                    .unwrap_or(VOICE_BITRATE),
                talked: None,
                congested: None,
                probed: None,
            },
            planner: Planner::new(),
            stats: StatsWindow::default(),
            #[cfg(any(test, feature = "testing"))]
            shims: None,
        };
        for participant in &ready.participants {
            for track in &participant.tracks {
                media.watch(participant.user_id, track);
            }
        }
        Ok(media)
    }

    /// Someone joined: their voice on `ssrc`, their screen share's sound
    /// (when watched) on `screen_ssrc`.
    pub fn hear(&mut self, user_id: i64, ssrc: u32, screen_ssrc: u32) {
        self.users_by_ssrc.insert(ssrc, user_id);
        self.unknown_ssrcs.remove(&ssrc);
        let mut api = self.rtc.direct_api();
        hear(&mut api, ssrc);
        if screen_ssrc != 0 {
            self.streams_by_ssrc.insert(screen_ssrc, user_id);
            hear(&mut api, screen_ssrc);
        }
    }

    /// The channel's music stream started, on an SSRC and the one its lost
    /// packets come again on (0 for none), or ended.
    pub fn set_music(&mut self, stream: Option<(u32, u32)>) {
        let ssrc = stream.map(|(ssrc, _)| ssrc);
        if self.music_ssrc == ssrc {
            return;
        }
        let mut api = self.rtc.direct_api();
        if let Some(old) = self.music_ssrc.take() {
            api.remove_media(receive_mid(old).as_str().into());
            self.stats.jitter.remove(&old);
        }
        if let Some((new, rtx)) = stream {
            hear_music(&mut api, new, rtx);
        }
        self.music_ssrc = ssrc;
    }

    /// Someone left: their audio and video go.
    pub fn forget(&mut self, user_id: i64) {
        let gone: Vec<u32> = self
            .users_by_ssrc
            .iter()
            .chain(&self.streams_by_ssrc)
            .filter(|(_, user)| **user == user_id)
            .map(|(ssrc, _)| *ssrc)
            .collect();
        for ssrc in gone {
            self.users_by_ssrc.remove(&ssrc);
            self.streams_by_ssrc.remove(&ssrc);
            self.stats.jitter.remove(&ssrc);
            self.rtc
                .direct_api()
                .remove_media(receive_mid(ssrc).as_str().into());
        }
        let tracks: Vec<u32> = self
            .incoming
            .iter()
            .filter(|(_, incoming)| incoming.user_id == user_id)
            .map(|(ssrc, _)| *ssrc)
            .collect();
        for ssrc in tracks {
            self.incoming.remove(&ssrc);
            self.rtc
                .direct_api()
                .remove_media(receive_mid(ssrc).as_str().into());
        }
    }

    /// Gets ready to receive someone's track.
    pub fn watch(&mut self, user_id: i64, track: &voice::Track) {
        if track.ssrc == 0 || self.incoming.contains_key(&track.ssrc) {
            return;
        }
        let mid = receive_mid(track.ssrc);
        let rtx = (track.rtx_ssrc != 0).then(|| Ssrc::from(track.rtx_ssrc));
        let mut api = self.rtc.direct_api();
        api.declare_media(mid.as_str().into(), MediaKind::Video);
        api.expect_stream_rx(Ssrc::from(track.ssrc), rtx, mid.as_str().into(), None);
        self.incoming.insert(
            track.ssrc,
            Incoming {
                user_id,
                track_id: track.track_id.clone(),
                assembler: FrameAssembler::default(),
                keyframe_asked: None,
            },
        );
    }

    pub fn unwatch(&mut self, user_id: i64, track_id: &str) {
        let found = self
            .incoming
            .iter()
            .find(|(_, incoming)| incoming.user_id == user_id && incoming.track_id == track_id)
            .map(|(ssrc, _)| *ssrc);
        if let Some(ssrc) = found {
            self.incoming.remove(&ssrc);
            self.rtc
                .direct_api()
                .remove_media(receive_mid(ssrc).as_str().into());
        }
    }

    /// Starts sending a track the node accepted, on the SSRCs it gave;
    /// `requested` is what was asked for.
    pub fn publish(
        &mut self,
        requested: &TrackRequest,
        layers: &[voice::LayerSsrc],
        events: &mpsc::UnboundedSender<VoiceEvent>,
    ) {
        let Some(first) = layers.first() else {
            return;
        };
        let mid = video_mid(first.ssrc);
        let mut api = self.rtc.direct_api();
        api.declare_media(mid.as_str().into(), MediaKind::Video);
        for layer in layers {
            let rtx = (layer.rtx_ssrc != 0).then(|| Ssrc::from(layer.rtx_ssrc));
            api.declare_stream_tx(
                Ssrc::from(layer.ssrc),
                rtx,
                mid.as_str().into(),
                Some(layer.rid.as_str().into()),
            );
        }
        let spec = |rid: &str| {
            requested
                .layers
                .iter()
                .find(|asked| asked.rid == rid)
                .cloned()
                .unwrap_or_else(|| Layer {
                    rid: rid.to_owned(),
                    width: 0,
                    height: 0,
                    fps: 0,
                    max_bitrate: 0,
                })
        };
        self.outgoing.push(Outgoing {
            track_id: requested.track_id.clone(),
            kind: requested.kind,
            mid,
            layers: layers
                .iter()
                .map(|layer| OutLayer {
                    rid: layer.rid.clone(),
                    ssrc: layer.ssrc,
                    next_seq: u64::from(u16::from_ne_bytes(random::<2>())),
                    wanted: true,
                    sent: RateMeter::default(),
                    gate: VideoGate::default(),
                })
                .collect(),
            specs: layers.iter().map(|layer| spec(&layer.rid)).collect(),
            plan: None,
        });
        self.update_desired();
        self.replan(Instant::now(), events);
    }

    /// The layers of a track the node says anyone needs.
    pub fn set_wanted(
        &mut self,
        track_id: &str,
        rids: &[String],
        events: &mpsc::UnboundedSender<VoiceEvent>,
    ) {
        if let Some(track) = self
            .outgoing
            .iter_mut()
            .find(|track| track.track_id == track_id)
        {
            for layer in &mut track.layers {
                layer.wanted = rids.contains(&layer.rid);
            }
        }
        self.update_desired();
        self.replan(Instant::now(), events);
    }

    /// The estimator probes up to what the wanted layers and voice take,
    /// so a layer cut for lack of room comes back once there is room.
    fn update_desired(&mut self) {
        let video: u64 = self
            .outgoing
            .iter()
            .flat_map(|track| track.layers.iter().zip(&track.specs))
            .filter(|(layer, _)| layer.wanted)
            .map(|(_, spec)| u64::from(spec.max_bitrate))
            .sum();
        let desired = if video > 0 {
            video + self.uplink.voice
        } else {
            0
        };
        self.uplink.desired = desired;
        self.rtc.bwe().set_desired_bitrate(Bitrate::bps(desired));
    }

    /// Once a second: a probe if the uplink wants more than it has, and a
    /// step back up for the publisher once there is room.
    pub fn tick(&mut self, now: Instant, events: &mpsc::UnboundedSender<VoiceEvent>) {
        self.probe_if_limited(now);
        self.replan(now, events);
    }

    /// What each track should encode (plan §7.10); the publisher hears of
    /// every change.
    fn replan(&mut self, now: Instant, events: &mpsc::UnboundedSender<VoiceEvent>) {
        let wanted: Vec<Vec<bool>> = self
            .outgoing
            .iter()
            .map(|track| track.layers.iter().map(|layer| layer.wanted).collect())
            .collect();
        let sent: Vec<Vec<u64>> = self
            .outgoing
            .iter()
            .map(|track| {
                track
                    .layers
                    .iter()
                    .map(|layer| layer.sent.bits_per_second(now))
                    .collect()
            })
            .collect();
        let tracks: Vec<Sending<'_>> = self
            .outgoing
            .iter()
            .zip(&wanted)
            .zip(&sent)
            .map(|((track, wanted), sent)| Sending {
                kind: track.kind,
                layers: &track.specs,
                wanted,
                sent,
            })
            .collect();
        let talking = self
            .uplink
            .talked
            .is_some_and(|at| now.saturating_duration_since(at) < TALKING);
        let voice = if talking { self.uplink.voice } else { 0 };
        let plans = self
            .planner
            .update(now, self.uplink.estimate, voice, &tracks);
        for (track, plan) in self.outgoing.iter_mut().zip(plans) {
            if track.plan.as_ref() == Some(&plan) {
                continue;
            }
            let (layers, bitrates) = track
                .layers
                .iter()
                .zip(plan.active.iter().zip(&plan.bitrates))
                .filter(|(_, (on, _))| **on)
                .map(|(layer, (_, bitrate))| (layer.rid.clone(), *bitrate))
                .unzip();
            let _ = events.send(VoiceEvent::Encode {
                track_id: track.track_id.clone(),
                layers,
                bitrates,
                fps_scale: plan.fps_scale,
                size_scale: plan.size_scale,
            });
            track.plan = Some(plan);
        }
    }

    /// Asks for a probe when the uplink wants more than its estimate and
    /// has been calm: a fresh estimator from the current estimate probes
    /// at 3x and 6x of it.
    fn probe_if_limited(&mut self, now: Instant) {
        // Over the media socket a probe's padding and the layers a jump in
        // the estimate turns on wait in line in front of the sound, and
        // what a probe measures there is the queue: it probes only to get
        // video back once none goes, from the estimate as it is.
        let on_tcp = self.links.sending_on() == Some(MediaPath::Tcp);
        let video_goes = self.outgoing.iter().any(|track| {
            track
                .plan
                .as_ref()
                .is_some_and(|plan| plan.active.iter().any(|on| *on))
        });
        if on_tcp && video_goes {
            return;
        }
        let uplink = &self.uplink;
        let limited = uplink.desired > uplink.estimate;
        let calm = uplink
            .congested
            .is_none_or(|at| now.saturating_duration_since(at) >= CALM);
        let due = uplink
            .probed
            .is_none_or(|at| now.saturating_duration_since(at) >= PROBE_EVERY);
        let sharing = self
            .outgoing
            .iter()
            .any(|track| track.kind == TrackKind::Screen);
        let trusted = sharing
            && !on_tcp
            && uplink
                .congested
                .is_none_or(|at| now.saturating_duration_since(at) >= TRUST_AFTER);
        if limited && calm && due {
            self.uplink.probed = Some(now);
            if trusted {
                let start = (self.uplink.desired as f64 * TRUST_MARGIN) as u64;
                self.rtc.bwe().reset(Bitrate::bps(start));
                // The plan made in the same tick uses it.
                self.uplink.estimate = start;
                return;
            }
            // From half the target at least: one probe passes it.
            let start = if on_tcp {
                self.uplink.estimate
            } else {
                self.uplink.estimate.max(self.uplink.desired / 2)
            };
            self.rtc.bwe().reset(Bitrate::bps(start));
        }
    }

    pub fn unpublish(&mut self, track_id: &str) {
        let Some(index) = self
            .outgoing
            .iter()
            .position(|track| track.track_id == track_id)
        else {
            return;
        };
        let track = self.outgoing.remove(index);
        self.rtc
            .direct_api()
            .remove_media(track.mid.as_str().into());
        self.update_desired();
    }

    pub fn send_audio(&mut self, frame: AudioFrame) {
        self.timeout();
        self.uplink.talked = Some(Instant::now());
        let seq = self.next_seq;
        self.next_seq += 1;
        // RTP timestamps are the capture clock, wrapped to 32 bits.
        let timestamp = self.timestamp_base.wrapping_add(frame.position as u32);
        let payload = self.transform.outbound_audio(frame.payload);
        let mut api = self.rtc.direct_api();
        let Some(stream) = api.stream_tx(&Ssrc::from(self.audio_ssrc)) else {
            return;
        };
        stream.write_rtp(
            RtpWrite::new(
                Pt::from(OPUS_PAYLOAD_TYPE),
                seq.into(),
                timestamp,
                Instant::now(),
                payload,
            )
            .marker(frame.marker)
            .ext_vals(ExtensionValues {
                audio_level: Some(frame.audio_level),
                voice_activity: Some(frame.voice_activity),
                ..ExtensionValues::default()
            }),
        );
    }

    /// Cuts a picture into packets on its layer's stream.
    pub fn send_video(&mut self, frame: VideoFrame, events: &mpsc::UnboundedSender<VoiceEvent>) {
        // str0m stamps packets with the time it last saw; the bandwidth
        // estimator needs the real send time.
        self.timeout();
        let Some(track) = self
            .outgoing
            .iter_mut()
            .find(|track| track.track_id == frame.track_id)
        else {
            return;
        };
        // Layers count from the track's lowest: a screen's are "l" and "h".
        let Some(layer) = track.layers.get_mut(usize::from(frame.layer)) else {
            return;
        };
        // On the media socket, video that waits too long skips frames
        // before they become packets (Decision 9).
        let now = Instant::now();
        let admit = layer
            .gate
            .admit(now, frame.keyframe, self.links.tcp_video_age(now));
        if admit.keyframe {
            let _ = events.send(VoiceEvent::KeyframeRequested {
                track_id: track.track_id.clone(),
                layer: frame.layer,
            });
        }
        if !admit.send {
            return;
        }
        let elapsed = frame.captured.saturating_duration_since(self.video_start);
        let ticks = u32::try_from(elapsed.as_micros() * 9 / 100).unwrap_or(u32::MAX);
        let timestamp = self.video_base.wrapping_add(ticks);
        let nal_units = self.transform.outbound_video(frame.nal_units);
        let packets = packetize(&nal_units, MAX_VIDEO_PAYLOAD);
        let count = packets.len();
        let bytes: usize = packets.iter().map(Vec::len).sum();
        layer.sent.add(Instant::now(), bytes);
        let mut api = self.rtc.direct_api();
        let Some(stream) = api.stream_tx(&Ssrc::from(layer.ssrc)) else {
            return;
        };
        for (index, payload) in packets.into_iter().enumerate() {
            let seq = layer.next_seq;
            layer.next_seq += 1;
            let first = index == 0;
            let mut ext_vals = ExtensionValues::default();
            ext_vals.user_values.set(FrameMarking {
                keyframe: frame.keyframe,
                start: first,
                layer: frame.layer,
                size: (frame.keyframe && first).then_some((frame.width, frame.height)),
            });
            stream.write_rtp(
                RtpWrite::new(
                    Pt::from(H264_PAYLOAD_TYPE),
                    seq.into(),
                    timestamp,
                    frame.captured,
                    payload,
                )
                .marker(index + 1 == count)
                .nackable(true)
                .ext_vals(ext_vals),
            );
        }
    }

    /// One packet of this client's screen share sound, stamped with its
    /// capture time so sender reports tie it to the video's clock.
    pub fn send_screen_audio(&mut self, frame: EncodedScreenAudio) {
        self.timeout();
        let seq = self.screen_next_seq;
        self.screen_next_seq += 1;
        let timestamp = self
            .screen_timestamp_base
            .wrapping_add(frame.position as u32);
        let payload = self.transform.outbound_audio(frame.payload);
        let mut api = self.rtc.direct_api();
        let Some(stream) = api.stream_tx(&Ssrc::from(self.screen_audio_ssrc)) else {
            return;
        };
        stream.write_rtp(RtpWrite::new(
            Pt::from(OPUS_PAYLOAD_TYPE),
            seq.into(),
            timestamp,
            frame.captured,
            payload,
        ));
    }

    /// A packet read at `at` on path `path`. The bandwidth estimator
    /// needs arrival times as they were, not when the packet got its turn.
    pub fn receive(
        &mut self,
        at: Instant,
        path: PathId,
        data: &[u8],
        events: &mpsc::UnboundedSender<VoiceEvent>,
    ) {
        #[cfg(any(test, feature = "testing"))]
        if let Some(shims) = self.shims.as_mut() {
            let routed = Routed {
                path,
                data: data.to_vec(),
            };
            shims.inbound.push(at, routed);
            return;
        }
        self.handle_datagram(at, path, data);
        // In RTP mode str0m holds one received packet until polled.
        self.poll(events);
    }

    fn handle_datagram(&mut self, at: Instant, path: PathId, data: &[u8]) {
        // A path closed meanwhile: what it still brings is dropped.
        let Some((source, destination)) = self.links.received(path, data) else {
            return;
        };
        let Ok(contents) = data.try_into() else {
            return;
        };
        let input = Input::Receive(
            at,
            Receive {
                proto: Protocol::Udp,
                source,
                destination,
                contents,
            },
        );
        if let Err(error) = self.rtc.handle_input(input) {
            tracing::debug!(%error, "a media packet was refused");
        }
    }

    pub fn timeout(&mut self) {
        if let Err(error) = self.rtc.handle_input(Input::Timeout(Instant::now())) {
            tracing::debug!(%error, "a media timeout failed");
        }
    }

    /// Sends what str0m wants sent and reports what happened.
    pub fn drain(&mut self, events: &mpsc::UnboundedSender<VoiceEvent>) {
        loop {
            if !self.poll(events) {
                return;
            }
            // A path opened, closed or changed: str0m has more to send.
            if self.links.settle(&mut self.rtc, Instant::now(), events) {
                continue;
            }
            // Frames that came together, and losses that need a keyframe;
            // asking for one gives str0m more to send.
            if !self.collect_frames(events) {
                return;
            }
        }
    }

    /// The last second of the connection, from str0m's peer statistics
    /// and the voices' jitter; `None` for the first report, which has
    /// nothing to measure the bitrates against.
    fn summarize(&mut self, stats: &str0m::stats::PeerStats) -> Option<ConnectionStats> {
        let (rx, tx) = (stats.peer_bytes_rx, stats.peer_bytes_tx);
        let last = self.stats.last.replace((stats.timestamp, rx, tx));
        let (at, last_rx, last_tx) = last?;
        let seconds = stats.timestamp.saturating_duration_since(at).as_secs_f64();
        if seconds <= 0.0 {
            return None;
        }
        let rate =
            |now: u64, before: u64| (now.saturating_sub(before) as f64 * 8.0 / seconds) as u64;
        let rtt = stats.rtt.or_else(|| {
            stats
                .selected_candidate_pair
                .as_ref()
                .and_then(|pair| pair.current_round_trip_time)
        });
        if let Some(rtt) = rtt {
            self.links.round_trip(rtt);
        }
        let jitter = self
            .stats
            .jitter
            .values()
            .map(|jitter| jitter.value)
            .reduce(f64::max)
            .map(Duration::from_secs_f64);
        Some(ConnectionStats {
            rtt,
            jitter,
            loss_in: stats.ingress_loss_fraction,
            loss_out: stats.egress_loss_fraction,
            bitrate_in: rate(rx, last_rx),
            bitrate_out: rate(tx, last_tx),
        })
    }

    /// Everything str0m has now; false when the connection failed.
    fn poll(&mut self, events: &mpsc::UnboundedSender<VoiceEvent>) -> bool {
        loop {
            match self.rtc.poll_output() {
                Ok(Output::Timeout(at)) => {
                    self.timeout = at;
                    return true;
                }
                Ok(Output::Transmit(transmit)) => {
                    let Some(path) = self.links.route(transmit.source, transmit.destination) else {
                        // Not exactly one of the open paths (Decision 11).
                        continue;
                    };
                    self.transmit(path, transmit.contents.to_vec());
                }
                Ok(Output::Event(Event::Connected)) => {
                    tracing::info!("voice media connected");
                    self.links.connected(events);
                }
                Ok(Output::Event(Event::IceConnectionStateChange(
                    IceConnectionState::Disconnected,
                ))) => self.links.ice_disconnected(events),
                Ok(Output::Event(Event::RtpPacket(packet))) => self.on_rtp(packet, events),
                Ok(Output::Event(Event::KeyframeRequest(request))) => {
                    self.on_keyframe_request(&request.mid, request.rid.as_deref(), events);
                }
                Ok(Output::Event(Event::EgressBitrateEstimate(BweKind::Twcc {
                    estimate, ..
                }))) => {
                    let estimate = estimate.as_u64();
                    if (estimate as f64) < self.uplink.estimate as f64 * ESTIMATE_DROP {
                        self.uplink.congested = Some(Instant::now());
                    }
                    self.uplink.estimate = estimate;
                    self.links.uplink(estimate);
                    let _ = events.send(VoiceEvent::UplinkEstimate(estimate));
                    self.replan(Instant::now(), events);
                }
                Ok(Output::Event(Event::PeerStats(stats))) => {
                    if let Some(summary) = self.summarize(&stats) {
                        let _ = events.send(VoiceEvent::Stats(summary));
                    }
                }
                Ok(Output::Event(_)) => {}
                Err(error) => {
                    tracing::warn!(%error, "the media connection failed");
                    let _ = events.send(VoiceEvent::MediaDisconnected);
                    self.timeout = Instant::now() + Duration::from_secs(3600);
                    return false;
                }
            }
        }
    }

    fn transmit(&mut self, path: PathId, data: Vec<u8>) {
        #[cfg(any(test, feature = "testing"))]
        if let Some(shims) = self.shims.as_mut() {
            shims.outbound.push(Instant::now(), Routed { path, data });
            return;
        }
        self.links.send(path, data, Instant::now());
    }

    fn on_rtp(&mut self, packet: RtpPacket, events: &mpsc::UnboundedSender<VoiceEvent>) {
        let ssrc = *packet.header.ssrc;
        if *packet.header.payload_type == H264_PAYLOAD_TYPE {
            if let Some(incoming) = self.incoming.get_mut(&ssrc) {
                incoming.assembler.push(VideoPacket {
                    seq: *packet.seq_no,
                    timestamp: packet.header.timestamp,
                    marker: packet.header.marker,
                    marking: packet.header.ext_vals.user_values.get().copied(),
                    payload: packet.payload,
                    arrived: packet.timestamp,
                });
            }
            return;
        }
        if self.music_ssrc == Some(ssrc) {
            self.stats
                .jitter
                .entry(ssrc)
                .or_default()
                .arrived(packet.timestamp, packet.header.timestamp);
            // From the server, not a person: no transform applies.
            let _ = events.send(VoiceEvent::MusicAudio(ReceivedAudio {
                user_id: MUSIC_SOURCE,
                ssrc,
                seq: *packet.seq_no,
                timestamp: packet.header.timestamp,
                marker: packet.header.marker,
                payload: packet.payload,
                audio_level: None,
                arrived: packet.timestamp,
            }));
            return;
        }
        let (user_id, stream) = match self.users_by_ssrc.get(&ssrc) {
            Some(user_id) => (*user_id, false),
            None => match self.streams_by_ssrc.get(&ssrc) {
                Some(user_id) => (*user_id, true),
                None => {
                    let packets = self.unknown_ssrcs.entry(ssrc).or_default();
                    *packets += 1;
                    if *packets == UNKNOWN_AUDIO_TOLD_AFTER {
                        tracing::warn!(
                            ssrc,
                            "audio for 5 s from someone the node never named here: nobody hears them"
                        );
                    }
                    return;
                }
            },
        };
        self.stats
            .jitter
            .entry(ssrc)
            .or_default()
            .arrived(packet.timestamp, packet.header.timestamp);
        let Some(payload) = self.transform.inbound_audio(user_id, packet.payload) else {
            return;
        };
        let wrap = if stream {
            VoiceEvent::StreamAudio
        } else {
            VoiceEvent::Audio
        };
        let _ = events.send(wrap(ReceivedAudio {
            user_id,
            ssrc,
            seq: *packet.seq_no,
            timestamp: packet.header.timestamp,
            marker: packet.header.marker,
            payload,
            audio_level: packet.header.ext_vals.audio_level,
            arrived: packet.timestamp,
        }));
    }

    fn on_keyframe_request(
        &self,
        mid: &Mid,
        rid: Option<&str>,
        events: &mpsc::UnboundedSender<VoiceEvent>,
    ) {
        let Some(track) = self
            .outgoing
            .iter()
            .find(|track| Mid::from(track.mid.as_str()) == *mid)
        else {
            return;
        };
        let Some(layer) = track
            .layers
            .iter()
            .position(|layer| Some(layer.rid.as_str()) == rid)
            .and_then(|position| u8::try_from(position).ok())
        else {
            return;
        };
        let _ = events.send(VoiceEvent::KeyframeRequested {
            track_id: track.track_id.clone(),
            layer,
        });
    }

    /// Asks for a keyframe of a track received here, unless one was asked
    /// for less than [`KEYFRAME_AGAIN`] ago.
    pub fn request_keyframe(&mut self, track_id: &str) {
        let now = Instant::now();
        let Self { incoming, rtc, .. } = self;
        for (ssrc, stream) in incoming.iter_mut() {
            let allowed = stream
                .keyframe_asked
                .is_none_or(|at| now.saturating_duration_since(at) >= KEYFRAME_AGAIN);
            if stream.track_id == track_id
                && allowed
                && let Some(rx) = rtc.direct_api().stream_rx(&Ssrc::from(*ssrc))
            {
                rx.request_keyframe(KeyframeRequestKind::Pli);
                stream.keyframe_asked = Some(now);
            }
        }
    }

    /// Hands over finished frames; asks for keyframes where pictures were
    /// lost. Returns whether it asked for any.
    fn collect_frames(&mut self, events: &mpsc::UnboundedSender<VoiceEvent>) -> bool {
        let now = Instant::now();
        let Self {
            incoming,
            transform,
            rtc,
            ..
        } = self;
        let mut asked = false;
        for (ssrc, stream) in incoming.iter_mut() {
            let mut lost = false;
            while let Some(assembled) = stream.assembler.poll(now) {
                match assembled {
                    Assembled::Frame(frame) => {
                        let Some(nal_units) =
                            transform.inbound_video(stream.user_id, frame.nal_units)
                        else {
                            continue;
                        };
                        let _ = events.send(VoiceEvent::Video(ReceivedVideo {
                            user_id: stream.user_id,
                            track_id: stream.track_id.clone(),
                            layer: frame.layer,
                            keyframe: frame.keyframe,
                            size: frame.size,
                            timestamp: frame.timestamp,
                            nal_units,
                            arrived: frame.arrived,
                        }));
                    }
                    Assembled::Lost => lost = true,
                }
            }
            let waiting = stream.assembler.needs_keyframe() && stream.assembler.len() > 0;
            let allowed = stream
                .keyframe_asked
                .is_none_or(|at| now.saturating_duration_since(at) >= KEYFRAME_AGAIN);
            if (lost || waiting)
                && allowed
                && let Some(rx) = rtc.direct_api().stream_rx(&Ssrc::from(*ssrc))
            {
                rx.request_keyframe(KeyframeRequestKind::Pli);
                stream.keyframe_asked = Some(now);
                asked = true;
            }
        }
        asked
    }

    /// Impairs packets both ways from now (plan §15).
    #[cfg(any(test, feature = "testing"))]
    pub fn set_impairment(
        &mut self,
        inbound: &super::impairment::Impairment,
        outbound: &super::impairment::Impairment,
    ) {
        use super::impairment::{Impairment, Shim};
        if *inbound == Impairment::default() && *outbound == Impairment::default() {
            // Straight through again. What the shims still hold is lost, as
            // packets in flight on a link that went away would be.
            self.shims = None;
            return;
        }
        match self.shims.as_mut() {
            Some(shims) => {
                shims.inbound.set(inbound);
                shims.outbound.set(outbound);
            }
            None => {
                let seed = u64::from_ne_bytes(random::<8>());
                self.shims = Some(Shims {
                    inbound: Shim::new(inbound, seed),
                    outbound: Shim::new(outbound, seed.wrapping_add(1)),
                });
            }
        }
    }

    /// When impaired packets are next due.
    pub fn shims_due(&self) -> Option<Instant> {
        #[cfg(any(test, feature = "testing"))]
        if let Some(shims) = &self.shims {
            return match (shims.inbound.next_due(), shims.outbound.next_due()) {
                (Some(a), Some(b)) => Some(a.min(b)),
                (a, b) => a.or(b),
            };
        }
        None
    }

    /// Lets impaired packets through once they are due.
    #[cfg_attr(
        not(any(test, feature = "testing")),
        expect(unused_variables, reason = "only shims hold packets")
    )]
    pub fn release_shims(&mut self, events: &mpsc::UnboundedSender<VoiceEvent>) {
        #[cfg(any(test, feature = "testing"))]
        {
            let now = Instant::now();
            let (mut inbound, mut outbound) = (Vec::new(), Vec::new());
            if let Some(shims) = self.shims.as_mut() {
                while let Some(datagram) = shims.inbound.pop(now) {
                    inbound.push(datagram);
                }
                while let Some(datagram) = shims.outbound.pop(now) {
                    outbound.push(datagram);
                }
            }
            for routed in inbound {
                self.handle_datagram(now, routed.path, &routed.data);
                self.poll(events);
            }
            for routed in outbound {
                self.links.send(routed.path, routed.data, now);
            }
        }
    }
}

fn hear(api: &mut str0m::change::DirectApi<'_>, ssrc: u32) {
    let mid = receive_mid(ssrc);
    api.declare_media(mid.as_str().into(), MediaKind::Audio);
    api.expect_stream_rx(Ssrc::from(ssrc), None, mid.as_str().into(), None);
}

/// The channel's music, with its lost packets asked for again when the
/// node resends them (`rtx` is not 0).
fn hear_music(api: &mut str0m::change::DirectApi<'_>, ssrc: u32, rtx: u32) {
    let mid = receive_mid(ssrc);
    api.declare_media(mid.as_str().into(), MediaKind::Audio);
    let rtx = (rtx != 0).then(|| Ssrc::from(rtx));
    api.expect_stream_rx(Ssrc::from(ssrc), rtx, mid.as_str().into(), None);
}
