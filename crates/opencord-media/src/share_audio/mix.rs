//! Adds recordings of one machine's sound into one stream. Windows can't
//! leave Opencord out of a whole screen's sound and keep its plugin pages
//! in, so the pages are recorded on their own and added here.
//!
//! The recordings run at one rate but hand their blocks over at moments of
//! their own, one may be read late, and one with nothing playing may hand
//! over nothing at all. So they are lined up by when they were captured:
//! blocks wait for the others only as long as [`LATE`], and a recording
//! that goes on without having been waited for finds its place again.

use std::collections::VecDeque;
use std::time::{Duration, Instant};

/// Interleaved stereo at 48 kHz, as every capture here.
const CHANNELS: usize = 2;
const RATE: usize = 48_000;
/// An input that brought nothing for this long is not waited for.
const LATE: Duration = Duration::from_millis(40);
/// Inputs that go on together may seem this far apart, since a block's time
/// is only known by when it was read; further, one has lost some sound.
const APART: Duration = Duration::from_millis(20);

fn time(samples: usize) -> Duration {
    Duration::from_nanos((samples / CHANNELS) as u64 * 1_000_000_000 / RATE as u64)
}

fn samples(time: Duration) -> usize {
    (time.as_nanos() * RATE as u128 / 1_000_000_000) as usize * CHANNELS
}

struct Input {
    id: u32,
    queued: VecDeque<f32>,
    /// When it was last read: its newest frame's time.
    read: Instant,
}

impl Input {
    /// When its next frame to go out was captured. Told anew by every read,
    /// so it can't drift from the clock the video goes by.
    fn first(&self) -> Instant {
        let queued = time(self.queued.len());
        self.read.checked_sub(queued).unwrap_or(self.read)
    }
}

/// The recordings going on now, lined up with each other.
#[derive(Default)]
pub struct Mixer {
    inputs: Vec<Input>,
}

impl Mixer {
    /// Takes what `id` has recorded since it was last read, up to `read`.
    pub fn push(&mut self, id: u32, recorded: &[f32], read: Instant) {
        let next = self
            .inputs
            .iter()
            .filter(|input| input.id != id)
            .map(Input::first)
            .min();
        let index = match self.inputs.iter().position(|input| input.id == id) {
            Some(index) => index,
            None => {
                self.inputs.push(Input {
                    id,
                    queued: VecDeque::new(),
                    read,
                });
                self.inputs.len() - 1
            }
        };
        let input = &mut self.inputs[index];
        input.queued.extend(recorded);
        input.read = read;
        let Some(next) = next else {
            return;
        };
        let first = input.first();
        let ahead = first.saturating_duration_since(next);
        let behind = next.saturating_duration_since(first);
        if ahead > APART {
            // It was silent, or lost some, while the others went on.
            for _ in 0..samples(ahead) {
                input.queued.push_front(0.0);
            }
        } else if behind > APART {
            // The others have gone out without this part of it.
            let gone = samples(behind).min(input.queued.len());
            input.queued.drain(..gone);
        }
    }

