//! This device's screen share (Phase 2 plan §9): a source picked (the
//! system's picker, or Opencord's own where the system has none) and
//! captured by this system's backend (`opencord_media::video::screen`),
//! published as a screen track and sent in its layers. The streamer's own tile shows a small,
//! slow preview (plan §9.4). Going live on the main server is the
//! client's part; this is the media.

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{Receiver, sync_channel};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use opencord_common::video::ScreenPreset;
use opencord_media::share_audio::{self, Capture, Source, sender::Encoded};
use opencord_media::transport::{EncodedScreenAudio, TrackError, TrackKind, TrackRequest};
use opencord_media::video::camera::RawFrame;
use opencord_media::video::layers::{ScreenShape, screen_layers};
use opencord_media::video::screen::{
    self as screens, ScreenError, SourceKind, StartRequest, WindowSound,
};
use opencord_media::video::sender::VideoSender;

use super::{Outlet, Video, lock};
use crate::api::types::{
    CoreError, ScreenProblem, ScreenShareRequest, ScreenShareResolution, ScreenShareStarted,
    StreamSourceKind,
};

/// The streamer's own preview is drawn this often at most.
const PREVIEW_EVERY: Duration = Duration::from_millis(200);
/// And this large until its tile says.
const PREVIEW: (u32, u32) = (480, 270);

pub(super) struct Share {
    /// The call it is in.
    pub server_key: String,
    /// That call's connection, while it has one.
    pub outlet: Outlet,
    pub stream_key: String,
    pub request: TrackRequest,
    pub sender: VideoSender,
    pub kind: StreamSourceKind,
    pub size: (u32, u32),
    pub preview_size: Arc<Mutex<(u32, u32)>>,
    /// The voice node stopped its track.
    pub stopped: bool,
    /// Its call does not have the microphone: the capture goes on, but
    /// nothing is encoded or sent (spec §3.9).
    pub paused: bool,
    /// The same for its sound, which its own thread sends.
    sound_paused: Arc<AtomicBool>,
    /// The capture, and with it the system's sharing session.
    capture: Box<dyn ScreenCapture>,
    /// What sound is shared (plan §10.1): a screen's everything but
    /// Opencord, a window's chosen app.
    audio_source: Source,
    audio: Option<ScreenAudio>,
}

/// The shared sound: captured and sent while held.
struct ScreenAudio {
    capture: Capture,
    _sender: share_audio::sender::Sender,
}

/// What captures the shared screen or window: the system, or a test's
/// stand-in. Dropped, it stops.
pub(crate) trait ScreenCapture: Send {
    /// The source's size when capture started.
    fn size(&self) -> (u32, u32);
    /// Whether capture has ended: the source went away.
    fn finished(&self) -> bool;
}

impl ScreenCapture for screens::Capture {
    fn size(&self) -> (u32, u32) {
        screens::Capture::size(self)
    }

    fn finished(&self) -> bool {
        screens::Capture::finished(self)
    }
}

/// A source chosen and capturing, not live yet.
pub(crate) struct Pending {
    capture: Box<dyn ScreenCapture>,
    frames: Receiver<RawFrame>,
    pub kind: StreamSourceKind,
    /// For sharing the same source again without the picker.
    pub restore_token: Option<String>,
    /// A window's app, when the system says which it is.
    sound: Option<WindowSound>,
}

/// A screen share gone live.
pub(crate) struct Live {
    pub started: ScreenShareStarted,
    /// The call's share it replaced, by server and stream key, when that
    /// was another stream: the server still has it.
    pub replaced: Option<(String, String)>,
}

#[cfg(test)]
impl Pending {
    /// A screen of `size` captured by a stand-in that sends nothing until
    /// the test does, on the sender returned.
    pub(crate) fn stand_in(size: (u32, u32)) -> (Self, std::sync::mpsc::SyncSender<RawFrame>) {
        struct StandIn((u32, u32));

        impl ScreenCapture for StandIn {
            fn size(&self) -> (u32, u32) {
                self.0
            }

            fn finished(&self) -> bool {
                false
            }
        }

        let (frames, received) = sync_channel(4);
        let pending = Self {
            capture: Box::new(StandIn(size)),
            frames: received,
            kind: StreamSourceKind::Screen,
            restore_token: None,
            sound: None,
        };
        (pending, frames)
    }
}

