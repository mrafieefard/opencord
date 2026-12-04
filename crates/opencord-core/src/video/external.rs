//! Video through the phone's own codecs (phone P7, design §7.2: B).
//!
//! On Android and iOS, frames never reach Rust: the phone's hardware
//! decoder draws straight into a tile's view, and its hardware encoder takes
//! the camera or the screen straight from the capture. What crosses is
//! encoded H.264, both ways, and the transport's decisions: which layers to
//! encode at what bitrates, and when to send a keyframe.
//!
//! [`NativeVideo`] is that native side, as the core sees it; the phone
//! facade implements it over its C bridge. [`ExternalReceiver`] takes the
//! place of the desktop's decoding `VideoReceiver` for a track, and
//! [`ExternalSender`] the place of its encoding `VideoSender`.
//!
//! The types here build everywhere, so their tests run on Linux; `Video`
//! routes through them only on Android and iOS (and in this crate's tests),
//! once a native side is set.

use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use opencord_media::transport::{Layer, ReceivedVideo, VideoFrame};
use opencord_media::video::layers::ScreenShape;

use super::{FrameSink, lock};
use crate::api::types::CoreError;
#[cfg(any(target_os = "android", target_os = "ios", test))]
use {
    crate::api::types::{
        CameraProblem, CameraStarted, ScreenProblem, ScreenShareStarted, StreamSourceKind,
    },
    opencord_media::transport::{TrackError, TrackKind, TrackRequest},
    opencord_media::video::layers::{phone_camera_layers, screen_layers},
    std::sync::atomic::{AtomicI64, Ordering},
};

/// What a native sender captures.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SenderKind {
    Camera,
    Screen,
    /// The screen and its sound: the native side hands the sound over as
    /// PCM ([`SoundInlet`]) beside the pictures (Task 12).
    ScreenWithSound,
}

/// What a phone's screen share captures: its sound too when the share asked
/// for it and the native side can (Android 10 and up).
pub fn screen_sender_kind(has_audio: bool, support: NativeSupport) -> SenderKind {
    if has_audio && support.screen_sound {
        SenderKind::ScreenWithSound
    } else {
        SenderKind::Screen
    }
}

/// What the native side can do.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct NativeSupport {
    /// Others' cameras and screens can be decoded and shown.
    pub receive: bool,
    pub camera: bool,
    pub screen: bool,
    /// A screen share can send the screen's sound.
    pub screen_sound: bool,
}

/// The phone's own video code. Its methods are called on the core's
/// threads, never with one of the core's locks held, and return at once.
pub trait NativeVideo: Send + Sync {
    /// What it can do now.
    fn support(&self) -> NativeSupport;
    /// A new tile view, for one track; its id is the track's `texture_id`.
    fn create_view(&self) -> Option<i64>;
    /// The view's track is gone.
    fn release_view(&self, id: i64);
    /// One received picture, for the view's decoder.
    fn decode(&self, view_id: i64, video: &ReceivedVideo);
    /// Starts capturing and encoding in `layers` (lowest first: a layer's
    /// index is its number in [`Self::keyframe`] and in what comes back).
    fn start_sender(&self, id: i64, kind: SenderKind, layers: &[Layer]) -> Result<(), CoreError>;
    /// Only the layers named in `rids`, at the bitrates beside them.
    fn encode(&self, id: i64, rids: &[String], bitrates: &[u32], fps_scale: f32, size_scale: f32);
    /// The layer's next picture is a keyframe.
    fn keyframe(&self, id: i64, layer: u8);
    fn stop_sender(&self, id: i64);
}

/// The size a phone's camera is encoded at, its largest layer (Task 9:
/// 640×360 and 320×180).
pub const PHONE_CAMERA: (u32, u32) = (640, 360);

/// A phone's screen share: at most 720p and 30 fps, under whatever the
/// server allows.
const PHONE_SCREEN_MAX_PIXELS: u32 = 1280 * 720;
const PHONE_SCREEN_MAX_FPS: u32 = 30;

/// `shape` capped for a phone.
pub fn phone_screen_shape(shape: ScreenShape) -> ScreenShape {
    ScreenShape {
        max_pixels: shape.max_pixels.min(PHONE_SCREEN_MAX_PIXELS),
        fps: shape.fps.min(PHONE_SCREEN_MAX_FPS),
    }
}

/// One encoded picture of one layer, from a native encoder.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NativePicture {
    pub layer: u8,
    pub keyframe: bool,
    pub width: u16,
    pub height: u16,
    /// When it was captured, on the native side's monotonic clock: only
    /// the differences between one sender's pictures count.
    pub captured_ns: i64,
    /// NAL units without start codes.
    pub nal_units: Vec<Vec<u8>>,
}

/// A native tile view as the core's texture: pictures never come through
/// Rust, so drawing is nothing. The view is released when the last holder
/// lets go of it, which the core does outside its locks.
pub struct NativeView {
    native: Arc<dyn NativeVideo>,
    id: i64,
}

impl NativeView {
    pub fn new(native: Arc<dyn NativeVideo>, id: i64) -> Self {
        Self { native, id }
    }
}

impl FrameSink for NativeView {
    fn id(&self) -> i64 {
        self.id
    }

    fn present(&self, _width: u32, _height: u32, _rgba: Vec<u8>) {}
}

impl Drop for NativeView {
    fn drop(&mut self) {
        self.native.release_view(self.id);
    }
}

/// Someone's track decoded by the phone into its tile's view. The view
/// scales the picture itself, so the tile's size isn't needed here.
#[derive(Clone)]
pub struct ExternalReceiver {
    native: Arc<dyn NativeVideo>,
    view_id: i64,
    /// Told each keyframe's size, for `VideoSizeChanged`.
    sized: Arc<dyn Fn(u32, u32) + Send + Sync>,
}

impl ExternalReceiver {
    pub fn new(
        native: Arc<dyn NativeVideo>,
        view_id: i64,
        sized: impl Fn(u32, u32) + Send + Sync + 'static,
    ) -> Self {
        Self {
            native,
            view_id,
            sized: Arc::new(sized),
        }
    }

    pub fn view_id(&self) -> i64 {
        self.view_id
    }

    /// Hands the picture to the view's decoder.
    pub fn push(&self, video: &ReceivedVideo) {
        if let Some((width, height)) = video.size {
            (self.sized)(u32::from(width), u32::from(height));
        }
        self.native.decode(self.view_id, video);
    }
}

/// This phone's camera or screen share, encoded by the phone. Clones share
/// one sender; the native sender stops when the last clone goes.
#[derive(Clone)]
pub struct ExternalSender {
    inner: Arc<SenderInner>,
}

