//! The paths of one voice connection (voice over TCP, plan Task 8): at
//! most one UDP socket and one media socket, each an ICE path of the same
//! str0m `Rtc`, opened, used and closed as [`Paths`] says.
//!
//! With a node that takes TCP:
//! - every local candidate comes from [`local_candidate`], numbered in the
//!   order the paths were opened, so the path not in use is always the
//!   later, lower one (Decision 11), and no address is ever a candidate
//!   twice (str0m would bring the old one back with its old priority);
//! - a packet str0m sends goes out only on the path that is exactly its
//!   source and destination: str0m pairs a media socket's address with the
//!   node's IPv6 address, and keeps sending from a candidate it was told
//!   to drop;
//! - the transport says when media is lost, not ICE (Decision 12).
//!
//! With an old node there is one UDP socket and everything stays as it
//! was: str0m's own candidates, rebinding on a send error or a new route.

use std::collections::{HashSet, VecDeque};
use std::net::{IpAddr, SocketAddr};
use std::time::{Duration, Instant};

use str0m::{Candidate, Input, Rtc};
use tokio::net::UdpSocket;
use tokio::sync::mpsc;
use tokio::task::JoinHandle;

use super::gateway::GatewayUrl;
use super::paths::{MediaPath, PathAction, PathEvent, PathId, PathTimings, Paths, local_candidate};
use super::tcp::{self, LABEL_REMOTE, MediaSocket};
use super::{Authority, TransportError, VoiceEvent};

/// A socket the call moved off is still read this long: the node sends to
/// it until it sees the new path nominated.
const RETIRE_FOR: Duration = Duration::from_secs(3);
/// With UDP the only path, a socket whose sends fail is replaced at most
/// this often (phones drop a socket when the network goes away).
const REBIND_EVERY: Duration = Duration::from_secs(5);
/// A new UDP socket that gets an address this `Rtc` already had is bound
/// again, at most this many times.
const BIND_TRIES: usize = 8;
/// Round trip assumed for the media socket's send buffer until one is
/// measured.
const ROUND_TRIP: Duration = Duration::from_millis(100);

/// How a connection chooses its paths.
#[derive(Debug, Clone)]
pub(super) struct PathOptions {
    pub high_quality: bool,
    /// Where UDP goes instead of the node's candidate (tests' relays).
    pub media_address: Option<SocketAddr>,
    pub timings: PathTimings,
}

/// Where and how the media socket is opened.
#[derive(Clone)]
pub(super) struct TcpTarget {
    pub url: GatewayUrl,
    pub fingerprint: Option<[u8; 32]>,
    pub authority: Option<Authority>,
    pub session_id: String,
    pub secret: Vec<u8>,
}

/// A background job that finished.
pub(super) enum Opened {
    Tcp(PathId, Result<MediaSocket, TransportError>),
    Lookup(Result<SocketAddr, TransportError>),
}

