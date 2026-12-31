//! Adds recordings of one machine's sound into one stream. Windows can't
//! leave Opencord out of a whole screen's sound and keep its plugin pages
//! in, so the pages are recorded on their own and added here.
//!
//! The recordings run at one rate but hand their blocks over at moments of
//! their own, and one with nothing playing may hand over nothing at all.
//! So a block waits for the others only as long as [`LATE`]; one that
//! starts again after a pause is lined up with what the others have.

use std::collections::VecDeque;
use std::time::{Duration, Instant};

/// Interleaved stereo at 48 kHz, as every capture here.
const CHANNELS: usize = 2;
const RATE: u64 = 48_000;
/// An input that brought nothing for this long is not waited for.
const LATE: Duration = Duration::from_millis(40);
/// Inputs further apart than this are lined up when one starts again:
/// 10 ms, a block of Windows' audio engine.
const APART: usize = RATE as usize / 100 * CHANNELS;
/// The most an input may have waiting, 200 ms: past it, one that brings less
/// than real time is not waited for either.
const MOST: usize = RATE as usize / 5 * CHANNELS;

fn time(samples: usize) -> Duration {
    Duration::from_micros((samples / CHANNELS) as u64 * 1_000_000 / RATE)
}

struct Input {
    id: u32,
    queued: VecDeque<f32>,
    /// When the first queued frame was captured.
    first: Instant,
    /// When it last brought anything.
    heard: Instant,
}

#[derive(Default)]
pub struct Mixer {
    inputs: Vec<Input>,
}

impl Mixer {
    /// Takes what `id` has recorded, read at `now`.
    pub fn push(&mut self, id: u32, samples: &[f32], now: Instant) {
        let others = self
            .inputs
            .iter()
            .filter(|input| input.id != id)
            .map(|input| input.queued.len())
            .max()
            .unwrap_or(0);
        let index = match self.inputs.iter().position(|input| input.id == id) {
            Some(index) => index,
            None => {
                self.inputs.push(Input {
                    id,
                    queued: VecDeque::new(),
                    first: now,
                    heard: now,
                });
                self.inputs.len() - 1
            }
        };
        let input = &mut self.inputs[index];
        if input.queued.is_empty() {
            // It was silent while the others went on: their blocks waited
            // for sound that never was.
            let behind = others.saturating_sub(samples.len());
            let silent = if behind > APART { behind } else { 0 };
            input.queued.extend(std::iter::repeat_n(0.0, silent));
            input.first = now.checked_sub(time(silent)).unwrap_or(now);
        }
        input.queued.extend(samples);
        input.heard = now;
    }

