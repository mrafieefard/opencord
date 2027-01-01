//! One voice session over two paths (voice over TCP, plan Task 1): a real
//! [`Sfu`] and real client `Rtc`s over an in-memory router, on a virtual
//! clock. The second path uses the made-up addresses the TCP media path
//! will (plan Decision 10): the client's str0m sees `198.51.100.1:<n>` to
//! `203.0.113.1:443`, the node sees `[2001:db8:7463::<n>]:9`.
//!
//! These test str0m, not our code: they prove the design (Decision 11)
//! before anything is built on it. The clock is virtual, so nothing here
//! depends on the machine's speed.

use std::net::{IpAddr, Ipv6Addr};

use str0m::net::Protocol;
use str0m::{CandidateKind, IceConnectionState};

use super::*;

/// What the client's str0m sees as the TCP path's two ends.
const LABEL_LOCAL: Ipv4Addr = Ipv4Addr::new(198, 51, 100, 1);
const LABEL_REMOTE: SocketAddr = SocketAddr::new(IpAddr::V4(Ipv4Addr::new(203, 0, 113, 1)), 443);
/// How often a talking client sends a frame.
const FRAME: Duration = Duration::from_millis(20);
/// How long a test lets a new path be checked before using it.
const CHECKED: Duration = Duration::from_secs(3);
/// Where the node sees the `n`th TCP path's packets come from.
fn label_at_node(n: u64) -> SocketAddr {
    let part = |shift: u32| (n >> shift) as u16;
    SocketAddr::new(
        IpAddr::V6(Ipv6Addr::new(
            0x2001,
            0xdb8,
            0x7463,
            0,
            part(48),
            part(32),
            part(16),
            part(0),
        )),
        9,
    )
}

/// Decision 11: the priority of a session's `nth` local candidate, one
/// counter for both address families, so a later candidate is always
/// lower. The same formula as the app's `local_candidate`
/// (`opencord-media`, `transport/paths.rs`).
fn nth_priority(nth: u32) -> u32 {
    (126 << 24) | ((60_000 - 2 * nth) << 8) | 255
}

