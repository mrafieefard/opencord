//! The sound of any file FFmpeg reads, a video's included, for uploads.

use std::collections::VecDeque;
use std::path::Path;

use ffmpeg_next as ffmpeg;
use ffmpeg_next::format::context::StreamIo;
use ffmpeg_next::util::error::EAGAIN;
use ffmpeg_next::{Packet, frame};

use super::PlayerError;
use super::decode::{StereoResampler, convert_audio_frame};

/// A file's title and artist, where its tags say.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Tags {
    pub title: Option<String>,
    pub artist: Option<String>,
}

fn open_error(error: ffmpeg::Error) -> PlayerError {
    PlayerError::Open(error.to_string())
}

fn decode_error(error: impl ToString) -> PlayerError {
    PlayerError::Decode(error.to_string())
}

/// Reads the sound of the file at `path` to its end, giving `take` 48 kHz
/// interleaved stereo a piece at a time; an error from it stops the reading.
pub fn read_audio(
    path: &Path,
    take: &mut dyn FnMut(&[f32]) -> Result<(), PlayerError>,
) -> Result<Tags, PlayerError> {
    super::ffmpeg::init();
    // Through our own reading: the FFmpeg the app carries has no protocols.
    let file = std::fs::File::open(path)?;
    let io = StreamIo::from_read_seek(file).map_err(open_error)?;
    let mut input = ffmpeg::format::input_from_stream_with_interrupt(io, None, None, || false)
        .map_err(open_error)?;
    let tags = Tags {
        title: input.metadata().get("title").map(str::to_owned),
        artist: input.metadata().get("artist").map(str::to_owned),
    };
    let stream = input
        .streams()
        .best(ffmpeg::media::Type::Audio)
        .ok_or_else(|| PlayerError::Open("the file has no sound".to_owned()))?;
    let index = stream.index();
    let mut decoder = ffmpeg::codec::context::Context::from_parameters(stream.parameters())
        .and_then(|context| context.decoder().audio())
        .map_err(decode_error)?;
    let mut sound = Sound::default();
    loop {
        let mut packet = Packet::empty();
        match packet.read(&mut input) {
            Ok(()) if packet.stream() == index => match decoder.send_packet(&packet) {
                // A damaged packet is skipped.
                Ok(()) | Err(ffmpeg::Error::InvalidData) => sound.drain(&mut decoder, take)?,
                Err(error) => return Err(decode_error(error)),
            },
            Ok(()) | Err(ffmpeg::Error::InvalidData) => {}
            // A damaged end is still a sound up to there.
            Err(_) => break,
        }
    }
    decoder.send_eof().map_err(decode_error)?;
    sound.drain(&mut decoder, take)?;
    sound.finish(take)?;
    Ok(tags)
}

/// What has been decoded on its way to 48 kHz.
#[derive(Default)]
struct Sound {
    resampler: Option<(u32, StereoResampler)>,
    out: VecDeque<f32>,
}

impl Sound {
    fn drain(
        &mut self,
        decoder: &mut ffmpeg::decoder::Audio,
        take: &mut dyn FnMut(&[f32]) -> Result<(), PlayerError>,
    ) -> Result<(), PlayerError> {
        let mut decoded = frame::Audio::empty();
        loop {
            match decoder.receive_frame(&mut decoded) {
                Ok(()) => {}
                Err(ffmpeg::Error::Eof) => return Ok(()),
                Err(ffmpeg::Error::Other { errno: EAGAIN }) => return Ok(()),
                Err(ffmpeg::Error::InvalidData) => continue,
                Err(error) => return Err(decode_error(error)),
            }
            let rate = decoded.rate();
            if self.resampler.as_ref().is_none_or(|(was, _)| *was != rate) {
                let resampler = StereoResampler::new(rate).map_err(decode_error)?;
                self.resampler = Some((rate, resampler));
            }
            let stereo = convert_audio_frame(&decoded).map_err(decode_error)?;
            if let Some((_, resampler)) = &mut self.resampler {
                resampler
                    .process(&stereo, &mut self.out)
                    .map_err(decode_error)?;
            }
            self.give(take)?;
        }
    }

    fn finish(
        &mut self,
        take: &mut dyn FnMut(&[f32]) -> Result<(), PlayerError>,
    ) -> Result<(), PlayerError> {
        if let Some((_, resampler)) = &mut self.resampler {
            resampler.flush(&mut self.out).map_err(decode_error)?;
        }
        self.give(take)
    }

    fn give(
        &mut self,
        take: &mut dyn FnMut(&[f32]) -> Result<(), PlayerError>,
    ) -> Result<(), PlayerError> {
        if self.out.is_empty() {
            return Ok(());
        }
        take(self.out.make_contiguous())?;
        self.out.clear();
        Ok(())
    }
}
