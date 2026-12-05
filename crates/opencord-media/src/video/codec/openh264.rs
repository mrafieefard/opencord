//! Cisco's OpenH264, the software encoder (plan §7.9). Cisco's own builds
//! are covered by its H.264 patent licence only when each computer
//! downloads them from Cisco, so the library is loaded at run time rather
//! than built in: Cisco's build, fetched into the app's data folder (the
//! core does the fetching, D100) and checked against the builds the
//! bindings know, or, while developing, a system copy of the same version.

use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::OnceLock;
use std::sync::atomic::{AtomicBool, Ordering};

use openh264::OpenH264API;
use openh264::encoder::{
    BitRate, Encoder, EncoderConfig, FrameRate, IntraFramePeriod, RateControlMode, UsageType,
};
use openh264::formats::YUVBuffer;
use openh264_sys2::API;
use sha2::{Digest, Sha256};

use super::CodecError;
use crate::video::picture::{Picture, PixelFormat};

/// The version the bindings were made for.
const VERSION: (u32, u32) = (2, 6);
/// What a system copy is called.
#[cfg(not(windows))]
const SYSTEM_LIBRARIES: [&str; 2] = ["libopenh264.so.8", "libopenh264.so.7"];
/// On Windows nothing installs OpenH264, so there is no system copy to
/// find; these are the names a loose one beside the exe would have.
#[cfg(windows)]
const SYSTEM_LIBRARIES: [&str; 2] = ["openh264-2.6.0-win64.dll", "openh264.dll"];

/// Cisco's build of OpenH264 for one kind of computer.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CiscoBuild {
    /// Where Cisco serves it, compressed with bzip2.
    pub url: &'static str,
    /// What it is called unpacked.
    pub file: &'static str,
    /// The unpacked library's SHA-256, from the `openh264` crate's list of
    /// Cisco's builds (`from_blob_path` loads nothing else). Checked
    /// against Cisco's own downloads on 2026-12-01.
    sha256: &'static str,
}

#[cfg(all(target_os = "linux", target_arch = "x86_64"))]
const CISCO: Option<CiscoBuild> = Some(CiscoBuild {
    url: "https://ciscobinary.openh264.org/libopenh264-2.6.0-linux64.8.so.bz2",
    file: "libopenh264-2.6.0-linux64.8.so",
    sha256: "2f0cde7c6a6abcf5cae76942894ea42897fa677bce4ed6c91a24dd1b041d5f04",
});
#[cfg(all(target_os = "linux", target_arch = "aarch64"))]
const CISCO: Option<CiscoBuild> = Some(CiscoBuild {
    url: "https://ciscobinary.openh264.org/libopenh264-2.6.0-linux-arm64.8.so.bz2",
    file: "libopenh264-2.6.0-linux-arm64.8.so",
    sha256: "12e7b33623667cdab0e575170c147b1b36eadb77d0d2aa7ceb5afd3e58902140",
});
#[cfg(all(windows, target_arch = "x86_64"))]
const CISCO: Option<CiscoBuild> = Some(CiscoBuild {
    url: "https://ciscobinary.openh264.org/openh264-2.6.0-win64.dll.bz2",
    file: "openh264-2.6.0-win64.dll",
    sha256: "2076cb5675ec6c1a4c70e7a2a322552f547b6eeed649d6dfcd9e02a543b24691",
});
#[cfg(all(windows, target_arch = "aarch64"))]
const CISCO: Option<CiscoBuild> = Some(CiscoBuild {
    url: "https://ciscobinary.openh264.org/openh264-2.6.0-win-arm64.dll.bz2",
    file: "openh264-2.6.0-win-arm64.dll",
    sha256: "fb75103938f4f47d119b983e06334df41a803bc72fb5c46e3623f6fea5782732",
});
#[cfg(not(any(
    all(
        target_os = "linux",
        any(target_arch = "x86_64", target_arch = "aarch64")
    ),
    all(windows, any(target_arch = "x86_64", target_arch = "aarch64")),
)))]
const CISCO: Option<CiscoBuild> = None;

/// The most an unpacked build may be; Cisco's are under 2 MB.
const LARGEST_BUILD: u64 = 16 << 20;

