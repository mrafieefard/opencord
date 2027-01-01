//! A send queue that forgets old packets.
//!
//! Over TCP a packet that waits too long is worse than no packet, and delay
//! piles up if nothing is dropped. Ages are read when a packet is popped,
//! never when it is pushed. Used by the voice node and by the app.

use std::collections::VecDeque;
use std::sync::{Arc, Mutex, PoisonError};
use std::time::{Duration, Instant};

use tokio::sync::Notify;

use crate::video::{H264_PAYLOAD_TYPE, H264_RTX_PAYLOAD_TYPE};

/// Sound older than this when its turn comes is dropped.
pub const AUDIO_MAX_AGE: Duration = Duration::from_millis(200);
/// At this age of the oldest waiting video packet, the node stops forwarding
/// that video to the viewer and the app skips frames (both resume at a keyframe).
pub const VIDEO_PAUSE_AGE: Duration = Duration::from_millis(250);
/// The backstop: past this age all waiting video is dropped at once.
pub const VIDEO_MAX_AGE: Duration = Duration::from_millis(500);
/// Control packets waiting at most; the oldest goes first.
pub const CONTROL_LIMIT: usize = 256;
/// Sound packets waiting at most. 500 ms of ten talkers at 20 ms is 250, so
/// in use the age rule decides, not this count.
pub const AUDIO_LIMIT: usize = 1024;
/// Video packets waiting at most. 500 ms of 8 Mbit/s is about 420 packets;
/// this leaves room for several streams and retransmissions.
pub const VIDEO_LIMIT: usize = 4096;

/// What a packet is, in the order the classes are sent.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PacketClass {
    Control,
    Audio,
    Video,
}

/// Tells STUN, DTLS, RTCP, video RTP and sound RTP apart. Anything that is
/// not clearly media is control, so it is never dropped for its age.
pub fn classify(packet: &[u8]) -> PacketClass {
    let (Some(&first), Some(&second)) = (packet.first(), packet.get(1)) else {
        return PacketClass::Control;
    };
    // STUN (0-3) and DTLS (20-63); RTP and RTCP are version 2 (128-191).
    if first >> 6 != 2 {
        return PacketClass::Control;
    }
    // RTCP: the second byte is the packet type, 192-223.
    if (192..=223).contains(&second) {
        return PacketClass::Control;
    }
    let payload_type = second & 0x7f;
    if payload_type == H264_PAYLOAD_TYPE || payload_type == H264_RTX_PAYLOAD_TYPE {
        PacketClass::Video
    } else {
        PacketClass::Audio
    }
}

/// Packets dropped since the last `take_dropped`.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Dropped {
    pub audio: u32,
    pub video: u32,
}

#[derive(Default)]
pub struct MediaQueue {
    control: VecDeque<Vec<u8>>,
    audio: VecDeque<(Instant, Vec<u8>)>,
    video: VecDeque<(Instant, Vec<u8>)>,
    dropped: Dropped,
}

impl MediaQueue {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn push(&mut self, now: Instant, packet: Vec<u8>) {
        match classify(&packet) {
            PacketClass::Control => {
                if self.control.len() >= CONTROL_LIMIT {
                    self.control.pop_front();
                }
                self.control.push_back(packet);
            }
            // A count cap, not an age check: a stuck writer never pops.
            PacketClass::Audio => {
                if self.audio.len() >= AUDIO_LIMIT {
                    self.audio.pop_front();
                    self.dropped.audio = self.dropped.audio.saturating_add(1);
                }
                self.audio.push_back((now, packet));
            }
            PacketClass::Video => {
                if self.video.len() >= VIDEO_LIMIT {
                    // As with age, a rest without its start is useless.
                    self.drop_all_video();
                }
                self.video.push_back((now, packet));
            }
        }
    }

    /// The next packet to send: control, then sound, then video. Drops what
    /// is too old first.
    pub fn pop(&mut self, now: Instant) -> Option<Vec<u8>> {
        self.drop_old(now);
        self.control
            .pop_front()
            .or_else(|| self.audio.pop_front().map(|(_, p)| p))
            .or_else(|| self.video.pop_front().map(|(_, p)| p))
    }

    fn drop_old(&mut self, now: Instant) {
        while let Some((at, _)) = self.audio.front() {
            if now.saturating_duration_since(*at) <= AUDIO_MAX_AGE {
                break;
            }
            self.audio.pop_front();
            self.dropped.audio = self.dropped.audio.saturating_add(1);
        }
        // A rest of a frame without its start is useless: all of it goes.
        if self.video_age(now) > VIDEO_MAX_AGE {
            self.drop_all_video();
        }
    }