struct SenderInner {
    native: Arc<dyn NativeVideo>,
    id: i64,
    track_id: String,
    /// Where its frames go: the voice connection.
    out: Box<dyn Fn(VideoFrame) + Send + Sync>,
    /// A native time and the moment it stood for.
    clock: Mutex<Option<(i64, Instant)>>,
    /// Why it stopped by itself, once it did.
    stopped: Mutex<Option<String>>,
}

impl Drop for SenderInner {
    fn drop(&mut self) {
        self.native.stop_sender(self.id);
    }
}

impl ExternalSender {
    /// Starts the native sender `id` for `track_id`, in `layers`; its
    /// frames go to `out`.
    pub fn start(
        native: Arc<dyn NativeVideo>,
        id: i64,
        kind: SenderKind,
        track_id: String,
        layers: &[Layer],
        out: impl Fn(VideoFrame) + Send + Sync + 'static,
    ) -> Result<Self, CoreError> {
        native.start_sender(id, kind, layers)?;
        Ok(Self {
            inner: Arc::new(SenderInner {
                native,
                id,
                track_id,
                out: Box::new(out),
                clock: Mutex::new(None),
                stopped: Mutex::new(None),
            }),
        })
    }

    pub fn id(&self) -> i64 {
        self.inner.id
    }

    pub fn track_id(&self) -> &str {
        &self.inner.track_id
    }

    /// The transport's `Encode`: the layers someone watches, within the
    /// uplink.
    pub fn encode(&self, rids: &[String], bitrates: &[u32], fps_scale: f32, size_scale: f32) {
        self.inner
            .native
            .encode(self.inner.id, rids, bitrates, fps_scale, size_scale);
    }

    /// The transport's `KeyframeRequested`.
    pub fn keyframe(&self, layer: u8) {
        self.inner.native.keyframe(self.inner.id, layer);
    }

    /// One picture the native encoder made, sent as this sender's track.
    pub fn push(&self, picture: NativePicture) {
        let captured = self.captured(picture.captured_ns);
        (self.inner.out)(VideoFrame {
            track_id: self.inner.track_id.clone(),
            layer: picture.layer,
            keyframe: picture.keyframe,
            width: picture.width,
            height: picture.height,
            captured,
            nal_units: picture.nal_units,
        });
    }

    /// The moment a native time stands for. The first picture's time is
    /// now; later ones keep their spacing from it. A time that would be in
    /// the future, or before the first, starts the count again from now.
    fn captured(&self, native_ns: i64) -> Instant {
        let now = Instant::now();
        let mut clock = lock(&self.inner.clock);
        if let Some((base_ns, base)) = *clock
            && let Some(since) = native_ns
                .checked_sub(base_ns)
                .and_then(|since| u64::try_from(since).ok())
            && let Some(at) = base.checked_add(Duration::from_nanos(since))
            && at <= now
        {
            return at;
        }
        *clock = Some((native_ns, now));
        now
    }

    /// The camera or the projection ended by itself.
    pub fn stopped_by_itself(&self, message: String) {
        *lock(&self.inner.stopped) = Some(message);
    }

    /// Why it ended by itself, if it did.
    pub fn stopped(&self) -> Option<String> {
        lock(&self.inner.stopped).clone()
    }
}

/// This phone's camera or screen share, published.
pub struct Outgoing {
    pub request: opencord_media::transport::TrackRequest,
    pub sender: ExternalSender,
    /// A screen share's server and stream key.
    pub stream: Option<(String, String)>,
    /// A screen share's sound, when it sends it.
    pub sound: Option<NativeSound>,
}

/// A phone's screen sound (Task 12): the PCM the native side captures,
/// encoded and sent as the share's sound by the desktop's own sender
/// (`share_audio::sender`), while held.
pub struct NativeSound {
    inlet: SoundInlet,
    sender: Option<opencord_media::share_audio::sender::Sender>,
}

/// Where the native side's screen sound goes in.
#[derive(Clone)]
pub struct SoundInlet {
    frames: std::sync::mpsc::SyncSender<opencord_media::share_audio::Captured>,
    /// The next frame's position on the share's 48 kHz clock.
    position: Arc<std::sync::atomic::AtomicU64>,
}

/// Captured blocks waiting to be encoded; more are dropped (the encoder
/// is behind, never the native side's capture thread).
const SOUND_QUEUE: usize = 16;

impl NativeSound {
    /// Encodes what comes in; `heard` sees each block first (the call's
    /// echo canceller), `send` gets each Opus packet.
    pub fn start(
        heard: impl FnMut(&[f32]) + Send + 'static,
        send: impl FnMut(opencord_media::share_audio::sender::Encoded) + Send + 'static,
    ) -> Self {
        let (frames, captured) = std::sync::mpsc::sync_channel(SOUND_QUEUE);
        let sender = opencord_media::share_audio::sender::Sender::start(captured, heard, send);
        Self {
            inlet: SoundInlet {
                frames,
                position: Arc::new(std::sync::atomic::AtomicU64::new(0)),
            },
            sender: Some(sender),
        }
    }

    pub fn inlet(&self) -> SoundInlet {
        self.inlet.clone()
    }
}

impl Drop for NativeSound {
    fn drop(&mut self) {
        if let Some(sender) = self.sender.take() {
            sender.stop();
            // Joins its thread: never on the async runtime.
            std::thread::spawn(move || drop(sender));
        }
    }
}

impl SoundInlet {
    /// Interleaved stereo at 48 kHz, as captured; an odd last sample is
    /// left out. Returns at once.
    pub fn push(&self, samples: &[f32]) {
        let frames = samples.len() / 2;
        if frames == 0 {
            return;
        }
        let position = self
            .position
            .fetch_add(frames as u64, std::sync::atomic::Ordering::Relaxed);
        let _ = self.frames.try_send(opencord_media::share_audio::Captured {
            samples: samples[..frames * 2].to_vec(),
            position,
            captured: Instant::now(),
        });
    }
}

/// `Video` on phones: the routing through the native side.
#[cfg(any(target_os = "android", target_os = "ios", test))]
impl super::Video {
    /// The phone's own codecs: others' tracks are decoded, and the camera
    /// and screen encoded, by them from now on.
    pub fn set_native_video(&self, native: Arc<dyn NativeVideo>) {
        lock(&self.hub).native = Some(native);
    }

    /// What the native side can do, once there is one.
    pub fn native_support(&self) -> Option<NativeSupport> {
        let native = self.native()?;
        Some(native.support())
    }

    pub(super) fn native(&self) -> Option<Arc<dyn NativeVideo>> {
        lock(&self.hub).native.clone()
    }

    /// This phone's camera or screen share that `found` picks, to call
    /// outside the lock.
    fn native_sender(&self, found: impl Fn(&Outgoing) -> bool) -> Option<ExternalSender> {
        let hub = lock(&self.hub);
        hub.native_camera
            .iter()
            .chain(hub.native_screen.iter())
            .find(|outgoing| found(outgoing))
            .map(|outgoing| outgoing.sender.clone())
    }

