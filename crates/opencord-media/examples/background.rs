//! Puts something behind the person in a clip, to look at the edges and
//! see what it costs: 1280x720 NV12 frames in, the same out, and the time
//! per frame on stderr.
//!
//!   ffmpeg -i clip.mp4 -vf scale=1280:720,fps=30 -f rawvideo -pix_fmt nv12 - \
//!     | cargo run --release -p opencord-media --example background -- blur \
//!     | ffmpeg -f rawvideo -pix_fmt nv12 -s 1280x720 -r 30 -i - out.mp4
//!
//! The first argument is `blur` or a picture's path; `WIDTH HEIGHT` after
//! it say another size.

use std::io::{Read, Write};
use std::path::Path;
use std::sync::Arc;
use std::time::Instant;

use opencord_media::video::background::{Backdrop, Background, Replacer};
use opencord_media::video::picture::{Picture, PixelFormat};

fn main() {
    let arguments: Vec<String> = std::env::args().skip(1).collect();
    let background = match arguments.first().map(String::as_str) {
        Some("blur") => Background::Blur,
        Some(path) => Background::Picture(Arc::new(
            Backdrop::open(Path::new(path)).expect("a picture to stand behind"),
        )),
        None => panic!("say what stands behind: blur, or a picture's path"),
    };
    let side = |index: usize, usual: u32| {
        arguments
            .get(index)
            .map_or(usual, |side| side.parse().expect("a size in points"))
    };
    let (width, height) = (side(1, 1280), side(2, 720));
    let (mut input, mut output) = (std::io::stdin().lock(), std::io::stdout().lock());
    let mut replacer = Replacer::new();
    let mut times = Vec::new();
    loop {
        let mut data = vec![0; Picture::bytes(width, height)];
        if input.read_exact(&mut data).is_err() {
            break;
        }
        let started = Instant::now();
        let picture = Picture::from_data(PixelFormat::Nv12, width, height, data, started)
            .expect("an even size");
        let shown = replacer.apply(&background, picture);
        times.push(started.elapsed());
        output.write_all(&shown.data).expect("somewhere to write");
    }
    // The first loads the network.
    let rest = times.get(1..).unwrap_or_default();
    if let (Some(first), Some(slowest)) = (times.first(), rest.iter().max()) {
        let mean = rest.iter().sum::<std::time::Duration>() / rest.len() as u32;
        eprintln!(
            "{} frames: the first {first:.1?}, then {mean:.2?} each, {slowest:.1?} at most",
            times.len()
        );
    }
}