pub(crate) fn screen_error(problem: ScreenProblem, message: impl Into<String>) -> CoreError {
    CoreError::Screen {
        problem,
        message: message.into(),
    }
}

pub(crate) fn problem(error: ScreenError) -> CoreError {
    let problem = match error {
        ScreenError::NotSupported => ScreenProblem::NotSupported,
        ScreenError::Cancelled => ScreenProblem::Cancelled,
        ScreenError::Denied => ScreenProblem::Denied,
        ScreenError::Failed(_) => ScreenProblem::Failed,
    };
    screen_error(problem, error.to_string())
}

/// What a preset and frame rate allow.
pub(crate) fn shape(request: &ScreenShareRequest) -> ScreenShape {
    let preset = match request.resolution {
        ScreenShareResolution::P480 => ScreenPreset::P480,
        ScreenShareResolution::P720 => ScreenPreset::P720,
        ScreenShareResolution::P1080 => ScreenPreset::P1080,
        ScreenShareResolution::P1440 => ScreenPreset::P1440,
        ScreenShareResolution::Source => ScreenPreset::Source,
    };
    ScreenShape {
        max_pixels: preset.max_pixels(),
        fps: request.fps,
    }
}

/// Picks the source (the system's picker, unless `restore_token` still
/// names one; or `source_id` from Opencord's own) and starts capturing it.
pub(crate) async fn pick(
    shape: ScreenShape,
    restore_token: Option<String>,
    source_id: Option<String>,
) -> Result<Pending, CoreError> {
    let (frames, received) = sync_channel(4);
    let request = StartRequest {
        fps: shape.fps,
        max_pixels: shape.max_pixels,
        restore_token,
        source_id,
    };
    let (capture, picked) = screens::start(request, frames).await.map_err(problem)?;
    let kind = match picked.kind {
        SourceKind::Window => StreamSourceKind::Window,
        SourceKind::Screen => StreamSourceKind::Screen,
    };
    Ok(Pending {
        capture: Box::new(capture),
        frames: received,
        kind,
        restore_token: picked.restore_token,
        sound: picked.sound,
    })
}

