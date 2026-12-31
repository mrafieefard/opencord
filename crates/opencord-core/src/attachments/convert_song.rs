//! Makes a song file of anything with sound that the server can't play as it
//! is, a video's sound included: WAV, or FLAC where the WAV is too big to
//! upload. Everything here blocks; callers run it on blocking threads.

use std::fs::File;
use std::io::{BufWriter, Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};

use flacenc::bitsink::ByteSink;
use flacenc::component::BitRepr;
use flacenc::error::{SourceError, SourceErrorReason, Verify};
use flacenc::source::{Fill, Source};
use opencord_media::player::{self, PlayerError, Tags};

use crate::api::types::CoreError;

/// What the server plays without help.
const PLAYED: [&str; 7] = ["mp3", "flac", "m4a", "aac", "ogg", "oga", "wav"];

const RATE: u32 = 48_000;
const CHANNELS: u16 = 2;
const BITS: u16 = 16;
/// Bytes of one instant of sound, both channels.
const FRAME_BYTES: usize = 4;
/// An hour: about 700 MB as WAV.
const MAX_BYTES: u64 = 60 * 60 * RATE as u64 * FRAME_BYTES as u64;

/// A converted song in a folder of its own, gone when this is dropped.
pub(crate) struct Converted {
    /// Held only to delete the folder.
    _folder: tempfile::TempDir,
    pub path: PathBuf,
    /// Where the samples start, in the WAV.
    data_at: u64,
}

impl Converted {
    pub fn filename(&self) -> String {
        self.path
            .file_name()
            .map(|name| name.to_string_lossy().into_owned())
            .unwrap_or_default()
    }
}

fn failed(error: impl std::fmt::Display) -> CoreError {
    CoreError::InvalidInput {
        message: format!("The file couldn't be converted: {error}"),
    }
}

/// Whether the file at `path` must be converted before the server can play
/// it: another kind of file, or Opus in Ogg, which the server doesn't decode.
pub(crate) fn needed(path: &Path) -> bool {
    let extension = path
        .extension()
        .map(|extension| extension.to_string_lossy().to_ascii_lowercase())
        .unwrap_or_default();
    if !PLAYED.contains(&extension.as_str()) {
        return true;
    }
    if !matches!(extension.as_str(), "ogg" | "oga") {
        return false;
    }
    let mut head = [0; 64];
    let read = File::open(path)
        .and_then(|mut file| file.read(&mut head))
        .unwrap_or(0);
    head[..read].windows(8).any(|bytes| bytes == b"OpusHead")
}

/// `source`'s name with another extension, in a new folder.
fn beside(source: &Path, extension: &str) -> Result<(tempfile::TempDir, PathBuf), CoreError> {
    let folder = tempfile::Builder::new()
        .prefix("opencord-song-")
        .tempdir()
        .map_err(failed)?;
    let stem = source
        .file_stem()
        .map_or_else(|| "song".into(), |stem| stem.to_string_lossy());
    let path = folder.path().join(format!("{stem}.{extension}"));
    Ok((folder, path))
}

/// The sound of `source` as a 48 kHz stereo 16-bit WAV, with its title and
/// artist where it has them.
pub(crate) fn to_wav(source: &Path) -> Result<Converted, CoreError> {
    let (folder, path) = beside(source, "wav")?;
    // The tags come first in a WAV but are known only once the file is open,
    // so the samples go to a file of their own and are then put behind them.
    let samples = folder.path().join("samples");
    let mut out = BufWriter::new(File::create(&samples).map_err(failed)?);
    let mut length = 0u64;
    let tags = player::read_audio(source, &mut |stereo| {
        length += 2 * stereo.len() as u64;
        if length > MAX_BYTES {
            return Err(PlayerError::Decode("it is longer than an hour".to_owned()));
        }
        for sample in stereo {
            let value = (sample.clamp(-1.0, 1.0) * f32::from(i16::MAX)) as i16;
            out.write_all(&value.to_le_bytes())?;
        }
        Ok(())
    })
    .map_err(failed)?;
    out.flush().map_err(failed)?;
    drop(out);
    if length == 0 {
        return Err(failed("it has no sound"));
    }
    let header = header(&tags, length);
    let data_at = header.len() as u64;
    let mut file = File::create(&path).map_err(failed)?;
    file.write_all(&header).map_err(failed)?;
    std::io::copy(&mut File::open(&samples).map_err(failed)?, &mut file).map_err(failed)?;
    std::fs::remove_file(&samples).map_err(failed)?;
    Ok(Converted {
        _folder: folder,
        path,
        data_at,
    })
}

/// Everything before the samples of a WAV holding `length` bytes of them.
fn header(tags: &Tags, length: u64) -> Vec<u8> {
    let mut info = b"INFO".to_vec();
    for (id, text) in [(b"INAM", &tags.title), (b"IART", &tags.artist)] {
        let Some(text) = text else { continue };
        let mut text = text.as_bytes().to_vec();
        text.push(0);
        info.extend_from_slice(id);
        info.extend_from_slice(&(text.len() as u32).to_le_bytes());
        info.extend_from_slice(&text);
        // Chunks start on even bytes.
        if text.len() % 2 == 1 {
            info.push(0);
        }
    }
    let list = if info.len() > 4 { 8 + info.len() } else { 0 };
    let mut header = b"RIFF".to_vec();
    header.extend_from_slice(&((36 + list as u64 + length) as u32).to_le_bytes());
    header.extend_from_slice(b"WAVEfmt ");
    header.extend_from_slice(&16u32.to_le_bytes());
    header.extend_from_slice(&1u16.to_le_bytes());
    header.extend_from_slice(&CHANNELS.to_le_bytes());
    header.extend_from_slice(&RATE.to_le_bytes());
    header.extend_from_slice(&(RATE * FRAME_BYTES as u32).to_le_bytes());
    header.extend_from_slice(&(FRAME_BYTES as u16).to_le_bytes());
    header.extend_from_slice(&BITS.to_le_bytes());
    if list > 0 {
        header.extend_from_slice(b"LIST");
        header.extend_from_slice(&(info.len() as u32).to_le_bytes());
        header.extend_from_slice(&info);
    }
    header.extend_from_slice(b"data");
    header.extend_from_slice(&(length as u32).to_le_bytes());
    header
}