/// See [`Links::waits`].
pub(super) struct Waits<'a> {
    pub udp: Option<(&'a UdpSocket, PathId)>,
    pub tcp: Option<(PathId, &'a mut tcp::Incoming)>,
    pub opened: &'a mut mpsc::UnboundedReceiver<Opened>,
}

/// A packet on one of the paths: which, and its bytes.
#[cfg(any(test, feature = "testing"))]
#[derive(Clone)]
pub(super) struct Routed {
    pub path: PathId,
    pub data: Vec<u8>,
}

#[cfg(any(test, feature = "testing"))]
impl AsRef<[u8]> for Routed {
    fn as_ref(&self) -> &[u8] {
        &self.data
    }
}

struct UdpPath {
    id: PathId,
    socket: UdpSocket,
    local: SocketAddr,
    remote: SocketAddr,
    candidate: Candidate,
    /// Its place among the local candidates (an old node's: 0).
    nth: u32,
}

struct TcpPath {
    id: PathId,
    local: SocketAddr,
    /// Its place among the local candidates, taken when it was opened.
    nth: u32,
    candidate: Option<Candidate>,
    socket: Option<MediaSocket>,
    opening: Option<JoinHandle<()>>,
}

impl Drop for TcpPath {
    fn drop(&mut self) {
        if let Some(opening) = self.opening.take() {
            opening.abort();
        }
    }
}

/// A socket the call moved off, read until `until`.
struct Retired<T> {
    id: PathId,
    socket: T,
    local: SocketAddr,
    remote: SocketAddr,
    until: Instant,
}

/// The sockets of one connection and which path is which.
pub(super) struct Links {
    /// `None` with an old node.
    paths: Option<Paths>,
    target: TcpTarget,
    /// The node's UDP candidate, as the node gave it.
    udp_host: Option<(String, u16)>,
    /// What it was looked up as; `None` until then, or when it failed.
    udp_remote: Option<SocketAddr>,
    /// A lookup running for this UDP path, and the path's number.
    looking_up: Option<(PathId, u32, JoinHandle<()>)>,
    udp: Option<UdpPath>,
    tcp: Option<TcpPath>,
    udp_retired: Option<Retired<UdpSocket>>,
    tcp_retired: Option<Retired<MediaSocket>>,
    /// The next local candidate's number (Decision 11).
    nth: u32,
    /// The last media socket's label number.
    labels: u16,
    /// Every local address this `Rtc` has had: each grows by one a
    /// socket, at most one every few seconds.
    used: HashSet<SocketAddr>,
    remotes: HashSet<SocketAddr>,
    opened: (
        mpsc::UnboundedSender<Opened>,
        mpsc::UnboundedReceiver<Opened>,
    ),
    actions: VecDeque<PathAction>,
    events: VecDeque<PathEvent>,
    /// str0m connected once.
    connected: bool,
    /// The kind of path media last left on, and what was last said.
    sending_on: Option<MediaPath>,
    told: Option<MediaPath>,
    ticked: Instant,
    /// The local address the system reaches the node's UDP address from.
    route: Option<IpAddr>,
    /// A UDP send failed since the socket was bound.
    send_failed: bool,
    rebound: Option<Instant>,
    /// What the media socket holds last followed this estimate.
    followed: Option<u64>,
    estimate: u64,
    round_trip: Duration,
    /// How often the route was asked for.
    #[cfg(test)]
    route_probes: std::cell::Cell<u32>,
}

impl Links {
    /// For a node that takes TCP (`takes_tcp`) the paths `options` ask
    /// for, or the one UDP socket of today for an old node, which fails
    /// the connection when it can't be set up. `udp_host` is the node's
    /// candidate; looked up here only if UDP is wanted from the start.
    pub async fn start(
        rtc: &mut Rtc,
        takes_tcp: bool,
        udp_host: Option<(String, u16)>,
        target: TcpTarget,
        options: PathOptions,
        estimate: u64,
    ) -> Result<Self, TransportError> {
        let now = Instant::now();
        let (paths, actions) = if takes_tcp {
            let (paths, actions) = Paths::new(now, options.high_quality, true, options.timings);
            (Some(paths), actions)
        } else {
            (None, Vec::new())
        };
        let mut links = Self {
            paths,
            target,
            udp_host,
            udp_remote: options.media_address,
            looking_up: None,
            udp: None,
            tcp: None,
            udp_retired: None,
            tcp_retired: None,
            nth: 0,
            labels: 0,
            used: HashSet::new(),
            remotes: HashSet::new(),
            opened: mpsc::unbounded_channel(),
            actions: actions.into(),
            events: VecDeque::new(),
            connected: false,
            sending_on: None,
            told: None,
            ticked: now,
            route: None,
            send_failed: false,
            rebound: None,
            followed: None,
            estimate,
            round_trip: ROUND_TRIP,
            #[cfg(test)]
            route_probes: std::cell::Cell::new(0),
        };
        let wants_udp = links
            .actions
            .iter()
            .any(|action| matches!(action, PathAction::Open(MediaPath::Udp, _)));
        if !takes_tcp || wants_udp {
            match links.resolve().await {
                Ok(remote) => links.udp_remote = Some(remote),
                Err(error) if !takes_tcp => return Err(error),
                Err(error) => tracing::warn!(%error, "voice media has no UDP address"),
            }
        }
        if !takes_tcp {
            let remote = links
                .udp_remote
                .ok_or_else(|| TransportError::Protocol("no media address".to_owned()))?;
            let (socket, local) = bind_udp(remote, &links.used)
                .map_err(|error| TransportError::Connect(error.to_string()))?;
            let candidate = Candidate::host(local, "udp").map_err(candidate_error)?;
            rtc.add_local_candidate(candidate.clone());
            rtc.add_remote_candidate(Candidate::host(remote, "udp").map_err(candidate_error)?);
            links.used.insert(local);
            links.route = Some(local.ip());
            links.udp = Some(UdpPath {
                id: 1,
                socket,
                local,
                remote,
                candidate,
                nth: 0,
            });
            log_udp("voice media connecting", remote, local);
        }
        Ok(links)
    }

    /// The node's UDP address: the test's, or the candidate looked up,
    /// IPv4 first (more networks carry it, and a name with both may have
    /// a node that hears only IPv4).
    async fn resolve(&self) -> Result<SocketAddr, TransportError> {
        if let Some(remote) = self.udp_remote {
            return Ok(remote);
        }
        let (host, port) = self
            .udp_host
            .clone()
            .ok_or_else(|| TransportError::Protocol("no media address".to_owned()))?;
        lookup(host, port).await
    }

    /// The kind of path media last went out on.
    pub fn sending_on(&self) -> Option<MediaPath> {
        self.sending_on
    }

    /// How old the oldest video waiting in the media socket is, while
    /// media goes over it.
    pub fn tcp_video_age(&self, now: Instant) -> Option<Duration> {
        if self.sending_on != Some(MediaPath::Tcp) {
            return None;
        }
        let socket = self.tcp.as_ref()?.socket.as_ref()?;
        Some(socket.queue.video_age(now))
    }

    /// The UDP socket to read, and its path; the one the call moved off
    /// while it is still read.
    pub fn udp_socket(&self) -> Option<(&UdpSocket, PathId)> {
        match (&self.udp, &self.udp_retired) {
            (Some(udp), _) => Some((&udp.socket, udp.id)),
            (None, Some(retired)) => Some((&retired.socket, retired.id)),
            (None, None) => None,
        }
    }

    /// More packets already read from the media socket of `id`.
    pub fn tcp_try_next(&mut self, id: PathId) -> Option<(Vec<u8>, Instant)> {
        let socket = match (&mut self.tcp, &mut self.tcp_retired) {
            (Some(tcp), _) if tcp.id == id => tcp.socket.as_mut(),
            (_, Some(retired)) if retired.id == id => Some(&mut retired.socket),
            _ => None,
        }?;
        socket.incoming.try_recv().ok()
    }

    /// What the connection waits on, borrowed apart: the UDP socket to
    /// read and its path, the media socket's packets and its path (the
    /// one the call moved off while it is still read), and background
    /// jobs.
    pub fn waits(&mut self) -> Waits<'_> {
        let udp = match (&self.udp, &self.udp_retired) {
            (Some(udp), _) => Some((&udp.socket, udp.id)),
            (None, Some(retired)) => Some((&retired.socket, retired.id)),
            (None, None) => None,
        };
        let tcp = match (&mut self.tcp, &mut self.tcp_retired) {
            (
                Some(TcpPath {
                    id,
                    socket: Some(socket),
                    ..
                }),
                _,
            ) => Some((*id, &mut socket.incoming)),
            (_, Some(retired)) => Some((retired.id, &mut retired.socket.incoming)),
            _ => None,
        };
        Waits {
            udp,
            tcp,
            opened: &mut self.opened.1,
        }
    }

    /// The media socket of path `id` closed: it is dropped, so it isn't
    /// waited on again, and the path failed.
    pub fn tcp_closed(&mut self, id: PathId) {
        if let Some(tcp) = self.tcp.as_mut().filter(|tcp| tcp.id == id) {
            if tcp.socket.take().is_some() {
                self.events.push_back(PathEvent::Failed(id));
            }
        } else if self.tcp_retired.as_ref().is_some_and(|r| r.id == id) {
            self.tcp_retired = None;
        }
    }

    /// When [`Self::tick`] is due.
    pub fn tick_due(&self) -> Option<Instant> {
        let paths = self.paths.as_ref()?;
        Some(self.ticked + paths.tick_every())
    }

    /// A packet read on path `id`: the addresses str0m is told it came
    /// between, and what it tells [`Paths`].
    pub fn received(&mut self, id: PathId, data: &[u8]) -> Option<(SocketAddr, SocketAddr)> {
        let addresses = self.addresses(id)?;
        if self.paths.is_some() {
            if is_stun_success(data) {
                self.events.push_back(PathEvent::Answered(id));
            } else if !is_stun(data) {
                self.events.push_back(PathEvent::MediaReceived(id));
            }
        }
        Some(addresses)
    }

    /// (remote, local) of path `id`, open or still read.
    fn addresses(&self, id: PathId) -> Option<(SocketAddr, SocketAddr)> {
        if let Some(udp) = self.udp.as_ref().filter(|udp| udp.id == id) {
            return Some((udp.remote, udp.local));
        }
        if let Some(tcp) = self.tcp.as_ref().filter(|tcp| tcp.id == id) {
            return Some((LABEL_REMOTE, tcp.local));
        }
        if let Some(retired) = self.udp_retired.as_ref().filter(|r| r.id == id) {
            return Some((retired.remote, retired.local));
        }
        self.tcp_retired
            .as_ref()
            .filter(|r| r.id == id)
            .map(|retired| (retired.remote, retired.local))
    }

    /// The open path a packet str0m sends goes out on: the one that is
    /// exactly its source and destination. Anything else goes nowhere.
    pub fn route(&self, source: SocketAddr, destination: SocketAddr) -> Option<PathId> {
        if let Some(udp) = &self.udp {
            // An old node: the one socket, as it always was.
            if self.paths.is_none() || (source == udp.local && destination == udp.remote) {
                return Some(udp.id);
            }
        }
        let tcp = self.tcp.as_ref()?;
        (tcp.socket.is_some() && source == tcp.local && destination == LABEL_REMOTE)
            .then_some(tcp.id)
    }

    /// Sends `data` on path `id`, if it is still open.
    pub fn send(&mut self, id: PathId, data: Vec<u8>, now: Instant) {
        let rtp = is_rtp(&data);
        let media = !is_stun(&data);
        if let Some(udp) = self.udp.as_ref().filter(|udp| udp.id == id) {
            match udp.socket.try_send(&data) {
                Ok(_) => {}
                // A full buffer drops the packet, as the network would.
                Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => {}
                Err(error) => {
                    self.udp_failed(id, &error);
                    return;
                }
            }
            if media {
                self.sending_on = Some(MediaPath::Udp);
            }
            if rtp && self.paths.is_some() {
                self.events.push_back(PathEvent::RtpSent(id));
            }
            return;
        }
        if let Some(socket) = self
            .tcp
            .as_ref()
            .filter(|tcp| tcp.id == id)
            .and_then(|tcp| tcp.socket.as_ref())
        {
            socket.queue.push(now, data);
            if media {
                self.sending_on = Some(MediaPath::Tcp);
            }
        }
    }

    /// Reading the UDP socket of `id` failed. An old node ignores it, as
    /// it always did.
    pub fn udp_read_failed(&mut self, id: PathId, error: &std::io::Error) {
        if self.paths.is_some() && self.udp.as_ref().is_some_and(|udp| udp.id == id) {
            self.udp_failed(id, error);
        }
    }

    /// A send, or a read that reports a refused send (ICMP), failed. An
    /// old node moves to a new socket; before media connected, a node
    /// that takes TCP has the path fail; after, silence decides
    /// (Decision 13), and the socket is rebound if UDP is all there is.
    fn udp_failed(&mut self, id: PathId, error: &std::io::Error) {
        let first = !self.send_failed;
        self.send_failed = true;
        if self.paths.is_some() && !self.connected {
            tracing::info!(%error, "voice media over UDP failed");
            self.events.push_back(PathEvent::Failed(id));
        } else if first {
            tracing::debug!(%error, "a voice media packet could not be sent");
        }
    }

    /// Someone's media connected: `events` hears of the path first.
    pub fn connected(&mut self, events: &mpsc::UnboundedSender<VoiceEvent>) {
        self.connected = true;
        if self.paths.is_some() {
            self.events.push_back(PathEvent::MediaConnected);
        }
        self.tell_path(events);
        let _ = events.send(VoiceEvent::MediaConnected);
    }

    /// str0m's ICE lost its path: passed on only for an old node
    /// (Decision 12).
    pub fn ice_disconnected(&self, events: &mpsc::UnboundedSender<VoiceEvent>) {
        if self.paths.is_none() {
            tracing::warn!("voice media disconnected");
            let _ = events.send(VoiceEvent::MediaDisconnected);
        }
    }

    fn tell_path(&mut self, events: &mpsc::UnboundedSender<VoiceEvent>) {
        let path = self
            .sending_on
            .or_else(|| self.paths.as_ref().and_then(Paths::in_use))
            .unwrap_or(MediaPath::Udp);
        if self.told != Some(path) {
            self.told = Some(path);
            tracing::info!(?path, "voice media goes over a new path");
            let _ = events.send(VoiceEvent::PathChanged(path));
        }
    }

    /// Whether the node takes media over TCP.
    pub fn takes_tcp(&self) -> bool {
        self.paths.is_some()
    }

    /// The switch was turned on or off.
    pub fn high_quality(&mut self, on: bool) {
        if self.paths.is_some() {
            self.events.push_back(PathEvent::HighQuality(on));
        }
    }

    /// The uplink estimate changed; what the media socket lets the kernel
    /// hold follows it on a change by a quarter or more.
    pub fn uplink(&mut self, estimate: u64) {
        self.estimate = estimate;
        self.follow_uplink();
    }

    pub fn round_trip(&mut self, round_trip: Duration) {
        self.round_trip = round_trip;
    }

    fn follow_uplink(&mut self) {
        let Some(socket) = self.tcp.as_ref().and_then(|tcp| tcp.socket.as_ref()) else {
            return;
        };
        if tcp::follows_estimate(self.followed, self.estimate) {
            self.followed = Some(self.estimate);
            socket.follow_uplink(self.estimate, self.round_trip);
        }
    }

    /// Once a second: a new route is a network change. An old node also
    /// rebinds after a failed send, as it always did; a node that takes
    /// TCP only while UDP is all there is, at most every 5 s.
    pub fn check_network(&mut self, rtc: &mut Rtc, now: Instant) {
        if !self.probes_route() {
            // The next UDP path starts from its own socket's address.
            self.route = None;
            return;
        }
        let route = self.udp_remote.and_then(|remote| self.route_to(remote));
        let moved = matches!((self.route, route), (Some(before), Some(after)) if before != after);
        if route.is_some() {
            self.route = route;
        }
        if self.paths.is_none() {
            // As it always was: a failed send, or any other route than the
            // socket's.
            let elsewhere = self.udp.as_ref().is_some_and(|udp| {
                self.route_to(udp.remote)
                    .is_some_and(|ip| ip != udp.local.ip())
            });
            if std::mem::take(&mut self.send_failed) || elsewhere {
                self.rebind(rtc, now);
            }
            return;
        }
        if moved {
            tracing::info!("the network changed");
            self.events.push_back(PathEvent::NetworkChanged);
            return;
        }
        let alone = self.udp.is_some() && self.tcp.is_none();
        let due = self
            .rebound
            .is_none_or(|at| now.saturating_duration_since(at) >= REBIND_EVERY);
        if self.connected && self.send_failed && alone && due {
            self.rebind(rtc, now);
        }
    }

    /// Whether [`Self::check_network`] asks the system for its route to the
    /// node, which binds a UDP socket: for an old node, and with the switch
    /// on, UDP path or not (with the switch off, no UDP socket at all).
    fn probes_route(&self) -> bool {
        self.paths.as_ref().is_none_or(Paths::high_quality_on)
    }

    fn route_to(&self, remote: SocketAddr) -> Option<IpAddr> {
        #[cfg(test)]
        self.route_probes.set(self.route_probes.get() + 1);
        route_to(remote)
    }

    /// As a network change would: an old node rebinds, a node that takes
    /// TCP starts its paths again.
    pub fn network_changed(&mut self, rtc: &mut Rtc, now: Instant) {
        if self.paths.is_some() {
            self.events.push_back(PathEvent::NetworkChanged);
        } else {
            self.rebind(rtc, now);
        }
    }

    /// Moves UDP to a new socket: its address becomes a new local
    /// candidate and the old one is dropped, so ICE checks the new path
    /// and moves over (the node learns the new address from the checks).
    /// DTLS and the voice session carry on.
    fn rebind(&mut self, rtc: &mut Rtc, now: Instant) {
        self.rebound = Some(now);
        self.send_failed = false;
        let Some(udp) = self.udp.as_ref() else {
            return;
        };
        let remote = udp.remote;
        let (socket, local) = match bind_udp(remote, &self.used) {
            Ok(bound) => bound,
            Err(error) => {
                tracing::debug!(%error, "could not move media to the new network yet");
                return;
            }
        };
        let candidate = match self.new_candidate(local) {
            Ok(candidate) => candidate,
            Err(error) => {
                tracing::debug!(%error, "could not move media to the new network yet");
                return;
            }
        };
        let old_node = self.paths.is_none();
        let Some(udp) = self.udp.as_mut() else {
            return;
        };
        // An old node adds the new address first, as it always did; with
        // numbered candidates the old one goes first (Decision 11).
        if !old_node {
            rtc.direct_api().invalidate_candidate(&udp.candidate);
        }
        if rtc.add_local_candidate(candidate.clone()).is_none() {
            tracing::warn!("str0m refused the new UDP socket's address");
        }
        if old_node {
            rtc.direct_api().invalidate_candidate(&udp.candidate);
        }
        self.used.insert(local);
        udp.socket = socket;
        udp.local = local;
        udp.candidate = candidate;
        udp.nth = self.nth.saturating_sub(1);
        log_udp("voice media moved to a new socket", remote, local);
    }

    /// The candidate for a new local address: numbered with a node that
    /// takes TCP, str0m's own for an old one.
    fn new_candidate(&mut self, local: SocketAddr) -> Result<Candidate, TransportError> {
        if self.paths.is_none() {
            return Candidate::host(local, "udp").map_err(candidate_error);
        }
        let candidate = local_candidate(local, self.nth);
        self.nth += 1;
        Ok(candidate)
    }

    /// Every [`Self::tick_due`].
    pub fn tick(&mut self, now: Instant) {
        self.ticked = now;
        if self.udp_retired.as_ref().is_some_and(|r| now >= r.until) {
            self.udp_retired = None;
        }
        if self.tcp_retired.as_ref().is_some_and(|r| now >= r.until) {
            self.tcp_retired = None;
        }
        if let Some(paths) = self.paths.as_mut() {
            self.actions.extend(paths.tick(now));
        }
    }

    /// A background job finished.
    pub fn on_opened(&mut self, rtc: &mut Rtc, opened: Opened) {
        match opened {
            Opened::Tcp(id, result) => self.tcp_opened(rtc, id, result),
            Opened::Lookup(result) => {
                let Some((id, nth, _)) = self.looking_up.take() else {
                    return;
                };
                match result {
                    Ok(remote) => {
                        self.udp_remote = Some(remote);
                        self.open_udp(rtc, id, Some(nth));
                    }
                    Err(error) => {
                        tracing::warn!(%error, "voice media has no UDP address");
                        self.events.push_back(PathEvent::Failed(id));
                    }
                }
            }
        }
    }

    fn tcp_opened(
        &mut self,
        rtc: &mut Rtc,
        id: PathId,
        result: Result<MediaSocket, TransportError>,
    ) {
        let Some(tcp) = self.tcp.as_mut().filter(|tcp| tcp.id == id) else {
            // Closed meanwhile: dropping it closes it.
            return;
        };
        tcp.opening = None;
        let socket = match result {
            Ok(socket) => socket,
            Err(error) => {
                tracing::info!(%error, "the media socket did not open");
                self.events.push_back(PathEvent::Failed(id));
                return;
            }
        };
        let candidate = local_candidate(tcp.local, tcp.nth);
        if rtc.add_local_candidate(candidate.clone()).is_none() {
            tracing::warn!("str0m refused the media socket's address");
            self.events.push_back(PathEvent::Failed(id));
            return;
        }
        tcp.candidate = Some(candidate);
        tcp.socket = Some(socket);
        let tcp_nth = tcp.nth;
        // The one the call left is no longer needed: this one is read.
        self.tcp_retired = None;
        if self.remotes.insert(LABEL_REMOTE) {
            rtc.add_remote_candidate(host(LABEL_REMOTE));
        }
        self.followed = None;
        self.follow_uplink();
        tracing::info!("the media socket is open");
        // A new media socket for a call on TCP comes after the UDP path
        // being tried: that one moves to a new socket and candidate, so the
        // path not in use stays the later one (Decision 11) and str0m
        // doesn't move to it before `Paths` says so.
        let on_tcp = self.paths.as_ref().and_then(Paths::in_use) == Some(MediaPath::Tcp);
        if on_tcp && self.udp.as_ref().is_some_and(|udp| udp.nth < tcp_nth) {
            self.rebind(rtc, Instant::now());
        }
    }

    /// Hands what happened to [`Paths`] and does what it says, until
    /// nothing follows; then tells `events` of a new path or of media
    /// lost or back. Whether any candidate changed, so str0m has more to
    /// send.
    pub fn settle(
        &mut self,
        rtc: &mut Rtc,
        now: Instant,
        events: &mpsc::UnboundedSender<VoiceEvent>,
    ) -> bool {
        let mut changed = false;
        loop {
            if let Some(action) = self.actions.pop_front() {
                changed |= self.apply(rtc, now, action, events);
                continue;
            }
            let Some(event) = self.events.pop_front() else {
                break;
            };
            if let Some(paths) = self.paths.as_mut() {
                self.actions.extend(paths.on(now, event));
            }
        }
        if changed && let Err(error) = rtc.handle_input(Input::Timeout(now)) {
            tracing::debug!(%error, "a media timeout failed");
        }
        if self.connected && self.told.is_some() && self.sending_on != self.told {
            self.tell_path(events);
        }
        changed
    }

    fn apply(
        &mut self,
        rtc: &mut Rtc,
        now: Instant,
        action: PathAction,
        events: &mpsc::UnboundedSender<VoiceEvent>,
    ) -> bool {
        match action {
            PathAction::Open(MediaPath::Udp, id) => {
                self.open_udp(rtc, id, None);
                true
            }
            PathAction::Open(MediaPath::Tcp, id) => {
                self.open_tcp(id);
                false
            }
            PathAction::Use(id) => {
                tracing::info!("voice media moves to another path");
                let other = [
                    self.udp.as_ref().map(|udp| udp.id),
                    self.tcp.as_ref().map(|tcp| tcp.id),
                ]
                .into_iter()
                .flatten()
                .find(|other| *other != id);
                if let Some(other) = other {
                    self.close(rtc, now, other, true);
                }
                true
            }
            PathAction::Close(id) => {
                self.close(rtc, now, id, false);
                true
            }
            PathAction::Lost => {
                tracing::warn!("voice media lost on every path");
                let _ = events.send(VoiceEvent::MediaDisconnected);
                false
            }
            PathAction::Recovered => {
                tracing::info!("voice media is back");
                self.tell_path(events);
                let _ = events.send(VoiceEvent::MediaConnected);
                false
            }
        }
    }

    /// Opens UDP path `id`, numbered `nth` if it was numbered when it
    /// opened, before its address was looked up.
    fn open_udp(&mut self, rtc: &mut Rtc, id: PathId, nth: Option<u32>) {
        let nth = nth.unwrap_or_else(|| {
            self.nth += 1;
            self.nth - 1
        });
        let Some(remote) = self.udp_remote else {
            self.look_up(id, nth);
            return;
        };
        let bound = bind_udp(remote, &self.used).map_err(|error| error.to_string());
        let (socket, local) = match bound {
            Ok(bound) => bound,
            Err(error) => {
                tracing::warn!(%error, "voice media over UDP could not start");
                self.events.push_back(PathEvent::Failed(id));
                return;
            }
        };
        let candidate = local_candidate(local, nth);
        self.used.insert(local);
        if rtc.add_local_candidate(candidate.clone()).is_none() {
            tracing::warn!("str0m refused the UDP socket's address");
            self.events.push_back(PathEvent::Failed(id));
            return;
        }
        if self.remotes.insert(remote) {
            rtc.add_remote_candidate(host(remote));
        }
        if self.route.is_none() {
            self.route = Some(local.ip());
        }
        self.send_failed = false;
        self.udp_retired = None;
        self.udp = Some(UdpPath {
            id,
            socket,
            local,
            remote,
            candidate,
            nth,
        });
        log_udp("voice media over UDP starting", remote, local);
    }

    /// Looks the node's UDP address up in the background for path `id`.
    fn look_up(&mut self, id: PathId, nth: u32) {
        let Some((host, port)) = self.udp_host.clone() else {
            tracing::warn!("voice media has no UDP address");
            self.events.push_back(PathEvent::Failed(id));
            return;
        };
        let done = self.opened.0.clone();
        let task = tokio::spawn(async move {
            // The receiver lives as long as the connection.
            let _ = done.send(Opened::Lookup(lookup(host, port).await));
        });
        if let Some((_, _, old)) = self.looking_up.replace((id, nth, task)) {
            old.abort();
        }
    }

    fn open_tcp(&mut self, id: PathId) {
        let nth = self.nth;
        self.nth += 1;
        let Some(n) = self.labels.checked_add(1) else {
            tracing::warn!("no media socket label is left");
            self.events.push_back(PathEvent::Failed(id));
            return;
        };
        self.labels = n;
        let target = self.target.clone();
        let done = self.opened.0.clone();
        let opening = tokio::spawn(async move {
            let started = Instant::now();
            let result = tcp::open(
                &target.url,
                target.fingerprint,
                target.authority,
                &target.session_id,
                &target.secret,
            )
            .await;
            tracing::debug!(
                ok = result.is_ok(),
                after_ms = started.elapsed().as_millis() as u64,
                "the media socket opened"
            );
            // The receiver lives as long as the connection.
            let _ = done.send(Opened::Tcp(id, result));
        });
        self.tcp = Some(TcpPath {
            id,
            local: tcp::label(n),
            nth,
            candidate: None,
            socket: None,
            opening: Some(opening),
        });
    }

    /// Closes path `id`: its candidate is dropped at once (Decision 11),
    /// and with `retire` its socket is still read a little while.
    fn close(&mut self, rtc: &mut Rtc, now: Instant, id: PathId, retire: bool) {
        if self
            .looking_up
            .as_ref()
            .is_some_and(|(looking, ..)| *looking == id)
            && let Some((.., task)) = self.looking_up.take()
        {
            task.abort();
        }
        if let Some(udp) = self.udp.take_if(|udp| udp.id == id) {
            rtc.direct_api().invalidate_candidate(&udp.candidate);
            self.udp_retired = retire.then(|| Retired {
                id,
                socket: udp.socket,
                local: udp.local,
                remote: udp.remote,
                until: now + RETIRE_FOR,
            });
        }
        if let Some(mut tcp) = self.tcp.take_if(|tcp| tcp.id == id) {
            if let Some(candidate) = &tcp.candidate {
                rtc.direct_api().invalidate_candidate(candidate);
            }
            if let (true, Some(socket)) = (retire, tcp.socket.take()) {
                self.tcp_retired = Some(Retired {
                    id,
                    socket,
                    local: tcp.local,
                    remote: LABEL_REMOTE,
                    until: now + RETIRE_FOR,
                });
            }
        }
    }
}

