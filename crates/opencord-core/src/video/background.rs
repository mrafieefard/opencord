//! What stands behind the person in this device's camera: the choice every
//! call's camera follows, and the copy of the picture the user chose.
//! Finding the person and mixing is opencord-media's `video::background`.

use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

use opencord_media::video::background::{Backdrop, Background, SharedBackground};
use sha2::{Digest, Sha256};

use super::{Video, lock};
use crate::api::types::{CameraBackground, CoreError};

/// Where the picture is kept, in the data directory.
const DIR: &str = "camera";
const PREFIX: &str = "background-";

/// The background in use, and which change set it: a picture that took
/// long to open doesn't replace what was chosen after it.
#[derive(Default)]
pub(super) struct Choice {
    shared: SharedBackground,
    changes: Mutex<u64>,
}

impl Choice {
    pub fn shared(&self) -> SharedBackground {
        self.shared.clone()
    }

    /// A new choice, shown as `now` until it is known better; its number.
    fn begin(&self, now: impl FnOnce(Background) -> Background) -> u64 {
        let mut changes = lock(&self.changes);
        *changes += 1;
        self.shared.set(now(self.shared.get()));
        *changes
    }

    /// Change `number` turned out to be `background`, unless another
    /// followed it.
    fn finish(&self, number: u64, background: Background) {
        let changes = lock(&self.changes);
        if *changes == number {
            self.shared.set(background);
        }
    }
}

impl Video {
    /// What stands behind the person from the next frame on, in any call's
    /// camera. While a picture opens, and when it can't be, the room is
    /// blurred (or stays behind the last picture): it never shows.
    pub async fn set_background(&self, background: CameraBackground) -> Result<(), CoreError> {
        let path = match background {
            CameraBackground::None => {
                self.background.begin(|_| Background::None);
                return Ok(());
            }
            CameraBackground::Blur => {
                self.background.begin(|_| Background::Blur);
                return Ok(());
            }
            CameraBackground::Picture { path } => path,
        };
        let number = self.background.begin(|last| match last {
            Background::None => Background::Blur,
            hidden => hidden,
        });
        let opened = self
            .runtime
            .spawn_blocking(move || Backdrop::open(Path::new(&path)))
            .await
            .map_err(invalid)
            .and_then(|opened| opened.map_err(invalid));
        match opened {
            Ok(backdrop) => {
                let picture = Background::Picture(Arc::new(backdrop));
                self.background.finish(number, picture);
                Ok(())
            }
            Err(error) => {
                tracing::warn!(%error, "the camera's background picture did not open");
                self.background.finish(number, Background::Blur);
                Err(error)
            }
        }
    }
}

/// Keeps a copy of the picture at `source` in `data_dir`, no larger than a
/// camera needs, in place of the last one; its path. A picture that can't
/// be opened leaves the last one.
pub(crate) fn keep(data_dir: &Path, source: &Path) -> Result<String, CoreError> {
    let file = Backdrop::open(source)
        .and_then(|backdrop| backdrop.to_jpeg())
        .map_err(invalid)?;
    let dir = data_dir.join(DIR);
    fs::create_dir_all(&dir).map_err(storage)?;
    // Named by what is in it, so the app never shows the last one's image
    // from its cache.
    let name: String = Sha256::digest(&file)[..8]
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect();
    let path = dir.join(format!("{PREFIX}{name}.jpg"));
    let partial = path.with_extension("jpg.partial");
    fs::write(&partial, &file).map_err(storage)?;
    fs::rename(&partial, &path).map_err(storage)?;
    forget_others(&dir, &path);
    Ok(path.to_string_lossy().into_owned())
}

/// Removes the pictures kept before `kept`. One that stays is only some
/// disk space, so a failure is logged and no more.
fn forget_others(dir: &Path, kept: &Path) {
    let entries = match fs::read_dir(dir) {
        Ok(entries) => entries,
        Err(error) => {
            tracing::warn!(%error, "old camera backgrounds could not be listed");
            return;
        }
    };
    let old: Vec<PathBuf> = entries
        .filter_map(Result::ok)
        .filter(|entry| entry.file_name().to_string_lossy().starts_with(PREFIX))
        .map(|entry| entry.path())
        .filter(|path| path != kept)
        .collect();
    for path in old {
        if let Err(error) = fs::remove_file(&path) {
            tracing::warn!(%error, "an old camera background could not be removed");
        }
    }
}

fn storage(error: impl std::fmt::Display) -> CoreError {
    CoreError::Storage {
        message: error.to_string(),
    }
}

fn invalid(error: impl std::fmt::Display) -> CoreError {
    CoreError::InvalidInput {
        message: error.to_string(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn picture(dir: &Path, name: &str, colour: [u8; 3]) -> PathBuf {
        let path = dir.join(name);
        image::RgbImage::from_pixel(64, 36, image::Rgb(colour))
            .save(&path)
            .unwrap();
        path
    }

    #[test]
    fn a_kept_picture_replaces_the_last_one_and_no_longer_needs_its_source() {
        let data = tempfile::tempdir().unwrap();
        let chosen = tempfile::tempdir().unwrap();
        let red = picture(chosen.path(), "red.png", [200, 0, 0]);
        let blue = picture(chosen.path(), "blue.png", [0, 0, 200]);

        let first = keep(data.path(), &red).unwrap();
        let second = keep(data.path(), &blue).unwrap();
        drop(chosen);

        assert_ne!(first, second);
        assert!(!Path::new(&first).exists());
        assert!(Backdrop::open(Path::new(&second)).is_ok());
        assert_eq!(fs::read_dir(data.path().join(DIR)).unwrap().count(), 1);
    }

    #[test]
    fn what_is_not_a_picture_leaves_the_last_one() {
        let data = tempfile::tempdir().unwrap();
        let chosen = tempfile::tempdir().unwrap();
        let kept = keep(data.path(), &picture(chosen.path(), "red.png", [200, 0, 0])).unwrap();
        let text = chosen.path().join("notes.png");
        fs::write(&text, "not a picture").unwrap();

        let refused = keep(data.path(), &text);

        assert!(
            matches!(refused, Err(CoreError::InvalidInput { .. })),
            "{refused:?}"
        );
        assert!(Path::new(&kept).exists());
    }

    #[test]
    fn a_picture_that_opens_late_does_not_replace_a_later_choice() {
        let choice = Choice::default();

        let picture = choice.begin(|_| Background::Blur);
        choice.begin(|_| Background::None);
        choice.finish(picture, Background::Blur);

        assert!(matches!(choice.shared().get(), Background::None));
    }
}
