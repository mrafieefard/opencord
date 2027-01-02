//! Finds the person in a camera's picture: MediaPipe's selfie segmentation
//! (landscape), run with tract. The model (Google, Apache-2.0) is the ONNX
//! export at huggingface.co/onnx-community/mediapipe_selfie_segmentation_landscape,
//! sha256 7a0adcfdb1715d3b0ff0f61486d8a181c33f4a208343a5abfccbc6540e872d24;
//! its licence is in `models/selfie_segmentation`.

use std::sync::{Arc, OnceLock};

use tract_onnx::prelude::*;

use crate::video::codec::CodecError;
use crate::video::codec::scale::Scaler;
use crate::video::picture::Picture;

/// The size of the network's input and of its mask. A camera of another
/// shape is stretched to it, as MediaPipe does.
pub(super) const MASK: (usize, usize) = (256, 144);

/// A region of the mask smaller than this part of the largest is not a
/// person but something on the wall; a second person is larger.
const SMALLEST_PERSON: f32 = 0.15;

/// How much of the last mask stays where the network is least sure.
const STEADY: f32 = 0.6;

const MODEL: &[u8] = include_bytes!(concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/models/selfie_segmentation/landscape.onnx"
));

#[derive(Debug, Clone, thiserror::Error)]
pub(super) enum PersonError {
    #[error("the person network failed: {0}")]
    Network(String),
    #[error("the frame did not convert for the person network: {0}")]
    Frame(String),
}

impl From<TractError> for PersonError {
    fn from(error: TractError) -> Self {
        Self::Network(format!("{error:#}"))
    }
}

impl From<CodecError> for PersonError {
    fn from(error: CodecError) -> Self {
        Self::Frame(error.to_string())
    }
}

/// Loaded once, by the first frame that needs it (some 60 ms).
fn network() -> Result<&'static Arc<TypedSimplePlan>, PersonError> {
    static NETWORK: OnceLock<Result<Arc<TypedSimplePlan>, PersonError>> = OnceLock::new();
    NETWORK
        .get_or_init(|| load().map_err(PersonError::from))
        .as_ref()
        .map_err(Clone::clone)
}

fn load() -> TractResult<Arc<TypedSimplePlan>> {
    let (width, height) = MASK;
    tract_onnx::onnx()
        // The file names its batch size; here it is always one.
        .with_ignore_output_shapes(true)
        .with_ignore_value_info(true)
        .model_for_read(&mut &*MODEL)?
        .with_input_fact(
            0,
            InferenceFact::dt_shape(f32::datum_type(), tvec!(1, 3, height, width)),
        )?
        .into_optimized()?
        .into_runnable()
}

/// The person's mask, steadied from one picture to the next.
#[derive(Default)]
pub(super) struct Person {
    /// What the network said, steadied.
    steady: Vec<f32>,
    /// How much of each point is the person, 0–1, rows of [`MASK`]:
    /// `steady` without its small regions.
    mask: Vec<f32>,
    #[cfg(test)]
    broken: bool,
}

impl Person {
    #[cfg(test)]
    pub fn broken() -> Self {
        Self {
            broken: true,
            ..Self::default()
        }
    }

    pub fn mask(&self) -> &[f32] {
        &self.mask
    }

    /// Finds the person in `picture`; `first`: the last mask is of
    /// something else.
    pub fn find(
        &mut self,
        scaler: &mut Scaler,
        picture: &Picture,
        first: bool,
    ) -> Result<(), PersonError> {
        #[cfg(test)]
        if self.broken {
            return Err(PersonError::Network("broken for a test".to_owned()));
        }
        let (width, height) = MASK;
        let rgba = scaler.rgba(picture, width as u32, height as u32)?;
        let pixels = rgba.as_chunks::<4>().0;
        if pixels.len() != width * height {
            return Err(PersonError::Frame("the wrong size".to_owned()));
        }
        let mut input = vec![0f32; width * height * 3];
        for (plane, values) in input.chunks_exact_mut(width * height).enumerate() {
            for (value, pixel) in values.iter_mut().zip(pixels) {
                *value = f32::from(pixel[plane]) / 255.0;
            }
        }
        let input = Tensor::from_shape(&[1, 3, height, width], &input)?;
        let output = network()?.run(tvec!(input.into()))?;
        let found = output[0].to_plain_array_view::<f32>()?;
        if found.len() != width * height {
            return Err(PersonError::Network("a mask of the wrong size".to_owned()));
        }
        if first || self.steady.len() != found.len() {
            self.steady = found.iter().copied().map(known).collect();
        } else {
            for (kept, &new) in self.steady.iter_mut().zip(found.iter()) {
                *kept = steadied(*kept, known(new));
            }
        }
        self.mask.clone_from(&self.steady);
        drop_small_regions(&mut self.mask, width);
        soften(&mut self.mask, width);
        Ok(())
    }
}