/// Publishes a screen track for `pending` and sends it; the share replaces
/// the call's own, if it has one.
pub(super) async fn publish(
    video: &Video,
    pending: Pending,
    server_key: String,
    stream_key: String,
    request: ScreenShareRequest,
) -> Result<Live, CoreError> {
    let outlet = video.outlet(&server_key);
    let Some(connection) = lock(&outlet).clone() else {
        drop_later(pending);
        return Err(screen_error(
            ScreenProblem::NotInVoice,
            "not in a voice channel",
        ));
    };
    let shape = shape(&request);
    let size = pending.capture.size();
    let layers = screen_layers(size.0, size.1, shape);
    let track_id = format!("screen-{:016x}", rand_id());
    let track = TrackRequest {
        track_id: track_id.clone(),
        kind: TrackKind::Screen,
        layers: layers.clone(),
    };
    let preview = lock(&video.hub)
        .textures
        .as_ref()
        .and_then(|textures| textures.create())
        .map(|sink| video.measured(&track_id, sink));
    let texture_id = preview.as_ref().map(|preview| preview.id());
    let preview_size = Arc::new(Mutex::new(PREVIEW));
    let sending_to = Arc::clone(&outlet);
    let sender = VideoSender::screen(
        track_id.clone(),
        layers,
        shape,
        pending.frames,
        move |frame| {
            if let Some(connection) = lock(&sending_to).as_ref() {
                connection.send_video(frame);
            }
        },
        slowly(super::camera::preview_drawer(
            preview,
            Arc::clone(&preview_size),
        )),
    );

    // A window's sound is its app's. Where the system doesn't say which app
    // that is, it waits until one is chosen (plan §10.4, "Sound from").
    let audio_app = pending.sound.as_ref().map(|sound| sound.app.clone());
    let audio_source = match (pending.kind, pending.sound) {
        (StreamSourceKind::Screen, _) => Source::Everything,
        (StreamSourceKind::Window, Some(sound)) => sound.source,
        (StreamSourceKind::Window, None) => Source::Nothing,
    };
    let sound_paused = Arc::new(AtomicBool::new(false));
    let audio = request
        .has_audio
        .then(|| start_audio(audio_source.clone(), &outlet, &video.engine, &sound_paused))
        .flatten();

    let share = Share {
        server_key: server_key.clone(),
        outlet,
        stream_key: stream_key.clone(),
        request: track.clone(),
        sender,
        kind: pending.kind,
        size,
        preview_size,
        stopped: false,
        paused: false,
        sound_paused,
        capture: pending.capture,
        audio_source,
        audio,
    };
    if let Err(error) = connection.publish_track(track).await {
        drop_later(share);
        return Err(match error {
            TrackError::Refused { reason, message } => CoreError::Server {
                code: crate::convert::error_code(reason),
                message,
                retry_after_ms: None,
            },
            other => screen_error(ScreenProblem::Failed, other.to_string()),
        });
    }
    let previous = lock(&video.hub).screens.insert(server_key.clone(), share);
    let mut replaced = None;
    if let Some(previous) = previous {
        // This call's share until now: a new source replaces it.
        if let Some(connection) = lock(&previous.outlet).as_ref() {
            connection.unpublish_track(&previous.request.track_id);
        }
        // In the same stream it keeps the stream and its viewers; another
        // stream is over, and its server must hear so.
        if previous.stream_key != stream_key {
            replaced = Some((server_key.clone(), previous.stream_key.clone()));
        }
        drop_later(previous);
    }
    let started = ScreenShareStarted {
        stream_key,
        track_id,
        texture_id,
        width: size.0,
        height: size.1,
        source_kind: pending.kind,
        audio_app,
    };
    Ok(Live { started, replaced })
}

/// Hands the shared sound to the echo canceller while its share is live.
/// With a share in each call, the paused ones capture the same desktop
/// sound, which would be in the reference twice.
pub(super) fn to_echo_canceller(paused: &AtomicBool, stereo: &[f32], hear: impl FnOnce(Vec<f32>)) {
    if !paused.load(Ordering::Relaxed) {
        hear(stereo.to_vec());
    }
}

/// Captures the shared sound (on Linux from the session's PipeWire: the
/// portal's connection shows only the screen) and sends it on its own
/// stream; the call's echo canceller hears it too (plan §10.6). A share goes on
/// without its sound when this fails.
fn start_audio(
    source: Source,
    outlet: &Outlet,
    engine: &super::Engine,
    paused: &Arc<AtomicBool>,
) -> Option<ScreenAudio> {
    let (captured, frames) = sync_channel(8);
    let capture = match Capture::start(source, captured) {
        Ok(capture) => capture,
        Err(error) => {
            tracing::warn!(%error, "screen audio capture could not start");
            return None;
        }
    };
    let outlet = Arc::clone(outlet);
    let engine = Arc::clone(engine);
    let paused = Arc::clone(paused);
    let heard = Arc::clone(&paused);
    let sender = share_audio::sender::Sender::start(
        frames,
        move |stereo: &[f32]| {
            to_echo_canceller(&heard, stereo, |sound| {
                if let Some(engine) = lock(&engine).as_ref() {
                    engine.shared_sound(sound);
                }
            });
        },
        move |encoded: Encoded| {
            if paused.load(Ordering::Relaxed) {
                return;
            }
            if let Some(connection) = lock(&outlet).as_ref() {
                connection.send_screen_audio(EncodedScreenAudio {
                    payload: encoded.payload,
                    position: encoded.position,
                    captured: encoded.captured,
                });
            }
        },
    );
    Some(ScreenAudio {
        capture,
        _sender: sender,
    })
}

/// A window share's sound comes from `app` from now on (none: silence).
pub(super) fn share_audio_from(share: &mut Share, app: Option<String>) {
    let source = app.map_or(Source::Nothing, Source::App);
    if let Some(audio) = &share.audio {
        audio.capture.share(source.clone());
    }
    share.audio_source = source;
}

