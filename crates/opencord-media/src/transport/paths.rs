//! Choosing the media path (voice over TCP, plan Task 7): with a node that
//! takes TCP, one str0m `Rtc` has up to two paths, UDP and the TCP media
//! socket. [`Paths`] decides which to open, which to use and which to
//! close, and when media is lost. It is pure: times come in, actions go
//! out, nothing sleeps and nothing touches a socket.
//!
//! str0m nominates the pair with the highest priority that answers, so the
//! path that isn't in use must always be the later local candidate
//! (Decision 11): [`local_candidate`] gives each new candidate of a session
//! a lower priority than every one before it.

use std::net::SocketAddr;
use std::time::{Duration, Instant};

use str0m::net::Protocol;
use str0m::{Candidate, CandidateKind};

/// Joining: how long UDP gets to connect before TCP is opened beside it.
pub const JOIN_TCP_AFTER: Duration = Duration::from_millis(2500);
/// Joining: how long a UDP path that answers may take to connect before
/// TCP is used (Decision 4).
pub const JOIN_UDP_CAP: Duration = Duration::from_secs(6);
/// UDP without a STUN answer this long is silent (Decision 7).
pub const SILENT_FOR: Duration = Duration::from_secs(3);
/// TCP without a STUN answer this long is replaced.
pub const TCP_SILENT_FOR: Duration = Duration::from_secs(6);
/// No answer on any path this long: media is lost (Decision 12).
pub const LOST_AFTER: Duration = Duration::from_secs(20);
/// Sending RTP over UDP this long with nothing but STUN back: UDP carries
/// no media.
pub const MEDIA_SILENT_FOR: Duration = Duration::from_secs(5);
/// On TCP, how often UDP is tried again.
pub const RETRY_UDP_EVERY: Duration = Duration::from_secs(5 * 60);
/// How long UDP answers, with no gap over [`SILENT_FOR`], before the call
/// goes back to it.
pub const UDP_PROVEN_FOR: Duration = Duration::from_secs(10);
/// At most one return to UDP this often (Decision 1).
pub const RETURN_AT_MOST_EVERY: Duration = Duration::from_secs(60);
/// Silent UDP in use opens TCP after [`SILENT_FOR`], but the call only
/// moves once UDP has had no STUN answer this long: after a lost check
/// str0m checks again within about a second, so ordinary loss answers
/// before then. The latency lab decides it (Task 10).
pub const MOVE_AFTER_SILENT: Duration = Duration::from_secs(5);

/// A UDP path tried from TCP that hasn't answered for [`UDP_PROVEN_FOR`]
/// this long after opening is closed.
const PROVE_WITHIN: Duration = Duration::from_secs(15);
/// RTP sent with a longer pause than this starts a new run for
/// [`MEDIA_SILENT_FOR`]: a muted person sends nothing, and that isn't
/// silence.
const RTP_GAP: Duration = Duration::from_secs(1);
/// Turned off while on UDP, UDP closes this long after at the latest
/// (Decision 5).
const OFF_UDP_FOR: Duration = Duration::from_secs(3);
/// After the `n`th TCP failure in a row, a new TCP path waits this long;
/// the last one repeats.
const TCP_RETRY: [Duration; 4] = [
    Duration::ZERO,
    Duration::from_secs(1),
    Duration::from_secs(2),
    Duration::from_secs(5),
];
/// How often [`Paths::tick`] wants to be called.
const TICK_UNDECIDED: Duration = Duration::from_millis(250);
const TICK_SETTLED: Duration = Duration::from_secs(1);
/// The last `nth` whose priority is still lower than the one before it.
const LAST_NTH: u32 = 29_999;

/// A session's `nth` local candidate (Decision 11), counted from 0 for the
/// first, one counter for both address families: str0m's own priorities
/// count IPv4 and IPv6 apart, so a later IPv6 candidate could outrank an
/// earlier IPv4 one. Each one has a lower priority than every one before
/// it, up to the 30 000th; past that they all share the lowest (a path
/// opened every second would take over eight hours to get there).
pub fn local_candidate(address: SocketAddr, nth: u32) -> Candidate {
    Candidate::from_parts(
        nth.to_string(),
        1,
        Protocol::Udp,
        local_priority(nth),
        address,
        CandidateKind::Host,
        None,
        None,
        None,
    )
}

/// `(126 << 24) | ((60_000 - 2 * nth) << 8) | 255`: a host candidate's
/// type preference, then a local preference that falls with `nth`.
fn local_priority(nth: u32) -> u32 {
    (126 << 24) | ((60_000 - 2 * nth.min(LAST_NTH)) << 8) | 255
}

/// The path media goes over.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MediaPath {
    Udp,
    Tcp,
}

/// A new one for each socket; events of a closed one are ignored.
pub(super) type PathId = u32;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum PathEvent {
    /// Couldn't open, or closed.
    Failed(PathId),
    /// A STUN success answer.
    Answered(PathId),
    /// RTP only.
    RtpSent(PathId),
    /// Anything that isn't STUN.
    MediaReceived(PathId),
    MediaConnected,
    /// The local address or route is another one.
    NetworkChanged,
    #[cfg_attr(
        not(any(test, feature = "testing")),
        expect(dead_code, reason = "the switch reaches the transport in Task 9")
    )]
    HighQuality(bool),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum PathAction {
    Open(MediaPath, PathId),
    /// Closes the other one.
    Use(PathId),
    Close(PathId),
    /// MediaDisconnected.
    Lost,
    /// MediaConnected again.
    Recovered,
}

/// The plan's constants; tests may shorten them.
#[derive(Debug, Clone)]
pub struct PathTimings {
    pub join_tcp_after: Duration,
    pub join_udp_cap: Duration,
    pub silent_for: Duration,
    pub tcp_silent_for: Duration,
    pub lost_after: Duration,
    pub media_silent_for: Duration,
    pub retry_udp_every: Duration,
    pub udp_proven_for: Duration,
    pub return_at_most_every: Duration,
    pub move_after_silent: Duration,
}

impl Default for PathTimings {
    fn default() -> Self {
        Self {
            join_tcp_after: JOIN_TCP_AFTER,
            join_udp_cap: JOIN_UDP_CAP,
            silent_for: SILENT_FOR,
            tcp_silent_for: TCP_SILENT_FOR,
            lost_after: LOST_AFTER,
            media_silent_for: MEDIA_SILENT_FOR,
            retry_udp_every: RETRY_UDP_EVERY,
            udp_proven_for: UDP_PROVEN_FOR,
            return_at_most_every: RETURN_AT_MOST_EVERY,
            move_after_silent: MOVE_AFTER_SILENT,
        }
    }
}

/// One open path.
struct Path {
    id: PathId,
    opened: Instant,
    first_answer: Option<Instant>,
    last_answer: Option<Instant>,
    /// When the current run of answers with no gap over `silent_for`
    /// started.
    run_start: Option<Instant>,
}

impl Path {
    fn new(id: PathId, now: Instant) -> Self {
        Self {
            id,
            opened: now,
            first_answer: None,
            last_answer: None,
            run_start: None,
        }
    }

    fn answered(&mut self, now: Instant, gap: Duration) {
        if self
            .last_answer
            .is_none_or(|last| now.saturating_duration_since(last) > gap)
        {
            self.run_start = Some(now);
        }
        self.first_answer.get_or_insert(now);
        self.last_answer = Some(now);
    }

    /// How long since the last answer, or since opening if none came.
    fn quiet_for(&self, now: Instant) -> Duration {
        now.saturating_duration_since(self.last_answer.unwrap_or(self.opened))
    }

