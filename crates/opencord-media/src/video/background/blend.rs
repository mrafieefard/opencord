//! Lays the person over another background: stretching masks and small
//! planes to the camera's size, blurring the room, and mixing the two.

use crate::video::codec::CodecError;
use crate::video::codec::scale::Scaler;
use crate::video::picture::{Picture, PixelFormat};

/// The blurred room's width; its height follows the camera's shape. A blur
/// this strong has nothing finer to show.
const SMALL_WIDTH: u32 = 160;
/// Each of the blur's passes, in points of the small picture's luma.
const BLUR_RADIUS: usize = 4;
const BLUR_PASSES: usize = 3;
/// How much the person counts in the blurred room, so that there is a
/// colour to show where nothing else is near.
const LEAST_WEIGHT: f32 = 0.002;

/// The mask's values the edge runs between: below the first is all room,
/// above the second all person. High, as the network is nearly certain of
/// people (254 in a test clip) and only half sure of a busy wall behind
/// them (90 to 190), and so that the edge cuts into the person rather than
/// showing a rim of the room.
const EDGE: (u16, u16) = (150, 235);

/// The blurred room at a small size; blue and red apart, at half the size
/// of the luma.
pub(super) struct Small {
    luma: Vec<u8>,
    blue: Vec<u8>,
    red: Vec<u8>,
    size: (usize, usize),
}

#[derive(Default)]
pub(super) struct Blurrer {
    spare: Vec<f32>,
}

impl Blurrer {
    /// The room behind the person, blurred. The person is left out of it,
    /// or their colours would glow around them.
    pub fn blur(
        &mut self,
        scaler: &mut Scaler,
        picture: &Picture,
        mask: Option<&[f32]>,
        mask_size: (usize, usize),
    ) -> Result<Small, CodecError> {
        let width = SMALL_WIDTH.min(picture.width) & !1;
        let scaled = u64::from(picture.height) * u64::from(width) / u64::from(picture.width.max(1));
        let height = ((scaled as u32) & !1).max(2);
        let small = scaler.picture(picture, width, height, PixelFormat::Nv12)?;
        let size = (width as usize, height as usize);
        let half = (size.0 / 2, size.1 / 2);
        let (luma, chroma) = small.data.split_at(size.0 * size.1);
        let pairs = chroma.as_chunks::<2>().0;
        let blue: Vec<u8> = pairs.iter().map(|pair| pair[0]).collect();
        let red: Vec<u8> = pairs.iter().map(|pair| pair[1]).collect();
        let whole_room = room(mask, mask_size, size);
        let half_room = room(mask, mask_size, half);
        let radius = BLUR_RADIUS;
        Ok(Small {
            luma: self.weighted(luma, &whole_room, size, radius),
            blue: self.weighted(&blue, &half_room, half, radius / 2),
            red: self.weighted(&red, &half_room, half, radius / 2),
            size,
        })
    }

    /// `plane` blurred, each point counting as `weights` says.
    fn weighted(
        &mut self,
        plane: &[u8],
        weights: &[f32],
        size: (usize, usize),
        radius: usize,
    ) -> Vec<u8> {
        let mut values: Vec<f32> = plane
            .iter()
            .zip(weights)
            .map(|(&value, weight)| f32::from(value) * weight)
            .collect();
        let mut weights = weights.to_vec();
        for _ in 0..BLUR_PASSES {
            box_blur(&mut values, &mut self.spare, size, radius);
            box_blur(&mut weights, &mut self.spare, size, radius);
        }
        values
            .iter()
            .zip(&weights)
            .map(|(value, weight)| (value / weight.max(f32::MIN_POSITIVE)).round() as u8)
            .collect()
    }
}

/// How much of each point of a `size` picture is the room.
fn room(mask: Option<&[f32]>, mask_size: (usize, usize), size: (usize, usize)) -> Vec<f32> {
    let Some(mask) = mask else {
        return vec![1.0; size.0 * size.1];
    };
    let (columns, rows) = (axis(mask_size.0, size.0), axis(mask_size.1, size.1));
    let mut room = Vec::with_capacity(size.0 * size.1);
    for &(top, bottom, down) in &rows {
        let (top, bottom) = (&mask[top * mask_size.0..], &mask[bottom * mask_size.0..]);
        let down = f32::from(down) / 256.0;
        for &(left, right, across) in &columns {
            let across = f32::from(across) / 256.0;
            let upper = top[left] + (top[right] - top[left]) * across;
            let lower = bottom[left] + (bottom[right] - bottom[left]) * across;
            let person = upper + (lower - upper) * down;
            room.push((1.0 - person).max(LEAST_WEIGHT));
        }
    }
    room
}