static LIBRARY_DIR: OnceLock<PathBuf> = OnceLock::new();
/// The user's switch for Cisco's build, which Cisco's licence asks for
/// ("enable, disable, or re-enable"). Off until the app says.
static CISCO_ENABLED: AtomicBool = AtomicBool::new(false);

/// Cisco's build for this computer, if Cisco makes one.
pub fn cisco_build() -> Option<CiscoBuild> {
    CISCO
}

/// Where the app keeps Cisco's library.
pub fn set_library_dir(dir: PathBuf) {
    let _ = LIBRARY_DIR.set(dir);
}

pub fn library_dir() -> Option<&'static Path> {
    LIBRARY_DIR.get().map(PathBuf::as_path)
}

/// Whether encoders may use Cisco's build. Encoders already open keep
/// theirs until they close.
pub fn set_cisco_enabled(enabled: bool) {
    CISCO_ENABLED.store(enabled, Ordering::Relaxed);
}

pub fn cisco_enabled() -> bool {
    CISCO_ENABLED.load(Ordering::Relaxed)
}

#[derive(Debug, thiserror::Error)]
pub enum InstallError {
    #[error("Cisco has no OpenH264 build for this computer")]
    NoBuild,
    #[error("the download could not be unpacked: {0}")]
    Unpack(std::io::Error),
    #[error("the download is not Cisco's {file} (its SHA-256 is {found})")]
    NotCiscos { file: &'static str, found: String },
    #[error("it could not be saved: {0}")]
    Save(std::io::Error),
}

/// Whether Cisco's build is in `dir`, whole.
pub fn cisco_installed(dir: &Path) -> bool {
    CISCO.is_some_and(|build| installed(dir, &build))
}

/// Unpacks a download of Cisco's build into `dir`, keeping it only if it
/// is Cisco's.
pub fn install_cisco(dir: &Path, compressed: &[u8]) -> Result<PathBuf, InstallError> {
    install(dir, compressed, &CISCO.ok_or(InstallError::NoBuild)?)
}

fn installed(dir: &Path, build: &CiscoBuild) -> bool {
    std::fs::read(dir.join(build.file)).is_ok_and(|library| sha256(&library) == build.sha256)
}

fn install(dir: &Path, compressed: &[u8], build: &CiscoBuild) -> Result<PathBuf, InstallError> {
    let path = dir.join(build.file);
    // One already there stays: Windows cannot replace a loaded library.
    if installed(dir, build) {
        return Ok(path);
    }
    let mut library = Vec::new();
    // A file the user chose may be unpacked already.
    if sha256(compressed) == build.sha256 {
        library.extend_from_slice(compressed);
    } else {
        bzip2::read::BzDecoder::new(compressed)
            .take(LARGEST_BUILD + 1)
            .read_to_end(&mut library)
            .map_err(InstallError::Unpack)?;
    }
    let found = sha256(&library);
    if found != build.sha256 {
        return Err(InstallError::NotCiscos {
            file: build.file,
            found,
        });
    }
    std::fs::create_dir_all(dir).map_err(InstallError::Save)?;
    // Under another name until it is whole, so nothing loads half of it.
    let mut file = tempfile::Builder::new()
        .prefix(".download-")
        .tempfile_in(dir)
        .map_err(InstallError::Save)?;
    file.write_all(&library).map_err(InstallError::Save)?;
    file.as_file().sync_all().map_err(InstallError::Save)?;
    file.persist(&path)
        .map_err(|error| InstallError::Save(error.error))?;
    Ok(path)
}

fn sha256(bytes: &[u8]) -> String {
    Sha256::digest(bytes)
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect()
}

/// Cisco's build from `dir`, while the switch is on.
fn cisco_api(dir: Option<&Path>, enabled: bool) -> Option<OpenH264API> {
    let (build, dir) = CISCO.filter(|_| enabled).zip(dir)?;
    // Checked against Cisco's hashes before it is loaded.
    OpenH264API::from_blob_path(dir.join(build.file)).ok()
}

/// The version of Cisco's build in `dir` if it loads, whatever the switch
/// says: the check after a download. A system copy doesn't count.
pub fn cisco_version(dir: &Path) -> Option<(u32, u32)> {
    let api = cisco_api(Some(dir), true)?;
    // SAFETY: Cisco's build for this computer, checked by its hash.
    let version = unsafe { api.WelsGetCodecVersion() };
    Some((version.uMajor, version.uMinor))
}

fn api() -> Result<OpenH264API, CodecError> {
    if let Some(api) = cisco_api(library_dir(), cisco_enabled()) {
        return Ok(api);
    }
    for name in SYSTEM_LIBRARIES {
        // SAFETY: only the version is asked for before it is checked; that
        // function's signature has not changed since OpenH264 1.x.
        let Ok(api) = (unsafe { OpenH264API::from_blob_path_unchecked(name) }) else {
            continue;
        };
        // SAFETY: as above.
        let version = unsafe { api.WelsGetCodecVersion() };
        if (version.uMajor, version.uMinor) == VERSION {
            return Ok(api);
        }
    }
    Err(CodecError::Unavailable("OpenH264"))
}

/// One OpenH264 encoder, for one layer.
pub(super) struct Software {
    encoder: Encoder,
    width: u32,
    height: u32,
}

impl Software {
    pub(super) fn open(
        width: u32,
        height: u32,
        fps: u32,
        bitrate: u32,
    ) -> Result<Self, CodecError> {
        let config = EncoderConfig::new()
            .bitrate(BitRate::from_bps(bitrate))
            .max_frame_rate(FrameRate::from_hz(fps as f32))
            .usage_type(UsageType::CameraVideoRealTime)
            .rate_control_mode(RateControlMode::Bitrate)
            // It can only hold the bitrate if it may skip a picture.
            .skip_frames(true)
            // Only the first picture is an IDR; later ones come on request.
            .intra_frame_period(IntraFramePeriod::from_num_frames(0))
            // Nor on a scene change, which a source that dropped frames
            // looks like: an IDR nobody asked for is a burst of bitrate.
            .scene_change_detect(false);
        let encoder = Encoder::with_api_config(api()?, config)
            .map_err(|error| CodecError::OpenH264(error.to_string()))?;
        Ok(Self {
            encoder,
            width,
            height,
        })
    }