fn host(address: SocketAddr) -> Candidate {
    Candidate::host(address, "udp").expect("a host candidate takes any address")
}

fn candidate_error(error: impl std::fmt::Display) -> TransportError {
    TransportError::Connect(error.to_string())
}

fn log_udp(what: &'static str, remote: SocketAddr, local: SocketAddr) {
    // Addresses become aliases in the session log (D82).
    tracing::info!(remote = %remote, local = %local, "{what}");
}

async fn lookup(host: String, port: u16) -> Result<SocketAddr, TransportError> {
    let started = Instant::now();
    let mut addresses: Vec<SocketAddr> = tokio::net::lookup_host((host.as_str(), port))
        .await
        .map_err(|error| TransportError::Connect(error.to_string()))?
        .collect();
    addresses.sort_by_key(SocketAddr::is_ipv6);
    let found = addresses
        .first()
        .copied()
        .ok_or_else(|| TransportError::Connect("the media host has no address".to_owned()));
    tracing::debug!(
        ok = found.is_ok(),
        after_ms = started.elapsed().as_millis() as u64,
        "voice media address looked up"
    );
    found
}

/// A UDP socket connected to `remote` at a local address not in `used`.
fn bind_udp(
    remote: SocketAddr,
    used: &HashSet<SocketAddr>,
) -> std::io::Result<(UdpSocket, SocketAddr)> {
    let any: SocketAddr = if remote.is_ipv4() {
        (std::net::Ipv4Addr::UNSPECIFIED, 0).into()
    } else {
        (std::net::Ipv6Addr::UNSPECIFIED, 0).into()
    };
    // Held until the end, so the next bind gets another port.
    let mut taken = Vec::new();
    for _ in 0..BIND_TRIES {
        let socket = std::net::UdpSocket::bind(any)?;
        socket.connect(remote)?;
        let local = socket.local_addr()?;
        if used.contains(&local) {
            taken.push(socket);
            continue;
        }
        socket.set_nonblocking(true)?;
        return Ok((UdpSocket::from_std(socket)?, local));
    }
    Err(std::io::Error::other(
        "every new port was one this call had",
    ))
}