/// A host candidate; `priority` replaces the one str0m would give it.
fn host(address: SocketAddr, priority: Option<u32>) -> Candidate {
    match priority {
        None => Candidate::host(address, "udp").unwrap(),
        Some(priority) => Candidate::from_parts(
            "chosen".to_owned(),
            1,
            Protocol::Udp,
            priority,
            address,
            CandidateKind::Host,
            None,
            None,
            None,
        ),
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Via {
    /// A UDP socket at this address, to the node's candidate of its family.
    Udp(SocketAddr),
    /// A TCP media socket, seen by str0m as one more candidate.
    Label,
}

/// What a path lets through, both ways.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Mode {
    Pass,
    StunOnly,
    Nothing,
}

#[derive(Debug, Clone)]
struct Path {
    /// Exactly what was added, so invalidating it matches.
    candidate: Candidate,
    local: SocketAddr,
    remote: SocketAddr,
    /// Where the node sees this path's packets come from.
    at_node: SocketAddr,
    mode: Mode,
    /// False once the client closed it.
    open: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Kind {
    Stun,
    Dtls,
    Rtp,
    Rtcp,
    Other,
}

fn kind(data: &[u8]) -> Kind {
    match data.first() {
        Some(0..=3) => Kind::Stun,
        Some(20..=63) => Kind::Dtls,
        Some(128..=191) if data.get(1).is_some_and(|pt| (192..=223).contains(pt)) => Kind::Rtcp,
        Some(128..=191) => Kind::Rtp,
        _ => Kind::Other,
    }
}

/// One datagram either side tried to send.
#[derive(Debug, Clone)]
struct Sent {
    at: Instant,
    client: usize,
    /// From the client to the node.
    up: bool,
    /// The client's path it went on; `None`: no path has these addresses.
    path: Option<usize>,
    delivered: bool,
    kind: Kind,
    /// A STUN binding request (else, for STUN, an answer).
    request: bool,
    /// A binding request with USE-CANDIDATE: the client chose this path.
    nominates: bool,
    source: SocketAddr,
    destination: SocketAddr,
}

struct PathClient {
    rtc: Rtc,
    peer: PeerId,
    ssrc: u32,
    paths: Vec<Path>,
    timeout: Instant,
    next_seq: u64,
    talking: bool,
    next_frame: Instant,
    /// Audio it heard: SSRC, payload, when.
    heard: Vec<(u32, Vec<u8>, Instant)>,
    connected: Option<Instant>,
    ice: Vec<(Instant, IceConnectionState)>,
}

impl PathClient {
    /// The next frame's payload: who said it and its number.
    fn send_audio(&mut self, now: Instant, index: usize) {
        let seq = self.next_seq;
        self.next_seq += 1;
        let mut payload = vec![index as u8];
        payload.extend_from_slice(&seq.to_be_bytes());
        let mut api = self.rtc.direct_api();
        let stream = api.stream_tx(&Ssrc::from(self.ssrc)).unwrap();
        stream.write_rtp(
            RtpWrite::new(
                Pt::from(OPUS_PAYLOAD_TYPE),
                seq.into(),
                u32::try_from(seq * 960).unwrap(),
                now,
                payload,
            )
            .ext_vals(ExtensionValues {
                audio_level: Some(-30),
                voice_activity: Some(true),
                ..Default::default()
            }),
        );
    }

    fn hear(&mut self, ssrc: u32) {
        let mid = receive_mid(ssrc);
        let mut api = self.rtc.direct_api();
        api.declare_media(mid.as_str().into(), MediaKind::Audio);
        api.expect_stream_rx(Ssrc::from(ssrc), None, mid.as_str().into(), None);
    }

    /// The frame numbers it heard from `ssrc` since `since`.
    fn heard_from(&self, ssrc: u32, since: Instant) -> Vec<u64> {
        self.heard
            .iter()
            .filter(|(from, _, at)| *from == ssrc && *at >= since)
            .map(|(_, payload, _)| u64::from_be_bytes(payload[1..9].try_into().unwrap()))
            .collect()
    }

    fn ice_since(&self, since: Instant, state: IceConnectionState) -> Option<Instant> {
        self.ice
            .iter()
            .find(|(at, seen)| *at >= since && *seen == state)
            .map(|(at, _)| *at)
    }
}

/// A node and its clients over paths the test opens, closes and blocks.
struct Paths {
    sfu: Sfu,
    clients: Vec<PathClient>,
    now: Instant,
    log: Vec<Sent>,
    events: Vec<(Instant, SfuEvent)>,
    /// TCP paths made so far: the next one's `n`.
    labels: u64,
    /// Candidates get str0m's own priorities instead of Decision 11's.
    str0m_priorities: bool,
}

impl Paths {
    fn new() -> Self {
        Self {
            sfu: Sfu::new(NODE_V4, NODE_V6).unwrap(),
            clients: Vec::new(),
            now: Instant::now(),
            log: Vec::new(),
            events: Vec::new(),
            labels: 0,
            str0m_priorities: false,
        }
    }

    /// A client joins on `via` with the app's settings, `tune`d; returns
    /// its index. It isn't waited for.
    fn join(&mut self, ssrc: u32, via: Via, tune: impl FnOnce(&mut RtcConfig)) -> usize {
        let index = self.clients.len();
        let setup = PeerSetup {
            user_id: 100 + index as i64,
            channel_id: CHANNEL,
            audio_ssrc: ssrc,
            screen_audio_ssrc: screen_audio(ssrc),
            state: PeerState::default(),
        };
        let (peer, node) = self.sfu.add_peer(self.now, setup).unwrap();
        let credentials = IceCreds::new();
        // As the app's transport builds it.
        let mut config = rtc_config();
        tune(&mut config);
        let mut rtc = config
            .set_local_ice_credentials(credentials.clone())
            .enable_bwe(Some(Bitrate::kbps(1000)))
            .set_stats_interval(Some(Duration::from_secs(1)))
            .build(self.now);
        let fingerprint = {
            let mut api = rtc.direct_api();
            api.set_remote_ice_credentials(IceCreds {
                ufrag: node.ice_ufrag,
                pass: node.ice_pwd,
            });
            api.set_remote_fingerprint(Fingerprint {
                hash_func: "sha-256".to_owned(),
                bytes: node.dtls_fingerprint,
            });
            api.set_ice_controlling(true);
            api.enable_twcc_feedback();
            api.declare_media(AUDIO_MID.into(), MediaKind::Audio);
            api.declare_stream_tx(Ssrc::from(ssrc), None, AUDIO_MID.into(), None);
            api.declare_media(SCREEN_AUDIO_MID.into(), MediaKind::Audio);
            api.declare_stream_tx(
                Ssrc::from(screen_audio(ssrc)),
                None,
                SCREEN_AUDIO_MID.into(),
                None,
            );
            api.start_dtls(true).unwrap();
            api.local_dtls_fingerprint().bytes.clone()
        };
        self.sfu
            .start_peer(
                peer,
                Transport {
                    ice_ufrag: credentials.ufrag,
                    ice_pwd: credentials.pass,
                    dtls_fingerprint: fingerprint,
                },
            )
            .unwrap();
        let others: Vec<u32> = self.clients.iter().map(|c| c.ssrc).collect();
        let mut client = PathClient {
            rtc,
            peer,
            ssrc,
            paths: Vec::new(),
            timeout: self.now,
            next_seq: 1,
            talking: false,
            next_frame: self.now,
            heard: Vec::new(),
            connected: None,
            ice: Vec::new(),
        };
        for other in others {
            client.hear(other);
        }
        for existing in &mut self.clients {
            existing.hear(ssrc);
        }
        self.clients.push(client);
        self.add_path(index, via, None);
        index
    }

    /// A client on a plain UDP path that connects.
    fn join_udp(&mut self, ssrc: u32, local: SocketAddr) -> usize {
        let index = self.join(ssrc, Via::Udp(local), |_| {});
        self.run(Duration::from_millis(500));
        assert!(self.clients[index].connected.is_some(), "{index} connected");
        index
    }

    /// Opens a path for client `index` and gives str0m its candidate, the
    /// latest local one, with Decision 11's priority unless `priority`
    /// says otherwise; returns the path's index.
    fn add_path(&mut self, index: usize, via: Via, priority: Option<u32>) -> usize {
        let (local, remote, at_node) = match via {
            Via::Udp(local) => {
                let node = if local.is_ipv4() { NODE_V4 } else { NODE_V6 };
                (local, node, local)
            }
            Via::Label => {
                self.labels += 1;
                let n = self.labels;
                let port = u16::try_from(n).unwrap();
                (
                    SocketAddr::from((LABEL_LOCAL, port)),
                    LABEL_REMOTE,
                    label_at_node(n),
                )
            }
        };
        let client = &mut self.clients[index];
        let nth = u32::try_from(client.paths.len()).unwrap();
        let priority = match (priority, self.str0m_priorities) {
            (Some(priority), _) => Some(priority),
            (None, true) => None,
            (None, false) => Some(nth_priority(nth)),
        };
        let candidate = host(local, priority);
        assert!(
            client.rtc.add_local_candidate(candidate.clone()).is_some(),
            "str0m took {local}"
        );
        client
            .rtc
            .add_remote_candidate(Candidate::host(remote, "udp").unwrap());
        client.paths.push(Path {
            candidate,
            local,
            remote,
            at_node,
            mode: Mode::Pass,
            open: true,
        });
        client.paths.len() - 1
    }

    /// Client `index` closes a path and invalidates its candidate.
    fn drop_path(&mut self, index: usize, path: usize) {
        let client = &mut self.clients[index];
        let candidate = client.paths[path].candidate.clone();
        assert!(
            client.rtc.direct_api().invalidate_candidate(&candidate),
            "str0m knew path {path}"
        );
        client.paths[path].open = false;
    }

    fn talk(&mut self, index: usize, talking: bool) {
        let client = &mut self.clients[index];
        if talking && !client.talking {
            client.next_frame = self.now;
        }
        client.talking = talking;
    }

    /// Where the node sends client `index`'s media.
    fn node_address(&self, index: usize) -> Option<SocketAddr> {
        self.sfu.peers[&self.clients[index].peer].address
    }

    fn at_node(&self, index: usize, path: usize) -> SocketAddr {
        self.clients[index].paths[path].at_node
    }

    /// Moves every packet and timer along for `duration` of virtual time,
    /// from one thing due to the next.
    fn run(&mut self, duration: Duration) {
        let end = self.now + duration;
        loop {
            self.send_frames();
            self.exchange();
            if self.now >= end {
                return;
            }
            let due = self
                .clients
                .iter()
                .flat_map(|client| {
                    let frame = client.talking.then_some(client.next_frame);
                    [Some(client.timeout), frame]
                })
                .chain([self.sfu.next_timeout()])
                .flatten()
                .min()
                .unwrap_or(end);
            self.now = due.max(self.now + STEP).min(end);
            self.sfu.handle_timeout(self.now);
            for client in &mut self.clients {
                client.rtc.handle_input(Input::Timeout(self.now)).unwrap();
            }
        }
    }

    fn send_frames(&mut self) {
        let now = self.now;
        for (index, client) in self.clients.iter_mut().enumerate() {
            while client.talking && client.next_frame <= now {
                client.send_audio(now, index);
                client.next_frame += FRAME;
            }
        }
    }

    fn exchange(&mut self) {
        for _ in 0..50 {
            let mut moved = false;
            for index in 0..self.clients.len() {
                for (source, destination, contents) in self.drain(index) {
                    moved = true;
                    self.route_up(index, source, destination, &contents);
                }
            }
            while let Some(transmit) = self.sfu.poll_transmit() {
                moved = true;
                self.route_down(transmit.destination, &transmit.contents);
            }
            while let Some(event) = self.sfu.poll_event() {
                self.events.push((self.now, event));
            }
            if !moved {
                return;
            }
        }
    }

    /// What client `index` sends now, with its addresses.
    fn drain(&mut self, index: usize) -> Vec<(SocketAddr, SocketAddr, Vec<u8>)> {
        let now = self.now;
        let client = &mut self.clients[index];
        let mut sent = Vec::new();
        loop {
            match client.rtc.poll_output().unwrap() {
                Output::Timeout(at) => {
                    client.timeout = at;
                    return sent;
                }
                Output::Transmit(transmit) => sent.push((
                    transmit.source,
                    transmit.destination,
                    transmit.contents.to_vec(),
                )),
                Output::Event(Event::Connected) => {
                    client.connected.get_or_insert(now);
                }
                Output::Event(Event::IceConnectionStateChange(state)) => {
                    client.ice.push((now, state));
                }
                Output::Event(Event::RtpPacket(packet)) => {
                    client
                        .heard
                        .push((*packet.header.ssrc, packet.payload.to_vec(), now));
                }
                Output::Event(_) => {}
            }
        }
    }

    /// A datagram from client `index`: it reaches the node only on an open
    /// path with exactly these addresses, as the path lets it.
    fn route_up(
        &mut self,
        index: usize,
        source: SocketAddr,
        destination: SocketAddr,
        contents: &[u8],
    ) {
        let kind = kind(contents);
        let path = self.clients[index]
            .paths
            .iter()
            .position(|path| path.open && path.local == source && path.remote == destination);
        let to = path.map(|path| &self.clients[index].paths[path]);
        let delivered = to.is_some_and(|path| lets_through(path.mode, kind));
        let at_node = to.map(|path| path.at_node);
        self.log.push(Sent {
            at: self.now,
            client: index,
            up: true,
            path,
            delivered,
            kind,
            request: contents.starts_with(&[0, 1]),
            nominates: nominates(contents),
            source,
            destination,
        });
        if let (true, Some(at_node)) = (delivered, at_node) {
            self.sfu.handle_receive(self.now, at_node, contents);
        }
    }

    /// A datagram from the node, to whichever path the node sees there.
    fn route_down(&mut self, destination: SocketAddr, contents: &[u8]) {
        let kind = kind(contents);
        let found = self.clients.iter().enumerate().find_map(|(index, client)| {
            client
                .paths
                .iter()
                .position(|path| path.at_node == destination)
                .map(|path| (index, path))
        });
        let Some((index, path)) = found else {
            self.log.push(Sent {
                at: self.now,
                client: usize::MAX,
                up: false,
                path: None,
                delivered: false,
                kind,
                request: false,
                nominates: false,
                source: NODE_V4,
                destination,
            });
            return;
        };
        let route = self.clients[index].paths[path].clone();
        let delivered = route.open && lets_through(route.mode, kind);
        self.log.push(Sent {
            at: self.now,
            client: index,
            up: false,
            path: Some(path),
            delivered,
            kind,
            request: false,
            nominates: false,
            source: route.remote,
            destination: route.local,
        });
        if !delivered {
            return;
        }
        let input = Input::Receive(
            self.now,
            Receive {
                proto: Protocol::Udp,
                source: route.remote,
                destination: route.local,
                contents: contents.try_into().unwrap(),
            },
        );
        self.clients[index].rtc.handle_input(input).unwrap();
    }

    /// What reached either end on client `index`'s `path` since `since`.
    fn delivered_on(&self, index: usize, path: usize, since: Instant) -> Vec<&Sent> {
        self.log
            .iter()
            .filter(|sent| {
                sent.client == index
                    && sent.path == Some(path)
                    && sent.delivered
                    && sent.at >= since
            })
            .collect()
    }

    fn disconnects(&self, index: usize) -> Vec<Instant> {
        let peer = self.clients[index].peer;
        self.events
            .iter()
            .filter(|(_, event)| *event == SfuEvent::Disconnected(peer))
            .map(|(at, _)| *at)
            .collect()
    }
}

fn nominates(data: &[u8]) -> bool {
    kind(data) == Kind::Stun
        && StunMessage::parse(data)
            .is_ok_and(|message| message.is_binding_request() && message.use_candidate())
}

fn lets_through(mode: Mode, kind: Kind) -> bool {
    match mode {
        Mode::Pass => true,
        Mode::StunOnly => kind == Kind::Stun,
        Mode::Nothing => false,
    }
}

fn udp(port: u16) -> Via {
    Via::Udp(SocketAddr::from((Ipv4Addr::new(10, 0, 1, 1), port)))
}

fn udp_v6(port: u16) -> Via {
    Via::Udp(SocketAddr::new(
        IpAddr::V6(Ipv6Addr::new(0xfd00, 1, 0, 0, 0, 0, 0, 1)),
        port,
    ))
}

/// Alice talking on `via`, Bob talking on plain UDP, both connected.
fn alice_and_bob(via: Via) -> (Paths, usize, usize) {
    alice_and_bob_in(Paths::new(), via)
}

fn alice_and_bob_in(mut net: Paths, via: Via) -> (Paths, usize, usize) {
    let alice = net.join(1001, via, |_| {});
    let bob = net.join_udp(1002, SocketAddr::from((Ipv4Addr::new(10, 0, 2, 1), 5000)));
    net.run(Duration::from_millis(500));
    assert!(net.clients[alice].connected.is_some(), "Alice connected");
    net.talk(alice, true);
    net.talk(bob, true);
    net.run(Duration::from_millis(500));
    (net, alice, bob)
}

/// Asserts client `index`'s `path` carried nothing but STUN since
/// `since`, either way, and the client never nominated it.
fn assert_unused(net: &Paths, index: usize, path: usize, since: Instant) {
    let used: Vec<&Sent> = net
        .log
        .iter()
        .filter(|sent| sent.client == index && sent.path == Some(path) && sent.at >= since)
        .filter(|sent| sent.kind != Kind::Stun || sent.nominates)
        .collect();
    assert!(
        used.is_empty(),
        "path {path} used: {} packets, first {:?}",
        used.len(),
        used.first()
    );
}

/// Asserts media flows both ways on Alice's `path` from `since` to
/// `within` later: Bob hears what she says after `since`, she hears Bob
/// through it.
fn media_flows_on(
    net: &Paths,
    alice: usize,
    bob: usize,
    path: usize,
    since: Instant,
    within: Duration,
) {
    let by = since + within;
    let on = net.delivered_on(alice, path, since);
    let first_up = on.iter().find(|sent| sent.up && sent.kind == Kind::Rtp);
    let first_down = on.iter().find(|sent| !sent.up && sent.kind == Kind::Rtp);
    assert!(
        first_up.is_some_and(|sent| sent.at <= by),
        "Alice's media on path {path} by {within:?}: {:?}",
        first_up.map(|sent| sent.at - since)
    );
    assert!(
        first_down.is_some_and(|sent| sent.at <= by),
        "Bob's media to Alice on path {path} by {within:?}: {:?}",
        first_down.map(|sent| sent.at - since)
    );
    assert!(
        !net.clients[bob].heard_from(1001, by).is_empty(),
        "Bob hears Alice after {within:?}"
    );
    assert!(
        !net.clients[alice].heard_from(1002, by).is_empty(),
        "Alice hears Bob after {within:?}"
    );
}

/// The priority the later path's candidate gets: Decision 11's.
const LATER_PRIORITY: Option<u32> = None;

#[test]
fn a_later_path_is_checked_but_not_used() {
    let (mut net, alice, bob) = alice_and_bob(udp(5000));
    let a = net.at_node(alice, 0);

    let added = net.now;
    let b = net.add_path(alice, Via::Label, LATER_PRIORITY);
    let mut answers_by_5_s = 0;
    for second in 1..=60 {
        net.run(Duration::from_secs(1));
        assert_eq!(net.node_address(alice), Some(a), "after {second} s");
        if second == 5 {
            answers_by_5_s = net
                .delivered_on(alice, b, added)
                .iter()
                .filter(|sent| !sent.up && sent.kind == Kind::Stun)
                .count();
        }
    }

    let on_b = net.delivered_on(alice, b, added);
    let answers = on_b
        .iter()
        .filter(|sent| !sent.up && sent.kind == Kind::Stun)
        .count();
    assert!(answers_by_5_s >= 1, "an answer on B within 5 s");
    assert!(answers >= 15, "{answers} answers on B in 60 s");
    assert_unused(&net, alice, b, added);
    assert!(
        net.clients[bob]
            .heard_from(1001, net.now - Duration::from_secs(1))
            .len()
            >= 40,
        "Bob still hears Alice"
    );
}

#[test]
fn dropping_the_path_in_use_moves_media_without_a_new_handshake() {
    let (mut net, alice, bob) = alice_and_bob(udp(5000));
    let b = net.add_path(alice, Via::Label, None);
    net.run(CHECKED);

    let moved = net.now;
    net.drop_path(alice, 0);
    net.run(Duration::from_secs(2));

    media_flows_on(&net, alice, bob, b, moved, Duration::from_secs(1));
    assert_eq!(net.node_address(alice), Some(net.at_node(alice, b)));
    let handshake: Vec<&Sent> = net
        .log
        .iter()
        .filter(|sent| sent.at >= moved && sent.kind == Kind::Dtls)
        .collect();
    assert!(
        handshake.is_empty(),
        "DTLS after the move: {:?}",
        handshake.first()
    );
    assert!(net.disconnects(alice).is_empty(), "{:?}", net.events);
}

#[test]
fn going_back_works_ten_times() {
    let (mut net, alice, bob) = alice_and_bob(udp(5000));

    let mut current = 0;
    for change in 1..=10_u16 {
        // A new address each time: a new socket for UDP, a new `n` for TCP.
        let via = if change % 2 == 1 {
            Via::Label
        } else {
            udp(5000 + change)
        };
        let added = net.now;
        let next = net.add_path(alice, via, None);
        net.run(CHECKED);
        assert_unused(&net, alice, next, added);
        assert_eq!(
            net.node_address(alice),
            Some(net.at_node(alice, current)),
            "change {change}: still on the old path while the new one is checked"
        );
        let moved = net.now;
        net.drop_path(alice, current);
        net.run(Duration::from_secs(2));
        media_flows_on(&net, alice, bob, next, moved, Duration::from_secs(1));
        current = next;
    }

    assert_eq!(net.node_address(alice), Some(net.at_node(alice, current)));
    let peer = net.clients[alice].peer;
    let sources: Vec<&SocketAddr> = net
        .sfu
        .by_source
        .iter()
        .filter(|(_, id)| **id == peer)
        .map(|(source, _)| source)
        .collect();
    assert_eq!(sources, vec![&net.at_node(alice, current)]);
    assert!(net.disconnects(alice).is_empty(), "{:?}", net.events);
}

#[test]
fn pairs_across_paths_send_nothing_real() {
    let (mut net, alice, bob) = alice_and_bob(udp(5000));
    let b = net.add_path(alice, Via::Label, None);
    net.run(Duration::from_secs(30));
    let moved = net.now;
    net.drop_path(alice, 0);
    net.run(Duration::from_secs(2));

    let real: Vec<(SocketAddr, SocketAddr)> = net.clients[alice]
        .paths
        .iter()
        .map(|path| (path.local, path.remote))
        .collect();
    let crossed: Vec<&Sent> = net
        .log
        .iter()
        .filter(|sent| sent.client == alice && sent.up)
        .filter(|sent| !real.contains(&(sent.source, sent.destination)))
        .collect();
    // str0m pairs every local candidate with every remote one of its
    // family: the router is what keeps those pairs from carrying anything.
    assert!(!crossed.is_empty(), "the crossed pairs were tried");
    assert!(
        crossed
            .iter()
            .all(|sent| !sent.delivered && sent.kind == Kind::Stun),
        "{:?}",
        crossed
            .iter()
            .find(|sent| sent.delivered || sent.kind != Kind::Stun)
    );
    // The node only ever sends to where a real path's packets come from.
    let at_node: Vec<SocketAddr> = net
        .clients
        .iter()
        .flat_map(|client| client.paths.iter().map(|path| path.at_node))
        .collect();
    let stray: Vec<&Sent> = net
        .log
        .iter()
        .filter(|sent| !sent.up && sent.path.is_none())
        .collect();
    assert!(stray.is_empty(), "{:?}", stray.first());
    assert!(
        net.sfu
            .by_source
            .keys()
            .all(|source| at_node.contains(source))
    );
    media_flows_on(&net, alice, bob, b, moved, Duration::from_secs(1));
}

#[test]
fn a_session_with_no_path_for_15_s_takes_a_new_one() {
    let (mut net, alice, bob) = alice_and_bob(udp(5000));

    let lost = net.now;
    net.drop_path(alice, 0);
    net.run(Duration::from_secs(15));
    let found = net.now;
    let b = net.add_path(alice, Via::Label, None);
    net.run(Duration::from_secs(3));

    media_flows_on(&net, alice, bob, b, found, Duration::from_secs(2));
    let handshake: Vec<&Sent> = net
        .log
        .iter()
        .filter(|sent| sent.at >= lost && sent.kind == Kind::Dtls)
        .collect();
    assert!(
        handshake.is_empty(),
        "DTLS after the loss: {:?}",
        handshake.first()
    );
    assert_eq!(net.node_address(alice), Some(net.at_node(alice, b)));
    let into_the_void = net
        .log
        .iter()
        .filter(|sent| sent.client == alice && sent.up && sent.at >= lost && sent.at < found)
        .filter(|sent| sent.kind != Kind::Stun)
        .count();
    eprintln!(
        "client ICE: {:?}; node Disconnected: {:?}; media sent from the closed path in the gap: {into_the_void}",
        net.clients[alice]
            .ice
            .iter()
            .map(|(at, state)| (*at - lost, *state))
            .collect::<Vec<_>>(),
        net.disconnects(alice)
            .iter()
            .map(|at| *at - lost)
            .collect::<Vec<_>>(),
    );
}

#[test]
fn paths_of_different_families_live_together() {
    // UDP over IPv6 in use, a TCP path (IPv4 to str0m) added, and back.
    let (mut net, alice, bob) = alice_and_bob(udp_v6(5000));
    let added = net.now;
    let b = net.add_path(alice, Via::Label, None);
    net.run(CHECKED);
    assert_unused(&net, alice, b, added);
    assert_eq!(net.node_address(alice), Some(net.at_node(alice, 0)));
    assert!(
        !net.delivered_on(alice, b, net.now - CHECKED).is_empty(),
        "B checked"
    );
    let moved = net.now;
    net.drop_path(alice, 0);
    net.run(Duration::from_secs(2));
    media_flows_on(&net, alice, bob, b, moved, Duration::from_secs(1));

    let added = net.now;
    let a = net.add_path(alice, udp_v6(5001), None);
    net.run(CHECKED);
    assert_unused(&net, alice, a, added);
    assert_eq!(
        net.node_address(alice),
        Some(net.at_node(alice, b)),
        "a later IPv6 path is not used while TCP is"
    );
    let moved = net.now;
    net.drop_path(alice, b);
    net.run(Duration::from_secs(2));
    media_flows_on(&net, alice, bob, a, moved, Duration::from_secs(1));

    // Joined on TCP alone, UDP over IPv6 added later (the switch turned
    // on in a call).
    let (mut net, alice, bob) = alice_and_bob(Via::Label);
    let added = net.now;
    let a = net.add_path(alice, udp_v6(5002), None);
    net.run(CHECKED);
    assert_unused(&net, alice, a, added);
    assert!(
        !net.delivered_on(alice, a, net.now - CHECKED).is_empty(),
        "A checked"
    );
    assert_eq!(
        net.node_address(alice),
        Some(net.at_node(alice, 0)),
        "a later IPv6 path is not used while TCP is"
    );
    let moved = net.now;
    net.drop_path(alice, 0);
    net.run(Duration::from_secs(2));
    media_flows_on(&net, alice, bob, a, moved, Duration::from_secs(1));

    // The same with str0m's own priorities, which count down for each
    // family apart: the later IPv6 candidate outranks the TCP one, and
    // the client nominates both (Decision 11 forbids it).
    let mut str0m = Paths::new();
    str0m.str0m_priorities = true;
    let (mut net, alice, _) = alice_and_bob_in(str0m, Via::Label);
    let a = net.add_path(alice, udp_v6(5003), None);
    let since = net.now + CHECKED;
    net.run(CHECKED + CHECKED);
    let nominated_on = |path| {
        net.log
            .iter()
            .any(|sent| sent.at >= since && sent.path == Some(path) && sent.nominates)
    };
    assert!(
        nominated_on(0) && nominated_on(a),
        "str0m's priorities nominate both pairs"
    );
}

/// How long the transport lets UDP that answers STUN connect before it
/// moves (plan: `JOIN_UDP_CAP`).
const JOIN_UDP_CAP: Duration = Duration::from_secs(6);
/// Before when a handshake moved at `JOIN_UDP_CAP` must connect.
const CONNECTED_BY: Duration = Duration::from_millis(8500);

#[test]
fn a_handshake_stuck_on_one_path_finishes_on_the_other() {
    // DTLS retransmits with jitter: each run is a new draw.
    let mut connected_after = Vec::new();
    for _ in 0..10 {
        let mut net = Paths::new();
        let alice = net.join(1001, udp(5000), |_| {});
        net.clients[alice].paths[0].mode = Mode::StunOnly;
        let joined = net.now;
        net.run(JOIN_UDP_CAP);
        assert!(net.clients[alice].connected.is_none(), "DTLS can't pass");
        assert!(
            net.delivered_on(alice, 0, joined)
                .iter()
                .any(|sent| !sent.up && sent.kind == Kind::Stun),
            "A answers STUN"
        );

        let switched = net.now;
        net.drop_path(alice, 0);
        let b = net.add_path(alice, Via::Label, None);
        net.run(Duration::from_secs(20));

        let connected = net.clients[alice].connected.expect("Connected on B");
        connected_after.push(connected - joined);
        assert!(
            net.delivered_on(alice, b, switched)
                .iter()
                .any(|sent| sent.kind == Kind::Dtls)
        );
        assert_eq!(net.node_address(alice), Some(net.at_node(alice, b)));
    }
    eprintln!("connected after the start: {connected_after:?}");
    assert!(
        connected_after.iter().all(|after| *after < CONNECTED_BY),
        "{connected_after:?}"
    );
}

/// Binding requests client `index` sent on `path` between `from` and `to`.
fn checks(net: &Paths, index: usize, path: usize, from: Instant, to: Instant) -> Vec<Instant> {
    net.log
        .iter()
        .filter(|sent| sent.client == index && sent.up && sent.path == Some(path))
        .filter(|sent| sent.request && sent.at >= from && sent.at < to)
        .map(|sent| sent.at)
        .collect()
}

/// Step 3: how often a connected pair is checked, and how long total
/// silence takes to become ICE `Disconnected`, with str0m's defaults and
/// with a check every second (Decision 6). Silence starts at each quarter
/// second of a whole check interval, since where it falls between two
/// checks moves the result.
#[test]
fn measured_checks_and_time_to_disconnected() {
    for (name, tuned, interval_ms) in [("default", false, 3000), ("1 s, 22", true, 1000)] {
        let tune = |config: &mut RtcConfig| {
            if tuned {
                config.set_max_stun_rto(Duration::from_secs(1));
                config.set_max_stun_retransmits(22);
            }
        };
        let mut client_lost = Vec::new();
        let mut node_lost = Vec::new();
        for offset in (0..interval_ms).step_by(250) {
            let mut net = Paths::new();
            let alice = net.join(1001, udp(5000), tune);
            net.run(Duration::from_secs(5));
            assert!(net.clients[alice].connected.is_some());
            let from = net.now;
            net.run(Duration::from_secs(60) + Duration::from_millis(offset));
            if offset == 0 {
                let sent = checks(&net, alice, 0, from, net.now);
                let gaps: Vec<Duration> = sent.windows(2).map(|pair| pair[1] - pair[0]).collect();
                eprintln!(
                    "{name}: {} checks in 60 s, gaps {:?}..{:?}",
                    sent.len(),
                    gaps.iter().min(),
                    gaps.iter().max(),
                );
            }

            let silent = net.now;
            net.clients[alice].paths[0].mode = Mode::Nothing;
            net.run(Duration::from_secs(40));
            let lost = net.clients[alice]
                .ice_since(silent, IceConnectionState::Disconnected)
                .expect("client Disconnected");
            client_lost.push(lost - silent);
            node_lost.extend(net.disconnects(alice).first().map(|at| *at - silent));
        }
        eprintln!(
            "{name}: silence to client Disconnected {:?}..{:?}, node Disconnected {:?}..{:?}",
            client_lost.iter().min(),
            client_lost.iter().max(),
            node_lost.iter().min(),
            node_lost.iter().max(),
        );
        if tuned {
            assert!(
                client_lost
                    .iter()
                    .all(|lost| (Duration::from_secs(19)..=Duration::from_secs(24)).contains(lost)),
                "{name}: {client_lost:?}"
            );
        }
    }
}

/// Step 3: what the node sends back to someone alone in a channel, muted
/// (nothing sent) and then talking, other than STUN answers.
#[test]
fn measured_what_the_node_sends_a_lone_client() {
    let mut net = Paths::new();
    let alice = net.join(1001, udp(5000), |_| {});
    net.run(Duration::from_secs(2));
    assert!(net.clients[alice].connected.is_some());

    let report = |net: &Paths, from: Instant, to: Instant| {
        let back: Vec<&Sent> = net
            .log
            .iter()
            .filter(|sent| !sent.up && sent.delivered && sent.at >= from && sent.at < to)
            .filter(|sent| sent.kind != Kind::Stun)
            .collect();
        let mut kinds: Vec<Kind> = back.iter().map(|sent| sent.kind).collect();
        kinds.dedup();
        let mut edges = vec![from];
        edges.extend(back.iter().map(|sent| sent.at));
        edges.push(to);
        let widest = edges.windows(2).map(|pair| pair[1] - pair[0]).max();
        let first = back.first().map(|sent| sent.at - from);
        (back.len(), kinds, first, widest)
    };

    let muted = net.now;
    net.run(Duration::from_secs(30));
    let (count, kinds, first, widest) = report(&net, muted, net.now);
    eprintln!("muted: {count} packets {kinds:?}, first after {first:?}, widest gap {widest:?}");

    let talking = net.now;
    net.talk(alice, true);
    net.run(Duration::from_secs(30));
    let (count, kinds, first, widest) = report(&net, talking, net.now);
    eprintln!("talking: {count} packets {kinds:?}, first after {first:?}, widest gap {widest:?}");
    assert!(
        widest.is_some_and(|gap| gap < Duration::from_secs(4)),
        "talking alone: {widest:?} without anything but STUN back"
    );
}
