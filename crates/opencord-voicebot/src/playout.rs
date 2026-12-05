//! What a listener would hear: each source through the app's own jitter
//! buffer, played out every 20 ms as the app plays it, counting what went
//! wrong. Packets that arrive are not the same as sound that plays: a
//! packet too late for its place, or a buffer that ran dry, is a glitch
//! the listener hears even though every packet arrived.

use std::sync::Arc;
use std::time::{Duration, Instant};

use opencord_media::audio::jitter::{JitterBuffer, Playout};

/// One source's playing, as counted.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct PlayoutReport {
    /// Frames played from their own packet.
    pub played: u64,
    /// Lost frames brought back from the next packet's forward error
    /// correction.
    pub recovered: u64,
    /// Lost frames concealed: an audible artifact.
    pub concealed: u64,
    /// Times the sound stopped while the source went on: it played,
    /// went silent and played again.
    pub dropouts: u64,
    /// How long those silences lasted, all together.
    pub silent: Duration,
    /// Packets that came after their frame had played.
    pub late: u64,
    /// The buffer's delay when the report was made.
    pub delay: Duration,
}

impl PlayoutReport {
    /// Concealed frames and dropouts: what a listener hears as glitches.
    pub fn glitches(&self) -> u64 {
        self.concealed + self.dropouts
    }
}

/// One source being played out.
pub struct PlayoutMeter {
    buffer: JitterBuffer,
    report: PlayoutReport,
    /// Something has played.
    started: bool,
    /// Silent ticks since the last frame, while it had started.
    silent_ticks: u32,
    frame: Duration,
}

impl PlayoutMeter {
    pub fn new(buffer: JitterBuffer) -> Self {
        Self {
            buffer,
            report: PlayoutReport::default(),
            started: false,
            silent_ticks: 0,
            frame: Duration::from_millis(20),
        }
    }

    pub fn insert(&mut self, timestamp: u32, marker: bool, payload: Arc<[u8]>, arrived: Instant) {
        self.buffer.insert(timestamp, marker, payload, arrived);
    }

    /// The next 20 ms, needed at `now`.
    pub fn tick(&mut self, now: Instant) {
        let playout = self.buffer.next_frame(now);
        if matches!(playout, Playout::Silence) {
            if self.started {
                self.silent_ticks += 1;
            }
            return;
        }
        if self.silent_ticks > 0 {
            // A silence between sounds: the source went on.
            self.report.dropouts += 1;
            self.report.silent += self.frame * self.silent_ticks;
            self.silent_ticks = 0;
        }
        self.started = true;
        match playout {
            Playout::Frame(_) => self.report.played += 1,
            Playout::Recover(_) => self.report.recovered += 1,
            Playout::Conceal => self.report.concealed += 1,
            Playout::Silence => {}
        }
    }

    /// What was heard so far. A silence at the end is the source stopping,
    /// not a dropout.
    pub fn report(&self) -> PlayoutReport {
        PlayoutReport {
            delay: self.buffer.target_delay(),
            late: self.buffer.late(),
            ..self.report.clone()
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn payload() -> Arc<[u8]> {
        // An Opus TOC byte for a 20 ms frame.
        Arc::from(vec![0xf8, 0])
    }

    #[test]
    fn a_steady_stream_plays_without_glitches() {
        let start = Instant::now();
        let mut meter = PlayoutMeter::new(JitterBuffer::new());
        let mut clock = start;
        for n in 0..100u32 {
            meter.insert(n * 960, n == 0, payload(), clock);
            meter.tick(clock);
            clock += Duration::from_millis(20);
        }
        let report = meter.report();
        assert_eq!(report.glitches(), 0, "{report:?}");
        assert!(report.played >= 95, "{report:?}");
    }

    #[test]
    fn a_stall_longer_than_the_buffer_is_a_dropout() {
        let start = Instant::now();
        let mut meter = PlayoutMeter::new(JitterBuffer::new());
        // The network holds everything from 400 ms for 600 ms, then lets
        // it through at once.
        let mut arrivals: Vec<(Instant, u32)> = (0..100u32)
            .map(|n| {
                let sent = start + Duration::from_millis(u64::from(n) * 20);
                let stall = Duration::from_millis(400)..Duration::from_millis(1000);
                let since = sent - start;
                let arrived = if stall.contains(&since) {
                    start + stall.end
                } else {
                    sent
                };
                (arrived, n)
            })
            .collect();
        arrivals.sort();
        let mut next = arrivals.into_iter().peekable();
        let mut clock = start;
        for _ in 0..150 {
            while let Some((_, n)) = next.next_if(|(arrived, _)| *arrived <= clock) {
                meter.insert(n * 960, n == 0, payload(), clock);
            }
            meter.tick(clock);
            clock += Duration::from_millis(20);
        }
        assert!(meter.report().glitches() > 0, "{:?}", meter.report());
    }
}