/// The local address the system would send to `remote` from now. Asking
/// sends nothing.
fn route_to(remote: SocketAddr) -> Option<IpAddr> {
    let any: SocketAddr = if remote.is_ipv4() {
        (std::net::Ipv4Addr::UNSPECIFIED, 0).into()
    } else {
        (std::net::Ipv6Addr::UNSPECIFIED, 0).into()
    };
    let probe = std::net::UdpSocket::bind(any).ok()?;
    probe.connect(remote).ok()?;
    probe.local_addr().ok().map(|address| address.ip())
}

/// STUN: two zero bits, then the magic cookie at bytes 4 to 8.
fn is_stun(data: &[u8]) -> bool {
    data.len() >= 20 && data[0] >> 6 == 0 && data[4..8] == [0x21, 0x12, 0xa4, 0x42]
}

/// A STUN binding success answer.
fn is_stun_success(data: &[u8]) -> bool {
    is_stun(data) && data[0..2] == [0x01, 0x01]
}

/// RTP, not RTCP.
fn is_rtp(data: &[u8]) -> bool {
    use opencord_common::media_queue::{PacketClass, classify};
    classify(data) != PacketClass::Control
}

#[cfg(test)]
mod tests {
    use futures_util::StreamExt;

    use super::*;

    fn stun(kind: [u8; 2]) -> Vec<u8> {
        let mut data = vec![0; 20];
        data[0..2].copy_from_slice(&kind);
        data[4..8].copy_from_slice(&[0x21, 0x12, 0xa4, 0x42]);
        data
    }

