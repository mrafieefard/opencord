//! FFmpeg, set up once, and pictures in and out of its frames.

use std::cell::RefCell;
use std::sync::Once;
use std::time::Instant;

use ff::format::Pixel;
use ff::frame;
use ffmpeg_next as ff;

use super::CodecError;
use crate::video::picture::{Picture, PixelFormat};

pub(super) fn init() {
    static INIT: Once = Once::new();
    INIT.call_once(|| {
        if let Err(error) = ff::init() {
            tracing::warn!(%error, "FFmpeg did not start");
        }
        // Encoders and decoders that fail say so through their results,
        // and an encoder that won't open also through `heard`.
        ff::log::set_level(ff::log::Level::Fatal);
        log::listen();
    });
}

pub(super) fn error(error: ff::Error) -> CodecError {
    CodecError::Ffmpeg(error.to_string())
}

/// `error`, with what FFmpeg logged about it ([`heard`]) in brackets.
pub(super) fn error_saying(error: ff::Error, said: &[String]) -> CodecError {
    if said.is_empty() {
        return self::error(error);
    }
    CodecError::Ffmpeg(format!("{error} ({})", said.join("; ")))
}

thread_local! {
    /// FFmpeg's error lines on this thread while [`heard`] runs, and `None`
    /// the rest of the time.
    static HEARD: RefCell<Option<Vec<String>>> = const { RefCell::new(None) };
}

/// Runs `open` and gives back its result with the error lines FFmpeg logged
/// on this thread meanwhile. An encoder that refuses to open says why only
/// there: AMF's result is "Internal bug, should not have happened", and its
/// log line names the call that failed and AMF's own code for it.
pub(super) fn heard<T>(open: impl FnOnce() -> T) -> (T, Vec<String>) {
    /// Stops listening even if `open` panics.
    struct Listening;
    impl Drop for Listening {
        fn drop(&mut self) {
            HEARD.with(|heard| heard.borrow_mut().take());
        }
    }
    HEARD.with(|heard| *heard.borrow_mut() = Some(Vec::new()));
    let listening = Listening;
    let result = open();
    let said = HEARD
        .with(|heard| heard.borrow_mut().take())
        .unwrap_or_default();
    drop(listening);
    (result, said)
}

/// FFmpeg's log callback, where the C `va_list` it is handed has a type
/// bindgen spells: a pointer to the one-element array on x86-64 Linux,
/// `char *` on Windows. Elsewhere FFmpeg keeps its own callback and
/// [`heard`] hears nothing.
#[cfg(any(windows, all(target_os = "linux", target_arch = "x86_64")))]
mod log {
    use std::ffi::CStr;
    use std::os::raw::{c_char, c_int, c_void};

    use ffmpeg_next::ffi;
    use ffmpeg_next::log::Level;

    use super::HEARD;

    #[cfg(windows)]
    type Arguments = ffi::va_list;
    #[cfg(not(windows))]
    type Arguments = *mut ffi::__va_list_tag;

    /// Longer lines are cut; FFmpeg's own are well under this.
    const LINE: usize = 512;
    /// More lines than this for one open are left out.
    const LINES: usize = 20;

    /// Whether a line is the AMD driver's, or says which graphics API AMF
    /// uses. FFmpeg passes what AMF's own log says on at the debug level,
    /// however bad it is, and asks AMF only for its errors at the level
    /// `init` sets. The format is the only mark such a line has
    /// (FFmpeg 9.0.2, `hwcontext_amf.c`).
    ///
    /// # Safety
    ///
    /// `format` is null or NUL-terminated.
    unsafe fn is_drivers(format: *const c_char) -> bool {
        if format.is_null() {
            return false;
        }
        // SAFETY: the caller's promise, and not null.
        let format = unsafe { CStr::from_ptr(format) }.to_bytes();
        format == b"%ls: %ls" || format.starts_with(b"AMF initialisation succeeded")
    }

    pub(super) fn listen() {
        // SAFETY: `callback` has the signature FFmpeg calls, and is safe
        // to call from any thread at any time.
        unsafe { ffi::av_log_set_callback(Some(callback)) };
    }