    /// The native sender of this phone's track `track_id`.
    pub(super) fn native_sender_of(&self, track_id: &str) -> Option<ExternalSender> {
        self.native_sender(|outgoing| outgoing.request.track_id == track_id)
    }

    /// The native decoder of someone's track, to call outside the lock.
    pub(super) fn external_receiver(&self, track_id: &str) -> Option<ExternalReceiver> {
        lock(&self.hub)
            .tracks
            .get(track_id)
            .and_then(|remote| remote.external.clone())
    }

    /// A new native view for `track_id`, measured like the desktop's
    /// textures. Made outside the lock.
    pub(super) fn native_view(
        &self,
        native: &Arc<dyn NativeVideo>,
        track_id: &str,
    ) -> Option<Arc<dyn FrameSink>> {
        let id = native.create_view()?;
        let view: Arc<dyn FrameSink> = Arc::new(NativeView::new(Arc::clone(native), id));
        Some(self.measured(track_id, view))
    }

    /// One picture from the native sender `sender_id`, sent on the call.
    pub fn push_encoded(&self, sender_id: i64, picture: NativePicture) {
        if let Some(sender) = self.native_sender(|outgoing| outgoing.sender.id() == sender_id) {
            sender.push(picture);
        }
    }

    /// The native sender `sender_id` ended by itself; the periodic check
    /// ends its camera or screen share, with `message` when there is one.
    ///
    /// A sender still being published, or not yet known (the native side
    /// reported from inside start_sender), keeps the stop: its start then
    /// fails instead of leaving a live track with no pictures.
    pub fn native_sender_stopped(&self, sender_id: i64, message: String) {
        let mut hub = lock(&self.hub);
        let known = hub
            .native_camera
            .iter()
            .chain(hub.native_screen.iter())
            .map(|outgoing| &outgoing.sender)
            .chain(hub.native_pending.values())
            .find(|sender| sender.id() == sender_id)
            .cloned();
        match known {
            Some(sender) => {
                drop(hub);
                sender.stopped_by_itself(message);
            }
            None => {
                if hub.native_stopped_early.len() >= STOPPED_EARLY_MAX {
                    hub.native_stopped_early.clear();
                }
                hub.native_stopped_early.insert(sender_id, message);
            }
        }
    }

    /// The view's decoder needs a keyframe: its surface is new, or it lost
    /// a picture.
    pub fn view_needs_keyframe(&self, view_id: i64) {
        let track_id = lock(&self.hub)
            .tracks
            .iter()
            .find(|(_, remote)| {
                remote
                    .external
                    .as_ref()
                    .is_some_and(|receiver| receiver.view_id() == view_id)
            })
            .map(|(track_id, _)| track_id.clone());
        if let Some(track_id) = track_id
            && let Some(connection) = lock(&self.outlet).as_ref()
        {
            connection.request_keyframe(&track_id);
        }
    }

    /// Starts a native sender for `track_id`; its frames go out on the
    /// call. Outside the lock.
    fn start_native_sender(
        &self,
        native: Arc<dyn NativeVideo>,
        kind: SenderKind,
        track_id: &str,
        layers: &[Layer],
    ) -> Result<ExternalSender, CoreError> {
        static NEXT: AtomicI64 = AtomicI64::new(1);
        let id = NEXT.fetch_add(1, Ordering::Relaxed);
        let outlet = Arc::clone(&self.outlet);
        let sender = ExternalSender::start(
            native,
            id,
            kind,
            track_id.to_owned(),
            layers,
            move |frame| {
                if let Some(connection) = lock(&outlet).as_ref() {
                    connection.send_video(frame);
                }
            },
        )?;
        // Pending until its track is published: a stop the native side
        // reports meanwhile, or reported already, is kept on the sender.
        let mut hub = lock(&self.hub);
        if let Some(message) = hub.native_stopped_early.remove(&id) {
            sender.stopped_by_itself(message);
        }
        hub.native_pending.insert(id, sender.clone());
        Ok(sender)
    }

    /// The sender's start was given up: no longer pending, so dropping it
    /// stops the native side.
    fn abandon_native_sender(&self, sender: &ExternalSender) {
        lock(&self.hub).native_pending.remove(&sender.id());
    }

    /// The published camera (`screen` false) or screen share takes its
    /// place. The one it replaces is unpublished through `unpublish` and
    /// dropped (its native sender stops). When the native side said the
    /// sender stopped while it was published, nothing takes the place: the
    /// track is unpublished and the stop's message comes back.
    fn adopt_native(
        &self,
        screen: bool,
        outgoing: Outgoing,
        unpublish: impl Fn(&str),
    ) -> Result<(), String> {
        let mut hub = lock(&self.hub);
        hub.native_pending.remove(&outgoing.sender.id());
        if let Some(message) = outgoing.sender.stopped() {
            drop(hub);
            unpublish(&outgoing.request.track_id);
            drop(outgoing);
            return Err(message);
        }
        let previous = if screen {
            hub.native_screen.replace(outgoing)
        } else {
            hub.native_camera.replace(outgoing)
        };
        drop(hub);
        if let Some(previous) = previous {
            unpublish(&previous.request.track_id);
            drop(previous);
        }
        Ok(())
    }

    /// Turns the phone's camera on, in [`phone_camera_layers`], and
    /// publishes it. The phone draws its own preview (Task 9), so there is
    /// no texture; which camera is the native side's.
    pub(super) async fn start_native_camera(
        &self,
        native: Arc<dyn NativeVideo>,
    ) -> Result<CameraStarted, CoreError> {
        let _one_at_a_time = self.native_starts.lock().await;
        let Some(connection) = lock(&self.outlet).clone() else {
            return Err(super::camera_error(
                CameraProblem::NotInVoice,
                "not in a voice channel",
            ));
        };
        self.stop_camera();
        let (width, height) = PHONE_CAMERA;
        let layers = phone_camera_layers(width, height);
        let track_id = format!("camera-{:016x}", rand_id());
        let request = TrackRequest {
            track_id: track_id.clone(),
            kind: TrackKind::Camera,
            layers: layers.clone(),
        };
        let sender = self.start_native_sender(native, SenderKind::Camera, &track_id, &layers)?;
        if let Err(error) = connection.publish_track(request.clone()).await {
            self.abandon_native_sender(&sender);
            drop(sender);
            return Err(refused(error, |message| {
                super::camera_error(CameraProblem::Failed, message)
            }));
        }
        let outgoing = Outgoing {
            request,
            sender,
            stream: None,
            sound: None,
        };
        self.adopt_native(false, outgoing, |track| connection.unpublish_track(track))
            .map_err(|message| super::camera_error(CameraProblem::Failed, message))?;
        Ok(CameraStarted {
            track_id,
            texture_id: None,
            width,
            height,
        })
    }