    #[test]
    fn packets_are_told_apart() {
        assert!(is_stun_success(&stun([0x01, 0x01])));
        assert!(!is_stun_success(&stun([0x00, 0x01])), "a request");
        assert!(is_stun(&stun([0x00, 0x01])));
        let rtp = [0x80, 111, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0];
        let rtcp = [0x80, 200, 0, 1];
        let dtls = [22, 254, 253, 0];
        assert!(is_rtp(&rtp) && !is_stun(&rtp));
        assert!(!is_rtp(&rtcp) && !is_stun(&rtcp));
        assert!(!is_rtp(&dtls) && !is_stun(&dtls));
    }

    fn target(url: &str) -> TcpTarget {
        TcpTarget {
            url: GatewayUrl::parse(url).unwrap(),
            fingerprint: None,
            authority: None,
            session_id: "session".to_owned(),
            secret: vec![1; 32],
        }
    }

    async fn start_links(takes_tcp: bool, high_quality: bool, url: &str) -> (Rtc, Links) {
        start_links_with(takes_tcp, high_quality, url, PathTimings::default()).await
    }

    async fn start_links_with(
        takes_tcp: bool,
        high_quality: bool,
        url: &str,
        timings: PathTimings,
    ) -> (Rtc, Links) {
        let mut rtc = opencord_common::voice::rtc_config().build(Instant::now());
        let options = PathOptions {
            high_quality,
            media_address: Some("127.0.0.1:9".parse().unwrap()),
            timings,
        };
        let links = Links::start(&mut rtc, takes_tcp, None, target(url), options, 1_000_000)
            .await
            .unwrap();
        (rtc, links)
    }

