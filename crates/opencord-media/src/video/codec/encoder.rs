//! H.264 encoders (plan §7.9): on Linux VA-API on Intel and AMD and NVENC on
//! NVIDIA; on Windows NVENC, AMF, Quick Sync and Media Foundation
//! (docs/plans/windows.md W3); Cisco's OpenH264 in software on both.
//! Real-time settings throughout: no B-frames, rate control with about a
//! second of buffer, one keyframe at the start and then only on request,
//! every picture out as soon as it is in.

use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::{Duration, Instant};

use ffmpeg_next as ff;

use super::openh264::Software;
#[cfg(target_os = "linux")]
use super::vaapi::{self, Frames};
use super::{CodecError, NAL_IDR, annexb, ffmpeg, nal_type};
pub use super::{Encoded, EncoderConfig};
use crate::video::picture::{Picture, PixelFormat};

/// Pictures between keyframes the encoder would make by itself: an hour,
/// so in practice they come only on request.
const GOP: u32 = 30 * 60 * 60;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Backend {
    #[cfg(target_os = "linux")]
    VaApi,
    Nvenc,
    #[cfg(windows)]
    Amf,
    #[cfg(windows)]
    Qsv,
    #[cfg(windows)]
    MediaFoundation,
    OpenH264,
}

impl Backend {
    /// Hardware first, as the plan says.
    ///
    /// On Windows Media Foundation's software encoder comes next: it is part
    /// of Windows and needs no download. Cisco's OpenH264 (D100) is last,
    /// for a PC without it (an N edition, say). W3 left Media Foundation
    /// out because it held 16 pictures back, measured without FFmpeg's
    /// low-delay flag, which it now gets; how many it holds is logged when
    /// its first picture comes out.
    #[cfg(target_os = "linux")]
    pub const ALL: [Backend; 3] = [Backend::VaApi, Backend::Nvenc, Backend::OpenH264];
    #[cfg(windows)]
    pub const ALL: [Backend; 5] = [
        Backend::Nvenc,
        Backend::Amf,
        Backend::Qsv,
        Backend::MediaFoundation,
        Backend::OpenH264,
    ];

    pub fn is_hardware(self) -> bool {
        #[cfg(windows)]
        if self == Backend::MediaFoundation {
            // FFmpeg's `hw_encoding` is off unless asked for.
            return false;
        }
        self != Backend::OpenH264
    }

    /// The FFmpeg encoder it is; `None` for the one that isn't FFmpeg's.
    fn ffmpeg_name(self) -> Option<&'static str> {
        Some(match self {
            #[cfg(target_os = "linux")]
            Self::VaApi => "h264_vaapi",
            Self::Nvenc => "h264_nvenc",
            #[cfg(windows)]
            Self::Amf => "h264_amf",
            #[cfg(windows)]
            Self::Qsv => "h264_qsv",
            #[cfg(windows)]
            Self::MediaFoundation => "h264_mf",
            Self::OpenH264 => return None,
        })
    }
}

/// One way of opening AMF.
#[cfg_attr(not(windows), allow(dead_code))]
struct AmfAttempt {
    name: &'static str,
    /// FFmpeg opens a D3D11 device for AMF itself instead of leaving it to
    /// AMF.
    own_device: bool,
    options: &'static [(&'static str, &'static str)],
}

/// AMF as the app wants it, then with less and less asked of it: an RX 580
/// refuses the first with AMF_ACCESS_DENIED, which doesn't say what it
/// objects to. The log says which one opened.
#[cfg_attr(not(windows), allow(dead_code))]
const AMF_ATTEMPTS: [AmfAttempt; 5] = [
    // AMF's own low-latency usecase, constant bitrate, speed over quality,
    // and the parameter sets in front of every IDR, which AMF leaves out by
    // default. One picture in flight; AMF's default of 16 would hold fifteen
    // of them back.
    AmfAttempt {
        name: "full",
        own_device: false,
        options: AMF_FULL,
    },
    AmfAttempt {
        name: "full, own device",
        own_device: true,
        options: AMF_FULL,
    },
    AmfAttempt {
        name: "no usage",
        own_device: false,
        options: &[
            ("profile", "high"),
            ("rc", "cbr"),
            ("quality", "speed"),
            ("latency", "1"),
            ("bf", "0"),
            ("forced_idr", "1"),
            ("header_spacing", "0"),
            ("async_depth", "1"),
        ],
    },
    AmfAttempt {
        name: "plain",
        own_device: false,
        options: AMF_PLAIN,
    },
    AmfAttempt {
        name: "plain, own device",
        own_device: true,
        options: AMF_PLAIN,
    },
];