/// The samples of a WAV made by [`to_wav`], for the FLAC encoder.
struct Samples {
    file: File,
    buffer: Vec<u8>,
}

impl Source for Samples {
    fn channels(&self) -> usize {
        usize::from(CHANNELS)
    }

    fn bits_per_sample(&self) -> usize {
        usize::from(BITS)
    }

    fn sample_rate(&self) -> usize {
        RATE as usize
    }

    fn read_samples<F: Fill>(
        &mut self,
        block_size: usize,
        dest: &mut F,
    ) -> Result<usize, SourceError> {
        self.buffer.resize(block_size * FRAME_BYTES, 0);
        let mut filled = 0;
        while filled < self.buffer.len() {
            let read = self
                .file
                .read(&mut self.buffer[filled..])
                .map_err(|_| SourceError::by_reason(SourceErrorReason::Open))?;
            if read == 0 {
                break;
            }
            filled += read;
        }
        let whole = filled - filled % FRAME_BYTES;
        dest.fill_le_bytes(&self.buffer[..whole], usize::from(BITS / 8))?;
        Ok(whole / FRAME_BYTES)
    }
}

/// The same sound as FLAC: nothing lost, and about half the size.
pub(crate) fn to_flac(wav: &Converted) -> Result<Converted, CoreError> {
    let (folder, path) = beside(&wav.path, "flac")?;
    let mut file = File::open(&wav.path).map_err(failed)?;
    file.seek(SeekFrom::Start(wav.data_at)).map_err(failed)?;
    let config = flacenc::config::Encoder::default()
        .into_verified()
        .map_err(|(_, error)| failed(error))?;
    let source = Samples {
        file,
        buffer: Vec::new(),
    };
    let stream = flacenc::encode_with_fixed_block_size(&config, source, config.block_size)
        .map_err(|error| failed(format!("{error:?}")))?;
    let mut sink = ByteSink::new();
    stream
        .write(&mut sink)
        .map_err(|error| failed(format!("{error:?}")))?;
    std::fs::write(&path, sink.as_slice()).map_err(failed)?;
    Ok(Converted {
        _folder: folder,
        path,
        data_at: 0,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Half a second of a tone at 44.1 kHz mono, as a WAV.
    fn tone(path: &Path) {
        let rate = 44_100u32;
        let data: Vec<u8> = (0..rate / 2)
            .flat_map(|n| {
                let value = (std::f32::consts::TAU * 440.0 * n as f32 / rate as f32).sin();
                ((value * 12_000.0) as i16).to_le_bytes()
            })
            .collect();
        let mut file = b"RIFF".to_vec();
        file.extend_from_slice(&(36 + data.len() as u32).to_le_bytes());
        file.extend_from_slice(b"WAVEfmt ");
        file.extend_from_slice(&16u32.to_le_bytes());
        file.extend_from_slice(&1u16.to_le_bytes());
        file.extend_from_slice(&1u16.to_le_bytes());
        file.extend_from_slice(&rate.to_le_bytes());
        file.extend_from_slice(&(rate * 2).to_le_bytes());
        file.extend_from_slice(&2u16.to_le_bytes());
        file.extend_from_slice(&16u16.to_le_bytes());
        file.extend_from_slice(b"data");
        file.extend_from_slice(&(data.len() as u32).to_le_bytes());
        file.extend_from_slice(&data);
        std::fs::write(path, file).unwrap();
    }

    #[test]
    fn what_the_server_plays_is_sent_as_it_is() {
        for name in ["a.mp3", "a.FLAC", "a.m4a", "a.ogg", "a.wav"] {
            assert!(!needed(Path::new(name)), "{name}");
        }
        for name in ["a.mp4", "a.mkv", "a.opus", "a.wma", "a"] {
            assert!(needed(Path::new(name)), "{name}");
        }
        let folder = tempfile::tempdir().unwrap();
        let opus = folder.path().join("a.ogg");
        std::fs::write(&opus, b"OggS\0\x02padding..........OpusHead\x01\x02").unwrap();
        assert!(needed(&opus));
    }

    #[test]
    fn sound_becomes_a_48_khz_stereo_wav_and_a_smaller_flac() {
        if !player::supported() {
            return;
        }
        let folder = tempfile::tempdir().unwrap();
        let source = folder.path().join("My Tune.mkv");
        tone(&source);

        let wav = to_wav(&source).unwrap();
        let flac = to_flac(&wav).unwrap();

        assert_eq!(wav.filename(), "My Tune.wav");
        assert_eq!(flac.filename(), "My Tune.flac");
        let wav_bytes = std::fs::read(&wav.path).unwrap();
        let samples = wav_bytes.len() as u64 - wav.data_at;
        // Half a second of 192 000 bytes a second, give or take a resampler.
        assert!(samples.abs_diff(96_000) < 4_000, "{samples}");
        let flac_bytes = std::fs::read(&flac.path).unwrap();
        assert_eq!(&flac_bytes[..4], b"fLaC");
        assert!(flac_bytes.len() < wav_bytes.len());

        // Gone with what holds it.
        let path = wav.path.clone();
        drop(wav);
        assert!(!path.exists());
    }
}