/// One pass of a box blur along rows, then along columns; past the edges
/// the edge repeats.
fn box_blur(
    values: &mut [f32],
    spare: &mut Vec<f32>,
    (width, height): (usize, usize),
    radius: usize,
) {
    let share = 1.0 / (2 * radius + 1) as f32;
    spare.clear();
    spare.resize(values.len(), 0.0);
    for (row, out) in values
        .chunks_exact(width)
        .zip(spare.chunks_exact_mut(width))
    {
        for (x, out) in out.iter_mut().enumerate() {
            let sum: f32 = (0..=2 * radius)
                .map(|step| row[(x + step).saturating_sub(radius).min(width - 1)])
                .sum();
            *out = sum * share;
        }
    }
    values.fill(0.0);
    for (y, out) in values.chunks_exact_mut(width).enumerate() {
        for step in 0..=2 * radius {
            let from = (y + step).saturating_sub(radius).min(height - 1);
            for (out, value) in out.iter_mut().zip(&spare[from * width..]) {
                *out += value * share;
            }
        }
    }
}

/// For each of `to` points, the two of `from` it lies between and how far
/// towards the second, of 256.
fn axis(from: usize, to: usize) -> Vec<(usize, usize, u16)> {
    let step = from as f32 / to as f32;
    (0..to)
        .map(|index| {
            let at = ((index as f32 + 0.5) * step - 0.5).clamp(0.0, (from - 1) as f32);
            let first = at as usize;
            (
                first,
                (first + 1).min(from - 1),
                ((at - first as f32) * 256.0) as u16,
            )
        })
        .collect()
}

/// A plane stretched to another size, smoothly; `out` keeps its memory.
fn stretch(plane: &[u8], from: (usize, usize), to: (usize, usize), out: &mut Vec<u8>) {
    let columns = axis(from.0, to.0);
    let across = |row: usize, line: &mut Vec<u16>| {
        let row = &plane[row * from.0..(row + 1) * from.0];
        line.clear();
        line.extend(columns.iter().map(|&(left, right, across)| {
            u16::from(row[left]) * (256 - across) + u16::from(row[right]) * across
        }));
    };
    let (mut upper, mut lower) = (Vec::new(), Vec::new());
    let mut held = (usize::MAX, usize::MAX);
    out.resize(to.0 * to.1, 0);
    for ((top, bottom, down), line) in axis(from.1, to.1)
        .into_iter()
        .zip(out.chunks_exact_mut(to.0))
    {
        if held != (top, bottom) {
            if held.1 == top {
                std::mem::swap(&mut upper, &mut lower);
            } else {
                across(top, &mut upper);
            }
            across(bottom, &mut lower);
            held = (top, bottom);
        }
        let down = u32::from(down);
        for ((value, &a), &b) in line.iter_mut().zip(&upper).zip(&lower) {
            *value = ((u32::from(a) * (256 - down) + u32::from(b) * down) >> 16) as u8;
        }
    }
}

/// How much of each point of the camera's picture is the person, and the
/// memory the mixing reuses.
#[derive(Default)]
pub(super) struct Layers {
    person: Vec<u8>,
    half_person: Vec<u8>,
    small_mask: Vec<u8>,
    luma: Vec<u8>,
    blue: Vec<u8>,
    red: Vec<u8>,
}

impl Layers {
    pub fn set_person(&mut self, mask: &[f32], mask_size: (usize, usize), size: (u32, u32)) {
        let (width, height) = (size.0 as usize, size.1 as usize);
        self.small_mask.clear();
        self.small_mask
            .extend(mask.iter().map(|value| (value * 255.0).round() as u8));
        for (to, out) in [
            ((width, height), &mut self.person),
            ((width / 2, height / 2), &mut self.half_person),
        ] {
            stretch(&self.small_mask, mask_size, to, out);
            for value in out.iter_mut() {
                let above = u16::from(*value).saturating_sub(EDGE.0);
                *value = (above.min(EDGE.1 - EDGE.0) * 255 / (EDGE.1 - EDGE.0)) as u8;
            }
        }
    }

    /// Nobody was found: the background covers everything.
    pub fn set_nobody(&mut self, size: (u32, u32)) {
        let points = size.0 as usize * size.1 as usize;
        for (out, length) in [
            (&mut self.person, points),
            (&mut self.half_person, points / 4),
        ] {
            out.clear();
            out.resize(length, 0);
        }
    }

    /// The person of `picture` over `behind`, both NV12 of one size.
    pub fn over(&self, picture: &mut Picture, behind: &Picture) {
        let points = self.person.len();
        let (luma, chroma) = picture.data.split_at_mut(points);
        let (behind_luma, behind_chroma) = behind.data.split_at(points);
        mix(luma, behind_luma, &self.person);
        for ((pair, behind), &person) in chroma
            .as_chunks_mut::<2>()
            .0
            .iter_mut()
            .zip(behind_chroma.as_chunks::<2>().0)
            .zip(&self.half_person)
        {
            *pair = [
                mixed(pair[0], behind[0], person),
                mixed(pair[1], behind[1], person),
            ];
        }
    }