    /// Error lines go to [`super::heard`] while it listens on this thread;
    /// everything else goes where FFmpeg's own callback sends it, which at
    /// the level `init` sets is nowhere but a fatal error to stderr.
    unsafe extern "C" fn callback(
        context: *mut c_void,
        level: c_int,
        format: *const c_char,
        arguments: Arguments,
    ) {
        // `try_with` and `try_borrow` throughout: a panic here would cross
        // into C and abort the app, and FFmpeg may log from a thread whose
        // thread-locals are already gone.
        // SAFETY: FFmpeg's formats are NUL-terminated.
        let wanted = level <= c_int::from(Level::Error) || unsafe { is_drivers(format) };
        let listening = wanted
            && HEARD
                .try_with(|heard| heard.try_borrow().is_ok_and(|heard| heard.is_some()))
                .unwrap_or(false);
        if !listening {
            // SAFETY: passes on exactly what FFmpeg passed in.
            unsafe { ffi::av_log_default_callback(context, level, format, arguments) };
            return;
        }
        let mut buffer = [0 as c_char; LINE];
        // No "[h264_amf @ 0x…]" in front: the caller knows which codec.
        let mut prefix: c_int = 0;
        // SAFETY: FFmpeg's own formatter, on what FFmpeg passed in, into a
        // buffer of the length it is given; it always ends the text with a
        // NUL inside the buffer.
        let text = unsafe {
            ffi::av_log_format_line2(
                context,
                level,
                format,
                arguments,
                buffer.as_mut_ptr(),
                LINE as c_int,
                &mut prefix,
            );
            CStr::from_ptr(buffer.as_ptr())
        };
        let line = text.to_string_lossy().trim().to_owned();
        if line.is_empty() {
            return;
        }
        let _ = HEARD.try_with(|heard| {
            if let Ok(mut heard) = heard.try_borrow_mut()
                && let Some(lines) = heard.as_mut()
                && lines.len() < LINES
            {
                lines.push(line);
            }
        });
    }
}

#[cfg(not(any(windows, all(target_os = "linux", target_arch = "x86_64"))))]
mod log {
    pub(super) fn listen() {}
}

pub(super) fn pixel(format: PixelFormat) -> Pixel {
    match format {
        PixelFormat::Nv12 => Pixel::NV12,
        PixelFormat::I420 => Pixel::YUV420P,
    }
}

/// The picture in an FFmpeg frame of its own.
pub(super) fn to_frame(picture: &Picture) -> frame::Video {
    let mut frame = frame::Video::new(pixel(picture.format), picture.width, picture.height);
    for (index, (plane, row)) in picture.planes().into_iter().enumerate() {
        let stride = frame.stride(index);
        let data = frame.data_mut(index);
        for (line, source) in plane.chunks_exact(row).enumerate() {
            data[line * stride..line * stride + row].copy_from_slice(source);
        }
    }
    frame
}

/// A frame as a packed picture; `None` for formats other than NV12 and
/// 4:2:0 planar.
pub(super) fn from_frame(frame: &frame::Video, captured: Instant) -> Option<Picture> {
    let format = match frame.format() {
        Pixel::NV12 => PixelFormat::Nv12,
        Pixel::YUV420P | Pixel::YUVJ420P => PixelFormat::I420,
        _ => return None,
    };
    let (width, height) = (frame.width(), frame.height());
    if !width.is_multiple_of(2) || !height.is_multiple_of(2) {
        return None;
    }
    let (w, h) = (width as usize, height as usize);
    let planes = match format {
        PixelFormat::Nv12 => vec![(w, h), (w, h / 2)],
        PixelFormat::I420 => vec![(w, h), (w / 2, h / 2), (w / 2, h / 2)],
    };
    let mut data = Vec::with_capacity(Picture::bytes(width, height));
    for (index, (row, rows)) in planes.into_iter().enumerate() {
        let stride = frame.stride(index);
        let source = frame.data(index);
        for line in 0..rows {
            data.extend_from_slice(&source[line * stride..line * stride + row]);
        }
    }
    Picture::from_data(format, width, height, data, captured)
}

/// The same picture in NV12.
pub(super) fn to_nv12(picture: &Picture) -> Picture {
    if picture.format == PixelFormat::Nv12 {
        return picture.clone();
    }
    let luma = picture.width as usize * picture.height as usize;
    let mut data = Vec::with_capacity(picture.data.len());
    data.extend_from_slice(&picture.data[..luma]);
    let (u, v) = picture.data[luma..].split_at(luma / 4);
    for (u, v) in u.iter().zip(v) {
        data.push(*u);
        data.push(*v);
    }
    Picture {
        format: PixelFormat::Nv12,
        data,
        ..*picture
    }
}