const AMF_FULL: &[(&str, &str)] = &[
    ("profile", "high"),
    ("usage", "ultralowlatency"),
    ("rc", "cbr"),
    ("quality", "speed"),
    ("latency", "1"),
    ("bf", "0"),
    ("forced_idr", "1"),
    ("header_spacing", "0"),
    ("async_depth", "1"),
];

/// Only what a call can't do without: no reordering, keyframes on request
/// that carry their parameter sets, one picture in flight.
const AMF_PLAIN: &[(&str, &str)] = &[
    ("bf", "0"),
    ("forced_idr", "1"),
    ("header_spacing", "0"),
    ("async_depth", "1"),
];

pub struct Encoder {
    /// Pictures that went in before the first came out; `None` once it has.
    held: Option<u32>,
    backend: Backend,
    config: EncoderConfig,
    inner: Inner,
}

enum Inner {
    Ffmpeg(Hardware),
    OpenH264(Box<Software>),
}

struct Hardware {
    encoder: ff::encoder::video::Encoder,
    /// VA-API's input surfaces; every other encoder takes frames in memory.
    /// D3D11 frames without a copy are V10's.
    #[cfg(target_os = "linux")]
    frames: Option<Frames>,
    packet: ff::Packet,
    pts: i64,
    /// Whether the encoder is still working when FFmpeg first asks it for the
    /// picture, so it has to be asked again.
    asks_again: bool,
}

/// How long a picture is waited for. An encoder that takes longer is left
/// one picture behind instead of waited for again.
const PICTURE_WITHIN: Duration = Duration::from_millis(100);

/// The attempt in [`AMF_ATTEMPTS`] that last opened, tried first: the layers
/// open a new encoder with every change of size.
#[cfg_attr(not(windows), allow(dead_code))]
static AMF_OPENED: AtomicUsize = AtomicUsize::new(0);

impl Encoder {
    /// The first of `backends` that opens for this configuration.
    pub fn open(config: EncoderConfig, backends: &[Backend]) -> Result<Self, CodecError> {
        let mut failure = CodecError::Unavailable("an H.264 encoder");
        for &backend in backends {
            let opened = match backend {
                Backend::OpenH264 => {
                    Software::open(config.width, config.height, config.fps, config.bitrate)
                        .map(|software| Inner::OpenH264(Box::new(software)))
                }
                hardware => open_hardware(hardware, config).map(Inner::Ffmpeg),
            };
            match opened {
                Ok(inner) => {
                    return Ok(Self {
                        held: Some(0),
                        backend,
                        config,
                        inner,
                    });
                }
                Err(error) => {
                    tracing::debug!(?backend, %error, "an encoder did not open");
                    failure = error;
                }
            }
        }
        Err(failure)
    }

    pub fn backend(&self) -> Backend {
        self.backend
    }

    pub fn config(&self) -> EncoderConfig {
        self.config
    }

    /// Encodes a picture of the configured size; an IDR picture when
    /// `keyframe` is set.
    pub fn encode(
        &mut self,
        picture: &Picture,
        keyframe: bool,
    ) -> Result<Option<Encoded>, CodecError> {
        if (picture.width, picture.height) != (self.config.width, self.config.height) {
            return Err(CodecError::WrongPicture);
        }
        let stream = match &mut self.inner {
            Inner::Ffmpeg(hardware) => hardware.encode(picture, keyframe)?,
            Inner::OpenH264(software) => software.encode(picture, keyframe)?,
        };
        let nal_units = annexb::split(&stream);
        if nal_units.is_empty() {
            self.held = self.held.map(|held| held + 1);
            return Ok(None);
        }
        if let Some(held) = self.held.take() {
            tracing::info!(backend = ?self.backend, held, "an encoder's first picture came out");
        }
        let keyframe = nal_units.iter().any(|unit| nal_type(unit) == Some(NAL_IDR));
        Ok(Some(Encoded {
            nal_units,
            keyframe,
        }))
    }
}