    /// The person of `picture` over a small background, stretched.
    pub fn over_small(&mut self, picture: &mut Picture, small: &Small) {
        let size = (picture.width as usize, picture.height as usize);
        let half = (size.0 / 2, size.1 / 2);
        let small_half = (small.size.0 / 2, small.size.1 / 2);
        stretch(&small.luma, small.size, size, &mut self.luma);
        stretch(&small.blue, small_half, half, &mut self.blue);
        stretch(&small.red, small_half, half, &mut self.red);
        let (luma, chroma) = picture.data.split_at_mut(size.0 * size.1);
        mix(luma, &self.luma, &self.person);
        for (((pair, &blue), &red), &person) in chroma
            .as_chunks_mut::<2>()
            .0
            .iter_mut()
            .zip(&self.blue)
            .zip(&self.red)
            .zip(&self.half_person)
        {
            *pair = [mixed(pair[0], blue, person), mixed(pair[1], red, person)];
        }
    }
}

fn mix(front: &mut [u8], behind: &[u8], person: &[u8]) {
    for ((front, &behind), &person) in front.iter_mut().zip(behind).zip(person) {
        *front = mixed(*front, behind, person);
    }
}

/// `person` of 255 parts `front`, the rest `behind`.
fn mixed(front: u8, behind: u8, person: u8) -> u8 {
    let person = u16::from(person);
    ((u16::from(front) * person + u16::from(behind) * (255 - person) + 127) / 255) as u8
}

#[cfg(test)]
mod tests {
    use std::time::Instant;

    use super::*;

    #[test]
    fn mixing_keeps_either_side_whole() {
        for value in [0, 16, 128, 235, 255] {
            assert_eq!(mixed(value, 77, 255), value);
            assert_eq!(mixed(77, value, 0), value);
        }
    }

    #[test]
    fn a_stretched_plane_keeps_its_values_and_runs_smoothly() {
        let mut flat = Vec::new();
        stretch(&[200; 12], (4, 3), (17, 9), &mut flat);
        assert!(flat.iter().all(|&value| value == 200), "{flat:?}");

        let mut ramp = Vec::new();
        stretch(&[0, 100, 200], (3, 1), (30, 4), &mut ramp);

        assert_eq!(ramp.len(), 120);
        assert!(ramp[..30].is_sorted(), "{:?}", &ramp[..30]);
        assert_eq!((ramp[0], ramp[29]), (0, 200));
        assert_eq!(ramp[..30], ramp[90..]);
    }

    /// The left half is the person, white; the right half the room, black.
    #[test]
    fn the_person_does_not_glow_into_the_blurred_room() {
        crate::video::codec::needs_codec!();
        let mut picture = Picture::black(PixelFormat::Nv12, 320, 180, Instant::now());
        for row in picture.data[..320 * 180].as_chunks_mut::<320>().0 {
            row[..160].fill(235);
        }
        let mask: Vec<f32> = (0..32 * 18).map(|at| f32::from(at % 32 < 16)).collect();
        let mut blurrer = Blurrer::default();
        let mut scaler = Scaler::new();

        let without = blurrer.blur(&mut scaler, &picture, None, (32, 18)).unwrap();
        let with = blurrer
            .blur(&mut scaler, &picture, Some(&mask), (32, 18))
            .unwrap();

        // Just right of the edge, in the small picture's middle row.
        let at = with.size.0 * (with.size.1 / 2) + with.size.0 / 2 + 4;
        assert!(without.luma[at] > 50, "{}", without.luma[at]);
        assert!(with.luma[at] < 30, "{}", with.luma[at]);
    }

    /// Stripes a point wide, looked at away from the sides, where the edge
    /// repeats.
    #[test]
    fn a_blurred_plane_keeps_its_mean_and_loses_its_detail() {
        let mut values: Vec<f32> = (0..64 * 32).map(|at| f32::from(at % 2 == 0)).collect();

        for _ in 0..BLUR_PASSES {
            box_blur(&mut values, &mut Vec::new(), (64, 32), BLUR_RADIUS);
        }

        let side = BLUR_PASSES * BLUR_RADIUS;
        let furthest = values
            .as_chunks::<64>()
            .0
            .iter()
            .flat_map(|row| &row[side..64 - side])
            .map(|value| (value - 0.5).abs())
            .fold(0.0, f32::max);
        assert!(furthest < 0.01, "{furthest}");
    }
}