    /// What can go out at `now`, and when its first frame was captured.
    pub fn take(&mut self, now: Instant) -> Option<(Vec<f32>, Instant)> {
        self.inputs
            .retain(|input| !input.queued.is_empty() || now.duration_since(input.heard) < LATE);
        let longest = self.inputs.iter().map(|input| input.queued.len()).max()?;
        // What everyone still going has; all there is when nobody is.
        let ready = self
            .inputs
            .iter()
            .filter(|input| now.duration_since(input.heard) < LATE)
            .map(|input| input.queued.len())
            .min()
            .unwrap_or(longest)
            .max(longest.saturating_sub(MOST));
        if ready == 0 {
            return None;
        }
        let mut mixed = vec![0.0f32; ready];
        let mut captured = now;
        for input in &mut self.inputs {
            if input.queued.is_empty() {
                continue;
            }
            captured = captured.min(input.first);
            let taken = ready.min(input.queued.len());
            for (sum, sample) in mixed.iter_mut().zip(input.queued.drain(..taken)) {
                *sum += sample;
            }
            input.first += time(taken);
        }
        for sample in &mut mixed {
            *sample = sample.clamp(-1.0, 1.0);
        }
        Some((mixed, captured))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const BLOCK: Duration = Duration::from_millis(10);

    /// 10 ms at one level.
    fn block(level: f32) -> Vec<f32> {
        vec![level; APART]
    }

    // Fails if a lone recording is held back: today's share, with no plugin
    // open, would get slower.
    #[test]
    fn a_recording_alone_goes_straight_through() {
        let mut mixer = Mixer::default();
        let now = Instant::now();
        assert!(mixer.take(now).is_none());

        mixer.push(1, &block(0.25), now);

        assert_eq!(mixer.take(now), Some((block(0.25), now)));
        assert!(mixer.take(now).is_none());
    }

    // Fails if two recordings go out one after the other instead of added:
    // twice as much sound as time, and the share falls behind.
    #[test]
    fn two_recordings_are_added_not_strung_together() {
        let mut mixer = Mixer::default();
        let start = Instant::now();
        let mut out = Vec::new();
        for turn in 0..100 {
            let now = start + BLOCK * turn;
            mixer.push(1, &block(0.25), now);
            out.extend(mixer.take(now).map(|(samples, _)| samples));
            // The other's block comes half a block later.
            let later = now + BLOCK / 2;
            mixer.push(2, &block(0.5), later);
            out.extend(mixer.take(later).map(|(samples, _)| samples));
        }
        let out = out.concat();

        assert!(out.len() <= APART * 101, "{} samples", out.len());
        assert!(out.len() >= APART * 99, "{} samples", out.len());
        // Past the first block, before the second one was there.
        assert!(out[APART..].iter().all(|sample| *sample == 0.75));
    }

    // Fails if a silent app (Windows hands over nothing) holds the plugin's
    // sound back for good, or the other way round.
    #[test]
    fn one_that_stops_is_not_waited_for_longer_than_late() {
        let mut mixer = Mixer::default();
        let start = Instant::now();
        mixer.push(1, &block(0.25), start);
        mixer.push(2, &block(0.5), start);
        assert!(mixer.take(start).is_some());

        // Only the second goes on.
        let mut heard = 0;
        for turn in 1..=10 {
            let now = start + BLOCK * turn;
            mixer.push(2, &block(0.5), now);
            if let Some((samples, _)) = mixer.take(now) {
                assert!(now >= start + LATE);
                assert!(samples.iter().all(|sample| *sample == 0.5));
                heard += samples.len();
            }
        }
        assert_eq!(heard, APART * 10, "nothing is lost while waiting");
    }

    // Fails if each short pause of one leaves the other further behind: a
    // plugin's sound would drift away from its picture.
    #[test]
    fn pauses_do_not_add_up_to_a_delay() {
        let mut mixer = Mixer::default();
        let start = Instant::now();
        let mut out = 0;
        for turn in 0..1_000 {
            let now = start + BLOCK * turn;
            mixer.push(2, &block(0.5), now);
            // Two blocks on, two off.
            if turn % 4 < 2 {
                mixer.push(1, &block(0.25), now);
            }
            while let Some((samples, _)) = mixer.take(now) {
                out += samples.len();
            }
        }

        let behind = APART * 1_000 - out;
        assert!(behind <= APART * 4, "{behind} samples still wait");
    }

    // Fails if a recording that brings less than real time is always waited
    // for: the other's queue would grow for as long as the share runs.
    #[test]
    fn a_recording_slower_than_time_does_not_hold_the_other_back() {
        let mut mixer = Mixer::default();
        let start = Instant::now();
        let mut out = 0;
        for turn in 0..1_000 {
            let now = start + BLOCK * turn;
            mixer.push(1, &block(0.25), now);
            mixer.push(2, &block(0.5)[..APART / 2], now);
            while let Some((samples, _)) = mixer.take(now) {
                out += samples.len();
            }
        }

        assert!(APART * 1_000 - out <= MOST);
    }

    // Fails if what goes out is stamped later than it was captured: the
    // sound would play late against the video.
    #[test]
    fn what_goes_out_says_when_it_was_captured() {
        let mut mixer = Mixer::default();
        let start = Instant::now();
        mixer.push(1, &block(0.25), start);
        mixer.push(2, &block(0.5), start);
        mixer.take(start);
        for turn in 1..=4 {
            mixer.push(2, &block(0.5), start + BLOCK * turn);
        }

        let (samples, captured) = mixer.take(start + LATE).expect("not waited for any more");

        assert_eq!(samples.len(), APART * 4);
        assert_eq!(captured, start + BLOCK);
    }

    // Fails if loud sounds add up past what 16 bits hold: the encoder would
    // get samples it distorts.
    #[test]
    fn loud_sounds_stay_within_full_scale() {
        let mut mixer = Mixer::default();
        let now = Instant::now();
        mixer.push(1, &block(0.9), now);
        mixer.push(2, &block(0.9), now);

        let (samples, _) = mixer.take(now).unwrap();

        assert!(samples.iter().all(|sample| *sample == 1.0));
    }
}