    /// Publishes the phone's screen, `size` as the system captures it, in
    /// the layers [`phone_screen_shape`] allows, replacing any other share.
    /// The consent and the size come from the native side first (Tasks 12
    /// and 13). Its sound, when `request` asks for it and the native side
    /// can, comes as PCM through [`Self::push_screen_audio`].
    pub async fn start_native_screen(
        &self,
        size: (u32, u32),
        server_key: String,
        stream_key: String,
        request: &crate::api::types::ScreenShareRequest,
    ) -> Result<ScreenShareStarted, CoreError> {
        let Some(native) = self.native() else {
            return Err(super::screen::screen_error(
                ScreenProblem::NotSupported,
                "Screen sharing is not available on this system yet",
            ));
        };
        let _one_at_a_time = self.native_starts.lock().await;
        let Some(connection) = lock(&self.outlet).clone() else {
            return Err(super::screen::screen_error(
                ScreenProblem::NotInVoice,
                "not in a voice channel",
            ));
        };
        // One projection at a time: the share it replaces stops first, so
        // the native side never runs two (phone P7 review M3).
        if let Some(previous) = self.take_native_screen() {
            connection.unpublish_track(&previous.request.track_id);
            drop(previous);
        }
        let shape = phone_screen_shape(super::screen::shape(request));
        let layers = screen_layers(size.0, size.1, shape);
        if layers.is_empty() {
            return Err(super::screen::screen_error(
                ScreenProblem::Failed,
                "the screen has no size",
            ));
        }
        let track_id = format!("screen-{:016x}", rand_id());
        let track = TrackRequest {
            track_id: track_id.clone(),
            kind: TrackKind::Screen,
            layers: layers.clone(),
        };
        let kind = screen_sender_kind(request.has_audio, native.support());
        // The sound's encoder runs before the native side captures any.
        let sound = (kind == SenderKind::ScreenWithSound).then(|| self.native_sound());
        let sender = self.start_native_sender(native, kind, &track_id, &layers)?;
        if let Err(error) = connection.publish_track(track.clone()).await {
            self.abandon_native_sender(&sender);
            drop(sender);
            drop(sound);
            return Err(refused(error, |message| {
                super::screen::screen_error(ScreenProblem::Failed, message)
            }));
        }
        let outgoing = Outgoing {
            request: track,
            sender,
            stream: Some((server_key, stream_key.clone())),
            sound,
        };
        self.adopt_native(true, outgoing, |track| connection.unpublish_track(track))
            .map_err(|message| super::screen::screen_error(ScreenProblem::Failed, message))?;
        Ok(ScreenShareStarted {
            stream_key,
            track_id,
            texture_id: None,
            width: size.0,
            height: size.1,
            source_kind: StreamSourceKind::Screen,
            audio_app: None,
        })
    }

    /// The screen's sound, sent on the call as the desktop's is (Phase 2
    /// plan §10.5); the call's echo canceller hears it too.
    fn native_sound(&self) -> NativeSound {
        let engine = Arc::clone(&self.engine);
        let outlet = Arc::clone(&self.outlet);
        NativeSound::start(
            move |stereo: &[f32]| {
                if let Some(engine) = lock(&engine).as_ref() {
                    engine.shared_sound(stereo.to_vec());
                }
            },
            move |encoded| {
                if let Some(connection) = lock(&outlet).as_ref() {
                    connection.send_screen_audio(opencord_media::transport::EncodedScreenAudio {
                        payload: encoded.payload,
                        position: encoded.position,
                        captured: encoded.captured,
                    });
                }
            },
        )
    }

    /// The screen's sound from the native sender `sender_id`: interleaved
    /// stereo at 48 kHz. Nothing when that share sends no sound.
    pub fn push_screen_audio(&self, sender_id: i64, samples: &[f32]) {
        let inlet = lock(&self.hub)
            .native_screen
            .as_ref()
            .filter(|share| share.sender.id() == sender_id)
            .and_then(|share| share.sound.as_ref().map(NativeSound::inlet));
        if let Some(inlet) = inlet {
            inlet.push(samples);
        }
    }

    /// Takes the phone's camera out, to stop it outside the lock.
    pub(super) fn take_native_camera(&self) -> Option<Outgoing> {
        lock(&self.hub).native_camera.take()
    }

    /// Takes the phone's screen share out, to stop it outside the lock.
    pub(super) fn take_native_screen(&self) -> Option<Outgoing> {
        lock(&self.hub).native_screen.take()
    }
}

/// Early stops kept for senders the core doesn't know yet, at most.
#[cfg(any(target_os = "android", target_os = "ios", test))]
const STOPPED_EARLY_MAX: usize = 16;

/// A refused track as the core's error; `other` for anything but a refusal.
#[cfg(any(target_os = "android", target_os = "ios", test))]
fn refused(error: TrackError, other: impl FnOnce(String) -> CoreError) -> CoreError {
    match error {
        TrackError::Refused { reason, message } => CoreError::Server {
            code: crate::convert::error_code(reason),
            message,
            retry_after_ms: None,
        },
        error => other(error.to_string()),
    }
}

#[cfg(any(target_os = "android", target_os = "ios", test))]
fn rand_id() -> u64 {
    let mut bytes = [0u8; 8];
    let _ = getrandom::fill(&mut bytes);
    u64::from_ne_bytes(bytes)
}

#[cfg(test)]
mod tests {
    use std::sync::mpsc;

    use opencord_media::video::layers::screen_layers;

    use super::*;

    /// A native side that records what it was asked.
    #[derive(Default)]
    pub(crate) struct FakeNative {
        pub calls: Mutex<Vec<String>>,
        pub decoded: Mutex<Vec<(i64, String, bool, u32)>>,
        next_view: Mutex<i64>,
    }

    impl FakeNative {
        pub fn calls(&self) -> Vec<String> {
            lock(&self.calls).clone()
        }
    }

    impl NativeVideo for FakeNative {
        fn support(&self) -> NativeSupport {
            NativeSupport {
                receive: true,
                camera: true,
                screen: false,
                screen_sound: false,
            }
        }

        fn create_view(&self) -> Option<i64> {
            let mut next = lock(&self.next_view);
            *next += 1;
            lock(&self.calls).push(format!("create_view {}", 40 + *next));
            Some(40 + *next)
        }

        fn release_view(&self, id: i64) {
            lock(&self.calls).push(format!("release_view {id}"));
        }

        fn decode(&self, view_id: i64, video: &ReceivedVideo) {
            lock(&self.decoded).push((
                view_id,
                video.track_id.clone(),
                video.keyframe,
                video.timestamp,
            ));
        }

