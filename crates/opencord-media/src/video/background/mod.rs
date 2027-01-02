//! What stands behind the person in the camera's picture: the room, the
//! room blurred, or a picture. A small network finds the person
//! ([`person`]); everything else is replaced before the preview and the
//! encoders see the frame.
//!
//! **The room never shows while it should be hidden.** Whatever fails (the
//! network, a conversion), the frame is hidden whole: blurred all over,
//! the chosen picture alone, or black.

mod blend;
mod person;
mod picture;

use std::sync::{Arc, Mutex, PoisonError};

use self::blend::{Blurrer, Layers};
use self::person::{MASK, Person};
pub use self::picture::{Backdrop, BackdropError};
use crate::video::codec::CodecError;
use crate::video::codec::scale::Scaler;
use crate::video::picture::{Picture, PixelFormat};

/// The network runs on every this many frames; those between reuse its
/// mask. At 30 fps the mask is then at most 33 ms old, for half the cost.
const MASK_EVERY: u32 = 2;

#[derive(Debug, Clone, Default)]
pub enum Background {
    /// The room as it is.
    #[default]
    None,
    Blur,
    Picture(Arc<Backdrop>),
}

/// The background in use, shared by whoever sets it and every camera's
/// sender: one that starts later, or is sending already, follows it from
/// its next frame.
#[derive(Debug, Clone, Default)]
pub struct SharedBackground(Arc<Mutex<Background>>);

impl SharedBackground {
    pub fn set(&self, background: Background) {
        *self.0.lock().unwrap_or_else(PoisonError::into_inner) = background;
    }

    pub fn get(&self) -> Background {
        self.0
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()
    }
}

/// Replaces the background of one camera's frames, one after another.
#[derive(Default)]
pub struct Replacer {
    scaler: Scaler,
    person: Person,
    blurrer: Blurrer,
    layers: Layers,
    /// The chosen picture at the camera's size.
    fitted: Option<(Arc<Backdrop>, Picture)>,
    /// Frames since the background was turned on or the size changed.
    frames: u32,
    size: (u32, u32),
    /// The last frame had no mask, and the log says so already.
    failing: bool,
}

impl Replacer {
    pub fn new() -> Self {
        Self::default()
    }

    /// `picture` with its background replaced; as it is for
    /// [`Background::None`].
    pub fn apply(&mut self, background: &Background, picture: Picture) -> Picture {
        if matches!(background, Background::None) {
            if self.frames > 0 {
                // The fitted picture and the buffers are megabytes.
                *self = Self::default();
            }
            return picture;
        }
        let (width, height, captured) = (picture.width, picture.height, picture.captured);
        match self.replace(background, picture) {
            Ok(replaced) => replaced,
            Err(error) => {
                self.failed(&error);
                Picture::black(PixelFormat::Nv12, width, height, captured)
            }
        }
    }

    fn replace(
        &mut self,
        background: &Background,
        picture: Picture,
    ) -> Result<Picture, CodecError> {
        let size = (picture.width, picture.height);
        let mut picture = match picture.format {
            PixelFormat::Nv12 => picture,
            PixelFormat::I420 => {
                self.scaler
                    .picture(&picture, size.0, size.1, PixelFormat::Nv12)?
            }
        };
        if self.size != size {
            self.size = size;
            self.frames = 0;
        }
        let found = self.find_person(&picture);
        if found {
            self.layers.set_person(self.person.mask(), MASK, size);
        } else {
            self.layers.set_nobody(size);
        }
        match background {
            Background::None => {}
            Background::Blur => {
                let mask = found.then(|| self.person.mask());
                let small = self.blurrer.blur(&mut self.scaler, &picture, mask, MASK)?;
                self.layers.over_small(&mut picture, &small);
            }
            Background::Picture(backdrop) => {
                let fitted = match &self.fitted {
                    Some((of, fitted))
                        if Arc::ptr_eq(of, backdrop) && (fitted.width, fitted.height) == size =>
                    {
                        fitted
                    }
                    _ => {
                        let fitted = backdrop
                            .fitted(size.0, size.1)
                            .ok_or(CodecError::WrongPicture)?;
                        &self.fitted.insert((Arc::clone(backdrop), fitted)).1
                    }
                };
                self.layers.over(&mut picture, fitted);
            }
        }
        Ok(picture)
    }

    /// Updates the mask where it is due; false when there is none to use.
    fn find_person(&mut self, picture: &Picture) -> bool {
        let first = self.frames == 0;
        let due = first || self.failing || self.frames.is_multiple_of(MASK_EVERY);
        self.frames = self.frames.wrapping_add(1).max(1);
        if !due {
            return true;
        }
        match self.person.find(&mut self.scaler, picture, first) {
            Ok(()) => {
                self.failing = false;
                true
            }
            Err(error) => {
                self.failed(&error);
                false
            }
        }
    }

    fn failed(&mut self, error: &dyn std::fmt::Display) {
        if !self.failing {
            tracing::warn!(%error, "the camera's background could not be replaced; hiding all of it");
        }
        self.failing = true;
    }

    /// A replacer whose network always fails.
    #[cfg(test)]
    pub(crate) fn broken() -> Self {
        Self {
            person: Person::broken(),
            ..Self::default()
        }
    }
}

#[cfg(test)]
mod tests;
