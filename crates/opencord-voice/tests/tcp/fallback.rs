//! Voice over TCP (plan Task 8): the app's own transport falls back to
//! the media socket by itself, and comes back. The app under test reaches
//! the node through a TCP relay (its gateway and media socket) and a UDP
//! relay; the one it talks with joins straight over UDP.

use std::net::SocketAddr;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use opencord_media::transport::{
    ConnectOptions, MediaPath, PathTimings, SinkWant, VoiceConnection, VoiceEvent, VoiceTarget,
};
use opencord_media::video::pattern::TestPattern;
use opencord_voice::node::NodeEvent;
use tokio::sync::mpsc::UnboundedReceiver;
use tokio::task::JoinHandle;

use super::common::publisher::{Publisher, VIDEO, camera_layers};
use super::common::relay::{Direction, TcpRelay, UdpRelay};
use super::common::*;
use super::{FRAME, frame};

/// The app's user, and the one it talks with.
pub(super) const APP: i64 = 1;
pub(super) const BOB: i64 = 2;

pub(super) fn shared_runner() -> bool {
    let shared = std::env::var_os("OPENCORD_SHARED_RUNNER").is_some();
    if shared {
        eprintln!("skipped: needs a machine of its own, not a shared runner");
    }
    shared
}

/// The networks between the app and the node.
pub(super) struct Net {
    pub(super) tcp: TcpRelay,
    pub(super) udp: UdpRelay,
}

impl Net {
    pub(super) async fn start(node: &Node) -> Self {
        let udp = SocketAddr::from(([127, 0, 0, 1], node.node.udp_port()));
        Self {
            tcp: TcpRelay::start(media_address(node)).await,
            udp: UdpRelay::start(udp).await,
        }
    }

    pub(super) fn options(&self) -> ConnectOptions {
        ConnectOptions {
            media_address: Some(self.udp.address()),
            ..ConnectOptions::default()
        }
    }

    pub(super) fn target(&self, node: &Node, user_id: i64, permissions: u64) -> VoiceTarget {
        VoiceTarget {
            gateway_url: format!("ws://{}/voice", self.tcp.address()),
            ..target(node, user_id, token_with(node, user_id, permissions, None))
        }
    }
}

/// Every event a connection gets, with when it came.
#[derive(Clone)]
pub(super) struct Log {
    pub(super) entries: Arc<Mutex<Vec<(Instant, VoiceEvent)>>>,
    began: Instant,
}

impl Log {
    pub(super) fn start(mut events: UnboundedReceiver<VoiceEvent>) -> (Self, JoinHandle<()>) {
        let log = Self {
            entries: Arc::new(Mutex::new(Vec::new())),
            began: Instant::now(),
        };
        let entries = Arc::clone(&log.entries);
        let task = tokio::spawn(async move {
            while let Some(event) = events.recv().await {
                entries.lock().unwrap().push((Instant::now(), event));
            }
        });
        (log, task)
    }

    pub(super) fn all(&self, pick: impl Fn(&VoiceEvent) -> bool) -> Vec<Instant> {
        self.entries
            .lock()
            .unwrap()
            .iter()
            .filter(|(_, event)| pick(event))
            .map(|(at, _)| *at)
            .collect()
    }

    /// When `user_id`'s sound arrived, from `since` on.
    pub(super) fn heard(&self, user_id: i64, since: Instant) -> Vec<Instant> {
        self.entries
            .lock()
            .unwrap()
            .iter()
            .filter_map(|(_, event)| match event {
                VoiceEvent::Audio(audio) if audio.user_id == user_id && audio.arrived >= since => {
                    Some(audio.arrived)
                }
                _ => None,
            })
            .collect()
    }

    pub(super) fn paths(&self) -> Vec<MediaPath> {
        self.entries
            .lock()
            .unwrap()
            .iter()
            .filter_map(|(_, event)| match event {
                VoiceEvent::PathChanged(path) => Some(*path),
                _ => None,
            })
            .collect()
    }

    /// Waits for media to connect, the first time.
    pub(super) async fn connected(&self) -> Instant {
        self.until_after(self.began, WAIT, connected)
            .await
            .expect("connected")
    }