    #[tokio::test]
    async fn with_the_switch_off_no_udp_socket_is_bound() {
        let (mut rtc, mut links) = start_links(true, false, "ws://127.0.0.1:9/voice").await;
        let (events, _) = mpsc::unbounded_channel();
        links.settle(&mut rtc, Instant::now(), &events);

        for _ in 0..3 {
            links.check_network(&mut rtc, Instant::now());
        }

        assert!(links.udp.is_none());
        assert_eq!(links.route_probes.get(), 0, "routes asked for");
        // With the switch on it asks, UDP path or not (on TCP between
        // tries of UDP): a new route is a network change.
        let (mut rtc, mut on) = start_links(true, true, "ws://127.0.0.1:9/voice").await;
        on.settle(&mut rtc, Instant::now(), &events);
        on.udp = None;
        on.looking_up = None;
        on.check_network(&mut rtc, Instant::now());
        assert_eq!(
            on.route_probes.get(),
            1,
            "routes asked for with the switch on"
        );
        // An old node asks, as it always did.
        let (mut rtc, mut old) = start_links(false, true, "ws://127.0.0.1:9/voice").await;
        old.check_network(&mut rtc, Instant::now());
        assert_eq!(old.route_probes.get(), 2);
    }

    #[tokio::test]
    async fn an_old_node_ignores_udp_read_errors_as_before() {
        let (mut rtc, mut old) = start_links(false, true, "ws://127.0.0.1:9/voice").await;
        let refused = std::io::Error::from(std::io::ErrorKind::ConnectionRefused);

        old.udp_read_failed(1, &refused);
        let local = old.udp.as_ref().unwrap().local;
        old.check_network(&mut rtc, Instant::now());

        assert!(old.events.is_empty());
        assert_eq!(old.udp.as_ref().unwrap().local, local, "rebound");
    }