        fn start_sender(
            &self,
            id: i64,
            kind: SenderKind,
            layers: &[Layer],
        ) -> Result<(), CoreError> {
            let rids: Vec<&str> = layers.iter().map(|layer| layer.rid.as_str()).collect();
            lock(&self.calls).push(format!("start_sender {id} {kind:?} {rids:?}"));
            Ok(())
        }

        fn encode(
            &self,
            id: i64,
            rids: &[String],
            bitrates: &[u32],
            fps_scale: f32,
            size_scale: f32,
        ) {
            lock(&self.calls).push(format!(
                "encode {id} {rids:?} {bitrates:?} {fps_scale} {size_scale}"
            ));
        }

        fn keyframe(&self, id: i64, layer: u8) {
            lock(&self.calls).push(format!("keyframe {id} {layer}"));
        }

        fn stop_sender(&self, id: i64) {
            lock(&self.calls).push(format!("stop_sender {id}"));
        }
    }

    pub(crate) fn picture(layer: u8, keyframe: bool, captured_ns: i64) -> NativePicture {
        NativePicture {
            layer,
            keyframe,
            width: if layer == 0 { 320 } else { 640 },
            height: if layer == 0 { 180 } else { 360 },
            captured_ns,
            nal_units: vec![vec![0x65, layer, 1]],
        }
    }

    fn camera_layers() -> Vec<Layer> {
        opencord_media::video::layers::phone_camera_layers(PHONE_CAMERA.0, PHONE_CAMERA.1)
    }

