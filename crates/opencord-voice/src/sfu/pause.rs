//! Video for a viewer who can't keep up (plan Decision 9). A viewer whose
//! media socket holds video older than `VIDEO_PAUSE_AGE` is *behind*: it
//! gets no video at all until its queue is empty, not even
//! retransmissions, since gaps make it ask for retransmissions into a pipe
//! that is already full. Then it resumes at a keyframe, through the same
//! switch a layer change uses; the publisher is asked for one at most once
//! in [`KEYFRAME_FOR_SLOW_EVERY`] for each such viewer, so the others'
//! picture and bitrate don't change. Sound never pauses.
//!
//! Falling behind counts as congestion: for [`PAUSE_HOLD`], and after
//! that until its estimate carries them again, the viewer's video budget
//! drops to half of what it was being sent, but never below the lowest
//! layers of what it wants. While it is behind its downlink isn't probed
//! and the estimator is told it wants its sound alone.

use std::time::{Duration, Instant};

use opencord_common::media_queue::{PacketClass, classify};

use super::{Peer, PeerId, Sfu};

/// How often a viewer coming back from a pause may cost its publishers a
/// keyframe.
pub(super) const KEYFRAME_FOR_SLOW_EVERY: Duration = Duration::from_secs(5);
/// Of what a viewer was being sent when it fell behind, the share its
/// budget keeps.
const PAUSE_SHARE: f64 = 0.5;
/// How long after it last fell behind a viewer's budget stays lowered.
const PAUSE_HOLD: Duration = Duration::from_secs(20);

/// One viewer's pausing.
#[derive(Debug, Default)]
pub(super) struct Pause {
    behind: bool,
    /// Back from a pause, and some video still waits for its keyframe.
    resuming: bool,
    /// When it last fell behind.
    fell_at: Option<Instant>,
    /// Its budget is to be lowered at the next allocation.
    lower: bool,
    /// Its video budget while lowered, in bits per second.
    cap: Option<u64>,
    /// When a keyframe was last asked for it while resuming.
    keyframe_asked: Option<Instant>,
}

impl Pause {
    pub(super) fn behind(&self) -> bool {
        self.behind
    }

    /// Whether a packet str0m sends this viewer is dropped: while behind,
    /// any video, retransmissions and probes included.
    pub(super) fn drops(&self, packet: &[u8]) -> bool {
        self.behind && classify(packet) == PacketClass::Video
    }

    /// Whether a keyframe may be asked for on this viewer's behalf now;
    /// `waiting` says whether any of its video waits for one.
    pub(super) fn may_ask(&mut self, now: Instant, waiting: bool) -> bool {
        if !waiting {
            self.resuming = false;
        }
        if self.behind {
            return false;
        }
        // Several tracks may ask at the same moment.
        !self.resuming
            || self.keyframe_asked.is_none_or(|at| {
                at == now || now.saturating_duration_since(at) >= KEYFRAME_FOR_SLOW_EVERY
            })
    }

    /// A keyframe was asked for on its behalf.
    pub(super) fn asked(&mut self, now: Instant) {
        if self.resuming {
            self.keyframe_asked = Some(now);
        }
    }
}

/// `budget`, lowered for a viewer that fell behind lately. `sent` is what
/// its video was costing, `floor` the lowest layers of what it wants.
pub(super) fn within_pause_cap(
    peer: &mut Peer,
    now: Instant,
    budget: u64,
    sent: u64,
    floor: u64,
) -> u64 {
    let pause = &mut peer.pause;
    if std::mem::take(&mut pause.lower) {
        let lowered = (sent as f64 * PAUSE_SHARE) as u64;
        let cap = pause.cap.map_or(lowered, |cap| cap.min(lowered));
        pause.cap = Some(cap.max(floor));
    }
    let lately = pause
        .fell_at
        .is_some_and(|at| now.saturating_duration_since(at) < PAUSE_HOLD);
    if pause.behind {
        // Not calm: no probe, and no estimate taken on trust.
        peer.congested = Some(now);
    } else if !lately && budget >= floor {
        // Lifted only once the estimate alone carries the lowest layers
        // again: otherwise no video would go, the queue would never age,
        // and nothing would bring the picture back.
        pause.cap = None;
    }
    // While a viewer's pauses hold its budget, they stop its video, not
    // the estimate: it falls while no video goes, and could keep it off
    // for good. If even the lowest layers don't fit, the queue ages and
    // the viewer pauses again.
    pause.cap.map_or(budget, |cap| cap.min(budget).max(floor))
}

/// What the estimator is told a viewer wants: while it is behind, its
/// sound alone. Padding str0m would send to probe for more is dropped
/// (it is video), and the viewer would report it lost, dragging its
/// estimate down for nothing.
pub(super) fn desired_bitrate(peer: &Peer, wanted: u64, audio: u64) -> u64 {
    if peer.pause.behind { audio } else { wanted }
}

impl Sfu {
    /// `peer`'s media socket holds video older than `VIDEO_PAUSE_AGE`
    /// (`behind`), or holds no video any more. The runtime calls it when
    /// that changes.
    pub fn set_video_behind(&mut self, now: Instant, peer: PeerId, behind: bool) {
        let Some(viewer) = self.peers.get_mut(&peer) else {
            return;
        };
        let pause = &mut viewer.pause;
        if pause.behind == behind {
            return;
        }
        pause.behind = behind;
        if behind {
            pause.fell_at = Some(now);
            pause.lower = true;
            pause.resuming = false;
            viewer.congested = Some(now);
            for sending in &mut viewer.sending {
                sending.pause();
            }
        } else {
            pause.resuming = true;
        }
        tracing::debug!(peer, behind, "a viewer's video queue changed");
        // Layers are chosen again now: lower, or asked for at once.
        self.allocate_at = self.allocate_at.min(now);
    }

    /// `peer`'s media no longer goes over the media socket it fell behind
    /// on: the socket went, or the peer moved to another path. Its pause
    /// ends, and so does the budget its pauses lowered: that budget
    /// measured the socket, and a viewer back on UDP must not stay on its
    /// lowest layers.
    pub fn leave_pause(&mut self, now: Instant, peer: PeerId) {
        self.set_video_behind(now, peer, false);
        let Some(viewer) = self.peers.get_mut(&peer) else {
            return;
        };
        let pause = &mut viewer.pause;
        if pause.cap.is_none() && pause.fell_at.is_none() {
            return;
        }
        pause.cap = None;
        pause.fell_at = None;
        pause.lower = false;
        self.allocate_at = self.allocate_at.min(now);
    }
}