    /// What can go out at `now`, and when its first frame was captured.
    pub fn take(&mut self, now: Instant) -> Option<(Vec<f32>, Instant)> {
        let going = |input: &Input| now.saturating_duration_since(input.read) < LATE;
        let longest = self.inputs.iter().map(|input| input.queued.len()).max()?;
        // What everyone still going has; all there is when nobody is.
        let ready = self
            .inputs
            .iter()
            .filter(|input| going(input))
            .map(|input| input.queued.len())
            .min()
            .unwrap_or(longest);
        if ready == 0 {
            self.inputs
                .retain(|input| going(input) || !input.queued.is_empty());
            return None;
        }
        let captured = self
            .inputs
            .iter()
            .filter(|input| !input.queued.is_empty())
            .map(Input::first)
            .min()?;
        let mut mixed = vec![0.0f32; ready];
        self.inputs.retain_mut(|input| {
            let taken = ready.min(input.queued.len());
            for (sum, sample) in mixed.iter_mut().zip(input.queued.drain(..taken)) {
                *sum += sample;
            }
            going(input) || !input.queued.is_empty()
        });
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
    /// Samples in a [`BLOCK`].
    const SIZE: usize = RATE / 100 * CHANNELS;

    fn blocks(count: u32) -> usize {
        SIZE * count as usize
    }

    /// `count` blocks at one level.
    fn sound(level: f32, count: u32) -> Vec<f32> {
        vec![level; blocks(count)]
    }

    /// Everything that can go out at `now`, onto the end of `out`.
    fn drain(mixer: &mut Mixer, now: Instant, out: &mut Vec<f32>) {
        while let Some((samples, _)) = mixer.take(now) {
            out.extend(samples);
        }
    }

    /// How much of `out` holds a level, in blocks.
    fn at(out: &[f32], level: f32) -> f32 {
        out.iter().filter(|sample| **sample == level).count() as f32 / SIZE as f32
    }

    // Fails if a lone recording is held back: today's share, with no plugin
    // open, would get slower.
    #[test]
    fn a_recording_alone_goes_straight_through() {
        let mut mixer = Mixer::default();
        let now = Instant::now() + LATE;
        assert!(mixer.take(now).is_none());

        mixer.push(1, &sound(0.25, 1), now);

        assert_eq!(mixer.take(now), Some((sound(0.25, 1), now - BLOCK)));
        assert!(mixer.take(now).is_none());
    }

    // Fails if two recordings go out one after the other instead of added:
    // twice as much sound as time, and the share falls behind.
    #[test]
    fn two_recordings_are_added_not_strung_together() {
        let mut mixer = Mixer::default();
        let start = Instant::now() + LATE;
        let mut out = Vec::new();
        for turn in 0..100 {
            let now = start + BLOCK * turn;
            mixer.push(1, &sound(0.25, 1), now);
            drain(&mut mixer, now, &mut out);
            // The other's block comes half a block later.
            let later = now + BLOCK / 2;
            mixer.push(2, &sound(0.5, 1), later);
            drain(&mut mixer, later, &mut out);
        }

        assert!(out.len() <= blocks(101), "{} samples", out.len());
        assert!(out.len() >= blocks(98), "{} samples", out.len());
        // Past the start, before the second one was there.
        assert!(out[blocks(2)..].iter().all(|sample| *sample == 0.75));
    }

    // Fails if a silent app (Windows hands over nothing) holds the plugin's
    // sound back for good, or the other way round.
    #[test]
    fn one_that_stops_is_not_waited_for_longer_than_late() {
        let mut mixer = Mixer::default();
        let start = Instant::now() + LATE;
        mixer.push(1, &sound(0.25, 1), start);
        mixer.push(2, &sound(0.5, 1), start);
        assert!(mixer.take(start).is_some());

        // Only the second goes on.
        let mut heard = Vec::new();
        for turn in 1..=10 {
            let now = start + BLOCK * turn;
            mixer.push(2, &sound(0.5, 1), now);
            drain(&mut mixer, now, &mut heard);
            assert!(heard.is_empty() || now >= start + LATE);
        }
        assert_eq!(heard, sound(0.5, 10), "nothing is lost while waiting");
    }

    // Fails if each short pause of one leaves the other further behind: a
    // plugin's sound would drift away from its picture.
    #[test]
    fn pauses_do_not_add_up_to_a_delay() {
        let mut mixer = Mixer::default();
        let start = Instant::now() + LATE;
        let mut out = Vec::new();
        for turn in 0..1_000 {
            let now = start + BLOCK * turn;
            mixer.push(2, &sound(0.5, 1), now);
            // Six blocks on, six off.
            if turn % 12 < 6 {
                mixer.push(1, &sound(0.25, 1), now);
            }
            drain(&mut mixer, now, &mut out);
        }

        assert!(out.len() <= blocks(1_000));
        assert!(out.len() >= blocks(995), "{} samples", out.len());
        // Both at once exactly when both played.
        let both = at(&out, 0.75);
        assert!((490.0..=505.0).contains(&both), "{both} blocks of both");
        assert_eq!(at(&out, 0.25), 0.0, "never the first alone");
    }

    // Fails if a recording read late, its sound all there, is taken for one
    // that was silent: gaps in it, and more sound than time.
    #[test]
    fn a_recording_read_late_has_no_gaps() {
        for held in [1, 2, 3] {
            let mut mixer = Mixer::default();
            let start = Instant::now() + LATE;
            let mut out = Vec::new();
            let mut waiting = 0;
            for turn in 0..1_000 {
                let now = start + BLOCK * turn;
                mixer.push(1, &sound(0.25, 1), now);
                waiting += 1;
                // Once a second the other is read `held` blocks late.
                if turn % 100 < 100 - held {
                    mixer.push(2, &sound(0.5, waiting), now);
                    waiting = 0;
                }
                drain(&mut mixer, now, &mut out);
            }

            assert!(out.len() <= blocks(1_000), "held {held}");
            let both = at(&out, 0.75);
            assert!(both >= 990.0, "held {held}: {both} blocks of both");
        }
    }

    // As above, held longer than the others wait. Fails if the part that
    // missed its turn goes out later, or holds the others up.
    #[test]
    fn what_comes_too_late_is_left_out() {
        let mut mixer = Mixer::default();
        let start = Instant::now() + LATE;
        let mut out = Vec::new();
        let mut waiting = 0;
        for turn in 0..1_000 {
            let now = start + BLOCK * turn;
            mixer.push(1, &sound(0.25, 1), now);
            waiting += 1;
            if turn % 100 < 92 {
                mixer.push(2, &sound(0.5, waiting), now);
                waiting = 0;
            }
            drain(&mut mixer, now, &mut out);
        }

        assert!(out.len() <= blocks(1_000));
        assert!(out.len() >= blocks(995), "{} samples", out.len());
        assert_eq!(at(&out, 0.0), 0.0, "no gaps");
        assert_eq!(at(&out, 0.5), 0.0, "the late one never on its own");
        assert!(at(&out, 0.75) >= 900.0);
    }

    // Fails if the reader's own hiccups, after which one recording comes as
    // one piece and the other as several, put gaps in either.
    #[test]
    fn a_reader_held_up_leaves_no_gaps() {
        let mut mixer = Mixer::default();
        let start = Instant::now() + LATE;
        let mut out = Vec::new();
        let mut pieces = Vec::new();
        for turn in 0..1_000 {
            let now = start + BLOCK * turn;
            pieces.push(now);
            if turn % 100 >= 94 {
                continue;
            }
            mixer.push(1, &sound(0.25, pieces.len() as u32), now);
            for piece in pieces.drain(..) {
                mixer.push(2, &sound(0.5, 1), piece);
            }
            drain(&mut mixer, now, &mut out);
        }

        assert!(out.len() <= blocks(1_000));
        assert!(at(&out, 0.75) >= 990.0, "{} of both", at(&out, 0.75));
    }

    // Fails if sound one recording lost (its buffer ran over) leaves the
    // other late from then on.
    #[test]
    fn lost_sound_does_not_leave_the_other_behind() {
        let mut mixer = Mixer::default();
        let start = Instant::now() + LATE;
        let mut out = Vec::new();
        for turn in 0..1_000 {
            let now = start + BLOCK * turn;
            mixer.push(1, &sound(0.25, 1), now);
            // Three blocks are lost every second.
            if turn % 100 < 97 {
                mixer.push(2, &sound(0.5, 1), now);
            }
            drain(&mut mixer, now, &mut out);
        }

        assert!(out.len() <= blocks(1_000));
        assert!(out.len() >= blocks(995), "{} samples", out.len());
    }

    // Fails if a recording that brings less than real time is always waited
    // for: the other's queue would grow for as long as the share runs.
    #[test]
    fn a_recording_slower_than_time_does_not_hold_the_other_back() {
        let mut mixer = Mixer::default();
        let start = Instant::now() + LATE;
        let mut out = Vec::new();
        for turn in 0..1_000 {
            let now = start + BLOCK * turn;
            mixer.push(1, &sound(0.25, 1), now);
            mixer.push(2, &sound(0.5, 1)[..SIZE / 2], now);
            drain(&mut mixer, now, &mut out);
        }

        assert!(blocks(1_000) - out.len() <= blocks(5));
    }

    // Fails if the time told goes by the count of samples: the sound card's
    // clock isn't the computer's, and over a long share the sound would
    // leave the video behind.
    #[test]
    fn the_time_told_does_not_drift_with_the_sound_cards_clock() {
        let mut mixer = Mixer::default();
        let start = Instant::now() + LATE;
        // A card a thousandth slow: 200 ms behind by the end.
        let block = BLOCK + BLOCK / 1_000;
        let mut worst = Duration::ZERO;
        for turn in 0..20_000 {
            let now = start + block * turn;
            mixer.push(1, &sound(0.25, 1), now);
            // One lost block: the first has one waiting from here on.
            if turn != 1 {
                mixer.push(2, &sound(0.5, 1), now);
            }
            while let Some((_, captured)) = mixer.take(now) {
                worst = worst.max(now - captured);
            }
        }

        assert!(worst <= BLOCK * 3, "{worst:?} behind");
    }

    // Fails if what goes out is stamped later than it was captured: the
    // sound would play late against the video.
    #[test]
    fn what_goes_out_says_when_it_was_captured() {
        let mut mixer = Mixer::default();
        let start = Instant::now() + LATE;
        mixer.push(1, &sound(0.25, 1), start);
        mixer.push(2, &sound(0.5, 1), start);
        mixer.take(start);
        for turn in 1..=4 {
            mixer.push(2, &sound(0.5, 1), start + BLOCK * turn);
        }

        let (samples, captured) = mixer.take(start + LATE).expect("not waited for any more");

        assert_eq!(samples.len(), blocks(4));
        assert_eq!(captured, start);
    }

    // Fails if loud sounds add up past full scale: the encoder would get
    // samples it distorts.
    #[test]
    fn loud_sounds_stay_within_full_scale() {
        let mut mixer = Mixer::default();
        let now = Instant::now() + LATE;
        mixer.push(1, &sound(0.9, 1), now);
        mixer.push(2, &sound(0.9, 1), now);

        let (samples, _) = mixer.take(now).unwrap();

        assert!(samples.iter().all(|sample| *sample == 1.0));
    }
}