    /// The picture as an Annex B byte stream.
    pub(super) fn encode(
        &mut self,
        picture: &Picture,
        keyframe: bool,
    ) -> Result<Vec<u8>, CodecError> {
        if (picture.width, picture.height) != (self.width, self.height) {
            return Err(CodecError::WrongPicture);
        }
        if keyframe {
            self.encoder.force_intra_frame();
        }
        let buffer =
            YUVBuffer::from_vec(to_i420(picture), self.width as usize, self.height as usize);
        let stream = self
            .encoder
            .encode(&buffer)
            .map_err(|error| CodecError::OpenH264(error.to_string()))?;
        Ok(stream.to_vec())
    }
}

fn to_i420(picture: &Picture) -> Vec<u8> {
    if picture.format == PixelFormat::I420 {
        return picture.data.clone();
    }
    let luma = picture.width as usize * picture.height as usize;
    let mut data = Vec::with_capacity(picture.data.len());
    data.extend_from_slice(&picture.data[..luma]);
    let chroma = &picture.data[luma..];
    data.extend(chroma.iter().step_by(2));
    data.extend(chroma.iter().skip(1).step_by(2));
    data
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Instant;

    fn compressed(bytes: &[u8]) -> Vec<u8> {
        let mut encoder = bzip2::write::BzEncoder::new(Vec::new(), bzip2::Compression::default());
        encoder.write_all(bytes).unwrap();
        encoder.finish().unwrap()
    }

    fn build_of(library: &[u8]) -> CiscoBuild {
        CiscoBuild {
            url: "https://example.invalid/library.bz2",
            file: "libopenh264-test.so",
            sha256: Box::leak(sha256(library).into_boxed_str()),
        }
    }

    fn files_in(dir: &Path) -> Vec<String> {
        let mut names: Vec<String> = std::fs::read_dir(dir)
            .map(|entries| {
                entries
                    .flatten()
                    .map(|entry| entry.file_name().to_string_lossy().into_owned())
                    .collect()
            })
            .unwrap_or_default();
        names.sort();
        names
    }

    #[test]
    fn a_download_that_is_cisco_s_build_is_kept_under_its_name() {
        let dir = tempfile::tempdir().unwrap();
        let library = b"a library".to_vec();
        let build = build_of(&library);

        let path = install(dir.path(), &compressed(&library), &build).unwrap();

        assert_eq!(path, dir.path().join(build.file));
        assert_eq!(std::fs::read(&path).unwrap(), library);
        assert_eq!(files_in(dir.path()), [build.file]);
        assert!(installed(dir.path(), &build));
    }

    #[test]
    fn a_download_that_is_not_cisco_s_build_leaves_nothing_behind() {
        let dir = tempfile::tempdir().unwrap();
        let build = build_of(b"Cisco's library");

        let error = install(dir.path(), &compressed(b"something else"), &build).unwrap_err();

        assert!(matches!(error, InstallError::NotCiscos { .. }), "{error}");
        assert!(files_in(dir.path()).is_empty());
    }

    #[test]
    fn an_unpacked_build_is_kept_too() {
        let dir = tempfile::tempdir().unwrap();
        let build = build_of(b"a library");

        install(dir.path(), b"a library", &build).unwrap();

        assert!(installed(dir.path(), &build));
    }

    #[test]
    fn a_download_that_is_not_bzip2_is_refused() {
        let dir = tempfile::tempdir().unwrap();
        let build = build_of(b"Cisco's library");

        let error = install(dir.path(), b"<html>not found</html>", &build).unwrap_err();

        assert!(matches!(error, InstallError::Unpack(_)), "{error}");
        assert!(files_in(dir.path()).is_empty());
    }

    #[test]
    fn a_damaged_copy_is_replaced_and_a_whole_one_kept() {
        let dir = tempfile::tempdir().unwrap();
        let library = b"a library".to_vec();
        let build = build_of(&library);
        std::fs::write(dir.path().join(build.file), b"half a lib").unwrap();
        assert!(!installed(dir.path(), &build));

        install(dir.path(), &compressed(&library), &build).unwrap();
        assert!(installed(dir.path(), &build));

        // Whole now, so a second download is not even unpacked.
        install(dir.path(), b"not bzip2", &build).unwrap();
        assert_eq!(std::fs::read(dir.path().join(build.file)).unwrap(), library);
    }

    /// The user's switch is off: Cisco's build is not loaded even when the
    /// folder has one.
    #[test]
    fn cisco_s_build_is_not_loaded_while_the_switch_is_off() {
        let Some(build) = cisco_build() else {
            return;
        };
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join(build.file), b"whatever").unwrap();

        assert!(cisco_api(Some(dir.path()), false).is_none());
        assert!(cisco_api(None, true).is_none());
    }