    fn drop_all_video(&mut self) {
        let count = u32::try_from(self.video.len()).unwrap_or(u32::MAX);
        self.dropped.video = self.dropped.video.saturating_add(count);
        self.video.clear();
    }

    /// Age of the oldest waiting video packet; zero if none.
    pub fn video_age(&self, now: Instant) -> Duration {
        self.video
            .front()
            .map_or(Duration::ZERO, |(at, _)| now.saturating_duration_since(*at))
    }

    /// What was dropped since the last call.
    pub fn take_dropped(&mut self) -> Dropped {
        std::mem::take(&mut self.dropped)
    }
}

#[derive(Default)]
struct Shared {
    queue: Mutex<State>,
    wake: Notify,
}

#[derive(Default)]
struct State {
    queue: MediaQueue,
    closed: bool,
}

/// A queue one side fills and a writer task empties.
#[derive(Clone, Default)]
pub struct SharedQueue {
    shared: Arc<Shared>,
}

impl SharedQueue {
    pub fn new() -> Self {
        Self::default()
    }

    fn state(&self) -> std::sync::MutexGuard<'_, State> {
        // The state holds plain data and is never left half-changed.
        self.shared
            .queue
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
    }

    /// Ignored once the queue is closed.
    pub fn push(&self, now: Instant, packet: Vec<u8>) {
        let mut state = self.state();
        if state.closed {
            return;
        }
        state.queue.push(now, packet);
        drop(state);
        self.shared.wake.notify_one();
    }

    /// Waits for the next packet to send. `None` once the queue is closed
    /// (what still waits is not sent).
    pub async fn next(&self) -> Option<Vec<u8>> {
        loop {
            {
                let mut state = self.state();
                if state.closed {
                    return None;
                }
                if let Some(packet) = state.queue.pop(Instant::now()) {
                    return Some(packet);
                }
            }
            self.shared.wake.notified().await;
        }
    }

    pub fn video_age(&self, now: Instant) -> Duration {
        self.state().queue.video_age(now)
    }

    pub fn take_dropped(&self) -> Dropped {
        self.state().queue.take_dropped()
    }

    pub fn close(&self) {
        self.state().closed = true;
        self.shared.wake.notify_one();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn rtp(payload_type: u8, marker: bool, tag: u8) -> Vec<u8> {
        vec![0x80, payload_type | if marker { 0x80 } else { 0 }, 0, tag]
    }
    fn audio(tag: u8) -> Vec<u8> {
        rtp(111, false, tag)
    }
    fn video(tag: u8) -> Vec<u8> {
        rtp(H264_PAYLOAD_TYPE, false, tag)
    }
    fn stun(tag: u8) -> Vec<u8> {
        vec![0, 1, 0, tag]
    }
    fn ms(n: u64) -> Duration {
        Duration::from_millis(n)
    }

    #[test]
    fn packets_are_told_apart() {
        assert_eq!(classify(&[0, 1, 0, 0]), PacketClass::Control); // STUN
        assert_eq!(classify(&[3, 1]), PacketClass::Control);
        assert_eq!(classify(&[20, 254, 253]), PacketClass::Control); // DTLS
        assert_eq!(classify(&[63, 0]), PacketClass::Control);
        assert_eq!(classify(&[0x81, 200, 0, 6]), PacketClass::Control); // RTCP SR
        assert_eq!(classify(&[0x80, 223]), PacketClass::Control);
        for marker in [false, true] {
            assert_eq!(
                classify(&rtp(H264_PAYLOAD_TYPE, marker, 0)),
                PacketClass::Video
            );
            assert_eq!(
                classify(&rtp(H264_RTX_PAYLOAD_TYPE, marker, 0)),
                PacketClass::Video
            );
            assert_eq!(classify(&rtp(111, marker, 0)), PacketClass::Audio);
            assert_eq!(classify(&rtp(112, marker, 0)), PacketClass::Audio);
        }
        assert_eq!(classify(&[]), PacketClass::Control);
        assert_eq!(classify(&[0x80]), PacketClass::Control);
    }

    #[test]
    fn sound_goes_before_video_and_control_before_both() {
        let t = Instant::now();
        let mut q = MediaQueue::new();
        q.push(t, video(1));
        q.push(t, audio(2));
        q.push(t, stun(3));
        q.push(t, video(4));
        q.push(t, audio(5));
        q.push(t, stun(6));
        let order: Vec<u8> = std::iter::from_fn(|| q.pop(t)).map(|p| p[3]).collect();
        assert_eq!(order, [3, 6, 2, 5, 1, 4]);
    }

    #[test]
    fn old_sound_is_dropped_oldest_first() {
        let t = Instant::now();
        let mut q = MediaQueue::new();
        for i in 0..30u8 {
            q.push(t + ms(20 * u64::from(i)), audio(i));
        }
        let now = t + ms(600);
        let first = q.pop(now).unwrap();
        // Pushed at 400 ms: exactly 200 ms old, so kept.
        assert_eq!(first[3], 20);
        assert_eq!(
            q.take_dropped(),
            Dropped {
                audio: 20,
                video: 0
            }
        );
        assert_eq!(q.take_dropped(), Dropped::default());
        assert_eq!(q.pop(now).unwrap()[3], 21);
    }

    #[test]
    fn old_video_goes_all_at_once() {
        let t = Instant::now();
        let mut q = MediaQueue::new();
        q.push(t, video(0));
        q.push(t + ms(491), video(1)); // 10 ms old at 501 ms
        q.push(t + ms(491), audio(2));
        let now = t + ms(501);
        assert_eq!(q.video_age(now), ms(501));
        assert_eq!(q.pop(now).unwrap()[3], 2);
        assert_eq!(q.pop(now), None);
        assert_eq!(q.take_dropped(), Dropped { audio: 0, video: 2 });
        assert_eq!(q.video_age(now), Duration::ZERO);
        // At exactly 500 ms nothing is dropped yet.
        q.push(t, video(3));
        assert_eq!(q.pop(t + VIDEO_MAX_AGE).unwrap()[3], 3);
    }

    #[test]
    fn control_is_never_too_old() {
        let t = Instant::now();
        let mut q = MediaQueue::new();
        q.push(t, stun(1));
        let later = t + Duration::from_secs(3600);
        assert_eq!(q.pop(later).unwrap()[3], 1);
        assert_eq!(q.take_dropped(), Dropped::default());

        for i in 0..300u16 {
            let mut p = stun(0);
            p.extend_from_slice(&i.to_be_bytes());
            q.push(t, p);
        }
        let mut seen = Vec::new();
        while let Some(p) = q.pop(later) {
            seen.push(u16::from_be_bytes([p[4], p[5]]));
        }
        assert_eq!(seen.len(), CONTROL_LIMIT);
        assert_eq!(seen[0], 300 - CONTROL_LIMIT as u16); // the oldest went
        assert_eq!(*seen.last().unwrap(), 299);
    }

    #[test]
    fn ages_are_read_when_sending() {
        let t = Instant::now();
        let mut q = MediaQueue::new();
        // Fresh when pushed (pushed "now"), old when popped.
        q.push(t, audio(1));
        q.push(t, video(2));
        assert_eq!(q.pop(t + ms(600)), None);
        assert_eq!(q.take_dropped(), Dropped { audio: 1, video: 1 });
    }

    #[test]
    fn a_stalled_writer_cannot_make_the_queue_grow_without_end() {
        let t = Instant::now();
        let mut q = MediaQueue::new();
        // No pop at all, as when the socket is stuck in a write.
        for i in 0..10_000u32 {
            q.push(t, rtp(111, false, (i % 251) as u8));
            q.push(t, rtp(H264_PAYLOAD_TYPE, false, (i % 251) as u8));
            q.push(t, stun(0));
            assert!(q.audio.len() <= AUDIO_LIMIT);
            assert!(q.video.len() <= VIDEO_LIMIT);
            assert!(q.control.len() <= CONTROL_LIMIT);
        }
        let dropped = q.take_dropped();
        assert_eq!(dropped.audio as usize, 10_000 - AUDIO_LIMIT);
        assert!(dropped.video > 0);
        assert_eq!(dropped.video as usize + q.video.len(), 10_000);
    }

    #[tokio::test]
    async fn the_shared_queue_hands_packets_to_its_writer_and_ends_on_close() {
        let q = SharedQueue::new();
        let writer = {
            let q = q.clone();
            tokio::spawn(async move {
                let mut got = Vec::new();
                while let Some(p) = q.next().await {
                    got.push(p[3]);
                }
                got
            })
        };
        let now = Instant::now();
        q.push(now, audio(1));
        assert_eq!(q.video_age(now), Duration::ZERO);
        q.push(now, audio(2));
        // Wait (by yielding, not by the clock) until the writer has both.
        while !q.state().queue.audio.is_empty() {
            tokio::task::yield_now().await;
        }
        q.close();
        assert_eq!(writer.await.unwrap(), [1, 2]);
        assert_eq!(q.next().await, None);
        q.push(Instant::now(), audio(3)); // ignored after close
        assert_eq!(q.next().await, None);
    }
}