    /// Answers for `proven_for` with no gap over `gap`, the last one
    /// less than `gap` ago.
    fn proven(&self, now: Instant, proven_for: Duration, gap: Duration) -> bool {
        match (self.run_start, self.last_answer) {
            (Some(start), Some(last)) => {
                last.saturating_duration_since(start) >= proven_for
                    && now.saturating_duration_since(last) <= gap
            }
            _ => false,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Phase {
    /// Nothing in use yet: joining, or starting again on UDP after a
    /// network change (`after_change`).
    Joining { since: Instant, after_change: bool },
    /// Media goes over this path; if `id` is no longer open, the path in
    /// use isn't working and whichever answers first is used.
    On { kind: MediaPath, id: PathId },
}

pub(super) struct Paths {
    timings: PathTimings,
    /// The node takes no TCP: one UDP path, nothing else.
    inert: bool,
    high_quality: bool,
    next_id: PathId,
    udp: Option<Path>,
    tcp: Option<Path>,
    phase: Phase,
    /// Something was in use once.
    was_connected: bool,
    /// UDP carried no media: not tried again until `NetworkChanged` or
    /// `HighQuality(true)`.
    udp_banned: bool,
    /// The last change from one kind of path to the other.
    last_change: Option<Instant>,
    tcp_failures: usize,
    tcp_retry_at: Option<Instant>,
    /// A TCP path just failed: open UDP beside the next one.
    udp_beside: bool,
    /// On TCP, when UDP is tried again.
    udp_retry_at: Option<Instant>,
    /// Turned off while on UDP: UDP closes then at the latest.
    udp_close_at: Option<Instant>,
    /// The RTP sent over UDP in use since media last came back over it:
    /// when it started, and the last one.
    rtp_run: Option<(Instant, Instant)>,
    /// UDP in use carried no media for `media_silent_for`.
    no_media: bool,
    last_any_answer: Instant,
    lost_at: Option<Instant>,
}

impl Paths {
    pub fn new(
        now: Instant,
        high_quality: bool,
        node_takes_tcp: bool,
        timings: PathTimings,
    ) -> (Self, Vec<PathAction>) {
        let mut paths = Self {
            timings,
            inert: !node_takes_tcp,
            high_quality,
            next_id: 1,
            udp: None,
            tcp: None,
            phase: Phase::Joining {
                since: now,
                after_change: false,
            },
            was_connected: false,
            udp_banned: false,
            last_change: None,
            tcp_failures: 0,
            tcp_retry_at: None,
            udp_beside: false,
            udp_retry_at: None,
            udp_close_at: None,
            rtp_run: None,
            no_media: false,
            last_any_answer: now,
            lost_at: None,
        };
        let mut actions = Vec::new();
        match (node_takes_tcp, high_quality) {
            (_, true) => paths.open(now, MediaPath::Udp, &mut actions),
            (true, false) => paths.open(now, MediaPath::Tcp, &mut actions),
            // Refused before it gets here (Task 9).
            (false, false) => {}
        }
        (paths, actions)
    }

    pub fn on(&mut self, now: Instant, event: PathEvent) -> Vec<PathAction> {
        let mut actions = Vec::new();
        if self.inert {
            return actions;
        }
        match event {
            PathEvent::Failed(id) => self.failed(now, id, &mut actions),
            PathEvent::Answered(id) => {
                let gap = self.timings.silent_for;
                if let Some(path) = self.path_mut(id) {
                    path.answered(now, gap);
                    self.last_any_answer = now;
                }
                if self.is(MediaPath::Tcp, id) {
                    // It works: the next failure is retried at once.
                    self.tcp_failures = 0;
                }
            }
            PathEvent::RtpSent(id) => self.rtp_sent(now, id),
            PathEvent::MediaReceived(id) => self.media_received(id, &mut actions),
            PathEvent::MediaConnected => self.media_connected(&mut actions),
            PathEvent::NetworkChanged => self.network_changed(now, &mut actions),
            PathEvent::HighQuality(on) => self.high_quality(now, on, &mut actions),
        }
        self.decide(now, &mut actions);
        actions
    }

    pub fn tick(&mut self, now: Instant) -> Vec<PathAction> {
        let mut actions = Vec::new();
        if !self.inert {
            self.decide(now, &mut actions);
        }
        actions
    }

    pub fn in_use(&self) -> Option<MediaPath> {
        match self.phase {
            Phase::On { kind, .. } => Some(kind),
            Phase::Joining { .. } => None,
        }
    }

    /// How soon [`Paths::tick`] wants to be called again: often while
    /// anything is undecided.
    pub fn tick_every(&self) -> Duration {
        let settled = self.inert
            || (self.in_use_working()
                && match self.phase {
                    Phase::On {
                        kind: MediaPath::Udp,
                        ..
                    } => self.tcp.is_none(),
                    _ => self.udp.is_none(),
                }
                && self.tcp_retry_at.is_none()
                && self.udp_close_at.is_none()
                && self.lost_at.is_none());
        if settled {
            TICK_SETTLED
        } else {
            TICK_UNDECIDED
        }
    }

    fn path_mut(&mut self, id: PathId) -> Option<&mut Path> {
        [self.udp.as_mut(), self.tcp.as_mut()]
            .into_iter()
            .flatten()
            .find(|path| path.id == id)
    }

    fn path(&self, kind: MediaPath) -> Option<&Path> {
        match kind {
            MediaPath::Udp => self.udp.as_ref(),
            MediaPath::Tcp => self.tcp.as_ref(),
        }
    }

    fn is(&self, kind: MediaPath, id: PathId) -> bool {
        self.path(kind).is_some_and(|path| path.id == id)
    }

    /// The path in use is open.
    fn in_use_working(&self) -> bool {
        match self.phase {
            Phase::On { kind, id } => self.is(kind, id),
            Phase::Joining { .. } => false,
        }
    }

    fn open(&mut self, now: Instant, kind: MediaPath, actions: &mut Vec<PathAction>) {
        let id = self.next_id;
        self.next_id += 1;
        let path = Some(Path::new(id, now));
        match kind {
            MediaPath::Udp => {
                self.udp = path;
                self.rtp_run = None;
                self.no_media = false;
                self.udp_retry_at = Some(now + self.timings.retry_udp_every);
            }
            MediaPath::Tcp => {
                self.tcp = path;
                self.tcp_retry_at = None;
            }
        }
        actions.push(PathAction::Open(kind, id));
    }

    fn close(&mut self, kind: MediaPath, actions: &mut Vec<PathAction>) {
        let path = match kind {
            MediaPath::Udp => self.udp.take(),
            MediaPath::Tcp => self.tcp.take(),
        };
        if let Some(path) = path {
            actions.push(PathAction::Close(path.id));
        }
    }

    /// Media goes over the open path of `kind` from now; the other one is
    /// closed by the transport.
    fn use_path(&mut self, now: Instant, kind: MediaPath, actions: &mut Vec<PathAction>) {
        let Some(id) = self.path(kind).map(|path| path.id) else {
            return;
        };
        actions.push(PathAction::Use(id));
        match kind {
            MediaPath::Udp => {
                self.tcp = None;
                self.tcp_retry_at = None;
                self.tcp_failures = 0;
                self.rtp_run = None;
                self.no_media = false;
            }
            MediaPath::Tcp => {
                self.udp = None;
                self.udp_close_at = None;
                self.udp_retry_at = Some(now + self.timings.retry_udp_every);
            }
        }
        if let Phase::On { kind: before, .. } = self.phase
            && before != kind
        {
            self.last_change = Some(now);
        }
        self.phase = Phase::On { kind, id };
        self.was_connected = true;
    }

    /// Joining or starting again, UDP carries media: it is in use.
    fn connected_over_udp(&mut self, actions: &mut Vec<PathAction>) {
        let Some(id) = self.udp.as_ref().map(|path| path.id) else {
            return;
        };
        self.close(MediaPath::Tcp, actions);
        self.tcp_retry_at = None;
        self.tcp_failures = 0;
        self.phase = Phase::On {
            kind: MediaPath::Udp,
            id,
        };
        self.was_connected = true;
    }

    fn failed(&mut self, now: Instant, id: PathId, actions: &mut Vec<PathAction>) {
        if self.is(MediaPath::Udp, id) {
            // A UDP path isn't opened again for its own failure: a socket
            // that can't bind would fail again at once.
            self.close(MediaPath::Udp, actions);
        } else if self.is(MediaPath::Tcp, id) {
            self.close(MediaPath::Tcp, actions);
            self.tcp_failed(now);
        }
    }

    fn tcp_failed(&mut self, now: Instant) {
        self.tcp_failures += 1;
        let wait = TCP_RETRY[(self.tcp_failures - 1).min(TCP_RETRY.len() - 1)];
        self.tcp_retry_at = Some(now + wait);
        self.udp_beside = true;
    }

    fn rtp_sent(&mut self, now: Instant, id: PathId) {
        if self.phase
            != (Phase::On {
                kind: MediaPath::Udp,
                id,
            })
            || !self.is(MediaPath::Udp, id)
            || self.no_media
        {
            return;
        }
        // "Nothing but STUN back": while STUN doesn't come back either,
        // the path is silent, not carrying no media, and the run waits.
        if self
            .udp
            .as_ref()
            .is_some_and(|udp| udp.quiet_for(now) >= self.timings.silent_for)
        {
            self.rtp_run = None;
            return;
        }
        let start = match self.rtp_run {
            Some((start, last)) if now.saturating_duration_since(last) <= RTP_GAP => start,
            _ => now,
        };
        self.rtp_run = Some((start, now));
        if now.saturating_duration_since(start) >= self.timings.media_silent_for {
            self.no_media = true;
        }
    }

    fn media_received(&mut self, id: PathId, actions: &mut Vec<PathAction>) {
        if !self.is(MediaPath::Udp, id) {
            return;
        }
        self.rtp_run = None;
        self.no_media = false;
        // After a network change DTLS is done already: media over the new
        // UDP path is the connection.
        if let Phase::Joining {
            after_change: true, ..
        } = self.phase
        {
            self.connected_over_udp(actions);
        }
    }

    fn media_connected(&mut self, actions: &mut Vec<PathAction>) {
        let Phase::Joining { .. } = self.phase else {
            return;
        };
        // Until TCP is used, str0m connects over UDP: it is the earlier,
        // higher candidate. TCP that answered while UDP never did is used
        // before anything connects.
        let udp_answered = self
            .udp
            .as_ref()
            .is_some_and(|udp| udp.first_answer.is_some());
        let tcp_answered = self
            .tcp
            .as_ref()
            .is_some_and(|tcp| tcp.first_answer.is_some());
        if self.udp.is_some() && (udp_answered || !tcp_answered) {
            self.connected_over_udp(actions);
        }
    }

    fn network_changed(&mut self, now: Instant, actions: &mut Vec<PathAction>) {
        let kind = match self.phase {
            Phase::On { kind, .. } => kind,
            Phase::Joining { .. } if self.high_quality => MediaPath::Udp,
            Phase::Joining { .. } => MediaPath::Tcp,
        };
        let other = match kind {
            MediaPath::Udp => MediaPath::Tcp,
            MediaPath::Tcp => MediaPath::Udp,
        };
        self.close(kind, actions);
        self.close(other, actions);
        self.udp_banned = false;
        self.tcp_failures = 0;
        self.tcp_retry_at = None;
        self.udp_beside = false;
        self.udp_close_at = None;
        if kind == MediaPath::Udp && self.high_quality {
            self.phase = Phase::Joining {
                since: now,
                after_change: self.was_connected,
            };
            self.open(now, MediaPath::Udp, actions);
            return;
        }
        if let Phase::Joining { after_change, .. } = self.phase {
            self.phase = Phase::Joining {
                since: now,
                after_change,
            };
        }
        self.open(now, MediaPath::Tcp, actions);
        // On TCP, the new TCP path takes over as the one in use: UDP
        // beside it has to prove itself as after any other try. Only if
        // the new one fails too does whichever answers first win.
        if let (
            Phase::On {
                kind: MediaPath::Tcp,
                ..
            },
            Some(tcp),
        ) = (self.phase, &self.tcp)
        {
            self.phase = Phase::On {
                kind: MediaPath::Tcp,
                id: tcp.id,
            };
        }
        if self.high_quality {
            self.open(now, MediaPath::Udp, actions);
        }
    }

    /// Whether the switch is on.
    pub(super) fn high_quality_on(&self) -> bool {
        self.high_quality
    }

    fn high_quality(&mut self, now: Instant, on: bool, actions: &mut Vec<PathAction>) {
        self.high_quality = on;
        if !on {
            if self.in_use_working()
                && matches!(
                    self.phase,
                    Phase::On {
                        kind: MediaPath::Udp,
                        ..
                    }
                )
            {
                self.udp_close_at.get_or_insert(now + OFF_UDP_FOR);
            }
            return;
        }
        self.udp_banned = false;
        self.udp_close_at = None;
        match self.phase {
            // Turned on before anything connected: join on.
            Phase::Joining { after_change, .. } => {
                self.phase = Phase::Joining {
                    since: now,
                    after_change,
                };
                if self.udp.is_none() {
                    self.open(now, MediaPath::Udp, actions);
                }
            }
            Phase::On {
                kind: MediaPath::Tcp,
                ..
            } if self.udp.is_none() => self.open(now, MediaPath::Udp, actions),
            Phase::On { .. } => {}
        }
    }

    /// UDP in use is silent (Decision 7): no STUN answer for `for_`, or
    /// no media.
    fn udp_silent(&self, now: Instant, for_: Duration) -> bool {
        self.no_media
            || self
                .udp
                .as_ref()
                .is_none_or(|udp| udp.quiet_for(now) >= for_)
    }

    fn wants_tcp(&self, now: Instant) -> bool {
        if !self.high_quality {
            return true;
        }
        match self.phase {
            Phase::Joining { since, .. } => {
                self.udp.is_none()
                    || now.saturating_duration_since(since) >= self.timings.join_tcp_after
            }
            Phase::On {
                kind: MediaPath::Tcp,
                ..
            } => true,
            Phase::On {
                kind: MediaPath::Udp,
                id,
            } => !self.is(MediaPath::Udp, id) || self.udp_silent(now, self.timings.silent_for),
        }
    }

    fn udp_allowed(&self) -> bool {
        self.high_quality && !self.udp_banned
    }

    /// Everything that follows from the facts as they are now.
    fn decide(&mut self, now: Instant, actions: &mut Vec<PathAction>) {
        if self
            .tcp
            .as_ref()
            .is_some_and(|tcp| tcp.quiet_for(now) >= self.timings.tcp_silent_for)
        {
            self.close(MediaPath::Tcp, actions);
            self.tcp_failed(now);
        }

        self.choose(now, actions);

        if self.wants_tcp(now) {
            if self.tcp.is_none() && self.tcp_retry_at.is_none_or(|at| now >= at) {
                self.open(now, MediaPath::Tcp, actions);
            }
        } else if self.tcp.is_some() {
            self.close(MediaPath::Tcp, actions);
            self.tcp_failures = 0;
        }
        if !self.wants_tcp(now) {
            self.tcp_retry_at = None;
        }

        if std::mem::take(&mut self.udp_beside) && self.udp.is_none() && self.udp_allowed() {
            self.open(now, MediaPath::Udp, actions);
        }

        if !self.high_quality && self.udp.is_some() {
            let in_use = self.udp.as_ref().is_some_and(|udp| {
                self.phase
                    == (Phase::On {
                        kind: MediaPath::Udp,
                        id: udp.id,
                    })
            });
            if !in_use || self.udp_close_at.is_none_or(|at| now >= at) {
                self.close(MediaPath::Udp, actions);
                self.udp_close_at = None;
            }
        }

        if matches!(
            self.phase,
            Phase::On {
                kind: MediaPath::Tcp,
                ..
            }
        ) && self.udp.is_none()
            && self.udp_allowed()
            && self.udp_retry_at.is_some_and(|at| now >= at)
        {
            self.open(now, MediaPath::Udp, actions);
        }

        if self.was_connected
            && self.lost_at.is_none()
            && now.saturating_duration_since(self.last_any_answer) >= self.timings.lost_after
        {
            self.lost_at = Some(now);
            actions.push(PathAction::Lost);
        }
        if let (Some(lost_at), Phase::On { kind, id }) = (self.lost_at, self.phase)
            && let Some(path) = self.path(kind).filter(|path| path.id == id)
            && path.last_answer.is_some_and(|answer| answer > lost_at)
        {
            self.lost_at = None;
            actions.push(PathAction::Recovered);
        }
    }

    fn choose(&mut self, now: Instant, actions: &mut Vec<PathAction>) {
        let answered = |path: Option<&Path>| path.is_some_and(|path| path.first_answer.is_some());
        let tcp_answered = answered(self.tcp.as_ref());
        match self.phase {
            Phase::Joining { since, .. } => {
                if !tcp_answered {
                    return;
                }
                if !self.high_quality || !answered(self.udp.as_ref()) {
                    self.use_path(now, MediaPath::Tcp, actions);
                } else if now.saturating_duration_since(since) >= self.timings.join_udp_cap {
                    // UDP answered but never connected: it carries no media.
                    self.udp_banned = true;
                    self.use_path(now, MediaPath::Tcp, actions);
                }
            }
            Phase::On {
                kind: MediaPath::Udp,
                id,
            } if self.is(MediaPath::Udp, id) => {
                // TCP opens at `silent_for` and waits open; the call moves
                // only at `move_after_silent`, unless UDP answers first.
                let silent = self.udp_silent(now, self.timings.move_after_silent);
                if tcp_answered && (!self.high_quality || silent) {
                    // Banned only if UDP still answers STUN: a blackout
                    // isn't a path that carries no media.
                    let answering = self
                        .udp
                        .as_ref()
                        .is_some_and(|udp| udp.quiet_for(now) < self.timings.silent_for);
                    if self.no_media && answering {
                        self.udp_banned = true;
                    }
                    self.use_path(now, MediaPath::Tcp, actions);
                }
            }
            Phase::On {
                kind: MediaPath::Tcp,
                id,
            } if self.is(MediaPath::Tcp, id) => {
                // A new TCP path after a network change: used as soon as
                // it answers, nothing else until then.
                if !tcp_answered {
                    return;
                }
                let Some(udp) = self.udp.as_ref().filter(|_| self.high_quality) else {
                    return;
                };
                if udp.proven(now, self.timings.udp_proven_for, self.timings.silent_for) {
                    let waited = self.last_change.is_none_or(|change| {
                        now.saturating_duration_since(change) >= self.timings.return_at_most_every
                    });
                    if waited {
                        self.use_path(now, MediaPath::Udp, actions);
                    }
                } else if now.saturating_duration_since(udp.opened) >= PROVE_WITHIN {
                    self.close(MediaPath::Udp, actions);
                }
            }
            // The path in use isn't working: whichever answers first.
            Phase::On { .. } => {
                let udp = self
                    .udp
                    .as_ref()
                    .filter(|udp| self.high_quality && udp.quiet_for(now) < self.timings.silent_for)
                    .and_then(|udp| udp.first_answer);
                let tcp = self.tcp.as_ref().and_then(|tcp| tcp.first_answer);
                match (udp, tcp) {
                    (Some(udp), Some(tcp)) if udp <= tcp => {
                        self.use_path(now, MediaPath::Udp, actions)
                    }
                    (Some(_), None) => self.use_path(now, MediaPath::Udp, actions),
                    (_, Some(_)) => self.use_path(now, MediaPath::Tcp, actions),
                    (None, None) => {}
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use std::collections::HashMap;
    use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};

    use super::MediaPath::{Tcp, Udp};
    use super::PathAction::{Close, Lost, Open, Recovered, Use};
    use super::PathEvent::{
        Answered, Failed, HighQuality, MediaConnected, MediaReceived, NetworkChanged, RtpSent,
    };
    use super::*;

    /// The test clock's step, in milliseconds.
    const STEP: u64 = 10;
    /// The transport ticks at least this often while anything is undecided.
    const TICK: u64 = 250;

    /// One `Paths` on a virtual clock, counted in milliseconds from joining.
    struct Run {
        paths: Paths,
        start: Instant,
        ms: u64,
        log: Vec<(u64, PathAction)>,
        /// The paths open now, in the order they were opened.
        open: Vec<(MediaPath, PathId)>,
        kinds: HashMap<PathId, MediaPath>,
        /// Until when the open UDP path answers every second, 300 ms past it.
        udp_until: u64,
    }

    impl Run {
        fn new(high_quality: bool) -> Self {
            Self::with(high_quality, true, PathTimings::default())
        }

        fn with(high_quality: bool, node_takes_tcp: bool, timings: PathTimings) -> Self {
            let start = Instant::now();
            let (paths, actions) = Paths::new(start, high_quality, node_takes_tcp, timings);
            let mut run = Self {
                paths,
                start,
                ms: 0,
                log: Vec::new(),
                open: Vec::new(),
                kinds: HashMap::new(),
                udp_until: 0,
            };
            run.record(actions);
            run
        }

        fn now(&self) -> Instant {
            self.start + Duration::from_millis(self.ms)
        }

        fn record(&mut self, actions: Vec<PathAction>) {
            for action in actions {
                match action {
                    Open(kind, id) => {
                        self.open.push((kind, id));
                        self.kinds.insert(id, kind);
                    }
                    Close(id) => self.open.retain(|(_, open)| *open != id),
                    Use(id) => self.open.retain(|(_, open)| *open == id),
                    Lost | Recovered => {}
                }
                self.log.push((self.ms, action));
            }
        }

        fn on(&mut self, event: PathEvent) {
            let actions = self.paths.on(self.now(), event);
            self.record(actions);
        }

        fn tick(&mut self) {
            let actions = self.paths.tick(self.now());
            self.record(actions);
        }

        /// The open path of this kind, if there is one.
        fn id(&self, kind: MediaPath) -> Option<PathId> {
            self.open
                .iter()
                .find(|(open, _)| *open == kind)
                .map(|(_, id)| *id)
        }

        /// The path of this kind opened last, open or not.
        fn last(&self, kind: MediaPath) -> PathId {
            self.log
                .iter()
                .rev()
                .find_map(|(_, action)| match action {
                    Open(open, id) if *open == kind => Some(*id),
                    _ => None,
                })
                .expect("opened")
        }

        /// To `until` ms in steps of 10 ms, ticking every 250 ms; `script`
        /// runs first at each step.
        fn play(&mut self, until: u64, mut script: impl FnMut(u64, &mut Run)) {
            while self.ms < until {
                self.ms += STEP;
                let t = self.ms;
                answers(self, t, Udp, 300, 0, self.udp_until);
                script(t, self);
                if self.ms.is_multiple_of(TICK) {
                    self.tick();
                }
            }
        }

        fn after(&self, ms: u64) -> Vec<(u64, PathAction)> {
            self.log
                .iter()
                .filter(|(at, _)| *at > ms)
                .copied()
                .collect()
        }

        fn when(&self, wanted: PathAction) -> Option<u64> {
            self.log
                .iter()
                .find(|(_, action)| *action == wanted)
                .map(|(at, _)| *at)
        }

        fn uses(&self, kind: MediaPath) -> Vec<u64> {
            self.log
                .iter()
                .filter(|(_, action)| matches!(action, Use(id) if self.kinds[id] == kind))
                .map(|(at, _)| *at)
                .collect()
        }

        fn opens(&self, kind: MediaPath) -> Vec<u64> {
            self.log
                .iter()
                .filter(|(_, action)| matches!(action, Open(open, _) if *open == kind))
                .map(|(at, _)| *at)
                .collect()
        }
    }

    /// A STUN answer on the open `kind` path every second, `phase` ms past
    /// the second, while `from <= t <= to`.
    fn answers(run: &mut Run, t: u64, kind: MediaPath, phase: u64, from: u64, to: u64) {
        if (from..=to).contains(&t)
            && t % 1000 == phase
            && let Some(id) = run.id(kind)
        {
            run.on(Answered(id));
        }
    }

    /// Joined with the switch on, connected over UDP at 500 ms; UDP answers
    /// every second at 300 ms past it until `answers_until`.
    fn on_udp(answers_until: u64) -> Run {
        let mut run = Run::new(true);
        run.udp_until = answers_until;
        run.play(1000, |t, run| {
            if t == 500 {
                run.on(MediaConnected);
            }
        });
        assert_eq!(run.paths.in_use(), Some(Udp));
        run
    }

    /// Joined with the switch on, UDP failed at once, on TCP from 200 ms.
    fn on_tcp_after_udp_failed() -> Run {
        let mut run = Run::new(true);
        run.play(200, |t, run| {
            if t == 10 {
                run.on(Failed(1));
            }
            answers(run, t, Tcp, 200, 0, u64::MAX);
        });
        assert_eq!(run.uses(Tcp), vec![200]);
        run
    }

    // Decision 11's priorities.

    #[test]
    fn a_later_candidate_is_always_lower_whatever_its_family() {
        let v4 = SocketAddr::new(IpAddr::V4(Ipv4Addr::new(192, 0, 2, 1)), 5000);
        let v6 = SocketAddr::new(IpAddr::V6(Ipv6Addr::LOCALHOST), 5000);
        assert_eq!(
            local_candidate(v4, 0).prio(),
            (126 << 24) | (60_000 << 8) | 255
        );
        assert_eq!(
            local_candidate(v6, 1).prio(),
            (126 << 24) | (59_998 << 8) | 255
        );
        for nth in [0, 1, 2, 100, 29_998] {
            for (a, b) in [(v4, v6), (v6, v4), (v4, v4), (v6, v6)] {
                assert!(
                    local_candidate(a, nth).prio() > local_candidate(b, nth + 1).prio(),
                    "{nth}: {a} before {b}"
                );
            }
        }
        // Past the last one they share the lowest, without overflowing.
        assert_eq!(local_priority(30_000), local_priority(u32::MAX));
        assert_eq!(local_candidate(v6, 7).addr(), v6);
    }

    // One test for each row of the plan's table.

    #[test]
    fn joining_on_opens_udp_then_tcp_at_2_5_s() {
        let mut run = Run::new(true);
        assert_eq!(run.log, vec![(0, Open(Udp, 1))]);
        run.play(2490, |t, run| answers(run, t, Udp, 300, 0, u64::MAX));
        assert_eq!(run.log.len(), 1, "{:?}", run.log);
        run.play(2500, |t, run| answers(run, t, Udp, 300, 0, u64::MAX));
        assert_eq!(run.after(2490), vec![(2500, Open(Tcp, 2))]);
    }

    #[test]
    fn a_udp_path_that_fails_opens_tcp_at_once() {
        let mut run = Run::new(true);
        run.play(100, |t, run| {
            if t == 100 {
                run.on(Failed(1));
            }
        });
        assert_eq!(run.after(0), vec![(100, Close(1)), (100, Open(Tcp, 2))]);
    }

    #[test]
    fn media_connected_over_udp_closes_tcp() {
        let mut run = Run::new(true);
        run.play(10_000, |t, run| {
            answers(run, t, Udp, 300, 0, u64::MAX);
            if t == 2800 {
                run.on(MediaConnected);
            }
        });
        assert_eq!(run.after(0), vec![(2500, Open(Tcp, 2)), (2800, Close(2))]);
        assert_eq!(run.paths.in_use(), Some(Udp));
    }

    #[test]
    fn tcp_is_used_when_udp_never_answered() {
        let mut run = Run::new(true);
        run.play(10_000, |t, run| answers(run, t, Tcp, 700, 0, u64::MAX));
        assert_eq!(run.after(0), vec![(2500, Open(Tcp, 2)), (2700, Use(2))]);
        assert_eq!(run.paths.in_use(), Some(Tcp));
    }

    #[test]
    fn udp_that_answers_gets_until_6_s() {
        let mut run = Run::new(true);
        run.play(10_000, |t, run| {
            answers(run, t, Udp, 300, 0, u64::MAX);
            answers(run, t, Tcp, 500, 0, u64::MAX);
        });
        assert_eq!(run.after(0), vec![(2500, Open(Tcp, 2)), (6000, Use(2))]);
    }

    #[test]
    fn silent_udp_moves_to_tcp_when_tcp_answers() {
        let mut run = on_udp(10_300);
        run.play(20_000, |t, run| {
            if t >= 13_800 {
                answers(run, t, Tcp, 800, 0, u64::MAX);
            }
        });
        // The last answer was at 10.3 s: silent from 13.3 s, seen at the
        // next tick; moved at 5 s of silence, at the 15.5 s tick.
        assert_eq!(
            run.after(1000),
            vec![(13_500, Open(Tcp, 2)), (15_500, Use(2))]
        );
    }

    #[test]
    fn a_silent_udp_is_left_only_after_5_s() {
        // UDP's last answer at 10.3 s: TCP opens at 3 s of silence and
        // answers at 3.5 s, but waits open (moving at once would use it at
        // 13.8 s); UDP answers at 4 s of silence: TCP is closed, never
        // used. The move at 5 s is `silent_udp_moves_to_tcp_when_tcp_answers`.
        let mut run = on_udp(10_300);
        run.play(20_000, |t, run| {
            if t >= 13_800 {
                answers(run, t, Tcp, 800, 0, u64::MAX);
            }
            if t >= 14_300 {
                answers(run, t, Udp, 300, 0, u64::MAX);
            }
        });
        assert_eq!(
            run.after(1000),
            vec![(13_500, Open(Tcp, 2)), (14_300, Close(2))]
        );
        assert!(run.uses(Tcp).is_empty());
    }

    /// Talking on UDP: RTP out every 20 ms from 1 s; media and STUN
    /// answers come back except while `dark(t)`.
    fn talking_on_udp(run: &mut Run, t: u64, dark: impl Fn(u64) -> bool) {
        if let (Some(Udp), Some(id)) = (run.paths.in_use(), run.id(Udp)) {
            if t >= 1000 && t % 20 == 10 {
                run.on(RtpSent(id));
            }
            if !dark(t) && t.is_multiple_of(20) {
                run.on(MediaReceived(id));
            }
        }
        if !dark(t) {
            answers(run, t, Udp, 300, 0, u64::MAX);
        }
    }

    #[test]
    fn a_blackout_while_talking_does_not_ban_udp() {
        // Everything stops right after the answer at 20.3 s, for 8 s. TCP
        // answers from 25.5 s, before media comes back over UDP at 28.3 s.
        let dark = |t: u64| (20_301..28_300).contains(&t);
        let mut run = on_udp(0);
        run.play(400_000, |t, run| {
            talking_on_udp(run, t, dark);
            if t >= 25_500 {
                answers(run, t, Tcp, 500, 0, u64::MAX);
            }
        });
        // TCP may be used; UDP is still tried again 5 min later.
        let used = run.uses(Tcp);
        assert_eq!(used.len(), 1, "{:?}", run.log);
        let retried = run.opens(Udp);
        assert!(
            retried
                .iter()
                .any(|at| *at >= used[0] + 300_000 && *at <= used[0] + 301_000),
            "UDP opened at {retried:?}, TCP used at {used:?}"
        );
    }

    #[test]
    fn udp_that_goes_silent_both_ways_is_retried() {
        // A firewall starts blocking UDP right after the answer at 20.3 s.
        let dark = |t: u64| t > 20_300;
        let mut run = on_udp(0);
        run.play(400_000, |t, run| {
            talking_on_udp(run, t, dark);
            answers(run, t, Tcp, 900, 0, u64::MAX);
        });
        let used = run.uses(Tcp);
        assert_eq!(used.len(), 1, "{:?}", run.log);
        let retried = run.opens(Udp);
        assert!(
            retried
                .iter()
                .any(|at| *at >= used[0] + 300_000 && *at <= used[0] + 301_000),
            "UDP opened at {retried:?}, TCP used at {used:?}"
        );
    }

    #[test]
    fn a_failing_tcp_is_reopened_after_0_1_2_5_then_5_s() {
        let mut run = Run::new(false);
        run.play(30_000, |t, run| {
            if let Some(id) = run.id(Tcp)
                && run.when(Open(Tcp, id)).map(|at| at + 1000) == Some(t)
            {
                run.on(Failed(id));
            }
        });
        // Opened at 0, each fails a second after it opens.
        assert_eq!(
            run.opens(Tcp),
            vec![0, 1000, 3000, 6000, 12_000, 18_000, 24_000, 30_000]
        );
        assert!(run.opens(Udp).is_empty());

        // An answer starts the count again.
        run.play(31_000, |t, run| {
            if t == 30_500 {
                run.on(Answered(run.id(Tcp).unwrap()));
            }
            if t == 31_000 {
                run.on(Failed(run.id(Tcp).unwrap()));
            }
        });
        assert_eq!(run.opens(Tcp).last(), Some(&31_000));
    }

    #[test]
    fn a_silent_tcp_is_replaced_with_udp_beside() {
        let mut run = on_tcp_after_udp_failed();
        run.play(12_000, |t, run| answers(run, t, Tcp, 200, 0, 5200));
        // Last answer at 5.2 s: 6 s later, at the next tick.
        assert_eq!(
            run.after(5200),
            vec![
                (11_250, Close(2)),
                (11_250, Open(Tcp, 3)),
                (11_250, Open(Udp, 4))
            ]
        );
    }

    #[test]
    fn on_tcp_udp_is_tried_every_5_min_and_closed_without_10_s_of_answers() {
        let mut run = on_tcp_after_udp_failed();
        run.play(610_000, |t, run| answers(run, t, Tcp, 200, 0, u64::MAX));
        // TCP in use at 0.2 s: 5 min later (TCP's answers decide as
        // ticks do); never answered, closed 15 s after.
        assert_eq!(run.opens(Udp), vec![0, 300_200, 600_200]);
        let first_try = run
            .log
            .iter()
            .find_map(|(at, action)| match action {
                Open(Udp, id) if *at == 300_200 => Some(*id),
                _ => None,
            })
            .unwrap();
        assert_eq!(run.when(Close(first_try)), Some(315_200));
        assert!(run.uses(Udp).is_empty());
    }

    #[test]
    fn a_udp_tried_from_tcp_is_used_after_10_s_of_answers() {
        let mut run = Run::new(false);
        run.play(110_500, |t, run| {
            answers(run, t, Tcp, 200, 0, u64::MAX);
            if t == 100_000 {
                run.on(HighQuality(true));
            }
            answers(run, t, Udp, 300, 100_000, u64::MAX);
        });
        assert_eq!(run.opens(Udp), vec![100_000]);
        assert_eq!(run.uses(Udp), vec![110_300]);
        assert_eq!(run.paths.in_use(), Some(Udp));
    }

    #[test]
    fn a_gap_over_3_s_starts_the_10_s_again() {
        let mut run = Run::new(false);
        run.play(130_000, |t, run| {
            answers(run, t, Tcp, 200, 0, u64::MAX);
            if t == 100_000 {
                run.on(HighQuality(true));
            }
            // 101.3 s, then 104.5 s: a 3.2 s gap.
            answers(run, t, Udp, 300, 100_000, 101_300);
            answers(run, t, Udp, 500, 104_500, u64::MAX);
        });
        assert_eq!(run.uses(Udp), vec![114_500]);
    }

    #[test]
    fn a_proven_udp_waits_until_a_minute_after_the_last_change() {
        let mut run = on_udp(20_300);
        run.play(100_000, |t, run| {
            if t > 23_300 {
                answers(run, t, Tcp, 700, 0, u64::MAX);
            }
            if t == 30_000 {
                run.on(HighQuality(true));
            }
            answers(run, t, Udp, 300, 30_000, u64::MAX);
        });
        // Left without waiting for the minute: TCP opened at 3 s of
        // silence, used at 5 s (25.3 s, the 25.5 s tick).
        assert_eq!(run.uses(Tcp), vec![25_500]);
        // Proven at 40.3 s, back a minute after the change, to the tick.
        assert_eq!(run.uses(Udp), vec![85_500]);
    }

    #[test]
    fn while_tcp_isnt_working_the_first_path_to_answer_is_used() {
        for (first, at) in [(Udp, 36_400), (Tcp, 36_300)] {
            let mut run = on_tcp_after_udp_failed();
            run.play(40_000, |t, run| {
                answers(run, t, Tcp, 200, 0, 30_200);
                if t >= at {
                    answers(run, t, first, at % 1000, 0, u64::MAX);
                }
            });
            let id = run.last(first);
            assert_eq!(
                run.after(30_200)[..4],
                [
                    (36_250, Close(2)),
                    (36_250, Open(Tcp, 3)),
                    (36_250, Open(Udp, 4)),
                    (at, Use(id)),
                ],
                "{first:?}"
            );
        }
    }

    #[test]
    fn udp_that_ran_out_its_6_s_is_not_retried() {
        let mut run = Run::new(true);
        run.play(700_000, |t, run| {
            answers(run, t, Udp, 300, 0, u64::MAX);
            answers(run, t, Tcp, 700, 0, u64::MAX);
        });
        assert_eq!(run.uses(Tcp), vec![6000]);
        assert_eq!(run.opens(Udp), vec![0]);
        run.play(700_010, |t, run| {
            if t == 700_010 {
                run.on(NetworkChanged);
            }
        });
        assert_eq!(
            run.after(700_000),
            vec![
                (700_010, Close(2)),
                (700_010, Open(Tcp, 3)),
                (700_010, Open(Udp, 4))
            ]
        );
    }

    #[test]
    fn a_network_change_on_udp_starts_as_joining() {
        let mut run = on_udp(u64::MAX);
        run.play(35_000, |t, run| {
            if t == 30_000 {
                run.on(NetworkChanged);
            }
        });
        assert_eq!(
            run.after(1000),
            vec![
                (30_000, Close(1)),
                (30_000, Open(Udp, 2)),
                (32_500, Open(Tcp, 3))
            ]
        );

        // Media coming back over the new UDP path connects it.
        let mut run = on_udp(u64::MAX);
        run.play(40_000, |t, run| {
            if t == 30_000 {
                run.on(NetworkChanged);
            }
            if t == 30_400 {
                run.on(MediaReceived(2));
            }
        });
        assert_eq!(
            run.after(1000),
            vec![(30_000, Close(1)), (30_000, Open(Udp, 2))]
        );
        assert_eq!(run.paths.in_use(), Some(Udp));
    }

    #[test]
    fn a_network_change_on_tcp_opens_tcp_then_udp() {
        let mut run = on_tcp_after_udp_failed();
        run.play(31_000, |t, run| {
            answers(run, t, Tcp, 200, 0, u64::MAX);
            if t == 30_000 {
                run.on(NetworkChanged);
            }
        });
        assert_eq!(
            run.after(200)[..3],
            [
                (30_000, Close(2)),
                (30_000, Open(Tcp, 3)),
                (30_000, Open(Udp, 4))
            ]
        );
    }

    #[test]
    fn after_a_network_change_on_tcp_udp_still_proves_itself() {
        let mut run = on_tcp_after_udp_failed();
        run.play(120_000, |t, run| {
            if t == 30_000 {
                run.on(NetworkChanged);
            }
            if t < 30_000 {
                answers(run, t, Tcp, 200, 0, u64::MAX);
            } else {
                answers(run, t, Udp, 100, 0, u64::MAX);
                answers(run, t, Tcp, 400, 0, u64::MAX);
            }
        });
        // The new TCP path is in use from the start, as the earlier
        // candidate, with no `Use` (that would close UDP); UDP is used
        // after 10 s of answers, not when it first answers (the first
        // change of path, so no minute to wait).
        assert_eq!(run.uses(Tcp), vec![200]);
        assert_eq!(run.paths.in_use(), Some(Udp));
        assert_eq!(run.uses(Udp), vec![40_100]);

        // If the new TCP path never answers, it is replaced after 6 s and
        // UDP, answering, is used at once.
        let mut run = on_tcp_after_udp_failed();
        run.play(40_000, |t, run| {
            if t == 30_000 {
                run.on(NetworkChanged);
            }
            if t < 30_000 {
                answers(run, t, Tcp, 200, 0, u64::MAX);
            } else {
                answers(run, t, Udp, 100, 0, u64::MAX);
            }
        });
        assert_eq!(run.uses(Tcp), vec![200]);
        assert_eq!(run.uses(Udp), vec![36_000]);
    }

    #[test]
    fn joining_off_opens_only_tcp() {
        let mut run = Run::new(false);
        assert_eq!(run.log, vec![(0, Open(Tcp, 1))]);
        run.play(700_000, |t, run| answers(run, t, Tcp, 200, 0, u64::MAX));
        assert_eq!(run.after(0), vec![(200, Use(1))]);
    }

    #[test]
    fn turned_off_on_udp_uses_tcp_when_it_answers() {
        let mut run = on_udp(u64::MAX);
        run.play(20_000, |t, run| {
            if t == 10_000 {
                run.on(HighQuality(false));
            }
            answers(run, t, Tcp, 500, 0, u64::MAX);
        });
        assert_eq!(
            run.after(1000),
            vec![(10_000, Open(Tcp, 2)), (10_500, Use(2))]
        );
    }

    #[test]
    fn turned_off_on_udp_closes_udp_after_3_s() {
        let mut run = on_udp(u64::MAX);
        run.play(14_000, |t, run| {
            if t == 10_000 {
                run.on(HighQuality(false));
            }
        });
        assert_eq!(
            run.after(1000),
            vec![(10_000, Open(Tcp, 2)), (13_000, Close(1))]
        );
    }

    #[test]
    fn twenty_silent_seconds_are_lost_once_then_recovered() {
        let mut run = on_udp(10_300);
        run.play(60_000, |t, run| {
            answers(run, t, Udp, 0, 40_000, u64::MAX);
        });
        let lost: Vec<_> = run.log.iter().filter(|(_, a)| *a == Lost).collect();
        // The last answer was at 10.3 s.
        assert_eq!(lost, vec![&(30_500, Lost)]);
        assert_eq!(run.when(Recovered), Some(40_000));
        assert_eq!(run.paths.in_use(), Some(Udp));
    }

    // The plan's other tests.

    #[test]
    fn udp_that_answers_but_carries_no_media_is_left_and_not_retried() {
        let mut run = on_udp(u64::MAX);
        run.play(700_000, |t, run| {
            if let (Some(Udp), Some(id)) = (run.paths.in_use(), run.id(Udp)) {
                // Talking from 1 s; media comes back until 10 s, then only
                // STUN does.
                if t >= 1000 && t % 20 == 10 {
                    run.on(RtpSent(id));
                }
                if t <= 10_000 && t % 20 == 0 {
                    run.on(MediaReceived(id));
                }
            }
            answers(run, t, Udp, 300, 0, u64::MAX);
            answers(run, t, Tcp, 100, 0, u64::MAX);
        });
        // The first RTP with nothing back left at 10.01 s: 5 s later.
        assert_eq!(run.opens(Tcp), vec![15_010]);
        assert_eq!(run.uses(Tcp), vec![15_100]);
        // Not tried again, not even every 5 min.
        assert_eq!(run.opens(Udp), vec![0]);

        // Until the switch is turned on again.
        run.play(700_010, |t, run| {
            if t == 700_010 {
                run.on(HighQuality(true));
            }
        });
        assert_eq!(run.opens(Udp), vec![0, 700_010]);
    }

    #[test]
    fn a_slow_handshake_stays_on_udp() {
        // 300 ms round trip.
        let mut run = Run::new(true);
        run.play(60_000, |t, run| {
            answers(run, t, Udp, 300, 0, u64::MAX);
            if t >= 3000 {
                answers(run, t, Tcp, 0, 0, u64::MAX);
            }
            if t == 5000 {
                run.on(MediaConnected);
            }
        });
        assert!(run.uses(Tcp).is_empty(), "{:?}", run.log);
        assert_eq!(run.after(0), vec![(2500, Open(Tcp, 2)), (5000, Close(2))]);
        assert_eq!(run.paths.in_use(), Some(Udp));
    }

    #[test]
    fn silence_with_nothing_sent_is_not_a_failure() {
        let mut run = on_udp(u64::MAX);
        run.play(3_600_000, |t, run| answers(run, t, Udp, 300, 0, u64::MAX));
        assert_eq!(run.log, vec![(0, Open(Udp, 1))]);
    }

    #[test]
    fn udp_answering_again_first_keeps_udp() {
        let mut run = on_udp(10_300);
        run.play(30_000, |t, run| {
            if t == 13_600 {
                run.on(Answered(1));
            }
            if t == 13_700 {
                run.on(Answered(2));
            }
            if t > 13_600 {
                answers(run, t, Udp, 600, 0, u64::MAX);
            }
        });
        assert_eq!(
            run.after(1000),
            vec![(13_500, Open(Tcp, 2)), (13_600, Close(2))]
        );
        assert!(run.uses(Tcp).is_empty());
    }

    #[test]
    fn news_from_a_replaced_socket_is_ignored() {
        let mut run = Run::new(false);
        run.play(20_000, |t, run| {
            answers(run, t, Tcp, 200, 0, 2200);
            answers(run, t, Tcp, 0, 9000, u64::MAX);
            if t == 9500 {
                run.on(Failed(1));
                run.on(Answered(1));
                run.on(RtpSent(1));
                run.on(MediaReceived(1));
            }
        });
        // Silent from 2.2 s, replaced at 8.2 s, at the next tick.
        assert_eq!(
            run.after(0),
            vec![
                (200, Use(1)),
                (8250, Close(1)),
                (8250, Open(Tcp, 2)),
                (9000, Use(2))
            ]
        );
        assert_eq!(run.paths.in_use(), Some(Tcp));
    }

    /// splitmix64: the same numbers for the same seed, everywhere.
    struct Rng(u64);

    impl Rng {
        fn next(&mut self) -> u64 {
            self.0 = self.0.wrapping_add(0x9e37_79b9_7f4a_7c15);
            let mut z = self.0;
            z = (z ^ (z >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
            z = (z ^ (z >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
            z ^ (z >> 31)
        }

        fn below(&mut self, n: u64) -> u64 {
            self.next() % n
        }

        fn chance(&mut self, p: f64) -> bool {
            (self.next() >> 11) as f64 / (1u64 << 53) as f64 <= p
        }
    }

    /// 10,000 random events, with time passing and ticks between them.
    fn storm(run: &mut Run, seed: u64, allowed: &[PathEvent]) {
        let mut rng = Rng(seed);
        for _ in 0..10_000 {
            run.ms += rng.below(2000);
            let highest = run
                .log
                .iter()
                .filter(|(_, a)| matches!(a, Open(..)))
                .count() as u64;
            let id = rng.below(highest + 2) as PathId;
            let event = match allowed[rng.below(allowed.len() as u64) as usize] {
                Failed(_) => Failed(id),
                Answered(_) => Answered(id),
                RtpSent(_) => RtpSent(id),
                MediaReceived(_) => MediaReceived(id),
                other => other,
            };
            run.on(event);
            if rng.chance(0.5) {
                run.tick();
            }
        }
    }

    #[test]
    fn never_udp_while_off() {
        for seed in 1..=5 {
            let mut run = Run::new(false);
            storm(
                &mut run,
                seed,
                &[
                    Failed(0),
                    Answered(0),
                    RtpSent(0),
                    MediaReceived(0),
                    MediaConnected,
                    NetworkChanged,
                    HighQuality(false),
                ],
            );
            assert!(run.opens(Udp).is_empty(), "seed {seed}");
            assert!(
                run.opens(Tcp).len() > 10,
                "seed {seed}: the storm did something"
            );
        }
    }

    #[test]
    fn an_old_node_changes_nothing() {
        for seed in 1..=5 {
            let mut run = Run::with(true, false, PathTimings::default());
            storm(
                &mut run,
                seed,
                &[
                    Failed(0),
                    Answered(0),
                    RtpSent(0),
                    MediaReceived(0),
                    MediaConnected,
                    NetworkChanged,
                    HighQuality(true),
                    HighQuality(false),
                ],
            );
            assert_eq!(run.log, vec![(0, Open(Udp, 1))], "seed {seed}");
        }
    }

    /// What the network lets through on UDP.
    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    enum Let {
        All,
        Nothing,
    }

    /// One candidate pair as str0m checks it (the `is` crate's
    /// `next_binding_attempt`, with the app's `set_max_stun_rto(1 s)`
    /// and the default 250 ms first RTO).
    struct Pair {
        id: PathId,
        kind: MediaPath,
        /// When a TCP path's socket is up and str0m can check over it.
        ready: u64,
        next_check: u64,
        attempts: u64,
        /// The checks sent since the last answer.
        unanswered: Vec<u64>,
        /// When answers on their way arrive.
        arriving: Vec<u64>,
    }

    impl Pair {
        /// The delay before the check after one sent at `sent`.
        fn delay(&self, sent: u64) -> u64 {
            let count = match self.unanswered.first() {
                Some(since) if sent - since > 500 => self.unanswered.len() as u64,
                _ => self.attempts.min(22),
            };
            (250u64 << (count - 1).min(10)).min(1000)
        }
    }

    /// A call on a lossy network: str0m's checks, media both ways while
    /// talking, and a TCP path that takes three round trips to open.
    struct Net {
        run: Run,
        rng: Rng,
        /// Each way, on UDP; TCP retransmits, so it loses nothing.
        loss: f64,
        round_trip: u64,
        udp: Box<dyn Fn(u64) -> Let>,
        pairs: Vec<Pair>,
        connect_at: Option<u64>,
        connected: bool,
        next_tick: u64,
    }

    impl Net {
        fn new(seed: u64, loss: f64, timings: PathTimings, udp: Box<dyn Fn(u64) -> Let>) -> Self {
            Self {
                run: Run::with(true, true, timings),
                rng: Rng(seed),
                loss,
                round_trip: 100,
                udp,
                pairs: Vec::new(),
                connect_at: None,
                connected: false,
                next_tick: TICK,
            }
        }

        fn passes(&mut self, t: u64) -> bool {
            (self.udp)(t) == Let::All && !self.rng.chance(self.loss)
        }

        fn run_until(&mut self, until: u64) {
            while self.run.ms < until {
                self.run.ms += STEP;
                let t = self.run.ms;
                self.follow_opens(t);
                self.check(t);
                self.media(t);
                if t >= self.next_tick {
                    self.run.tick();
                    self.next_tick = t + self.run.paths.tick_every().as_millis() as u64;
                }
            }
        }

        fn follow_opens(&mut self, t: u64) {
            let open = self.run.open.clone();
            self.pairs
                .retain(|pair| open.iter().any(|(_, id)| *id == pair.id));
            for (kind, id) in open {
                if self.pairs.iter().any(|pair| pair.id == id) {
                    continue;
                }
                let ready = match kind {
                    Udp => t,
                    // Connect, TLS, then the upgrade and hello; each lost
                    // round trip costs a retransmission.
                    Tcp => {
                        let mut ready = t;
                        for wait in [1000, 300, 300] {
                            ready += self.round_trip;
                            let lost = 1.0 - (1.0 - self.loss).powi(2);
                            if self.rng.chance(lost) {
                                ready += wait;
                            }
                        }
                        ready
                    }
                };
                self.pairs.push(Pair {
                    id,
                    kind,
                    ready,
                    next_check: ready,
                    attempts: 0,
                    unanswered: Vec::new(),
                    arriving: Vec::new(),
                });
            }
        }

        fn check(&mut self, t: u64) {
            for index in 0..self.pairs.len() {
                let (kind, ready, next) = {
                    let pair = &self.pairs[index];
                    (pair.kind, pair.ready, pair.next_check)
                };
                if t >= ready && t >= next {
                    let through = kind == Tcp || (self.passes(t) && self.passes(t));
                    let round_trip = self.round_trip;
                    let pair = &mut self.pairs[index];
                    pair.attempts += 1;
                    pair.unanswered.push(t);
                    if through {
                        pair.arriving.push(t + round_trip);
                    }
                    pair.next_check = t + pair.delay(t);
                }
                let pair = &mut self.pairs[index];
                if pair.arriving.first().is_some_and(|at| *at <= t) {
                    pair.arriving.remove(0);
                    let sent = *pair.unanswered.last().expect("sent");
                    pair.unanswered.clear();
                    pair.next_check = sent + pair.delay(sent);
                    let id = pair.id;
                    self.run.on(Answered(id));
                    if self.pairs.len() <= index {
                        return;
                    }
                }
            }
        }

        fn media(&mut self, t: u64) {
            let Some(kind) = self.run.paths.in_use() else {
                if !self.connected && self.connect_at.is_none() {
                    let answered = self.run.log.iter().any(|(_, a)| matches!(a, Open(Udp, _)))
                        && self.run.id(Udp).is_some()
                        && (self.udp)(t) == Let::All
                        && self
                            .pairs
                            .iter()
                            .any(|p| p.kind == Udp && p.attempts > 0 && p.unanswered.is_empty());
                    if answered {
                        self.connect_at = Some(t + 2 * self.round_trip);
                    }
                }
                if self.connect_at.is_some_and(|at| t >= at) && !self.connected {
                    self.connected = true;
                    self.run.on(MediaConnected);
                }
                return;
            };
            let Some(id) = self.run.id(kind) else {
                return;
            };
            if !self.connected {
                self.connected = true;
                self.run.on(MediaConnected);
            }
            if t.is_multiple_of(20) {
                self.run.on(RtpSent(id));
                if kind == Tcp || self.passes(t) {
                    self.run.on(MediaReceived(id));
                }
            }
        }
    }

    #[test]
    fn ordinary_loss_does_not_switch() {
        let mut broken = Vec::new();
        for (loss, at_most) in [(0.03, 0), (0.10, 2)] {
            for seed in 1..=3 {
                let mut net = Net::new(seed, loss, PathTimings::default(), Box::new(|_| Let::All));
                net.run_until(3_600_000);
                assert!(net.run.paths.in_use().is_some(), "{loss} loss, seed {seed}");
                let used = net.run.uses(Tcp).len();
                if used > at_most {
                    broken.push(format!(
                        "{loss} loss, seed {seed}: TCP used {used} times, opened {} times",
                        net.run.opens(Tcp).len()
                    ));
                }
            }
        }
        assert!(broken.is_empty(), "{broken:#?}");
    }

    #[test]
    fn udp_that_comes_and_goes_changes_the_path_at_most_twice_a_minute() {
        let timings = PathTimings {
            retry_udp_every: Duration::from_secs(20),
            ..PathTimings::default()
        };
        // Away for 10 s every 70 s, from 30 s.
        let away = |t: u64| t >= 30_000 && (t - 30_000) % 70_000 < 10_000;
        let mut net = Net::new(
            1,
            0.0,
            timings,
            Box::new(move |t| if away(t) { Let::Nothing } else { Let::All }),
        );
        net.run_until(900_000);
        let run = &net.run;
        let mut changes: Vec<(u64, MediaPath)> = run
            .uses(Tcp)
            .into_iter()
            .map(|at| (at, Tcp))
            .chain(run.uses(Udp).into_iter().map(|at| (at, Udp)))
            .collect();
        changes.sort_by_key(|(at, _)| *at);
        assert!(changes.len() >= 10, "{changes:?}");
        for window in changes.windows(3) {
            assert!(window[2].0 - window[0].0 >= 60_000, "{changes:?}");
        }
        for pair in changes.windows(2) {
            let (left, to) = pair[1];
            match to {
                // Back only a minute after the last change.
                Udp => assert!(left - pair[0].0 >= 60_000, "{changes:?}"),
                // Away without waiting for the minute: within 6 s of UDP
                // going (MOVE_AFTER_SILENT from the last answer, then
                // TCP's answer).
                Tcp => {
                    let went = (30_000..=left)
                        .rev()
                        .find(|t| away(*t) && !away(t - 10))
                        .expect("went");
                    assert!(left - went <= 6000, "{changes:?}");
                }
            }
        }
    }
}