/// Starts or stops the sound of `server_key`'s share, as `has_audio` now
/// says.
fn follow_audio(video: &Video, server_key: &str, has_audio: bool) {
    let mut hub = lock(&video.hub);
    let Some(share) = hub.screens.get_mut(server_key) else {
        return;
    };
    match (has_audio, share.audio.is_some()) {
        (true, false) => {
            share.audio = start_audio(
                share.audio_source.clone(),
                &share.outlet,
                &video.engine,
                &share.sound_paused,
            );
        }
        (false, true) => {
            if let Some(audio) = share.audio.take() {
                drop_later(audio);
            }
        }
        _ => {}
    }
}

/// A new quality for `server_key`'s share: a new track in the new layers,
/// then the old one goes. The sound follows `has_audio`.
pub(super) async fn reshape(
    video: &Video,
    server_key: &str,
    request: ScreenShareRequest,
) -> Result<(), CoreError> {
    follow_audio(video, server_key, request.has_audio);
    let not_live = || screen_error(ScreenProblem::Failed, "not sharing a screen");
    let (outlet, size) = lock(&video.hub)
        .screens
        .get(server_key)
        .map(|share| (Arc::clone(&share.outlet), share.size))
        .ok_or_else(not_live)?;
    let connection = lock(&outlet).clone().ok_or_else(not_live)?;
    let shape = shape(&request);
    let layers = screen_layers(size.0, size.1, shape);
    let unchanged = lock(&video.hub)
        .screens
        .get(server_key)
        .is_some_and(|share| share.request.layers == layers);
    if unchanged {
        // Only the sound changed.
        return Ok(());
    }
    let track = TrackRequest {
        track_id: format!("screen-{:016x}", rand_id()),
        kind: TrackKind::Screen,
        layers: layers.clone(),
    };
    connection
        .publish_track(track.clone())
        .await
        .map_err(|error| screen_error(ScreenProblem::Failed, error.to_string()))?;
    let mut hub = lock(&video.hub);
    let Some(share) = hub.screens.get_mut(server_key) else {
        connection.unpublish_track(&track.track_id);
        return Err(not_live());
    };
    share.sender.reshape(track.track_id.clone(), layers, shape);
    let old = std::mem::replace(&mut share.request, track);
    connection.unpublish_track(&old.track_id);
    Ok(())
}

impl Share {
    /// Pauses or goes on (spec §3.9): the capture stays open, so going on
    /// needs no picker; going on starts with a keyframe.
    pub fn pause(&mut self, paused: bool) {
        self.paused = paused;
        self.sender.pause(paused);
        self.sound_paused.store(paused, Ordering::Relaxed);
    }
}

/// Draws only every [`PREVIEW_EVERY`]: the streamer's own preview is
/// small and slow, so it does not mirror itself (plan §9.4).
fn slowly(
    mut draw: impl FnMut(&opencord_media::video::picture::Picture) + Send + 'static,
) -> impl FnMut(&opencord_media::video::picture::Picture) + Send + 'static {
    let mut drawn: Option<Instant> = None;
    move |picture| {
        let now = Instant::now();
        if drawn.is_some_and(|at| now.saturating_duration_since(at) < PREVIEW_EVERY) {
            return;
        }
        drawn = Some(now);
        draw(picture);
    }
}

/// Whether a share has ended by itself: its source went, or the node
/// stopped its track. Says why.
pub(super) fn ended(share: &Share) -> Option<&'static str> {
    if share.stopped {
        return Some("The screen share was stopped");
    }
    if !share.capture.finished() && !share.sender.finished() {
        return None;
    }
    Some(match share.kind {
        StreamSourceKind::Window => "The shared window was closed",
        StreamSourceKind::Screen => "The shared screen is no longer available",
    })
}

/// Joins a share's threads off the async runtime.
pub(super) fn drop_later<T: Send + 'static>(value: T) {
    std::thread::spawn(move || drop(value));
}

fn rand_id() -> u64 {
    let mut bytes = [0u8; 8];
    let _ = getrandom::fill(&mut bytes);
    u64::from_ne_bytes(bytes)
}
