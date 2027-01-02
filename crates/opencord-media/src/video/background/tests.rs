use std::time::Instant;

use image::RgbImage;

use super::*;
use crate::video::pattern::scene;

const SIZE: (u32, u32) = (320, 180);

fn green() -> Background {
    let picture = RgbImage::from_pixel(64, 36, image::Rgb([0, 200, 0]));
    let file = {
        let mut file = std::io::Cursor::new(Vec::new());
        picture
            .write_to(&mut file, image::ImageFormat::Png)
            .unwrap();
        file.into_inner()
    };
    Background::Picture(Arc::new(Backdrop::read(&file).unwrap()))
}

fn frame(number: u64) -> Picture {
    scene(SIZE.0, SIZE.1, number, Instant::now())
}

/// A room full of detail: dark and bright squares of six points.
fn checks() -> Picture {
    let mut picture = Picture::black(PixelFormat::Nv12, SIZE.0, SIZE.1, Instant::now());
    let width = SIZE.0 as usize;
    for (y, row) in picture.data[..width * SIZE.1 as usize]
        .chunks_exact_mut(width)
        .enumerate()
    {
        for (x, value) in row.iter_mut().enumerate() {
            *value = if (x / 6 + y / 6) % 2 == 0 { 40 } else { 220 };
        }
    }
    picture
}

/// How much neighbouring points of the luma differ, on average.
fn detail(picture: &Picture) -> f64 {
    let luma = picture.y();
    let sum: u64 = luma
        .windows(2)
        .map(|pair| u64::from(pair[0].abs_diff(pair[1])))
        .sum();
    sum as f64 / luma.len() as f64
}

#[test]
fn with_no_background_the_frame_is_untouched() {
    let original = frame(3);

    let shown = Replacer::new().apply(&Background::None, original.clone());

    assert_eq!(shown.data, original.data);
}

/// Also proves the bundled network loads and runs on this system.
#[test]
fn a_room_with_nobody_in_it_is_hidden() {
    crate::video::codec::needs_codec!();
    let mut replacer = Replacer::new();
    let green = green();
    let expected = {
        let Background::Picture(backdrop) = &green else {
            unreachable!()
        };
        backdrop.fitted(SIZE.0, SIZE.1).unwrap()
    };

    for number in 0..4 {
        let original = frame(number);
        let captured = original.captured;

        let shown = replacer.apply(&green, original);

        let hidden = shown
            .y()
            .iter()
            .zip(expected.y())
            .filter(|(shown, expected)| shown.abs_diff(**expected) < 8)
            .count();
        assert!(
            hidden * 100 > shown.y().len() * 90,
            "frame {number}: {hidden} of {} points",
            shown.y().len()
        );
        assert_eq!((shown.width, shown.height), SIZE);
        assert_eq!(shown.captured, captured);
    }
    assert!(!replacer.failing);
}

/// The rule: what fails hides the room, it never shows it.
#[test]
fn when_the_person_cannot_be_found_nothing_of_the_room_shows() {
    crate::video::codec::needs_codec!();
    let green = green();

    let blurred = Replacer::broken().apply(&Background::Blur, checks());

    assert!(
        detail(&blurred) < detail(&checks()) / 20.0,
        "{} of {}",
        detail(&blurred),
        detail(&checks())
    );

    let mut replacer = Replacer::broken();
    let first = replacer.apply(&green, frame(1));
    let second = replacer.apply(&green, frame(20));

    assert_eq!(first.data, second.data, "the chosen picture alone");
    assert!(replacer.failing);
}

#[test]
fn a_change_of_size_or_background_is_followed() {
    crate::video::codec::needs_codec!();
    let mut replacer = Replacer::new();

    let _ = replacer.apply(&green(), frame(0));
    let squarer = replacer.apply(&green(), scene(160, 120, 1, Instant::now()));
    let blurred = replacer.apply(&Background::Blur, scene(160, 120, 2, Instant::now()));
    let original = frame(3);
    let plain = replacer.apply(&Background::None, original.clone());

    assert_eq!((squarer.width, squarer.height), (160, 120));
    assert_eq!((blurred.width, blurred.height), (160, 120));
    assert_eq!(plain.data, original.data);
}

#[test]
fn whoever_holds_the_setting_sees_it_change() {
    let setting = SharedBackground::default();
    let held = setting.clone();

    setting.set(Background::Blur);

    assert!(matches!(held.get(), Background::Blur));
}