    #[test]
    fn a_native_picture_becomes_a_frame_of_the_senders_track() {
        let native = Arc::new(FakeNative::default());
        let (out, sent) = mpsc::channel();
        let sender = ExternalSender::start(
            native.clone(),
            3,
            SenderKind::Camera,
            "camera-1".to_owned(),
            &camera_layers(),
            move |frame| out.send(frame).unwrap(),
        )
        .unwrap();

        sender.push(picture(1, true, 5_000_000_000));

        let frame = sent.try_recv().expect("the frame went out");
        assert_eq!(frame.track_id, "camera-1");
        assert_eq!((frame.layer, frame.keyframe), (1, true));
        assert_eq!((frame.width, frame.height), (640, 360));
        assert_eq!(frame.nal_units, vec![vec![0x65, 1, 1]]);
        assert_eq!(
            native.calls(),
            vec![r#"start_sender 3 Camera ["l", "m"]"#.to_owned()]
        );
        drop(sender);
        assert_eq!(native.calls().last().unwrap(), "stop_sender 3");
    }

    #[test]
    fn captured_times_keep_the_native_clocks_spacing() {
        let native = Arc::new(FakeNative::default());
        let (out, sent) = mpsc::channel();
        let sender = ExternalSender::start(
            native,
            4,
            SenderKind::Camera,
            "camera-2".to_owned(),
            &camera_layers(),
            move |frame| out.send(frame).unwrap(),
        )
        .unwrap();
        let start = 9_000_000_000;

        sender.push(picture(0, true, start));
        sender.push(picture(1, true, start));
        std::thread::sleep(Duration::from_millis(40));
        sender.push(picture(1, false, start + 33_000_000));

        let frames: Vec<VideoFrame> = sent.try_iter().collect();
        assert_eq!(
            frames[0].captured, frames[1].captured,
            "every layer of one picture has one time"
        );
        assert_eq!(
            frames[2].captured - frames[0].captured,
            Duration::from_millis(33)
        );
        assert!(frames[2].captured <= Instant::now());
    }

    #[test]
    fn a_senders_encode_and_keyframe_are_the_native_sides() {
        let native = Arc::new(FakeNative::default());
        let sender = ExternalSender::start(
            native.clone(),
            5,
            SenderKind::Camera,
            "camera-3".to_owned(),
            &camera_layers(),
            |_| {},
        )
        .unwrap();

        sender.encode(&["m".to_owned()], &[400_000], 1.0, 1.0);
        sender.keyframe(1);

        assert_eq!(
            native.calls()[1..],
            [
                r#"encode 5 ["m"] [400000] 1 1"#.to_owned(),
                "keyframe 5 1".to_owned()
            ]
        );
    }

    #[test]
    fn a_receiver_hands_pictures_to_its_view_with_their_size() {
        let native = Arc::new(FakeNative::default());
        let sizes = Arc::new(Mutex::new(Vec::new()));
        let receiver = ExternalReceiver::new(native.clone(), 42, {
            let sizes = Arc::clone(&sizes);
            move |width, height| lock(&sizes).push((width, height))
        });
        let video = |keyframe: bool, size: Option<(u16, u16)>, timestamp: u32| ReceivedVideo {
            user_id: 9,
            track_id: "camera-9".to_owned(),
            layer: 1,
            keyframe,
            size,
            timestamp,
            nal_units: vec![vec![0x65, 1]],
            arrived: Instant::now(),
        };

        receiver.push(&video(true, Some((640, 360)), 3_000));
        receiver.push(&video(false, None, 6_000));

        assert_eq!(
            *lock(&native.decoded),
            vec![
                (42, "camera-9".to_owned(), true, 3_000),
                (42, "camera-9".to_owned(), false, 6_000)
            ]
        );
        assert_eq!(*lock(&sizes), vec![(640, 360)]);
    }

    #[test]
    fn a_phone_screen_share_is_capped_at_720p30() {
        let p1080_60 = ScreenShape {
            max_pixels: 1920 * 1080,
            fps: 60,
        };
        let p480_15 = ScreenShape {
            max_pixels: 854 * 480,
            fps: 15,
        };

        assert_eq!(
            phone_screen_shape(p1080_60),
            ScreenShape {
                max_pixels: 1280 * 720,
                fps: 30
            }
        );
        // Under the cap, the server's limits stand.
        assert_eq!(phone_screen_shape(p480_15), p480_15);
        // A portrait phone's screen, 1080×2400, at the cap.
        let layers = screen_layers(1080, 2400, phone_screen_shape(p1080_60));
        let main = layers.last().unwrap();
        assert!(main.width * main.height <= 1280 * 720, "{main:?}");
        assert_eq!(main.fps, 30);
    }

    /// A native side that also calls back into `Video` from every call, as
    /// a native side may: it must not find the video's lock held.
    struct Reentering {
        fake: FakeNative,
        video: std::sync::OnceLock<std::sync::Weak<super::super::Video>>,
    }

    impl Reentering {
        fn poke(&self) {
            if let Some(video) = self.video.get().and_then(std::sync::Weak::upgrade) {
                let _ = video.camera_on();
                video.view_needs_keyframe(0);
            }
        }
    }

    impl NativeVideo for Reentering {
        fn support(&self) -> NativeSupport {
            self.poke();
            self.fake.support()
        }
        fn create_view(&self) -> Option<i64> {
            self.poke();
            self.fake.create_view()
        }
        fn release_view(&self, id: i64) {
            self.poke();
            self.fake.release_view(id);
        }
        fn decode(&self, view_id: i64, video: &ReceivedVideo) {
            self.poke();
            self.fake.decode(view_id, video);
        }
        fn start_sender(
            &self,
            id: i64,
            kind: SenderKind,
            layers: &[Layer],
        ) -> Result<(), CoreError> {
            self.poke();
            self.fake.start_sender(id, kind, layers)
        }
        fn encode(
            &self,
            id: i64,
            rids: &[String],
            bitrates: &[u32],
            fps_scale: f32,
            size_scale: f32,
        ) {
            self.poke();
            self.fake.encode(id, rids, bitrates, fps_scale, size_scale);
        }
        fn keyframe(&self, id: i64, layer: u8) {
            self.poke();
            self.fake.keyframe(id, layer);
        }
        fn stop_sender(&self, id: i64) {
            self.poke();
            self.fake.stop_sender(id);
        }
    }

    /// A video in a call, with a native side that calls back into it.
    struct Call {
        video: Arc<super::super::Video>,
        native: Arc<Reentering>,
        events: tokio::sync::mpsc::UnboundedReceiver<crate::api::types::MediaEvent>,
        _runtime: tokio::runtime::Runtime,
    }

    fn call() -> Call {
        let runtime = tokio::runtime::Builder::new_current_thread()
            .build()
            .unwrap();
        let (events, received) = tokio::sync::mpsc::unbounded_channel();
        let video = Arc::new(super::super::Video::new(runtime.handle().clone(), events));
        let native = Arc::new(Reentering {
            fake: FakeNative::default(),
            video: std::sync::OnceLock::new(),
        });
        let _ = native.video.set(Arc::downgrade(&video));
        video.set_native_video(native.clone());
        lock(&video.hub).place = Some(("server-a".to_owned(), 77));
        Call {
            video,
            native,
            events: received,
            _runtime: runtime,
        }
    }

    /// Runs `work` on its own thread and fails if it hasn't finished in
    /// five seconds: a deadlock fails the test instead of hanging it.
    fn within_five_seconds(work: impl FnOnce() + Send + 'static) {
        let (done, finished) = mpsc::channel();
        std::thread::spawn(move || {
            work();
            let _ = done.send(());
        });
        finished
            .recv_timeout(Duration::from_secs(5))
            .expect("deadlocked: the video's lock was held across a native call");
    }

    fn camera_track(track_id: &str) -> opencord_media::transport::VoiceEvent {
        opencord_media::transport::VoiceEvent::Track {
            user_id: 9,
            track: opencord_media::transport::RemoteTrack {
                track_id: track_id.to_owned(),
                kind: opencord_media::transport::TrackKind::Camera,
                layers: opencord_media::video::layers::camera_layers(1280, 720),
                available: None,
            },
        }
    }

    fn received(track_id: &str, keyframe: bool, timestamp: u32) -> ReceivedVideo {
        ReceivedVideo {
            user_id: 9,
            track_id: track_id.to_owned(),
            layer: 1,
            keyframe,
            size: keyframe.then_some((640, 360)),
            timestamp,
            nal_units: vec![vec![0x65, 1]],
            arrived: Instant::now(),
        }
    }

    fn want(track_id: &str, width: u32, height: u32) -> crate::api::types::VideoWant {
        crate::api::types::VideoWant {
            track_id: track_id.to_owned(),
            width,
            height,
        }
    }

    #[test]
    fn a_received_picture_goes_to_its_tracks_view() {
        let mut call = call();
        let video = Arc::clone(&call.video);

        within_five_seconds(move || {
            assert!(video.on_event(&camera_track("camera-9")));
            video.set_wants(vec![want("camera-9", 360, 202)]);
            let picture =
                opencord_media::transport::VoiceEvent::Video(received("camera-9", true, 3_000));
            assert!(video.on_event(&picture));
        });

        match call.events.try_recv() {
            Ok(crate::api::types::MediaEvent::VideoTrackAdded {
                track_id,
                texture_id,
                ..
            }) => {
                assert_eq!(track_id, "camera-9");
                assert_eq!(texture_id, Some(41), "the native view's id");
            }
            other => panic!("expected VideoTrackAdded, got {other:?}"),
        }
        assert_eq!(
            *lock(&call.native.fake.decoded),
            vec![(41, "camera-9".to_owned(), true, 3_000)]
        );
        match call.events.try_recv() {
            Ok(crate::api::types::MediaEvent::VideoSizeChanged {
                track_id,
                width,
                height,
            }) => {
                assert_eq!((track_id.as_str(), width, height), ("camera-9", 640, 360));
            }
            other => panic!("expected VideoSizeChanged, got {other:?}"),
        }
    }

    #[test]
    fn a_track_nobody_watches_is_not_decoded_and_a_removed_one_releases_its_view() {
        let call = call();
        let video = Arc::clone(&call.video);

        within_five_seconds(move || {
            video.on_event(&camera_track("camera-9"));
            // Watched, then scrolled away: a hidden tile wants nothing.
            video.set_wants(vec![want("camera-9", 360, 202)]);
            video.set_wants(vec![want("camera-9", 0, 0)]);
            video.on_event(&opencord_media::transport::VoiceEvent::Video(received(
                "camera-9", true, 3_000,
            )));
            video.on_event(&opencord_media::transport::VoiceEvent::TrackRemoved {
                user_id: 9,
                track_id: "camera-9".to_owned(),
            });
        });

        assert!(lock(&call.native.fake.decoded).is_empty());
        assert_eq!(
            call.native.fake.calls(),
            vec!["create_view 41".to_owned(), "release_view 41".to_owned()]
        );
    }

    /// Puts a native camera sender in the call, its frames into `out`.
    fn native_camera(
        call: &Call,
        id: i64,
        track_id: &str,
        out: impl Fn(VideoFrame) + Send + Sync + 'static,
    ) {
        let layers = camera_layers();
        let sender = ExternalSender::start(
            call.native.clone(),
            id,
            SenderKind::Camera,
            track_id.to_owned(),
            &layers,
            out,
        )
        .unwrap();
        lock(&call.video.hub).native_camera = Some(Outgoing {
            sound: None,
            request: opencord_media::transport::TrackRequest {
                track_id: track_id.to_owned(),
                kind: opencord_media::transport::TrackKind::Camera,
                layers,
            },
            sender,
            stream: None,
        });
    }

    #[test]
    fn encode_and_keyframe_requests_reach_the_native_sender() {
        let call = call();
        native_camera(&call, 21, "camera-own", |_| {});
        let video = Arc::clone(&call.video);

        within_five_seconds(move || {
            assert!(
                video.on_event(&opencord_media::transport::VoiceEvent::Encode {
                    track_id: "camera-own".to_owned(),
                    layers: vec!["m".to_owned(), "l".to_owned()],
                    bitrates: vec![450_000, 120_000],
                    fps_scale: 1.0,
                    size_scale: 1.0,
                })
            );
            assert!(
                video.on_event(&opencord_media::transport::VoiceEvent::KeyframeRequested {
                    track_id: "camera-own".to_owned(),
                    layer: 0,
                })
            );
            // Someone else's track is not ours to encode.
            video.on_event(&opencord_media::transport::VoiceEvent::KeyframeRequested {
                track_id: "camera-other".to_owned(),
                layer: 0,
            });
        });

        assert_eq!(
            call.native.fake.calls(),
            vec![
                r#"start_sender 21 Camera ["l", "m"]"#.to_owned(),
                r#"encode 21 ["m", "l"] [450000, 120000] 1 1"#.to_owned(),
                "keyframe 21 0".to_owned(),
            ]
        );
    }

    #[test]
    fn a_native_frame_goes_out_on_the_connection_with_the_senders_track() {
        let call = call();
        let (out, sent) = mpsc::channel();
        let out = Mutex::new(out);
        native_camera(&call, 22, "camera-own", move |frame| {
            lock(&out).send(frame).unwrap();
        });

        call.video.push_encoded(22, picture(1, true, 1_000));
        // A sender that isn't this call's sends nothing.
        call.video.push_encoded(23, picture(1, true, 1_000));

        let frames: Vec<VideoFrame> = sent.try_iter().collect();
        assert_eq!(frames.len(), 1);
        assert_eq!(frames[0].track_id, "camera-own");
        assert_eq!((frames[0].layer, frames[0].keyframe), (1, true));
        assert_eq!(frames[0].nal_units, vec![vec![0x65, 1, 1]]);
    }

    #[test]
    fn a_camera_the_phone_stopped_ends_and_stopping_it_stops_the_sender() {
        let call = call();
        native_camera(&call, 24, "camera-own", |_| {});
        assert!(call.video.camera_on());
        assert!(!call.video.camera_ended());

        call.video
            .native_sender_stopped(24, "The camera was disconnected".to_owned());

        assert!(call.video.camera_ended());
        let video = Arc::clone(&call.video);
        within_five_seconds(move || assert!(video.stop_camera()));
        assert!(!call.video.camera_on());
        assert_eq!(call.native.fake.calls().last().unwrap(), "stop_sender 24");
    }

    #[test]
    fn support_is_the_native_sides() {
        let call = call();

        assert_eq!(
            call.video.native_support(),
            Some(NativeSupport {
                receive: true,
                camera: true,
                screen: false,
                screen_sound: false,
            })
        );
    }

    #[test]
    fn without_a_native_side_tracks_take_the_apps_textures() {
        struct Textures;
        struct Texture;
        impl FrameSink for Texture {
            fn id(&self) -> i64 {
                7
            }
            fn present(&self, _: u32, _: u32, _: Vec<u8>) {}
        }
        impl super::super::Textures for Textures {
            fn create(&self) -> Option<Arc<dyn FrameSink>> {
                Some(Arc::new(Texture))
            }
        }
        let runtime = tokio::runtime::Builder::new_current_thread()
            .build()
            .unwrap();
        let (events, mut received) = tokio::sync::mpsc::unbounded_channel();
        let video = super::super::Video::new(runtime.handle().clone(), events);
        video.set_textures(Arc::new(Textures));
        lock(&video.hub).place = Some(("server-a".to_owned(), 77));

        video.on_event(&camera_track("camera-9"));

        assert!(video.native_support().is_none());
        match received.try_recv() {
            Ok(crate::api::types::MediaEvent::VideoTrackAdded { texture_id, .. }) => {
                assert_eq!(texture_id, Some(7));
            }
            other => panic!("expected VideoTrackAdded, got {other:?}"),
        }
    }

    #[test]
    fn a_screen_sends_its_sound_only_when_asked_and_the_phone_can() {
        let can = NativeSupport {
            screen: true,
            screen_sound: true,
            ..NativeSupport::default()
        };
        let cannot = NativeSupport {
            screen: true,
            ..NativeSupport::default()
        };

        assert_eq!(screen_sender_kind(true, can), SenderKind::ScreenWithSound);
        assert_eq!(screen_sender_kind(false, can), SenderKind::Screen);
        // Below Android 10 the share goes on without its sound.
        assert_eq!(screen_sender_kind(true, cannot), SenderKind::Screen);
    }

    #[test]
    fn the_screens_sound_reaches_the_call_as_whole_opus_frames() {
        let call = call();
        let (out, packets) = mpsc::channel();
        let sound = NativeSound::start(
            |_| {},
            move |packet| {
                let _ = out.send(packet);
            },
        );
        let layers = screen_layers(
            1280,
            720,
            phone_screen_shape(ScreenShape {
                max_pixels: 1280 * 720,
                fps: 30,
            }),
        );
        let sender = ExternalSender::start(
            call.native.clone(),
            31,
            SenderKind::ScreenWithSound,
            "screen-own".to_owned(),
            &layers,
            |_| {},
        )
        .unwrap();
        lock(&call.video.hub).native_screen = Some(Outgoing {
            request: opencord_media::transport::TrackRequest {
                track_id: "screen-own".to_owned(),
                kind: opencord_media::transport::TrackKind::Screen,
                layers,
            },
            sender,
            stream: Some(("server-a".to_owned(), "stream:77:5".to_owned())),
            sound: Some(sound),
        });

        // 10 ms blocks of a tone, as Android's capture hands them over;
        // another sender's are not this share's.
        let block: Vec<f32> = (0..480)
            .flat_map(|frame| {
                let t = frame as f32 / 48_000.0;
                let sample = 0.5 * (2.0 * std::f32::consts::PI * 440.0 * t).sin();
                [sample, sample]
            })
            .collect();
        call.video.push_screen_audio(99, &block);
        for _ in 0..10 {
            call.video.push_screen_audio(31, &block);
        }

        // 4800 frames: five 960-frame packets, in order from 0.
        let mut positions = Vec::new();
        while positions.len() < 5 {
            let packet = packets
                .recv_timeout(Duration::from_secs(5))
                .expect("a packet within five seconds");
            positions.push(packet.position);
        }
        assert_eq!(positions, vec![0, 960, 1920, 2880, 3840]);
    }

    #[test]
    fn a_share_without_sound_takes_none() {
        let call = call();
        native_camera(&call, 32, "camera-own", |_| {});

        // Nothing to send it to: no panic, nothing queued.
        call.video.push_screen_audio(32, &[0.0; 960]);
        assert!(lock(&call.video.hub).native_screen.is_none());
    }

    /// A native side whose sender stops while it starts: it reports the
    /// stop from inside start_sender, as a phone whose camera fails at
    /// once may, before the core has the sender.
    struct StopsAtOnce {
        fake: FakeNative,
        video: std::sync::OnceLock<std::sync::Weak<super::super::Video>>,
    }

    impl NativeVideo for StopsAtOnce {
        fn support(&self) -> NativeSupport {
            self.fake.support()
        }
        fn create_view(&self) -> Option<i64> {
            self.fake.create_view()
        }
        fn release_view(&self, id: i64) {
            self.fake.release_view(id);
        }
        fn decode(&self, view_id: i64, video: &ReceivedVideo) {
            self.fake.decode(view_id, video);
        }
        fn start_sender(
            &self,
            id: i64,
            kind: SenderKind,
            layers: &[Layer],
        ) -> Result<(), CoreError> {
            self.fake.start_sender(id, kind, layers)?;
            if let Some(video) = self.video.get().and_then(std::sync::Weak::upgrade) {
                video.native_sender_stopped(id, "The camera stopped working.".to_owned());
            }
            Ok(())
        }
        fn encode(
            &self,
            id: i64,
            rids: &[String],
            bitrates: &[u32],
            fps_scale: f32,
            size_scale: f32,
        ) {
            self.fake.encode(id, rids, bitrates, fps_scale, size_scale);
        }
        fn keyframe(&self, id: i64, layer: u8) {
            self.fake.keyframe(id, layer);
        }
        fn stop_sender(&self, id: i64) {
            self.fake.stop_sender(id);
        }
    }

    /// Puts `sender` in the call as its camera, as a finished start does.
    fn adopt_camera(call: &Call, sender: ExternalSender) {
        lock(&call.video.hub).native_camera = Some(Outgoing {
            request: opencord_media::transport::TrackRequest {
                track_id: sender.track_id().to_owned(),
                kind: opencord_media::transport::TrackKind::Camera,
                layers: camera_layers(),
            },
            sender,
            stream: None,
            sound: None,
        });
    }

    // Fails if a stop the native side reports before the core holds the
    // sender is lost: the camera would stay "on" with no pictures.
    #[test]
    fn a_sender_that_stops_as_it_starts_is_not_lost() {
        let call = call();
        let native = Arc::new(StopsAtOnce {
            fake: FakeNative::default(),
            video: std::sync::OnceLock::new(),
        });
        let _ = native.video.set(Arc::downgrade(&call.video));
        let sender = call
            .video
            .start_native_sender(native, SenderKind::Camera, "camera-own", &camera_layers())
            .unwrap();

        adopt_camera(&call, sender);

        assert!(
            call.video.camera_ended(),
            "the stop reported during the start is kept"
        );
    }

    // Fails if a stop the native side reports while the track is being
    // published (the round trip to the voice node) is lost.
    #[test]
    fn a_sender_that_stops_while_its_track_is_published_is_not_lost() {
        let call = call();
        let native: Arc<dyn NativeVideo> = call.native.clone();
        let sender = call
            .video
            .start_native_sender(native, SenderKind::Camera, "camera-own", &camera_layers())
            .unwrap();

        call.video
            .native_sender_stopped(sender.id(), "Another app is using the camera.".to_owned());
        adopt_camera(&call, sender);

        assert!(
            call.video.camera_ended(),
            "the stop reported during the publish is kept"
        );
    }

    fn camera_outgoing(sender: ExternalSender) -> Outgoing {
        Outgoing {
            request: opencord_media::transport::TrackRequest {
                track_id: sender.track_id().to_owned(),
                kind: opencord_media::transport::TrackKind::Camera,
                layers: camera_layers(),
            },
            sender,
            stream: None,
            sound: None,
        }
    }

    // Fails if a sender that stopped while its track was published still
    // takes the camera's place (live, with no pictures) instead of the
    // start failing with the native side's words and the track going.
    #[test]
    fn a_sender_stopped_before_it_is_adopted_fails_the_start_and_unpublishes() {
        let call = call();
        let native: Arc<dyn NativeVideo> = call.native.clone();
        let sender = call
            .video
            .start_native_sender(native, SenderKind::Camera, "camera-own", &camera_layers())
            .unwrap();
        let id = sender.id();
        call.video
            .native_sender_stopped(id, "Another app is using the camera.".to_owned());
        let unpublished = Mutex::new(Vec::new());

        let adopted = call
            .video
            .adopt_native(false, camera_outgoing(sender), |track| {
                lock(&unpublished).push(track.to_owned());
            });

        assert_eq!(adopted, Err("Another app is using the camera.".to_owned()));
        assert_eq!(*lock(&unpublished), vec!["camera-own".to_owned()]);
        assert!(!call.video.camera_on());
        assert!(
            call.native
                .fake
                .calls()
                .contains(&format!("stop_sender {id}"))
        );
        assert!(lock(&call.video.hub).native_pending.is_empty());
    }

    // Fails if a camera that replaces another leaves the other's track
    // published (a ghost track others still see) or its sender running.
    #[test]
    fn a_replaced_camera_is_unpublished_and_stopped() {
        let call = call();
        let native: Arc<dyn NativeVideo> = call.native.clone();
        let first = call
            .video
            .start_native_sender(
                native.clone(),
                SenderKind::Camera,
                "camera-first",
                &camera_layers(),
            )
            .unwrap();
        let first_id = first.id();
        let second = call
            .video
            .start_native_sender(
                native,
                SenderKind::Camera,
                "camera-second",
                &camera_layers(),
            )
            .unwrap();
        let unpublished = Mutex::new(Vec::new());
        let record = |track: &str| lock(&unpublished).push(track.to_owned());

        call.video
            .adopt_native(false, camera_outgoing(first), record)
            .unwrap();
        call.video
            .adopt_native(false, camera_outgoing(second), record)
            .unwrap();

        assert_eq!(*lock(&unpublished), vec!["camera-first".to_owned()]);
        assert!(
            call.native
                .fake
                .calls()
                .contains(&format!("stop_sender {first_id}"))
        );
        assert!(call.video.camera_on());
    }

    // Fails if two phone camera starts can run at once (both would publish).
    #[test]
    fn phone_starts_wait_for_each_other() {
        let call = call();
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_time()
            .build()
            .unwrap();
        let native: Arc<dyn NativeVideo> = call.native.clone();
        let held = call.video.native_starts.try_lock().unwrap();

        let waited = runtime.block_on(async {
            tokio::time::timeout(
                Duration::from_millis(100),
                call.video.start_native_camera(native.clone()),
            )
            .await
        });
        assert!(waited.is_err(), "a second start waits while one runs");
        drop(held);
        let done = runtime.block_on(call.video.start_native_camera(native));
        // No voice connection here: it gets through the wait and refuses.
        assert!(matches!(
            done,
            Err(CoreError::Camera {
                problem: CameraProblem::NotInVoice,
                ..
            })
        ));
    }
}