    #[test]
    fn the_download_is_this_computer_s_build_from_cisco() {
        let Some(build) = cisco_build() else {
            return;
        };
        assert_eq!(
            build.url,
            format!("https://ciscobinary.openh264.org/{}.bz2", build.file)
        );
    }

    #[test]
    fn nv12_chroma_is_split_into_two_planes() {
        let mut data = vec![50; 8];
        data.extend([1, 2, 3, 4]);
        let nv12 = Picture::from_data(PixelFormat::Nv12, 4, 2, data, Instant::now()).unwrap();

        assert_eq!(&to_i420(&nv12)[8..], &[1, 3, 2, 4]);
    }

    /// A picture that jumps, as when frames are dropped, still gets no IDR
    /// of its own.
    #[test]
    fn a_jumpy_source_gets_keyframes_only_on_request() {
        use crate::video::codec::{NAL_IDR, annexb, nal_type};
        use crate::video::pattern::scene;

        let Ok(mut encoder) = Software::open(640, 360, 30, 500_000) else {
            eprintln!("skipped: no OpenH264 here");
            return;
        };
        let start = Instant::now();
        let keyframes: Vec<u64> = (0..40)
            .filter(|&number| {
                let picture = scene(640, 360, number * 10, start);
                let stream = encoder.encode(&picture, number == 0).unwrap();
                annexb::split(&stream)
                    .iter()
                    .any(|unit| nal_type(unit) == Some(NAL_IDR))
            })
            .collect();

        assert_eq!(keyframes, [0]);
    }
}