    /// Waits up to `within` for an event `pick` likes that came after
    /// `since`: when it came.
    pub(super) async fn until_after(
        &self,
        since: Instant,
        within: Duration,
        pick: impl Fn(&VoiceEvent) -> bool,
    ) -> Option<Instant> {
        let end = Instant::now() + within;
        loop {
            if let Some(at) = self.all(&pick).into_iter().find(|at| *at >= since) {
                return Some(at);
            }
            if Instant::now() >= end {
                return None;
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    }

    /// `user_id` joined or left after the start.
    fn comings_and_goings(&self, user_id: i64) -> usize {
        self.all(|event| match event {
            VoiceEvent::ClientDisconnected { user_id: gone } => *gone == user_id,
            _ => false,
        })
        .len()
            + self
                .all(|event| match event {
                    VoiceEvent::ClientConnected { user_id: came, .. } => *came == user_id,
                    _ => false,
                })
                .len()
                .saturating_sub(1)
    }
}

/// Sends a frame every 20 ms until dropped.
pub(super) struct Talker(JoinHandle<()>);

impl Drop for Talker {
    fn drop(&mut self) {
        self.0.abort();
    }
}

pub(super) fn talk(connection: Arc<VoiceConnection>) -> Talker {
    Talker(tokio::spawn(async move {
        let mut every = tokio::time::interval(FRAME);
        let mut index = 0u16;
        loop {
            every.tick().await;
            connection.send_audio(frame(index, 40));
            index = index.wrapping_add(1);
        }
    }))
}

/// The longest wait between `start` and `end` for the next of `times`.
pub(super) fn widest_gap(times: &[Instant], start: Instant, end: Instant) -> Duration {
    let mut last = start;
    let mut widest = Duration::ZERO;
    for at in times.iter().copied().filter(|at| *at > start && *at <= end) {
        widest = widest.max(at - last);
        last = at;
    }
    widest.max(end.saturating_duration_since(last))
}

/// The app, connecting through `net`; doesn't wait for media.
pub(super) async fn app(
    node: &Node,
    net: &Net,
    options: ConnectOptions,
) -> (Arc<VoiceConnection>, Log, JoinHandle<()>) {
    let (connection, events) =
        VoiceConnection::connect_with(net.target(node, APP, CONNECT), options)
            .await
            .unwrap();
    let (log, task) = Log::start(events);
    (Arc::new(connection), log, task)
}

/// Bob, straight over UDP, connected.
pub(super) async fn bob(node: &Node) -> (Arc<VoiceConnection>, Log, JoinHandle<()>) {
    let (connection, events) = join(node, BOB).await;
    let (log, task) = Log::start(events);
    (Arc::new(connection), log, task)
}

pub(super) fn connected(event: &VoiceEvent) -> bool {
    matches!(event, VoiceEvent::MediaConnected)
}

pub(super) fn disconnected(event: &VoiceEvent) -> bool {
    matches!(event, VoiceEvent::MediaDisconnected)
}

/// The app and Bob hear each other within `within` of `from`.
pub(super) async fn hear_each_other(app: &Log, bob: &Log, from: Instant, within: Duration) {
    let end = Instant::now() + within;
    loop {
        let (app_heard, bob_heard) = (app.heard(BOB, from).len(), bob.heard(APP, from).len());
        if app_heard >= 10 && bob_heard >= 10 {
            return;
        }
        assert!(
            Instant::now() < end,
            "the app heard {app_heard} frames of Bob, Bob {bob_heard} of the app"
        );
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
}

/// The node started one session for each user and ended none.
fn one_session_each(node: &mut Node) {
    let mut connected = 0;
    while let Ok(event) = node.events.try_recv() {
        match event {
            NodeEvent::Connected { user_id: APP, .. } => connected += 1,
            NodeEvent::Disconnected { user_id, .. } => panic!("{user_id} was disconnected"),
            _ => {}
        }
    }
    assert_eq!(connected, 1, "the app's sessions");
    assert_eq!(node.node.load().participants, 2);
}

#[tokio::test]
async fn with_all_udp_blocked_a_call_connects_over_tcp() {
    if shared_runner() {
        return;
    }
    let _machine = whole_machine().await;
    let node = node().await;
    let net = Net::start(&node).await;
    net.udp.block(Direction::Both);
    let (bob_connection, bob_events) = join_with(
        &node,
        BOB,
        token_with(&node, BOB, VIDEO, None),
        ConnectOptions::default(),
    )
    .await;

    let started = Instant::now();
    let (connection, events) =
        VoiceConnection::connect_with(net.target(&node, APP, VIDEO), net.options())
            .await
            .unwrap();
    let app = Publisher::start(
        connection,
        events,
        TestPattern::new("cam-app", camera_layers(), Instant::now()),
    )
    .await
    .unwrap();
    let bob = Publisher::start(
        bob_connection,
        bob_events,
        TestPattern::new("cam-bob", camera_layers(), Instant::now()),
    )
    .await
    .unwrap();
    let within = Duration::from_secs(5);
    while !app.saw(connected) && started.elapsed() < within {
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    let took = started.elapsed();
    eprintln!("connected over TCP {took:?} after the start");

    assert!(app.saw(connected), "not connected in {within:?}");
    assert!(app.saw(|event| matches!(event, VoiceEvent::PathChanged(MediaPath::Tcp))));
    assert!(!app.saw(|event| matches!(event, VoiceEvent::PathChanged(MediaPath::Udp))));
    let want = |track: &str| {
        vec![SinkWant {
            track_id: track.to_owned(),
            max_height: 360,
        }]
    };
    app.connection.set_sink_wants(want("cam-bob"));
    bob.connection.set_sink_wants(want("cam-app"));
    let talked = Instant::now();
    let _app_talks = talk(Arc::clone(&app.connection));
    let _bob_talks = talk(Arc::clone(&bob.connection));
    let video_from = |user: i64| move |event: &VoiceEvent| matches!(event, VoiceEvent::Video(video) if video.user_id == user);
    let heard_from = |user: i64| move |event: &VoiceEvent| matches!(event, VoiceEvent::Audio(audio) if audio.user_id == user && audio.arrived > talked);
    let end = Instant::now() + WAIT;
    while !(app.saw(video_from(BOB))
        && bob.saw(video_from(APP))
        && app.saw(heard_from(BOB))
        && bob.saw(heard_from(APP)))
    {
        assert!(Instant::now() < end, "sound or pictures missing");
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    assert!(net.udp.packets_from_app() > 0, "UDP was tried");
}

#[tokio::test]
async fn without_a_udp_address_tcp_starts_at_once() {
    if shared_runner() {
        return;
    }
    let _machine = whole_machine().await;
    let node = start_node_announcing(true, 0, "udp.invalid").await;
    let net = Net::start(&node).await;

    let started = Instant::now();
    let (_app, log, _task) = app(&node, &net, ConnectOptions::default()).await;
    let at = log
        .until_after(started, WAIT, connected)
        .await
        .expect("connected");

    eprintln!("connected {:?} after the start", at - started);
    assert!(at - started < Duration::from_secs(1), "{:?}", at - started);
    assert_eq!(log.paths(), [MediaPath::Tcp]);
    assert_eq!(net.tcp.media_connections(), 1);
}

#[tokio::test]
async fn with_udp_refused_tcp_starts_at_once() {
    if shared_runner() {
        return;
    }
    let _machine = whole_machine().await;
    let node = node().await;
    let net = Net::start(&node).await;
    net.udp.refuse();

    let started = Instant::now();
    let (_app, log, _task) = app(&node, &net, net.options()).await;
    let at = log
        .until_after(started, WAIT, connected)
        .await
        .expect("connected");
    eprintln!("connected {:?} after the start", at - started);
    tokio::time::sleep_until((started + Duration::from_secs(10)).into()).await;

    assert!(at - started < Duration::from_secs(1), "{:?}", at - started);
    assert_eq!(log.paths(), [MediaPath::Tcp]);
    assert_eq!(net.tcp.media_connections(), 1, "media sockets in 10 s");
}

#[tokio::test]
async fn a_network_that_only_answers_stun_connects_over_tcp() {
    if shared_runner() {
        return;
    }
    let _machine = whole_machine().await;
    let node = node().await;
    let net = Net::start(&node).await;
    net.udp.block(Direction::AllButStun);

    let started = Instant::now();
    let (_app, log, _task) = app(&node, &net, net.options()).await;
    let at = log
        .until_after(started, Duration::from_secs(12), connected)
        .await
        .expect("connected");

    eprintln!("connected {:?} after the start", at - started);
    assert!(at - started < Duration::from_secs(9), "{:?}", at - started);
    assert_eq!(log.paths(), [MediaPath::Tcp]);
}

/// On UDP, UDP stops as `direction` says: the sound is back within
/// `within`, nobody sees the app leave or join, the node keeps its
/// session.
async fn blocking_udp_mid_call_moves_to_tcp(direction: Direction, within: Duration) {
    if shared_runner() {
        return;
    }
    let _machine = whole_machine().await;
    let mut node = node().await;
    let net = Net::start(&node).await;
    let (bob, bob_log, _bob_task) = bob(&node).await;
    let (app, log, _task) = app(&node, &net, net.options()).await;
    log.connected().await;
    let _app_talks = talk(Arc::clone(&app));
    let _bob_talks = talk(Arc::clone(&bob));
    tokio::time::sleep(Duration::from_secs(2)).await;
    assert_eq!(log.paths(), [MediaPath::Udp]);

    let blocked = Instant::now();
    net.udp.block(direction);
    let moved = log
        .until_after(blocked, Duration::from_secs(20), |event| {
            matches!(event, VoiceEvent::PathChanged(MediaPath::Tcp))
        })
        .await
        .expect("moved to TCP");
    tokio::time::sleep(within + Duration::from_secs(3)).await;
    let end = Instant::now();

    let app_heard = log.heard(BOB, blocked);
    let bob_heard = bob_log.heard(APP, blocked);
    let gaps = (
        widest_gap(&app_heard, blocked, end),
        widest_gap(&bob_heard, blocked, end),
    );
    eprintln!(
        "{direction:?}: on TCP {:?} after the block; widest gaps: the app heard {:?}, Bob {:?}",
        moved - blocked,
        gaps.0,
        gaps.1
    );
    assert!(gaps.0 < within && gaps.1 < within, "{gaps:?}");
    assert!(log.all(disconnected).is_empty(), "MediaDisconnected");
    assert_eq!(bob_log.comings_and_goings(APP), 0);
    one_session_each(&mut node);
}

#[tokio::test]
async fn blocking_udp_mid_call_moves_to_tcp_both_ways() {
    blocking_udp_mid_call_moves_to_tcp(Direction::Both, Duration::from_secs(8)).await;
}

#[tokio::test]
async fn blocking_udp_mid_call_moves_to_tcp_towards_the_node() {
    blocking_udp_mid_call_moves_to_tcp(Direction::ToNode, Duration::from_secs(8)).await;
}

#[tokio::test]
async fn blocking_udp_mid_call_moves_to_tcp_towards_the_app() {
    blocking_udp_mid_call_moves_to_tcp(Direction::ToApp, Duration::from_secs(8)).await;
}

#[tokio::test]
async fn blocking_udp_mid_call_moves_to_tcp_all_but_stun() {
    blocking_udp_mid_call_moves_to_tcp(Direction::AllButStun, Duration::from_secs(12)).await;
}

#[tokio::test]
async fn udp_comes_back() {
    if shared_runner() {
        return;
    }
    let _machine = whole_machine().await;
    let node = node().await;
    let net = Net::start(&node).await;
    let (bob, bob_log, _bob_task) = bob(&node).await;
    net.udp.block(Direction::Both);
    let options = ConnectOptions {
        timings: PathTimings {
            return_at_most_every: Duration::from_secs(3),
            retry_udp_every: Duration::from_secs(5),
            ..PathTimings::default()
        },
        ..net.options()
    };
    let (app, log, _task) = app(&node, &net, options).await;
    log.connected().await;
    assert_eq!(log.paths(), [MediaPath::Tcp]);
    let _app_talks = talk(Arc::clone(&app));
    let _bob_talks = talk(Arc::clone(&bob));
    let from = Instant::now() + Duration::from_secs(1);
    let unblocked = Instant::now();
    net.udp.unblock();

    let back = log
        .until_after(unblocked, Duration::from_secs(30), |event| {
            matches!(event, VoiceEvent::PathChanged(MediaPath::Udp))
        })
        .await
        .expect("back on UDP");
    tokio::time::sleep(Duration::from_secs(3)).await;
    let end = Instant::now();

    let gaps = (
        widest_gap(&log.heard(BOB, from), from, end),
        widest_gap(&bob_log.heard(APP, from), from, end),
    );
    eprintln!(
        "back on UDP {:?} after it came back; widest gaps: the app heard {:?}, Bob {:?}",
        back - from,
        gaps.0,
        gaps.1
    );
    assert_eq!(log.paths(), [MediaPath::Tcp, MediaPath::Udp]);
    let most = Duration::from_millis(200);
    assert!(gaps.0 <= most && gaps.1 <= most, "{gaps:?}");
}

/// Alone for 60 s on a UDP path that works, talking or not: no other path.
async fn alone_stays_on_udp(talking: bool) {
    let _machine = shared_machine().await;
    let node = node().await;
    let net = Net::start(&node).await;
    let (app, log, _task) = app(&node, &net, net.options()).await;
    log.connected().await;
    let _talks = talking.then(|| talk(Arc::clone(&app)));

    tokio::time::sleep(Duration::from_secs(60)).await;

    assert_eq!(log.paths(), [MediaPath::Udp]);
    assert_eq!(net.tcp.media_connections(), 0, "media sockets opened");
    assert!(log.all(disconnected).is_empty());
}

#[tokio::test]
async fn alone_and_muted_stays_on_udp() {
    alone_stays_on_udp(false).await;
}

#[tokio::test]
async fn alone_and_talking_stays_on_udp() {
    alone_stays_on_udp(true).await;
}

/// The app on TCP with the switch off, Bob over UDP, both talking.
async fn on_tcp(
    node: &Node,
    net: &Net,
) -> (
    Arc<VoiceConnection>,
    Log,
    Arc<VoiceConnection>,
    Log,
    Vec<Talker>,
    Vec<JoinHandle<()>>,
) {
    let (bob, bob_log, bob_task) = bob(node).await;
    let options = ConnectOptions {
        high_quality: false,
        ..net.options()
    };
    let (app, log, task) = app(node, net, options).await;
    log.connected().await;
    assert_eq!(log.paths(), [MediaPath::Tcp]);
    let talkers = vec![talk(Arc::clone(&app)), talk(Arc::clone(&bob))];
    hear_each_other(&log, &bob_log, Instant::now(), WAIT).await;
    (app, log, bob, bob_log, talkers, vec![task, bob_task])
}

/// After `at`, sound comes back both ways within `within`, and nobody
/// lost media or saw the app leave.
async fn sound_back(log: &Log, bob_log: &Log, at: Instant, within: Duration) {
    tokio::time::sleep(within + Duration::from_secs(2)).await;
    let end = Instant::now();
    let gaps = (
        widest_gap(&log.heard(BOB, at), at, end),
        widest_gap(&bob_log.heard(APP, at), at, end),
    );
    eprintln!("widest gaps: the app heard {:?}, Bob {:?}", gaps.0, gaps.1);
    assert!(gaps.0 < within && gaps.1 < within, "{gaps:?}");
    assert!(log.all(disconnected).is_empty(), "MediaDisconnected");
    assert!(
        bob_log.all(disconnected).is_empty(),
        "Bob's MediaDisconnected"
    );
    assert_eq!(bob_log.comings_and_goings(APP), 0);
}

#[tokio::test]
async fn a_cut_media_socket_comes_back() {
    if shared_runner() {
        return;
    }
    let _machine = whole_machine().await;
    let mut node = node().await;
    let net = Net::start(&node).await;
    let (_app, log, _bob, bob_log, _talkers, _tasks) = on_tcp(&node, &net).await;

    let cut = Instant::now();
    net.tcp.cut_media();

    sound_back(&log, &bob_log, cut, Duration::from_secs(3)).await;
    assert_eq!(net.tcp.media_connections(), 2);
    one_session_each(&mut node);
}

#[tokio::test]
async fn a_frozen_media_socket_is_replaced() {
    if shared_runner() {
        return;
    }
    let _machine = whole_machine().await;
    let mut node = node().await;
    let net = Net::start(&node).await;
    let (_app, log, _bob, bob_log, _talkers, _tasks) = on_tcp(&node, &net).await;

    let frozen = Instant::now();
    net.tcp.freeze_media();

    sound_back(&log, &bob_log, frozen, Duration::from_secs(10)).await;
    assert_eq!(net.tcp.media_connections(), 2);
    one_session_each(&mut node);
}

#[tokio::test]
async fn a_network_change_on_tcp_reconnects() {
    if shared_runner() {
        return;
    }
    let _machine = whole_machine().await;
    let mut node = node().await;
    let net = Net::start(&node).await;
    let (app, log, _bob, bob_log, _talkers, _tasks) = on_tcp(&node, &net).await;

    let changed = Instant::now();
    app.simulate_network_change();

    sound_back(&log, &bob_log, changed, Duration::from_secs(3)).await;
    assert_eq!(net.tcp.media_connections(), 2);
    assert!(net.udp.packets_from_app() == 0, "UDP with the switch off");
    one_session_each(&mut node);
}

#[tokio::test]
async fn the_gateway_can_drop_and_resume_on_tcp() {
    if shared_runner() {
        return;
    }
    let _machine = whole_machine().await;
    let mut node = node().await;
    let net = Net::start(&node).await;
    let (app, log, _bob, bob_log, _talkers, _tasks) = on_tcp(&node, &net).await;

    let dropped = Instant::now();
    app.drop_gateway();

    log.until_after(dropped, WAIT, |event| matches!(event, VoiceEvent::Resumed))
        .await
        .expect("resumed");
    sound_back(&log, &bob_log, dropped, Duration::from_millis(500)).await;
    assert_eq!(net.tcp.media_connections(), 1, "the media socket stayed");
    one_session_each(&mut node);
}

#[tokio::test]
async fn media_that_recovers_late_says_so() {
    if shared_runner() {
        return;
    }
    let _machine = whole_machine().await;
    let node = node().await;
    let net = Net::start(&node).await;
    let (_app, log, _task) = app(&node, &net, net.options()).await;
    let first = log.connected().await;

    let blocked = Instant::now();
    net.udp.block(Direction::Both);
    net.tcp.refuse_media(true);
    tokio::time::sleep(Duration::from_secs(25)).await;
    let unblocked = Instant::now();
    net.udp.unblock();
    net.tcp.refuse_media(false);
    let back = log.until_after(unblocked, WAIT, connected).await;
    tokio::time::sleep(WAIT).await;

    let lost = log.all(disconnected);
    let connects = log.all(connected);
    eprintln!(
        "lost {:?} after the block; connected again {:?} after it ended",
        lost.iter().map(|at| *at - blocked).collect::<Vec<_>>(),
        connects
            .iter()
            .skip(1)
            .map(|at| *at - unblocked)
            .collect::<Vec<_>>()
    );
    assert!(back.is_some());
    assert_eq!(lost.len(), 1, "MediaDisconnected once");
    assert!(
        lost[0] - blocked >= Duration::from_secs(19),
        "lost too early"
    );
    assert_eq!(connects.len(), 2, "MediaConnected, then again");
    assert!(connects[0] == first && connects[1] > unblocked);
}

#[tokio::test]
async fn udp_over_ipv6_falls_back_too() {
    if std::net::UdpSocket::bind("[::1]:0").is_err() {
        eprintln!("skipped: no IPv6 here");
        return;
    }
    if shared_runner() {
        return;
    }
    let _machine = whole_machine().await;
    let node = node().await;
    let net = Net::start(&node).await;
    let v6 = UdpRelay::start(SocketAddr::from((
        std::net::Ipv6Addr::LOCALHOST,
        node.node.udp_port(),
    )))
    .await;
    let (bob, bob_log, _bob_task) = bob(&node).await;
    let options = ConnectOptions {
        high_quality: false,
        media_address: Some(v6.address()),
        timings: PathTimings {
            retry_udp_every: Duration::from_secs(5),
            ..PathTimings::default()
        },
        ..ConnectOptions::default()
    };
    let (app, log, _task) = app(&node, &net, options).await;
    log.connected().await;
    let _talkers = [talk(Arc::clone(&app)), talk(Arc::clone(&bob))];
    assert_eq!(v6.packets_from_app(), 0, "UDP with the switch off");

    // On: an IPv6 UDP candidate after the media socket's IPv4 one.
    let on = Instant::now();
    app.set_high_quality(true);
    let on_udp = log
        .until_after(on, Duration::from_secs(20), |event| {
            matches!(event, VoiceEvent::PathChanged(MediaPath::Udp))
        })
        .await
        .expect("on IPv6 UDP");
    tokio::time::sleep(Duration::from_secs(3)).await;
    assert_eq!(log.paths(), [MediaPath::Tcp, MediaPath::Udp]);
    let heard = on_udp + Duration::from_millis(500);
    hear_each_other(&log, &bob_log, heard, WAIT).await;

    // And back to TCP when IPv6 UDP stops.
    let blocked = Instant::now();
    v6.block(Direction::Both);
    let on_tcp = log
        .until_after(blocked, Duration::from_secs(20), |event| {
            matches!(event, VoiceEvent::PathChanged(MediaPath::Tcp))
        })
        .await;
    tokio::time::sleep(Duration::from_secs(2)).await;
    let paths = log.paths();
    eprintln!(
        "on IPv6 UDP {:?} after turning it on; paths {paths:?}",
        on_udp - on
    );
    assert!(on_tcp.is_some());
    assert_eq!(paths, [MediaPath::Tcp, MediaPath::Udp, MediaPath::Tcp]);
    hear_each_other(&log, &bob_log, Instant::now(), WAIT).await;
    eprintln!("on TCP {:?} after the block", on_tcp.map(|at| at - blocked));
    assert!(log.all(disconnected).is_empty());
}

#[tokio::test]
async fn a_slow_uplink_keeps_sound_fresh() {
    // On shared runners too: only there are the other systems' buffers
    // tested.
    let _machine = whole_machine().await;
    let node = node().await;
    let net = Net::start(&node).await;
    net.tcp.slow_media(300_000, Duration::from_millis(20));
    let (bob, bob_log, _bob_task) = bob(&node).await;
    let options = ConnectOptions {
        high_quality: false,
        ..net.options()
    };
    let (connection, events) =
        VoiceConnection::connect_with(net.target(&node, APP, VIDEO), options)
            .await
            .unwrap();
    let app = Publisher::start(
        connection,
        events,
        TestPattern::new("cam-app", camera_layers(), Instant::now()),
    )
    .await
    .unwrap();
    bob.set_sink_wants(vec![SinkWant {
        track_id: "cam-app".to_owned(),
        max_height: 720,
    }]);
    // Each frame's send time, by its number.
    let sent = Arc::new(Mutex::new(Vec::new()));
    let talker = {
        let (connection, sent) = (Arc::clone(&app.connection), Arc::clone(&sent));
        tokio::spawn(async move {
            let mut every = tokio::time::interval(FRAME);
            for index in 0..=u16::MAX {
                every.tick().await;
                sent.lock().unwrap().push(Instant::now());
                connection.send_audio(frame(index, 80));
            }
        })
    };
    tokio::time::sleep(Duration::from_secs(8)).await;
    let from = Instant::now();
    tokio::time::sleep(Duration::from_secs(15)).await;
    talker.abort();

    let sent = sent.lock().unwrap().clone();
    let mut ages: Vec<Duration> = bob_log
        .entries
        .lock()
        .unwrap()
        .iter()
        .filter_map(|(_, event)| match event {
            VoiceEvent::Audio(audio) if audio.user_id == APP && audio.arrived >= from => {
                let index = u16::from_be_bytes([audio.payload[2], audio.payload[3]]);
                sent.get(usize::from(index)).map(|at| audio.arrived - *at)
            }
            _ => None,
        })
        .collect();
    ages.sort();
    let layers: Vec<u8> = bob_log
        .entries
        .lock()
        .unwrap()
        .iter()
        .filter_map(|(at, event)| match event {
            VoiceEvent::Video(video) if video.user_id == APP && *at >= from => Some(video.layer),
            _ => None,
        })
        .collect();
    let most = if cfg!(target_os = "linux") {
        Duration::from_millis(400)
    } else {
        Duration::from_millis(900)
    };
    let pick = |share: f64| ages[((ages.len() - 1) as f64 * share) as usize];
    eprintln!(
        "{} frames heard in 15 s; ages: median {:?}, 95 % {:?}, oldest {:?}; video frames {}, top layer {:?}",
        ages.len(),
        pick(0.5),
        pick(0.95),
        ages.last(),
        layers.len(),
        layers.iter().max()
    );
    assert!(
        ages.len() > 15 * 50 / 2,
        "sound missing: {} frames",
        ages.len()
    );
    assert!(
        ages.last().is_some_and(|oldest| *oldest < most),
        "{:?}",
        ages.last()
    );
    assert!(!layers.is_empty(), "no video");
    assert!(
        layers.iter().all(|layer| *layer < 2),
        "top layer over 300 kbit/s"
    );
}

#[tokio::test]
async fn an_old_node_works_as_before() {
    if shared_runner() {
        return;
    }
    let _machine = whole_machine().await;
    let node = node().await;
    let net = Net::start(&node).await;
    let (bob, bob_log, _bob_task) = bob(&node).await;
    let (gateway_url, media_sockets) = old_gateway(&node).await;
    let target = VoiceTarget {
        gateway_url,
        ..net.target(&node, APP, CONNECT)
    };
    let (connection, events) = VoiceConnection::connect_with(target, net.options())
        .await
        .unwrap();
    let (log, _task) = Log::start(events);
    let app = Arc::new(connection);
    log.connected().await;
    let _talkers = [talk(Arc::clone(&app)), talk(Arc::clone(&bob))];
    hear_each_other(&log, &bob_log, Instant::now(), WAIT).await;
    assert_eq!(log.paths(), [MediaPath::Udp]);

    let blocked = Instant::now();
    net.udp.block(Direction::Both);
    let lost = log
        .until_after(blocked, Duration::from_secs(30), disconnected)
        .await;

    let lost = lost.expect("MediaDisconnected");
    eprintln!("MediaDisconnected {:?} after the block", lost - blocked);
    assert_eq!(log.paths(), [MediaPath::Udp]);
    assert_eq!(
        media_sockets.load(std::sync::atomic::Ordering::SeqCst),
        0,
        "media sockets with an old node"
    );
}

#[tokio::test]
async fn a_new_media_socket_keeps_the_call_off_a_udp_path_being_tried() {
    if shared_runner() {
        return;
    }
    let _machine = whole_machine().await;
    let node = node().await;
    let net = Net::start(&node).await;
    let (bob, bob_log, _bob_task) = bob(&node).await;
    // UDP is tried again soon, and not trusted within the test.
    net.udp.block(Direction::Both);
    let options = ConnectOptions {
        timings: PathTimings {
            retry_udp_every: Duration::from_secs(2),
            udp_proven_for: Duration::from_secs(60),
            ..PathTimings::default()
        },
        ..net.options()
    };
    let (app, log, _task) = app(&node, &net, options).await;
    log.connected().await;
    let _talkers = [talk(Arc::clone(&app)), talk(Arc::clone(&bob))];
    let tried = net.udp.packets_from_app();
    tokio::time::sleep(Duration::from_secs(3)).await;
    assert!(net.udp.packets_from_app() > tried, "UDP not tried");

    // A new media socket while the UDP path being tried is quiet...
    let cut = Instant::now();
    net.tcp.cut_media();
    sound_back(&log, &bob_log, cut, Duration::from_secs(3)).await;
    // ...and then that path answers: still not proven, so not used.
    net.udp.unblock();
    let answered = Instant::now();
    sound_back(&log, &bob_log, answered, Duration::from_secs(3)).await;

    eprintln!(
        "paths {:?}, media sockets {}",
        log.paths(),
        net.tcp.media_connections()
    );
    assert_eq!(net.tcp.media_connections(), 2);
    assert_eq!(log.paths(), [MediaPath::Tcp], "moved before Paths said so");
}