    #[tokio::test]
    async fn a_closed_media_socket_is_waited_on_no_more() {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("ws://{}/voice", listener.local_addr().unwrap());
        let server = tokio::spawn(async move {
            let (stream, _) = listener.accept().await.unwrap();
            let mut socket = tokio_tungstenite::accept_async(stream).await.unwrap();
            // The hello, then it closes.
            let _ = socket.next().await;
        });
        let (mut rtc, mut links) = start_links(true, false, &url).await;
        let (events, _) = mpsc::unbounded_channel();
        links.settle(&mut rtc, Instant::now(), &events);
        let opened = links.waits().opened.recv().await.unwrap();
        links.on_opened(&mut rtc, opened);
        let id = links.tcp.as_ref().unwrap().id;
        assert!(links.waits().tcp.is_some(), "open");
        server.await.unwrap();

        let (_, next) = links.waits().tcp.unwrap();
        while next.recv().await.is_some() {}
        links.tcp_closed(id);
        links.tcp_closed(id);

        assert!(links.waits().tcp.is_none(), "still waited on");
        let failed = links
            .events
            .iter()
            .filter(|event| matches!(event, PathEvent::Failed(failed) if *failed == id))
            .count();
        assert_eq!(failed, 1);
    }

    /// A gateway that takes media sockets and holds them open.
    async fn media_sockets() -> String {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("ws://{}/voice", listener.local_addr().unwrap());
        tokio::spawn(async move {
            while let Ok((stream, _)) = listener.accept().await {
                tokio::spawn(async move {
                    let Ok(mut socket) = tokio_tungstenite::accept_async(stream).await else {
                        return;
                    };
                    while let Some(Ok(_)) = socket.next().await {}
                });
            }
        });
        url
    }

