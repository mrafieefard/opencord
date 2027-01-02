//! Pictures to stand behind the person: read from a file the user chose,
//! kept as a copy no larger than a camera needs.

use std::io::Cursor;
use std::path::Path;
use std::time::Instant;

use image::imageops::FilterType;
use image::{DynamicImage, ImageDecoder, ImageReader, Limits, RgbImage, Rgba, RgbaImage};

use crate::video::codec::convert;
use crate::video::picture::{Picture, PixelFormat};

/// The most a camera sends (plan §8); larger pictures are shrunk to cover it.
const COVER: (u32, u32) = (1280, 720);
/// The largest file read.
const MAX_FILE: u64 = 64 * 1024 * 1024;
/// The largest side and the most memory a picture may take to read: a
/// 48-megapixel photo fits.
const MAX_SIDE: u32 = 16_384;
const MAX_MEMORY: u64 = 512 * 1024 * 1024;
const JPEG_QUALITY: u8 = 90;

#[derive(Debug, thiserror::Error)]
pub enum BackdropError {
    #[error("the picture could not be read: {0}")]
    File(#[from] std::io::Error),
    #[error("the picture could not be opened: {0}")]
    Picture(#[from] image::ImageError),
    #[error("the picture is larger than {} MB", MAX_FILE / 1024 / 1024)]
    TooLarge,
}

/// A picture to stand behind the person.
pub struct Backdrop(RgbImage);

impl std::fmt::Debug for Backdrop {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_tuple("Backdrop")
            .field(&self.0.dimensions())
            .finish()
    }
}

impl Backdrop {
    /// Reads a picture, upright and no larger than it needs to be. Slow for
    /// a large photo: not for the UI's thread.
    pub fn open(path: &Path) -> Result<Self, BackdropError> {
        if std::fs::metadata(path)?.len() > MAX_FILE {
            return Err(BackdropError::TooLarge);
        }
        Self::read(&std::fs::read(path)?)
    }

    pub fn read(file: &[u8]) -> Result<Self, BackdropError> {
        let mut reader = ImageReader::new(Cursor::new(file)).with_guessed_format()?;
        let mut limits = Limits::default();
        limits.max_image_width = Some(MAX_SIDE);
        limits.max_image_height = Some(MAX_SIDE);
        limits.max_alloc = Some(MAX_MEMORY);
        reader.limits(limits);
        let mut decoder = reader.into_decoder()?;
        // Phones store photos turned, with a note saying how.
        let orientation = decoder.orientation()?;
        let mut picture = DynamicImage::from_decoder(decoder)?;
        picture.apply_orientation(orientation);
        let (width, height) = (picture.width(), picture.height());
        let scale =
            (f64::from(COVER.0) / f64::from(width)).max(f64::from(COVER.1) / f64::from(height));
        if scale < 1.0 {
            let shrunk = |side: u32| (f64::from(side) * scale).ceil() as u32;
            picture = picture.resize_exact(shrunk(width), shrunk(height), FilterType::Triangle);
        }
        Ok(Self(opaque(picture)))
    }

    /// The picture as a JPEG file, to keep.
    pub fn to_jpeg(&self) -> Result<Vec<u8>, BackdropError> {
        let mut file = Vec::new();
        image::codecs::jpeg::JpegEncoder::new_with_quality(&mut file, JPEG_QUALITY)
            .encode_image(&self.0)?;
        Ok(file)
    }

    /// The middle of the picture filling `width` × `height`; `None` unless
    /// both are even.
    pub(super) fn fitted(&self, width: u32, height: u32) -> Option<Picture> {
        let filled = DynamicImage::ImageRgb8(self.0.clone())
            .resize_to_fill(width, height, FilterType::Triangle)
            .into_rgba8();
        let data =
            convert::rgbx_to_nv12(&filled, width as usize * 4, width as usize, height as usize);
        Picture::from_data(PixelFormat::Nv12, width, height, data, Instant::now())
    }
}

/// See-through parts on black.
fn opaque(picture: DynamicImage) -> RgbImage {
    if !picture.color().has_alpha() {
        return picture.into_rgb8();
    }
    let mut under = RgbaImage::from_pixel(picture.width(), picture.height(), Rgba([0, 0, 0, 255]));
    image::imageops::overlay(&mut under, &picture.into_rgba8(), 0, 0);
    DynamicImage::ImageRgba8(under).into_rgb8()
}

#[cfg(test)]
mod tests {
    use image::{ImageFormat, Rgb};

    use super::*;

    fn png(picture: DynamicImage) -> Vec<u8> {
        let mut file = Cursor::new(Vec::new());
        picture.write_to(&mut file, ImageFormat::Png).unwrap();
        file.into_inner()
    }

    #[test]
    fn a_large_picture_shrinks_to_cover_a_camera_and_a_small_one_stays() {
        let large = png(RgbImage::new(4000, 3000).into());
        let small = png(RgbImage::new(300, 200).into());

        assert_eq!(Backdrop::read(&large).unwrap().0.dimensions(), (1280, 960));
        assert_eq!(Backdrop::read(&small).unwrap().0.dimensions(), (300, 200));
    }

    #[test]
    fn see_through_parts_are_black() {
        let clear = RgbaImage::from_pixel(8, 8, Rgba([250, 10, 200, 0]));

        let read = Backdrop::read(&png(clear.into())).unwrap();

        assert_eq!(read.0.get_pixel(4, 4), &Rgb([0, 0, 0]));
    }

    #[test]
    fn a_picture_fills_the_frame_from_its_middle() {
        // Red edges left and right of a white middle, twice as wide as the
        // frame.
        let wide = RgbImage::from_fn(400, 100, |x, _| {
            if (100..300).contains(&x) {
                Rgb([255, 255, 255])
            } else {
                Rgb([255, 0, 0])
            }
        });

        let fitted = Backdrop(wide).fitted(200, 100).unwrap();

        assert_eq!((fitted.width, fitted.height), (200, 100));
        assert!(fitted.y()[2..198].iter().all(|&luma| luma > 230));
    }

    #[test]
    fn what_is_kept_opens_again() {
        let kept = Backdrop(RgbImage::new(64, 48)).to_jpeg().unwrap();

        assert_eq!(Backdrop::read(&kept).unwrap().0.dimensions(), (64, 48));
    }

    #[test]
    fn what_is_not_a_picture_is_refused() {
        assert!(matches!(
            Backdrop::read(b"not a picture"),
            Err(BackdropError::Picture(_))
        ));
        assert!(matches!(
            Backdrop::open(Path::new("/no/such/picture.png")),
            Err(BackdropError::File(_))
        ));
    }
}