/// NaN counts as the room, which is hidden.
fn known(value: f32) -> f32 {
    if value.is_nan() {
        0.0
    } else {
        value.clamp(0.0, 1.0)
    }
}

/// `new`, leaning on `last` where the network is unsure (near one half):
/// edges stop flickering, and a clear change still shows at once.
fn steadied(last: f32, new: f32) -> f32 {
    let sure = (new - 0.5) * 2.0;
    let unsure = 1.0 - sure * sure;
    new + (last - new) * unsure * STEADY
}

/// Rounds off the steps of the mask's edge, which are five points of a
/// 720p picture wide: each point the mean of itself and those around it,
/// nearer ones counting more.
fn soften(mask: &mut [f32], width: usize) {
    let mean = |before: f32, at: f32, after: f32| (before + 2.0 * at + after) / 4.0;
    for row in mask.chunks_exact_mut(width) {
        let mut before = row[0];
        for column in 0..width {
            let at = row[column];
            let after = row.get(column + 1).copied().unwrap_or(at);
            row[column] = mean(before, at, after);
            before = at;
        }
    }
    let last = mask.len() - width;
    for column in 0..width {
        let mut before = mask[column];
        for index in (column..mask.len()).step_by(width) {
            let at = mask[index];
            let after = if index < last {
                mask[index + width]
            } else {
                at
            };
            mask[index] = mean(before, at, after);
            before = at;
        }
    }
}

/// Clears the regions of `mask` (rows of `width`) much smaller than its
/// largest: points more likely the person than not, side by side.
fn drop_small_regions(mask: &mut [f32], width: usize) {
    const LIKELY: f32 = 0.5;
    let mut seen = vec![false; mask.len()];
    let mut regions: Vec<Vec<usize>> = Vec::new();
    for start in 0..mask.len() {
        if seen[start] || mask[start] <= LIKELY {
            continue;
        }
        seen[start] = true;
        let mut region = vec![start];
        let mut next = 0;
        while let Some(&at) = region.get(next) {
            next += 1;
            let column = at % width;
            let beside = [
                (column > 0).then(|| at - 1),
                (column + 1 < width).then(|| at + 1),
                at.checked_sub(width),
                Some(at + width).filter(|&below| below < mask.len()),
            ];
            for other in beside.into_iter().flatten() {
                if !seen[other] && mask[other] > LIKELY {
                    seen[other] = true;
                    region.push(other);
                }
            }
        }
        regions.push(region);
    }
    let largest = regions.iter().map(Vec::len).max().unwrap_or(0);
    for region in regions {
        if (region.len() as f32) < largest as f32 * SMALLEST_PERSON {
            for at in region {
                mask[at] = 0.0;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_sure_change_shows_at_once_and_an_unsure_one_is_steadied() {
        assert_eq!(steadied(0.0, 1.0), 1.0);
        assert_eq!(steadied(1.0, 0.0), 0.0);

        let unsure = steadied(1.0, 0.5);

        assert!((unsure - 0.8).abs() < 1e-6, "{unsure}");
    }

    #[test]
    fn softening_spreads_an_edge_and_keeps_what_is_even() {
        let mut even = vec![1f32; 8 * 4];
        soften(&mut even, 8);
        assert!(even.iter().all(|&value| value == 1.0), "{even:?}");

        let mut edge: Vec<f32> = (0..8 * 4).map(|at| f32::from(at % 8 < 4)).collect();
        soften(&mut edge, 8);

        for row in edge.as_chunks::<8>().0 {
            assert_eq!(*row, [1.0, 1.0, 1.0, 0.75, 0.25, 0.0, 0.0, 0.0]);
        }
    }

    /// Two people and a face on a poster; the unsure rim of a person stays.
    #[test]
    fn a_second_person_stays_and_a_small_region_goes() {
        let mut mask = vec![0f32; 40 * 20];
        let mut fill = |columns: std::ops::Range<usize>, rows: std::ops::Range<usize>, value| {
            for row in rows {
                mask[row * 40..][columns.clone()].fill(value);
            }
        };
        fill(0..12, 5..20, 1.0);
        fill(12..13, 5..20, 0.4);
        fill(18..26, 8..20, 1.0);
        fill(34..37, 2..5, 0.9);

        drop_small_regions(&mut mask, 40);

        let at = |column: usize, row: usize| mask[row * 40 + column];
        assert_eq!((at(5, 10), at(12, 10), at(20, 10)), (1.0, 0.4, 1.0));
        assert_eq!(at(35, 3), 0.0);
    }

    #[test]
    fn what_the_network_cannot_say_is_the_room() {
        assert_eq!(known(f32::NAN), 0.0);
        assert_eq!(known(7.0), 1.0);
    }
}