    async fn open_media_socket(rtc: &mut Rtc, links: &mut Links) {
        let opened = links.waits().opened.recv().await.unwrap();
        links.on_opened(rtc, opened);
        assert!(links.waits().tcp.is_some(), "the media socket didn't open");
    }

    #[tokio::test]
    async fn a_udp_path_being_tried_stays_after_a_new_media_socket() {
        let url = media_sockets().await;
        let timings = PathTimings {
            retry_udp_every: Duration::from_millis(100),
            ..PathTimings::default()
        };
        let (mut rtc, mut links) = start_links_with(true, true, &url, timings).await;
        let (events, _) = mpsc::unbounded_channel();
        let now = Instant::now();
        links.settle(&mut rtc, now, &events);
        let first_udp = links.udp.as_ref().unwrap().id;
        // UDP fails at once: the call goes on TCP.
        links.events.push_back(PathEvent::Failed(first_udp));
        links.settle(&mut rtc, now, &events);
        open_media_socket(&mut rtc, &mut links).await;
        let tcp = links.tcp.as_ref().unwrap().id;
        links.events.push_back(PathEvent::Answered(tcp));
        links.connected(&events);
        links.settle(&mut rtc, now, &events);
        assert_eq!(links.paths.as_ref().unwrap().in_use(), Some(MediaPath::Tcp));
        // UDP is tried again...
        let later = now + Duration::from_secs(1);
        links.tick(later);
        links.settle(&mut rtc, later, &events);
        let tried = links.udp.as_ref().expect("UDP tried again").nth;

        // ...and the media socket is replaced meanwhile.
        links.tcp_closed(tcp);
        links.settle(&mut rtc, later, &events);
        open_media_socket(&mut rtc, &mut links).await;

        let new_tcp = links.tcp.as_ref().unwrap().nth;
        let udp = links.udp.as_ref().expect("the UDP path stays").nth;
        assert!(new_tcp > tried, "the new media socket's place: {new_tcp}");
        assert!(
            udp > new_tcp,
            "the path not in use is the later candidate: UDP {udp}, TCP {new_tcp}"
        );
    }

    #[test]
    fn a_new_udp_socket_never_has_an_address_the_call_had() {
        let remote: SocketAddr = "127.0.0.1:9".parse().unwrap();
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_io()
            .build()
            .unwrap();
        let _entered = runtime.enter();
        let (first, local) = bind_udp(remote, &HashSet::new()).unwrap();
        let used = HashSet::from([local]);

        // The first socket is gone; its port may come back from the system.
        drop(first);
        for _ in 0..50 {
            let (_socket, again) = bind_udp(remote, &used).unwrap();
            assert_ne!(again, local);
        }
    }
}