#[cfg(test)]
mod tests {
    use std::os::raw::c_int;

    use super::*;
    use crate::video::pattern::scene;

    #[test]
    fn a_picture_survives_a_frame_and_back() {
        let picture = scene(320, 180, 3, Instant::now());

        let back = from_frame(&to_frame(&picture), picture.captured).unwrap();

        assert_eq!(back.format, PixelFormat::Nv12);
        assert_eq!(back.data, picture.data);
    }

    /// Logs `text` through FFmpeg's own `av_log`, with a number formatted
    /// in, as a codec would.
    fn ffmpeg_logs(level: ff::log::Level, text: &std::ffi::CStr, number: c_int) {
        // SAFETY: a format with one `%d`, given one int.
        unsafe {
            ff::ffi::av_log(
                std::ptr::null_mut(),
                c_int::from(level),
                text.as_ptr(),
                number,
            );
        }
    }

    /// Only where the callback is installed (see `mod log`).
    #[cfg(any(windows, all(target_os = "linux", target_arch = "x86_64")))]
    #[test]
    fn what_ffmpeg_logs_while_a_codec_opens_comes_back_with_its_result() {
        init();

        let (result, said) = heard(|| {
            ffmpeg_logs(
                ff::log::Level::Error,
                c"encoder->Init() failed with error %d\n",
                4,
            );
            ffmpeg_logs(ff::log::Level::Warning, c"just a warning %d\n", 1);
            7
        });

        assert_eq!(result, 7);
        assert_eq!(said, ["encoder->Init() failed with error 4"]);
    }

    /// The AMD driver's own words reach FFmpeg's log at the debug level.
    #[cfg(any(windows, all(target_os = "linux", target_arch = "x86_64")))]
    #[test]
    fn what_the_amd_driver_says_is_heard_though_it_is_only_debug() {
        fn wide(text: &str) -> Vec<Wide> {
            text.chars()
                .map(|c| c as u32 as Wide)
                .chain(std::iter::once(0))
                .collect()
        }
        #[cfg(windows)]
        type Wide = u16;
        #[cfg(not(windows))]
        type Wide = i32;
        init();

        let ((), said) = heard(|| {
            let (scope, message) = (wide("AMFEncoderVCE"), wide("no session\n"));
            // SAFETY: the format takes two NUL-terminated wide strings.
            unsafe {
                ff::ffi::av_log(
                    std::ptr::null_mut(),
                    c_int::from(ff::log::Level::Debug),
                    c"%ls: %ls".as_ptr(),
                    scope.as_ptr(),
                    message.as_ptr(),
                );
            }
            ffmpeg_logs(ff::log::Level::Debug, c"other debug %d\n", 1);
        });

        assert_eq!(said, ["AMFEncoderVCE: no session"]);
    }

    #[test]
    fn nothing_is_kept_outside_an_open() {
        init();
        ffmpeg_logs(ff::log::Level::Error, c"before %d\n", 1);

        let ((), said) = heard(|| {});
        ffmpeg_logs(ff::log::Level::Error, c"after %d\n", 2);
        let ((), again) = heard(|| {});

        assert!(said.is_empty(), "{said:?}");
        assert!(again.is_empty(), "{again:?}");
    }

    #[test]
    fn an_error_carries_what_ffmpeg_said_about_it() {
        // Fills in the errors' texts.
        init();
        let said = ["encoder->Init() failed with error 4".to_owned()];

        let explained = error_saying(ff::Error::Bug, &said).to_string();
        let plain = error_saying(ff::Error::Bug, &[]).to_string();

        assert_eq!(
            explained,
            "FFmpeg: Internal bug, should not have happened (encoder->Init() failed with error 4)"
        );
        assert_eq!(plain, "FFmpeg: Internal bug, should not have happened");
    }

    #[test]
    fn i420_becomes_nv12_with_chroma_interleaved() {
        let mut data = vec![50; 4 * 2];
        data.extend([1, 2]);
        data.extend([3, 4]);
        let i420 = Picture::from_data(PixelFormat::I420, 4, 2, data, Instant::now()).unwrap();

        let nv12 = to_nv12(&i420);

        assert_eq!(&nv12.data[8..], &[1, 3, 2, 4]);
    }
}