fn open_hardware(backend: Backend, config: EncoderConfig) -> Result<Hardware, CodecError> {
    #[cfg(windows)]
    if backend == Backend::Amf {
        return first_amf(&AMF_OPENED, |amf| open_ffmpeg(backend, config, amf));
    }
    open_ffmpeg(backend, config, &AMF_ATTEMPTS[0])
}

/// The attempt that `opened` last time, then the rest of [`AMF_ATTEMPTS`] in
/// order. If none opens, the error is the first in order's: it is about the
/// settings the app wants.
#[cfg_attr(not(windows), allow(dead_code))]
fn first_amf<T>(
    opened: &AtomicUsize,
    mut open: impl FnMut(&'static AmfAttempt) -> Result<T, CodecError>,
) -> Result<T, CodecError> {
    let last = opened.load(Ordering::Relaxed);
    let rest = (0..AMF_ATTEMPTS.len()).filter(|&index| index != last);
    let mut failure = CodecError::Unavailable("AMF");
    for index in std::iter::once(last).chain(rest) {
        let amf = &AMF_ATTEMPTS[index];
        match open(amf) {
            Ok(encoder) => {
                opened.store(index, Ordering::Relaxed);
                tracing::info!(settings = amf.name, "AMF opened");
                return Ok(encoder);
            }
            Err(error) => {
                tracing::debug!(settings = amf.name, %error, "AMF did not open");
                if index == 0 {
                    failure = error;
                }
            }
        }
    }
    Err(failure)
}

/// Asks `receive` for a picture until it has one or `within` is over.
fn ask_until<E>(within: Duration, mut receive: impl FnMut() -> Result<bool, E>) -> Result<bool, E> {
    let start = Instant::now();
    loop {
        if receive()? {
            return Ok(true);
        }
        if start.elapsed() >= within {
            return Ok(false);
        }
        std::thread::sleep(Duration::from_millis(1));
    }
}

#[cfg_attr(not(windows), allow(unused_variables))]
fn open_ffmpeg(
    backend: Backend,
    config: EncoderConfig,
    amf: &AmfAttempt,
) -> Result<Hardware, CodecError> {
    ffmpeg::init();
    let name = backend
        .ffmpeg_name()
        .ok_or(CodecError::Unavailable("that encoder"))?;
    let codec = ff::encoder::find_by_name(name).ok_or(CodecError::Unavailable("that encoder"))?;
    let mut video = ff::codec::context::Context::new_with_codec(codec)
        .encoder()
        .video()
        .map_err(ffmpeg::error)?;
    let fps = i32::try_from(config.fps).unwrap_or(30).max(1);
    video.set_width(config.width);
    video.set_height(config.height);
    video.set_time_base((1, fps));
    video.set_frame_rate(Some((fps, 1)));
    video.set_gop(GOP);
    video.set_max_b_frames(0);
    video.set_bit_rate(config.bitrate as usize);
    video.set_max_bit_rate(config.bitrate as usize);
    // SAFETY: a field of the context this encoder owns, set before opening.
    unsafe {
        (*video.as_mut_ptr()).rc_buffer_size = i32::try_from(config.bitrate).unwrap_or(i32::MAX);
    }
    let mut options = ff::Dictionary::new();
    // VA-API is the only one that wants its input in hardware surfaces.
    #[cfg(target_os = "linux")]
    let frames = match backend {
        Backend::VaApi => {
            options.set("profile", "high");
            let device = vaapi::device().ok_or(CodecError::Unavailable("VA-API"))?;
            let frames = device.frames(config.width, config.height)?;
            video.set_format(ff::format::Pixel::VAAPI);
            // SAFETY: the context takes the new reference and releases it
            // when it is freed.
            unsafe { (*video.as_mut_ptr()).hw_frames_ctx = frames.reference() };
            options.set("rc_mode", "VBR");
            // One picture in flight: out as soon as it is in.
            options.set("async_depth", "1");
            Some(frames)
        }
        _ => {
            video.set_format(ff::format::Pixel::NV12);
            nvenc(&mut options);
            None
        }
    };
    #[cfg(windows)]
    {
        video.set_format(ff::format::Pixel::NV12);
        match backend {
            Backend::Nvenc => nvenc(&mut options),
            // Without low delay FFmpeg doesn't ask AMF for a picture until
            // the next one is in. With it FFmpeg asks once, before the
            // picture is ready, so `encode` asks again.
            Backend::Amf => {
                video.set_flags(ff::codec::Flags::LOW_DELAY);
                for (name, value) in amf.options {
                    options.set(name, value);
                }
                if amf.own_device {
                    let device =
                        super::d3d11va::device().ok_or(CodecError::Unavailable("D3D11"))?;
                    // SAFETY: the context takes the new reference and
                    // releases it when it is freed.
                    unsafe { (*video.as_mut_ptr()).hw_device_ctx = device.reference() };
                }
            }
            // Quick Sync: the fastest preset, no look-ahead (it delays by
            // its depth), one picture in flight, and the bitrate obeyed
            // frame by frame rather than on average.
            Backend::Qsv => {
                options.set("profile", "high");
                options.set("preset", "veryfast");
                options.set("look_ahead", "0");
                options.set("async_depth", "1");
                options.set("bf", "0");
                options.set("forced_idr", "1");
                options.set("low_delay_brc", "1");
                options.set("idr_interval", "0");
            }
            // Media Foundation, which is both the last hardware encoder and
            // the way to Microsoft's software one. `hw_encoding` is left
            // alone so it takes whichever it has; asking for hardware on a
            // machine without it fails the open instead of falling back.
            //
            // No `profile`: `h264_mf` has no such option, and FFmpeg then
            // tries to parse "high" as the generic enum and refuses to open
            // the encoder at all. Measured — it is why this encoder reported
            // "Invalid argument" the first time round.
            //
            // Low delay is what turns on the encoder's own low-latency mode
            // (`CODECAPI_AVLowLatencyMode`): FFmpeg sets it only for this
            // flag, and W3 measured Media Foundation without it.
            Backend::MediaFoundation => {
                video.set_flags(ff::codec::Flags::LOW_DELAY);
                options.set("rate_control", "cbr");
                options.set("scenario", "video_conference");
            }
            Backend::OpenH264 => return Err(CodecError::Unavailable("that encoder")),
        }
    }
    // What FFmpeg logs while it opens is the only place some encoders say
    // why they won't: AMF's result is just "Internal bug".
    let (opened, said) = ffmpeg::heard(|| video.open_as_with(codec, options));
    let encoder = opened.map_err(|error| ffmpeg::error_saying(error, &said))?;
    Ok(Hardware {
        encoder,
        #[cfg(target_os = "linux")]
        frames,
        packet: ff::Packet::empty(),
        pts: 0,
        #[cfg(windows)]
        asks_again: backend == Backend::Amf,
        #[cfg(not(windows))]
        asks_again: false,
    })
}

/// NVENC's settings, the same on both systems.
fn nvenc(options: &mut ff::Dictionary) {
    options.set("profile", "high");
    options.set("preset", "p4");
    options.set("tune", "ull");
    options.set("zerolatency", "1");
    options.set("delay", "0");
    options.set("rc", "cbr");
    options.set("forced-idr", "1");
}

impl Hardware {
    fn encode(&mut self, picture: &Picture, keyframe: bool) -> Result<Vec<u8>, CodecError> {
        let mut frame = if picture.format == PixelFormat::Nv12 {
            ffmpeg::to_frame(picture)
        } else {
            ffmpeg::to_frame(&ffmpeg::to_nv12(picture))
        };
        #[cfg(target_os = "linux")]
        let mut input = match &self.frames {
            Some(frames) => frames.upload(&frame)?,
            None => std::mem::replace(&mut frame, ff::frame::Video::empty()),
        };
        #[cfg(windows)]
        let mut input = std::mem::replace(&mut frame, ff::frame::Video::empty());
        input.set_pts(Some(self.pts));
        self.pts += 1;
        input.set_kind(if keyframe {
            ff::picture::Type::I
        } else {
            ff::picture::Type::None
        });
        self.encoder.send_frame(&input).map_err(ffmpeg::error)?;
        let mut stream = Vec::new();
        if self.asks_again {
            // One picture a call: if the encoder fell behind, two would come
            // out as one.
            if ask_until(PICTURE_WITHIN, || self.receive(&mut stream))? {
                return Ok(stream);
            }
            tracing::info!("AMF took too long for a picture; not waiting for it any more");
            self.asks_again = false;
            return Ok(stream);
        }
        while self.receive(&mut stream)? {}
        Ok(stream)
    }

    /// Adds the next finished picture to `stream`; false when there is none.
    fn receive(&mut self, stream: &mut Vec<u8>) -> Result<bool, CodecError> {
        match self.encoder.receive_packet(&mut self.packet) {
            Ok(()) => {
                stream.extend_from_slice(self.packet.data().unwrap_or_default());
                Ok(true)
            }
            Err(ff::Error::Other { errno }) if errno == ff::error::EAGAIN => Ok(false),
            Err(error) => Err(ffmpeg::error(error)),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::video::codec::{NAL_PPS, NAL_SPS};
    use crate::video::pattern::scene;

    fn config(width: u32, height: u32, bitrate: u32) -> EncoderConfig {
        EncoderConfig {
            width,
            height,
            fps: 30,
            bitrate,
        }
    }

    /// Opens `backend`, or says why it cannot be tested here.
    fn open(backend: Backend, config: EncoderConfig) -> Option<Encoder> {
        match Encoder::open(config, &[backend]) {
            Ok(encoder) => Some(encoder),
            Err(error) => {
                eprintln!("{backend:?} cannot be tested here: {error}");
                None
            }
        }
    }

    fn types(encoded: &Encoded) -> Vec<u8> {
        encoded
            .nal_units
            .iter()
            .filter_map(|unit| nal_type(unit))
            .collect()
    }

    fn keyframes_on_request(backend: Backend) {
        let Some(mut encoder) = open(backend, config(640, 360, 500_000)) else {
            return;
        };
        let start = Instant::now();
        let mut encode = |number, keyframe| {
            encoder
                .encode(&scene(640, 360, number, start), keyframe)
                .unwrap()
                .expect("every picture comes out at once")
        };

        let first = encode(0, true);
        assert!(first.keyframe);
        for parameter_set in [NAL_SPS, NAL_PPS, NAL_IDR] {
            assert!(
                types(&first).contains(&parameter_set),
                "{:?}",
                types(&first)
            );
        }
        for number in 1..20 {
            let delta = encode(number, false);
            assert!(!delta.keyframe, "picture {number}");
            assert!(!types(&delta).contains(&NAL_SPS));
        }
        let asked = encode(20, true);
        assert!(asked.keyframe);
        assert!(types(&asked).contains(&NAL_SPS));
        assert_eq!(encoder.backend(), backend);
    }

    #[cfg(target_os = "linux")]
    #[test]
    fn vaapi_makes_keyframes_only_on_request() {
        keyframes_on_request(Backend::VaApi);
    }

    #[test]
    fn nvenc_makes_keyframes_only_on_request() {
        keyframes_on_request(Backend::Nvenc);
    }

    #[cfg(windows)]
    #[test]
    fn amf_makes_keyframes_only_on_request() {
        keyframes_on_request(Backend::Amf);
    }

    #[cfg(windows)]
    #[test]
    fn quick_sync_makes_keyframes_only_on_request() {
        keyframes_on_request(Backend::Qsv);
    }

    #[cfg(windows)]
    #[test]
    fn media_foundation_makes_keyframes_only_on_request() {
        keyframes_on_request(Backend::MediaFoundation);
    }

    #[test]
    fn amf_falls_back_until_something_opens() {
        let mut tried = Vec::new();

        let last = AtomicUsize::new(0);
        let opened = first_amf(&last, |amf| {
            tried.push(amf.name);
            if amf.name == "no usage" {
                Ok(amf.name)
            } else {
                Err(CodecError::Unavailable("AMF"))
            }
        });

        assert_eq!(opened.unwrap(), "no usage");
        assert_eq!(tried, ["full", "full, own device", "no usage"]);

        tried.clear();
        first_amf(&last, |amf| {
            tried.push(amf.name);
            Ok(())
        })
        .unwrap();
        assert_eq!(tried, ["no usage"], "what opened is tried first");
    }

    #[test]
    fn amf_tries_the_others_when_what_opened_no_longer_does() {
        let mut tried = Vec::new();
        let last = AtomicUsize::new(2);

        let result = first_amf(&last, |amf| {
            tried.push(amf.name);
            Err::<(), _>(CodecError::Ffmpeg(amf.name.to_owned()))
        });

        assert_eq!(
            tried,
            [
                "no usage",
                "full",
                "full, own device",
                "plain",
                "plain, own device"
            ]
        );
        assert_eq!(result.unwrap_err().to_string(), "FFmpeg: full");
    }

    #[test]
    fn a_picture_is_asked_for_until_it_is_ready() {
        let mut asked = 0;
        let ready = ask_until(Duration::from_secs(5), || {
            asked += 1;
            Ok::<_, ()>(asked == 3)
        });
        assert_eq!((ready, asked), (Ok(true), 3));
    }

    #[test]
    fn a_picture_that_never_comes_is_not_waited_for_for_ever() {
        let ready = ask_until(Duration::from_millis(5), || Ok::<_, ()>(false));
        assert_eq!(ready, Ok(false));
    }

    /// The error in the log is about the settings the app wants.
    #[test]
    fn amf_s_error_is_the_first_attempt_s() {
        let result = first_amf(&AtomicUsize::new(0), |amf| {
            Err::<(), _>(CodecError::Ffmpeg(amf.name.to_owned()))
        });

        assert_eq!(result.unwrap_err().to_string(), "FFmpeg: full");
    }

    /// Nothing in [`Backend::ALL`] may hold
    /// a picture back, because the sender hands the transport whatever each
    /// call returns and a delayed encoder is latency nobody asked for.
    #[test]
    fn no_encoder_in_all_holds_a_picture_back() {
        for backend in Backend::ALL {
            let Some(mut encoder) = open(backend, config(640, 360, 500_000)) else {
                continue;
            };
            let start = Instant::now();

            // Software may skip a picture to hold the bitrate, so only the
            // first one has to be immediate — that is what "no delay" means.
            let first = encoder.encode(&scene(640, 360, 0, start), true).unwrap();

            assert!(first.is_some(), "{backend:?} held its first picture back");
        }
    }

    #[test]
    fn openh264_makes_keyframes_only_on_request() {
        keyframes_on_request(Backend::OpenH264);
    }

    #[test]
    fn every_encoder_keeps_near_its_bitrate() {
        for backend in Backend::ALL {
            let Some(mut encoder) = open(backend, config(640, 360, 500_000)) else {
                continue;
            };
            let start = Instant::now();
            let mut bytes = 0;
            for number in 0..90 {
                // Software may skip a picture to hold the bitrate.
                let encoded = encoder
                    .encode(&scene(640, 360, number, start), number == 0)
                    .unwrap();
                bytes += encoded.map_or(0, |encoded| {
                    encoded.nal_units.iter().map(Vec::len).sum::<usize>()
                });
            }

            let bitrate = bytes * 8 / 3;
            eprintln!("{backend:?}: {bitrate} bit/s");
            assert!(
                (200_000..=650_000).contains(&bitrate),
                "{backend:?}: {bitrate} bit/s"
            );
        }
    }

    #[test]
    fn a_picture_of_another_size_is_refused() {
        let Ok(mut encoder) = Encoder::open(config(320, 180, 150_000), &Backend::ALL) else {
            eprintln!("no encoder here");
            return;
        };

        let wrong = encoder.encode(&scene(640, 360, 0, Instant::now()), true);

        assert!(matches!(wrong, Err(CodecError::WrongPicture)));
    }

    /// Whichever backend `ALL` settles on, every hardware one before it in
    /// the list must have refused to open — that is all "hardware first"
    /// can be checked to mean without asking each system what it has.
    #[test]
    fn hardware_comes_first_where_there_is_some() {
        let Ok(encoder) = Encoder::open(config(320, 180, 150_000), &Backend::ALL) else {
            eprintln!("no encoder here");
            return;
        };
        let chosen = encoder.backend();

        for earlier in Backend::ALL {
            if earlier == chosen {
                break;
            }
            assert!(
                Encoder::open(config(320, 180, 150_000), &[earlier]).is_err(),
                "{earlier:?} opens, so {chosen:?} should not have been chosen"
            );
        }
    }
}
