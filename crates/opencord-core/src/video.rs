//! Video in the core (Phase 2 plan §7.8-7.11, §8): this device's camera,
//! and others' tracks drawn into the app's textures at the size of their
//! tiles. Cameras, encoders and decoders exist on Linux only for now.

use std::collections::{BTreeMap, HashMap};
use std::sync::mpsc::SyncSender;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use futures_util::future::BoxFuture;
use opencord_media::transport::{RemoteTrack, SinkWant, TrackKind, VoiceConnection, VoiceEvent};
use opencord_media::video::camera::RawFrame;
use opencord_media::video::camera::mode::Mode;
use tokio::runtime::Handle;
use tokio::sync::mpsc;

use crate::api::types::{CameraProblem, CoreError, MediaEvent, VideoTrackKind, VideoWant};
use crate::media::MediaNotice;

pub(crate) mod background;
#[cfg(any(target_os = "linux", target_os = "macos", target_os = "windows"))]
pub mod flutter;
#[cfg(target_os = "linux")]
pub(crate) mod gl;
pub(crate) mod screen;

/// Where a track's pictures are drawn: one of the app's textures.
pub trait FrameSink: Send + Sync {
    fn id(&self) -> i64;
    /// Shows these RGBA rows from the next frame on.
    fn present(&self, width: u32, height: u32, rgba: Vec<u8>);
    /// Takes pictures still on the GPU ([`Self::present_gpu`]).
    #[cfg(target_os = "linux")]
    fn takes_gpu(&self) -> bool {
        false
    }
    /// Shows a picture the decoder left on the GPU, at `size`; `false`
    /// when it cannot, and pictures come as RGBA from then on.
    #[cfg(target_os = "linux")]
    fn present_gpu(
        &self,
        _picture: opencord_media::video::codec::dmabuf::DmaBufPicture,
        _size: (u32, u32),
    ) -> bool {
        false
    }
}

/// A sink that says when what is drawn into it changes size, so the tile
/// showing it keeps the video's shape. It wraps one of the app's textures
/// and passes every picture straight on.
///
/// The size a track is announced at is whatever its source said its
/// rectangle was: for a shared window that is more than the window draws
/// (its invisible resize border), and it stops being true the moment the
/// window is resized. What is drawn is the truth, and only this knows it.
/// Pictures arrive fitted to the tile, their shape kept, so the shape is
/// right even where the size is the tile's.
struct Measured {
    inner: Arc<dyn FrameSink>,
    drawn: Mutex<(u32, u32)>,
    changed: Box<dyn Fn(u32, u32) + Send + Sync>,
}

impl Measured {
    /// `inner` with `changed` called for each new size it is given,
    /// including the first.
    fn wrapping(
        inner: Arc<dyn FrameSink>,
        changed: impl Fn(u32, u32) + Send + Sync + 'static,
    ) -> Arc<dyn FrameSink> {
        Arc::new(Self {
            inner,
            drawn: Mutex::new((0, 0)),
            changed: Box::new(changed),
        })
    }

    fn note(&self, width: u32, height: u32) {
        if width == 0 || height == 0 {
            return;
        }
        {
            let mut drawn = lock(&self.drawn);
            if *drawn == (width, height) {
                return;
            }
            *drawn = (width, height);
        }
        (self.changed)(width, height);
    }
}

impl FrameSink for Measured {
    fn id(&self) -> i64 {
        self.inner.id()
    }

    fn present(&self, width: u32, height: u32, rgba: Vec<u8>) {
        self.note(width, height);
        self.inner.present(width, height, rgba);
    }

    #[cfg(target_os = "linux")]
    fn takes_gpu(&self) -> bool {
        self.inner.takes_gpu()
    }

    #[cfg(target_os = "linux")]
    fn present_gpu(
        &self,
        picture: opencord_media::video::codec::dmabuf::DmaBufPicture,
        size: (u32, u32),
    ) -> bool {
        self.note(size.0, size.1);
        self.inner.present_gpu(picture, size)
    }
}

/// Makes sinks for the app's engine.
pub trait Textures: Send + Sync {
    fn create(&self) -> Option<Arc<dyn FrameSink>>;
}

/// A call's voice connection, while it has one: video goes out on it.
pub(super) type Outlet = Arc<Mutex<Option<Arc<VoiceConnection>>>>;

/// A camera opened: what keeps it capturing (dropped, it stops), and what
/// it delivers.
pub(crate) struct OpenCamera {
    pub capture: Box<dyn Send>,
    pub mode: Mode,
}

/// Opens cameras: the system's, or a test's stand-in.
pub(crate) trait Cameras: Send + Sync {
    /// Starts the camera with this id, or the first one, sending its
    /// frames to `frames`. `switching`: another camera is still closing.
    fn open(
        &self,
        device_id: Option<String>,
        frames: SyncSender<RawFrame>,
        switching: bool,
    ) -> BoxFuture<'static, Result<OpenCamera, CoreError>>;
}

/// The computer's cameras.
struct SystemCameras;

impl Cameras for SystemCameras {
    fn open(
        &self,
        device_id: Option<String>,
        frames: SyncSender<RawFrame>,
        switching: bool,
    ) -> BoxFuture<'static, Result<OpenCamera, CoreError>> {
        Box::pin(async move {
            let capture = camera::open(device_id, frames, switching).await?;
            let mode = capture.mode();
            Ok(OpenCamera {
                capture: Box::new(capture),
                mode,
            })
        })
    }
}

pub struct Video {
    runtime: Handle,
    events: mpsc::UnboundedSender<MediaEvent>,
    notices: mpsc::UnboundedSender<MediaNotice>,
    /// Each call's voice connection, while it has one, by server. Taken
    /// while `hub` is held, never the other way round.
    outlets: Mutex<HashMap<String, Outlet>>,
    /// The calls' audio engine: the shared screen sound goes to its echo
    /// canceller (plan §10.6).
    engine: Engine,
    hub: Mutex<Hub>,
    cameras: Arc<dyn Cameras>,
    /// What stands behind the person in this device's camera, in any call.
    background: background::Choice,
    /// Held while a camera opens: tabs switched faster than that would
    /// open the device twice, and the second open finds it taken.
    opening: tokio::sync::Mutex<()>,
}

pub(super) type Engine = Arc<Mutex<Option<Arc<opencord_media::audio::engine::AudioEngine>>>>;

#[derive(Default)]
struct Hub {
    textures: Option<Arc<dyn Textures>>,
    /// How long each watched stream's sound waits to play, by server and
    /// streamer.
    stream_delays: HashMap<(String, i64), std::time::Duration>,
    /// Each live connection's channel, by server.
    places: HashMap<String, i64>,
    tracks: HashMap<String, Remote>,
    /// Tile sizes the app asked for, by track.
    wants: HashMap<String, (u32, u32)>,
    /// The call the microphone is with: this device's camera and screen
    /// share send only there, and pause in any other (spec §3.9).
    mic: Option<String>,
    /// This device's camera in each call that has it on, by server. Only
    /// the microphone's call captures.
    cameras: BTreeMap<String, camera::Camera>,
    /// The camera the user picked last (`None`: the system's first). A
    /// start or a resume, in any call, opens it.
    chosen_camera: Option<String>,
    /// This device's screen share in each call that has one, by server.
    /// Only the microphone's call sends; the others keep their capture.
    screens: BTreeMap<String, screen::Share>,
    /// Counts camera pauses and starts, so a resume that ends late knows
    /// whether it is still wanted.
    camera_runs: u64,
}

impl Hub {
    /// The sender of this device's camera or screen share with `track_id`.
    fn sender_of(&self, track_id: &str) -> Option<&opencord_media::video::sender::VideoSender> {
        let camera = self
            .cameras
            .values()
            .find(|camera| camera.request.track_id == track_id)
            .map(|camera| &camera.sender);
        let screen = self
            .screens
            .values()
            .find(|share| share.request.track_id == track_id)
            .map(|share| &share.sender);
        camera.or(screen)
    }

    /// What of this device's video is paused in `server_key`'s call.
    fn paused(&self, server_key: &str) -> (bool, bool) {
        let camera = self
            .cameras
            .get(server_key)
            .is_some_and(|camera| camera.paused);
        let screen = self
            .screens
            .get(server_key)
            .is_some_and(|share| share.paused);
        (camera, screen)
    }
}

struct Remote {
    /// The call it is in.
    server_key: String,
    user_id: i64,
    /// A screen share: its pictures wait for its sound.
    screen: bool,
    texture: Option<Arc<dyn FrameSink>>,
    receiver: Option<opencord_media::video::receiver::VideoReceiver>,
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

fn video_kind(kind: TrackKind) -> VideoTrackKind {
    match kind {
        TrackKind::Camera => VideoTrackKind::Camera,
        TrackKind::Screen | TrackKind::ScreenAudio => VideoTrackKind::Screen,
    }
}

/// Sends news the client or the app may no longer listen for.
fn tell<T>(to: &mpsc::UnboundedSender<T>, value: T) {
    if to.send(value).is_err() {
        tracing::debug!("video news with nobody to hear it");
    }
}

impl Video {
    pub(crate) fn new(
        runtime: Handle,
        events: mpsc::UnboundedSender<MediaEvent>,
        notices: mpsc::UnboundedSender<MediaNotice>,
    ) -> Self {
        Self::with_cameras(runtime, events, notices, Arc::new(SystemCameras))
    }

    pub(crate) fn with_cameras(
        runtime: Handle,
        events: mpsc::UnboundedSender<MediaEvent>,
        notices: mpsc::UnboundedSender<MediaNotice>,
        cameras: Arc<dyn Cameras>,
    ) -> Self {
        Self {
            runtime,
            events,
            notices,
            outlets: Mutex::new(HashMap::new()),
            engine: Arc::new(Mutex::new(None)),
            hub: Mutex::new(Hub::default()),
            cameras,
            background: background::Choice::default(),
            opening: tokio::sync::Mutex::new(()),
        }
    }

    /// `server_key`'s call's outlet, made the first time it is asked for.
    fn outlet(&self, server_key: &str) -> Outlet {
        Arc::clone(
            lock(&self.outlets)
                .entry(server_key.to_owned())
                .or_insert_with(|| Arc::new(Mutex::new(None))),
        )
    }

    /// `user_id`'s screen share sound in `server_key`'s call plays `delay`
    /// after arriving: its pictures wait as long (plan §10.5).
    pub fn set_stream_delay(&self, server_key: &str, user_id: i64, delay: std::time::Duration) {
        let mut hub = lock(&self.hub);
        hub.stream_delays
            .insert((server_key.to_owned(), user_id), delay);
        for remote in hub.tracks.values() {
            if remote.screen
                && remote.user_id == user_id
                && remote.server_key == server_key
                && let Some(receiver) = &remote.receiver
            {
                receiver.set_hold(delay);
            }
        }
    }

    /// The calls' audio engine, while there is a call.
    pub fn set_audio_engine(
        &self,
        engine: Option<Arc<opencord_media::audio::engine::AudioEngine>>,
    ) {
        *lock(&self.engine) = engine;
    }

    /// The calls that had `engine` ended (newer ones may have their own).
    pub fn release_audio_engine(&self, engine: &Arc<opencord_media::audio::engine::AudioEngine>) {
        let mut current = lock(&self.engine);
        if current
            .as_ref()
            .is_some_and(|held| Arc::ptr_eq(held, engine))
        {
            *current = None;
        }
    }

    /// Where pictures are drawn from now on (the app's engine).
    pub fn set_textures(&self, textures: Arc<dyn Textures>) {
        lock(&self.hub).textures = Some(textures);
    }

    /// Creates a new texture sink for video playback, if textures are configured.
    pub fn create_texture(&self) -> Option<Arc<dyn FrameSink>> {
        lock(&self.hub)
            .textures
            .as_ref()
            .and_then(|textures| textures.create())
    }

    /// `sink` reporting what it draws, so the tile showing `track_id`
    /// keeps the video's shape rather than the one its track was added
    /// with ([`MediaEvent::VideoSizeChanged`]).
    fn measured(&self, track_id: &str, sink: Arc<dyn FrameSink>) -> Arc<dyn FrameSink> {
        let events = self.events.clone();
        let track_id = track_id.to_owned();
        Measured::wrapping(sink, move |width, height| {
            let _ = events.send(MediaEvent::VideoSizeChanged {
                track_id: track_id.clone(),
                width,
                height,
            });
        })
    }

    /// `server_key`'s call has a live voice connection, in `channel_id`.
    /// This device's camera and screen share in that call are published on
    /// it, paused or not.
    pub fn connected(&self, server_key: &str, channel_id: i64, connection: Arc<VoiceConnection>) {
        *lock(&self.outlet(server_key)) = Some(Arc::clone(&connection));
        let mut hub = lock(&self.hub);
        hub.places.insert(server_key.to_owned(), channel_id);
        let requests = hub
            .cameras
            .get(server_key)
            .map(|camera| camera.request.clone())
            .into_iter()
            .chain(
                hub.screens
                    .get(server_key)
                    .map(|share| share.request.clone()),
            );
        for request in requests {
            let connection = Arc::clone(&connection);
            self.runtime.spawn(async move {
                if let Err(error) = connection.publish_track(request).await {
                    tracing::warn!(%error, "a track could not be published again");
                }
            });
        }
    }

    /// `server_key`'s connection is gone; others' tracks in that call with
    /// it (a new one announces them again). The camera keeps capturing.
    pub fn disconnected(&self, server_key: &str) {
        *lock(&self.outlet(server_key)) = None;
        let mut hub = lock(&self.hub);
        let ids: Vec<String> = hub
            .tracks
            .iter()
            .filter(|(_, remote)| remote.server_key == server_key)
            .map(|(track_id, _)| track_id.clone())
            .collect();
        let removed: Vec<(String, Remote)> = ids
            .into_iter()
            .filter_map(|track_id| hub.tracks.remove_entry(&track_id))
            .collect();
        let place = hub.places.remove(server_key);
        drop(hub);
        if let Some(channel_id) = place {
            for (track_id, remote) in removed {
                tell(
                    &self.events,
                    MediaEvent::VideoTrackRemoved {
                        server_key: server_key.to_owned(),
                        channel_id,
                        user_id: remote.user_id,
                        track_id,
                    },
                );
            }
        }
    }

    /// `server_key`'s call ended: its connection, tracks and delays go.
    pub fn call_ended(&self, server_key: &str) {
        self.disconnected(server_key);
        lock(&self.outlets).remove(server_key);
        lock(&self.hub)
            .stream_delays
            .retain(|(key, _), _| key != server_key);
    }

    /// Handles the transport's video news from `server_key`'s call;
    /// `false` for everything else.
    pub fn on_event(&self, server_key: &str, event: &VoiceEvent) -> bool {
        match event {
            VoiceEvent::Track { user_id, track } => self.track(server_key, *user_id, track),
            VoiceEvent::TrackRemoved { user_id, track_id } => {
                self.track_removed(server_key, *user_id, track_id)
            }
            VoiceEvent::Video(video) => {
                if let Some(receiver) = lock(&self.hub)
                    .tracks
                    .get(&video.track_id)
                    .and_then(|remote| remote.receiver.as_ref())
                {
                    receiver.push(video.clone());
                }
            }
            VoiceEvent::Encode {
                track_id,
                layers,
                bitrates,
                fps_scale,
                size_scale,
            } => {
                // The camera's or the screen share's: only the layers
                // someone watches, within the uplink.
                if let Some(sender) = lock(&self.hub).sender_of(track_id) {
                    sender.encode(layers, bitrates, *fps_scale, *size_scale);
                }
            }
            // A viewer that starts watching asks for a keyframe: without
            // one the node sends it nothing.
            VoiceEvent::KeyframeRequested { track_id, layer } => {
                if let Some(sender) = lock(&self.hub).sender_of(track_id) {
                    sender.keyframe(*layer);
                }
            }
            VoiceEvent::TrackStopped {
                track_id, message, ..
            } => {
                if let Some(share) = lock(&self.hub)
                    .screens
                    .values_mut()
                    .find(|share| share.request.track_id == *track_id)
                {
                    // The periodic check ends it, on the server too.
                    share.stopped = true;
                    return true;
                }
                let camera = {
                    let mut hub = lock(&self.hub);
                    let ours = hub
                        .cameras
                        .iter()
                        .find(|(_, camera)| camera.request.track_id == *track_id)
                        .map(|(server_key, _)| server_key.clone());
                    ours.and_then(|server_key| hub.cameras.remove(&server_key))
                };
                if let Some(camera) = camera {
                    let server_key = camera.server_key.clone();
                    camera.close();
                    tell(
                        &self.events,
                        MediaEvent::CameraStopped {
                            server_key: server_key.clone(),
                            message: message.clone(),
                        },
                    );
                    self.tell_paused(&server_key);
                }
            }
            _ => return false,
        }
        true
    }

    fn track(&self, server_key: &str, user_id: i64, track: &RemoteTrack) {
        let mut hub = lock(&self.hub);
        if hub.tracks.contains_key(&track.track_id) {
            return;
        }
        let texture = hub
            .textures
            .as_ref()
            .and_then(|textures| textures.create())
            .map(|sink| self.measured(&track.track_id, sink));
        let texture_id = texture.as_ref().map(|texture| texture.id());
        hub.tracks.insert(
            track.track_id.clone(),
            Remote {
                server_key: server_key.to_owned(),
                user_id,
                screen: track.kind == TrackKind::Screen,
                texture,
                receiver: None,
            },
        );
        if let Some(channel_id) = hub.places.get(server_key).copied() {
            let (width, height) = track
                .layers
                .iter()
                .max_by_key(|layer| layer.height)
                .map_or((16, 9), |layer| (layer.width, layer.height));
            tell(
                &self.events,
                MediaEvent::VideoTrackAdded {
                    server_key: server_key.to_owned(),
                    channel_id,
                    user_id,
                    track_id: track.track_id.clone(),
                    kind: video_kind(track.kind),
                    texture_id,
                    width,
                    height,
                },
            );
        }
        self.apply_wants(&mut hub);
    }

    fn track_removed(&self, server_key: &str, user_id: i64, track_id: &str) {
        let mut hub = lock(&self.hub);
        if hub.tracks.remove(track_id).is_none() {
            return;
        }
        if let Some(channel_id) = hub.places.get(server_key).copied() {
            tell(
                &self.events,
                MediaEvent::VideoTrackRemoved {
                    server_key: server_key.to_owned(),
                    channel_id,
                    user_id,
                    track_id: track_id.to_owned(),
                },
            );
        }
        self.apply_wants(&mut hub);
    }

    /// The tiles the app shows, and their sizes.
    pub fn set_wants(&self, wants: Vec<VideoWant>) {
        let mut hub = lock(&self.hub);
        hub.wants = wants
            .into_iter()
            .map(|want| (want.track_id, (want.width, want.height)))
            .collect();
        for camera in hub.cameras.values() {
            let size = hub.wants.get(&camera.told).copied();
            *lock(&camera.preview_size) = size.unwrap_or_default();
        }
        for share in hub.screens.values() {
            let size = hub.wants.get(&share.request.track_id).copied();
            *lock(&share.preview_size) = size.unwrap_or_default();
        }
        self.apply_wants(&mut hub);
    }

    /// Decodes what is shown, at its size; tells each call's node what to
    /// send.
    fn apply_wants(&self, hub: &mut Hub) {
        let Hub {
            tracks,
            wants,
            stream_delays,
            ..
        } = hub;
        // Every call with a connection hears what it should send, nothing
        // included.
        let mut sink_wants: HashMap<String, Vec<SinkWant>> = lock(&self.outlets)
            .keys()
            .map(|server_key| (server_key.clone(), Vec::new()))
            .collect();
        for (track_id, remote) in tracks.iter_mut() {
            let size = wants
                .get(track_id)
                .copied()
                .filter(|&(w, h)| w > 0 && h > 0);
            if let Some((_, height)) = size {
                sink_wants
                    .entry(remote.server_key.clone())
                    .or_default()
                    .push(SinkWant {
                        track_id: track_id.clone(),
                        max_height: height,
                    });
            }
            match (size, remote.texture.clone()) {
                (Some((width, height)), Some(texture)) => {
                    let receiver = remote.receiver.get_or_insert_with(|| {
                        let outlet = self.outlet(&remote.server_key);
                        let track_id = track_id.clone();
                        let lost = move || {
                            if let Some(connection) = lock(&outlet).as_ref() {
                                connection.request_keyframe(&track_id);
                            }
                        };
                        // Pictures stay on the GPU where the texture takes
                        // them (plan §7.11).
                        #[cfg(target_os = "linux")]
                        if texture.takes_gpu() {
                            let gpu = Arc::clone(&texture);
                            return opencord_media::video::receiver::VideoReceiver::start_with_gpu(
                                move |rgba| texture.present(rgba.width, rgba.height, rgba.data),
                                Box::new(move |picture, size| gpu.present_gpu(picture, size)),
                                lost,
                            );
                        }
                        opencord_media::video::receiver::VideoReceiver::start(
                            move |rgba| texture.present(rgba.width, rgba.height, rgba.data),
                            lost,
                        )
                    });
                    receiver.set_size(width, height);
                    if remote.screen
                        && let Some(delay) =
                            stream_delays.get(&(remote.server_key.clone(), remote.user_id))
                    {
                        receiver.set_hold(*delay);
                    }
                }
                _ => remote.receiver = None,
            }
        }
        for (server_key, wants) in sink_wants {
            if let Some(connection) = lock(&self.outlet(&server_key)).as_ref() {
                connection.set_sink_wants(wants);
            }
        }
    }

    /// Turns off the camera in the microphone's call; whether it was on.
    /// Other calls keep theirs.
    pub fn stop_camera(&self) -> bool {
        let mic = lock(&self.hub).mic.clone();
        mic.is_some_and(|server_key| self.stop_camera_in(&server_key))
    }

    /// Turns off the camera in `server_key`'s call; whether it was on.
    pub fn stop_camera_in(&self, server_key: &str) -> bool {
        let camera = lock(&self.hub).cameras.remove(server_key);
        let Some(camera) = camera else {
            return false;
        };
        camera.close();
        self.tell_paused(server_key);
        true
    }

    /// Turns off the camera in `server_key`'s call because the server did,
    /// and tells the app why.
    pub(crate) fn end_camera_in(&self, server_key: &str, message: &str) {
        if !self.stop_camera_in(server_key) {
            return;
        }
        tell(
            &self.events,
            MediaEvent::CameraStopped {
                server_key: server_key.to_owned(),
                message: message.to_owned(),
            },
        );
    }

    /// Publishes a picked screen in `server_key`'s call and sends it,
    /// replacing that call's share if it has one.
    pub(crate) async fn publish_screen(
        self: &Arc<Self>,
        pending: screen::Pending,
        server_key: String,
        stream_key: String,
        request: crate::api::types::ScreenShareRequest,
    ) -> Result<screen::Live, CoreError> {
        let started = screen::publish(self, pending, server_key, stream_key, request).await;
        self.apply_mic();
        started
    }

    /// A new quality for `server_key`'s screen share.
    pub(crate) async fn reshape_screen(
        &self,
        server_key: &str,
        request: crate::api::types::ScreenShareRequest,
    ) -> Result<(), CoreError> {
        screen::reshape(self, server_key, request).await
    }

    /// Whose sound the live window share sends: an app by name, or none.
    pub fn share_audio_from(&self, app: Option<String>) -> Result<(), CoreError> {
        let mut hub = lock(&self.hub);
        let mic = hub.mic.clone();
        let share = mic
            .and_then(|server_key| hub.screens.get_mut(&server_key))
            .ok_or_else(|| CoreError::InvalidInput {
                message: "not sharing a screen".to_owned(),
            })?;
        screen::share_audio_from(share, app);
        Ok(())
    }

    /// Ends the screen share in the microphone's call; its server and
    /// stream key, if it was on.
    pub fn stop_screen(&self) -> Option<(String, String)> {
        let mic = lock(&self.hub).mic.clone()?;
        self.stop_screen_in(&mic)
    }

    /// Ends the screen share in `server_key`'s call; its server and stream
    /// key, if it was on.
    pub fn stop_screen_in(&self, server_key: &str) -> Option<(String, String)> {
        let share = lock(&self.hub).screens.remove(server_key)?;
        if let Some(connection) = lock(&share.outlet).as_ref() {
            connection.unpublish_track(&share.request.track_id);
        }
        let keys = (share.server_key.clone(), share.stream_key.clone());
        screen::drop_later(share);
        self.tell_paused(server_key);
        Some(keys)
    }

    /// The server and stream key of the share in the microphone's call.
    pub fn screen_share(&self) -> Option<(String, String)> {
        let hub = lock(&self.hub);
        hub.mic
            .as_ref()
            .and_then(|server_key| hub.screens.get(server_key))
            .map(|share| (share.server_key.clone(), share.stream_key.clone()))
    }

    /// Whether a call other than `server_key`'s has a screen share.
    pub fn sharing_elsewhere(&self, server_key: &str) -> bool {
        lock(&self.hub).screens.keys().any(|key| key != server_key)
    }

    /// A screen share in `server_key`'s call that ended by itself (its
    /// window closed, its screen went, the node stopped it) is stopped here
    /// and reported; returns its server and stream key, for the server.
    pub fn screen_ended_in(&self, server_key: &str) -> Option<(String, String)> {
        let message = lock(&self.hub)
            .screens
            .get(server_key)
            .and_then(screen::ended)?;
        let keys = self.stop_screen_in(server_key)?;
        tell(
            &self.events,
            MediaEvent::ScreenShareStopped {
                server_key: keys.0.clone(),
                message: message.to_owned(),
            },
        );
        Some(keys)
    }

    /// `server_key`'s server ended this device's stream there (a permission
    /// or the server's maximum changed): stop sharing it here too, and say
    /// so.
    pub fn screen_ended_by_server(&self, server_key: &str, stream_key: &str) {
        let ours = lock(&self.hub)
            .screens
            .get(server_key)
            .is_some_and(|share| share.stream_key == stream_key);
        if ours && self.stop_screen_in(server_key).is_some() {
            tell(
                &self.events,
                MediaEvent::ScreenShareStopped {
                    server_key: server_key.to_owned(),
                    message: "The server ended the screen share".to_owned(),
                },
            );
        }
    }

    pub fn camera_on(&self) -> bool {
        !lock(&self.hub).cameras.is_empty()
    }

    /// Whether the camera is on in `server_key`'s call, paused or not.
    pub fn camera_on_in(&self, server_key: &str) -> bool {
        lock(&self.hub).cameras.contains_key(server_key)
    }

    /// The call the camera track `track_id` is in: the one it started in,
    /// wherever the microphone is by now.
    pub fn camera_call(&self, track_id: &str) -> Option<String> {
        lock(&self.hub)
            .cameras
            .iter()
            .find(|(_, camera)| camera.told == track_id)
            .map(|(server_key, _)| server_key.clone())
    }

    /// The encoders of the camera and screen share in the microphone's
    /// call, while on.
    pub fn encoders(&self) -> (Option<String>, Option<String>) {
        let hub = lock(&self.hub);
        let Some(mic) = &hub.mic else {
            return (None, None);
        };
        (
            hub.cameras
                .get(mic)
                .and_then(|camera| camera.sender.encoder()),
            hub.screens
                .get(mic)
                .and_then(|share| share.sender.encoder()),
        )
    }

    /// Whether the camera in `server_key`'s call is on but has stopped by
    /// itself (unplugged). One paused, or starting again, is not.
    pub fn camera_ended_in(&self, server_key: &str) -> bool {
        lock(&self.hub)
            .cameras
            .get(server_key)
            .is_some_and(|camera| camera.capturing() && camera.sender.finished())
    }

    /// Turns the camera on in the microphone's call and publishes it.
    pub async fn start_camera(
        self: &Arc<Self>,
        device_id: Option<String>,
    ) -> Result<crate::api::types::CameraStarted, CoreError> {
        let _turn = self.opening.lock().await;
        let started = camera::start(self, device_id).await;
        // The microphone may have moved while it started.
        self.apply_mic();
        started
    }

    /// The camera the user picked: every later start or resume opens it.
    /// Nothing starts now.
    pub fn choose_camera(&self, device_id: Option<String>) {
        lock(&self.hub).chosen_camera = device_id;
    }

    /// What of this device's camera and screen share is paused in
    /// `server_key`'s call: (camera, screen).
    pub fn paused(&self, server_key: &str) -> (bool, bool) {
        lock(&self.hub).paused(server_key)
    }

    /// The microphone is with `mic`'s call now: this device's camera and
    /// screen share pause in any other call and go on in it (spec §3.9).
    pub fn follow_mic(self: &Arc<Self>, mic: Option<&str>) {
        lock(&self.hub).mic = mic.map(str::to_owned);
        self.apply_mic();
    }

    /// Pauses or resumes each call's camera and screen share as the
    /// microphone's call says, and tells the client what changed.
    fn apply_mic(self: &Arc<Self>) {
        let mut changed: Vec<String> = Vec::new();
        let mut resume = None;
        {
            let mut hub = lock(&self.hub);
            let mic = hub.mic.clone();
            hub.camera_runs += 1;
            let run = hub.camera_runs;
            for (server_key, camera) in &mut hub.cameras {
                let away = mic.as_ref() != Some(server_key);
                if away && !camera.paused {
                    camera.pause(run);
                    changed.push(server_key.clone());
                } else if !away && camera.paused {
                    camera.paused = false;
                    camera.run = run;
                    resume = Some((server_key.clone(), run));
                    changed.push(server_key.clone());
                }
            }
            for (server_key, share) in &mut hub.screens {
                let away = mic.as_ref() != Some(server_key);
                if away != share.paused {
                    share.pause(away);
                    changed.push(server_key.clone());
                }
            }
        }
        if let Some((server_key, run)) = resume {
            let video = Arc::clone(self);
            self.runtime.spawn(async move {
                video.resume_camera(server_key, run).await;
            });
        }
        changed.sort();
        changed.dedup();
        for server_key in changed {
            self.tell_paused(&server_key);
        }
    }

    /// Starts `server_key`'s paused camera again, on the camera picked
    /// last; if it cannot start (unplugged, taken), it goes off as when it
    /// stops by itself.
    async fn resume_camera(&self, server_key: String, run: u64) {
        let _turn = self.opening.lock().await;
        let wanted = |hub: &Hub| {
            hub.cameras
                .get(&server_key)
                .is_some_and(|camera| camera.run == run && !camera.paused)
        };
        // Switched away again while waiting for its turn.
        let device_id = {
            let hub = lock(&self.hub);
            if !wanted(&hub) {
                return;
            }
            hub.chosen_camera.clone()
        };
        let (frames, captured) = std::sync::mpsc::sync_channel(4);
        let opened = match self.cameras.open(device_id, frames, true).await {
            // The camera picked last may give pictures of another shape.
            Ok(opened) => camera::fit(self, &server_key, opened).await,
            Err(error) => Err(error),
        };
        let mut hub = lock(&self.hub);
        let wanted = wanted(&hub);
        match opened {
            Ok((opened, reshaped)) if wanted => {
                if let Some(camera) = hub.cameras.get_mut(&server_key) {
                    if let Some(reshaped) = reshaped {
                        camera.reshaped(reshaped);
                    }
                    camera.resumed(opened.capture, captured);
                }
            }
            // Paused again, or off, meanwhile.
            Ok((opened, reshaped)) => {
                if let Some(reshaped) = reshaped {
                    reshaped.unpublish();
                }
                screen::drop_later(opened.capture);
            }
            Err(error) if wanted => {
                tracing::warn!(%error, "the camera could not start again after a pause");
                let camera = hub.cameras.remove(&server_key);
                drop(hub);
                if let Some(camera) = camera {
                    camera.close();
                    tell(
                        &self.events,
                        MediaEvent::CameraStopped {
                            server_key: server_key.clone(),
                            message: error.to_string(),
                        },
                    );
                    tell(
                        &self.notices,
                        MediaNotice::CameraOff {
                            server_key: server_key.clone(),
                        },
                    );
                    self.tell_paused(&server_key);
                }
            }
            Err(error) => {
                tracing::debug!(%error, "a camera no longer wanted could not start again");
            }
        }
    }

    /// Tells the client what is paused in `server_key`'s call now.
    fn tell_paused(&self, server_key: &str) {
        let (camera, screen) = self.paused(server_key);
        tell(
            &self.notices,
            MediaNotice::PauseChanged {
                server_key: server_key.to_owned(),
                camera,
                screen,
            },
        );
    }
}

pub(crate) fn camera_error(problem: CameraProblem, message: impl Into<String>) -> CoreError {
    CoreError::Camera {
        problem,
        message: message.into(),
    }
}

/// The cameras there are.
pub async fn cameras() -> Result<Vec<crate::api::types::CameraDevice>, CoreError> {
    opencord_media::video::camera::cameras()
        .await
        .map(|cameras| {
            cameras
                .into_iter()
                .map(|camera| crate::api::types::CameraDevice {
                    id: camera.id,
                    name: camera.name,
                })
                .collect()
        })
        .map_err(camera::problem)
}

mod camera {
    use std::sync::mpsc::{Receiver, SyncSender};
    use std::sync::{Arc, Mutex};
    use std::time::{Duration, Instant};

    use opencord_media::transport::{Layer, TrackError, TrackKind, TrackRequest};
    use opencord_media::video::background::SharedBackground;
    use opencord_media::video::camera::{CameraError, Capture, RawFrame};
    use opencord_media::video::codec::scale::Scaler;
    use opencord_media::video::layers::camera_layers;
    use opencord_media::video::sender::VideoSender;

    use super::{FrameSink, OpenCamera, Outlet, Video, camera_error, lock};
    use crate::api::types::{CameraProblem, CameraStarted, CoreError};

    /// How large the preview is drawn until the app says.
    const PREVIEW: (u32, u32) = (640, 360);

    pub(in crate::video) struct Camera {
        /// The call it is in.
        pub server_key: String,
        /// That call's connection, while it has one.
        pub outlet: Outlet,
        pub request: TrackRequest,
        /// The track the app was told of, and shows its preview under,
        /// though `request` changes when the pictures change shape.
        pub told: String,
        pub sender: VideoSender,
        pub preview_size: Arc<Mutex<(u32, u32)>>,
        preview: Option<Arc<dyn FrameSink>>,
        background: SharedBackground,
        /// What keeps the camera capturing; none while paused or starting
        /// again.
        capture: Option<Box<dyn Send>>,
        /// Not capturing: its call does not have the microphone.
        pub paused: bool,
        /// Which pause or resume it is on (`Hub::camera_runs`).
        pub run: u64,
        /// The pictures' size its layers were made for.
        size: (u32, u32),
    }

    /// A new track for a camera whose pictures changed shape, published
    /// and not yet swapped in.
    pub(in crate::video) struct Reshaped {
        request: TrackRequest,
        size: (u32, u32),
        outlet: Outlet,
    }

    impl Reshaped {
        /// Not wanted after all (the camera paused or went off meanwhile).
        pub fn unpublish(self) {
            if let Some(connection) = lock(&self.outlet).as_ref() {
                connection.unpublish_track(&self.request.track_id);
            }
        }
    }

    /// `opened`, a camera opened to resume the paused one, and a new track
    /// for it when its pictures have another size than the one published
    /// (a camera picked while paused): the old layers would stretch or
    /// upscale them. Published first, as a screen share's new quality is;
    /// the paused camera's own track goes once it is swapped in.
    pub(in crate::video) async fn fit(
        video: &Video,
        server_key: &str,
        opened: OpenCamera,
    ) -> Result<(OpenCamera, Option<Reshaped>), CoreError> {
        let size = (opened.mode.width, opened.mode.height);
        let outlet = {
            let hub = lock(&video.hub);
            match hub.cameras.get(server_key) {
                Some(camera) if camera.size != size => Arc::clone(&camera.outlet),
                _ => return Ok((opened, None)),
            }
        };
        let request = TrackRequest {
            track_id: format!("camera-{:016x}", rand_id()),
            kind: TrackKind::Camera,
            layers: camera_layers(size.0, size.1),
        };
        let connection = lock(&outlet).clone();
        let published = match connection {
            Some(connection) => connection
                .publish_track(request.clone())
                .await
                .map_err(|error| camera_error(CameraProblem::Failed, error.to_string())),
            None => Err(camera_error(
                CameraProblem::NotInVoice,
                "not in a voice channel",
            )),
        };
        if let Err(error) = published {
            std::thread::spawn(move || drop(opened));
            return Err(error);
        }
        Ok((
            opened,
            Some(Reshaped {
                request,
                size,
                outlet,
            }),
        ))
    }

    impl Camera {
        /// Stops capturing, so the camera's light goes off; the track
        /// stays published and viewers keep its last picture. The sender
        /// ends once the capture's frames stop.
        pub fn pause(&mut self, run: u64) {
            self.paused = true;
            self.run = run;
            if let Some(capture) = self.capture.take() {
                // A capture joins its threads when dropped.
                std::thread::spawn(move || drop(capture));
            }
        }

        /// Whether it is capturing.
        pub fn capturing(&self) -> bool {
            self.capture.is_some()
        }

        /// Its pictures change shape: `reshaped`'s track, already
        /// published, takes over from its own, which goes.
        pub fn reshaped(&mut self, reshaped: Reshaped) {
            let old = std::mem::replace(&mut self.request, reshaped.request);
            self.size = reshaped.size;
            if let Some(connection) = lock(&self.outlet).as_ref() {
                connection.unpublish_track(&old.track_id);
            }
        }

        /// Captures again into a new sender for its track (a new one after
        /// [`Self::reshaped`]), starting with a keyframe on every layer.
        pub fn resumed(&mut self, capture: Box<dyn Send>, frames: Receiver<RawFrame>) {
            let sender = sender(
                self.request.track_id.clone(),
                self.request.layers.clone(),
                frames,
                Arc::clone(&self.outlet),
                self.background.clone(),
                self.preview.clone(),
                Arc::clone(&self.preview_size),
            );
            let old = std::mem::replace(&mut self.sender, sender);
            std::thread::spawn(move || drop(old));
            for layer in 0..self.request.layers.len() {
                self.sender.keyframe(u8::try_from(layer).unwrap_or(u8::MAX));
            }
            self.capture = Some(capture);
        }

        /// Unpublishes it and lets it go, off the async runtime.
        pub fn close(self) {
            if let Some(connection) = lock(&self.outlet).as_ref() {
                connection.unpublish_track(&self.request.track_id);
            }
            // Joins its threads.
            std::thread::spawn(move || drop(self));
        }
    }

    pub(in crate::video) fn problem(error: CameraError) -> CoreError {
        let problem = match error {
            CameraError::NotSupported => CameraProblem::NotSupported,
            CameraError::NoCamera => CameraProblem::NoCamera,
            CameraError::Denied => CameraProblem::Denied,
            CameraError::NoUsableMode => CameraProblem::NoUsableMode,
            CameraError::Failed(_) => CameraProblem::Failed,
        };
        camera_error(problem, error.to_string())
    }

    /// A camera switched from may still be closing on its own thread for
    /// a moment (V4L2 and Media Foundation then say it is busy), so a
    /// switch tries again for up to this long.
    const SWITCH_WAIT: Duration = Duration::from_secs(1);
    const SWITCH_RETRY: Duration = Duration::from_millis(100);

    pub(in crate::video) async fn open(
        device_id: Option<String>,
        frames: SyncSender<RawFrame>,
        switching: bool,
    ) -> Result<Capture, CoreError> {
        let wait = if switching {
            SWITCH_WAIT
        } else {
            Duration::ZERO
        };
        let give_up = Instant::now() + wait;
        loop {
            match Capture::start(device_id.clone(), frames.clone()).await {
                Ok(capture) => return Ok(capture),
                Err(CameraError::Failed(_)) if Instant::now() < give_up => {
                    tokio::time::sleep(SWITCH_RETRY).await;
                }
                Err(error) => return Err(problem(error)),
            }
        }
    }

    /// The sender of a camera's track: each picture to its call's
    /// connection, and drawn into the preview first.
    fn sender(
        track_id: String,
        layers: Vec<Layer>,
        frames: Receiver<RawFrame>,
        outlet: Outlet,
        background: SharedBackground,
        preview: Option<Arc<dyn FrameSink>>,
        preview_size: Arc<Mutex<(u32, u32)>>,
    ) -> VideoSender {
        VideoSender::camera(
            track_id,
            layers,
            frames,
            background,
            move |frame| {
                if let Some(connection) = lock(&outlet).as_ref() {
                    connection.send_video(frame);
                }
            },
            preview_drawer(preview, preview_size),
        )
    }

    /// Opens the camera for `server_key`'s call and starts its sender; not
    /// published yet. `switching`: another camera is still closing.
    pub(in crate::video) async fn begin(
        video: &Video,
        server_key: String,
        device_id: Option<String>,
        switching: bool,
    ) -> Result<(Camera, CameraStarted), CoreError> {
        let (frames, captured) = std::sync::mpsc::sync_channel(4);
        let OpenCamera { capture, mode } = video.cameras.open(device_id, frames, switching).await?;
        let layers = camera_layers(mode.width, mode.height);
        let track_id = format!("camera-{:016x}", rand_id());
        let request = TrackRequest {
            track_id: track_id.clone(),
            kind: TrackKind::Camera,
            layers: layers.clone(),
        };
        let preview = lock(&video.hub)
            .textures
            .as_ref()
            .and_then(|textures| textures.create())
            .map(|sink| video.measured(&track_id, sink));
        let texture_id = preview.as_ref().map(|preview| preview.id());
        let preview_size = Arc::new(Mutex::new(PREVIEW));
        let outlet = video.outlet(&server_key);
        let sender = sender(
            track_id.clone(),
            layers,
            captured,
            Arc::clone(&outlet),
            video.background.shared(),
            preview.clone(),
            Arc::clone(&preview_size),
        );
        let camera = Camera {
            server_key,
            outlet,
            request,
            told: track_id.clone(),
            sender,
            preview_size,
            preview,
            background: video.background.shared(),
            capture: Some(capture),
            paused: false,
            run: 0,
            size: (mode.width, mode.height),
        };
        Ok((
            camera,
            CameraStarted {
                track_id,
                texture_id,
                width: mode.width,
                height: mode.height,
            },
        ))
    }

    /// Turns the camera on in the microphone's call and publishes it; other
    /// calls keep theirs, paused. One already capturing there (another
    /// camera picked) holds the device, so it closes first.
    pub(in crate::video) async fn start(
        video: &Video,
        device_id: Option<String>,
    ) -> Result<CameraStarted, CoreError> {
        let not_in_voice = || camera_error(CameraProblem::NotInVoice, "not in a voice channel");
        let server_key = {
            let mut hub = lock(&video.hub);
            // The camera started is the one picked last, here or on resume.
            hub.chosen_camera = device_id.clone();
            hub.mic.clone().ok_or_else(not_in_voice)?
        };
        let Some(connection) = lock(&video.outlet(&server_key)).clone() else {
            return Err(not_in_voice());
        };
        let (switching, capturing) = {
            let hub = lock(&video.hub);
            (
                // A pause lets its capture go on another thread: the device
                // may still be closing.
                !hub.cameras.is_empty(),
                hub.cameras
                    .get(&server_key)
                    .is_some_and(|camera| !camera.paused),
            )
        };
        if capturing {
            video.stop_camera_in(&server_key);
        }
        let (camera, started) = begin(video, server_key.clone(), device_id, switching).await?;
        if let Err(error) = connection.publish_track(camera.request.clone()).await {
            std::thread::spawn(move || drop(camera));
            return Err(match error {
                TrackError::Refused { reason, message } => CoreError::Server {
                    code: crate::convert::error_code(reason),
                    message,
                    retry_after_ms: None,
                },
                other => camera_error(CameraProblem::Failed, other.to_string()),
            });
        }
        let previous = lock(&video.hub).cameras.insert(server_key, camera);
        if let Some(previous) = previous {
            previous.close();
        }
        Ok(started)
    }

    /// Draws each camera picture into the preview at the size its tile
    /// asked for.
    pub(in crate::video) fn preview_drawer(
        preview: Option<Arc<dyn FrameSink>>,
        size: Arc<Mutex<(u32, u32)>>,
    ) -> impl FnMut(&opencord_media::video::picture::Picture) + Send + 'static {
        let mut scaler = Scaler::new();
        move |picture| {
            let Some(preview) = &preview else {
                return;
            };
            let (tile_width, tile_height) = *lock(&size);
            if tile_width == 0 || tile_height == 0 {
                return;
            }
            let scale = (f64::from(tile_width) / f64::from(picture.width))
                .min(f64::from(tile_height) / f64::from(picture.height))
                .min(1.0);
            let even = |value: f64| ((value.round() as u32) & !1).max(2);
            let (width, height) = (
                even(f64::from(picture.width) * scale),
                even(f64::from(picture.height) * scale),
            );
            if let Ok(rgba) = scaler.rgba(picture, width, height) {
                preview.present(width, height, rgba);
            }
        }
    }

    fn rand_id() -> u64 {
        let mut bytes = [0u8; 8];
        let _ = getrandom::fill(&mut bytes);
        u64::from_ne_bytes(bytes)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::api::types::CameraBackground;

    /// A texture that only remembers what it was given.
    struct Drawn(Mutex<Vec<(u32, u32)>>);

    impl FrameSink for Drawn {
        fn id(&self) -> i64 {
            7
        }

        fn present(&self, width: u32, height: u32, _rgba: Vec<u8>) {
            lock(&self.0).push((width, height));
        }
    }

    #[test]
    fn a_measured_texture_says_each_new_size_once_and_draws_them_all() {
        let inner = Arc::new(Drawn(Mutex::new(Vec::new())));
        let said = Arc::new(Mutex::new(Vec::new()));
        let sink = Measured::wrapping(Arc::clone(&inner) as Arc<dyn FrameSink>, {
            let said = Arc::clone(&said);
            move |width, height| lock(&said).push((width, height))
        });

        assert_eq!(sink.id(), 7, "the app's texture, not the wrapper");
        for size in [(1920, 1040), (1920, 1040), (1280, 720), (1280, 720)] {
            sink.present(size.0, size.1, Vec::new());
        }
        // A size nobody can draw says nothing and is passed on all the same.
        sink.present(0, 720, Vec::new());

        assert_eq!(
            *lock(&said),
            vec![(1920, 1040), (1280, 720)],
            "only the changes, and the first size among them"
        );
        assert_eq!(lock(&inner.0).len(), 5, "every picture reaches the texture");
    }

    use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
    use std::time::{Duration, Instant};

    use opencord_media::transport::{StandInCall, TrackError};
    use opencord_media::video::camera::RawFormat;

    /// A camera that sends the moving scene at 30 fps while open, and
    /// fails every open from `fail_from` on.
    struct FakeCameras {
        opened: AtomicUsize,
        open_now: Arc<AtomicUsize>,
        fail_from: usize,
        /// The device each open asked for, in order.
        devices: Mutex<Vec<Option<String>>>,
        /// How long each open takes, in milliseconds.
        slow: AtomicUsize,
        /// Opens under way now, and the most there were at once: a real
        /// camera can only be opened once at a time.
        opening: Arc<AtomicUsize>,
        most_opening: Arc<AtomicUsize>,
    }

    struct FakeCapture {
        stop: Arc<AtomicBool>,
        open_now: Arc<AtomicUsize>,
    }

    impl Drop for FakeCapture {
        fn drop(&mut self) {
            self.stop.store(true, Ordering::SeqCst);
            self.open_now.fetch_sub(1, Ordering::SeqCst);
        }
    }

    const SIZE: (u32, u32) = (320, 180);
    /// A camera whose pictures are 4:3, and their size.
    const SQUARER: &str = "usb-4x3";
    const SQUARER_SIZE: (u32, u32) = (240, 180);

    impl Cameras for FakeCameras {
        fn open(
            &self,
            device_id: Option<String>,
            frames: SyncSender<RawFrame>,
            _switching: bool,
        ) -> BoxFuture<'static, Result<OpenCamera, CoreError>> {
            // One camera of another shape, as a 4:3 webcam beside a 16:9 one.
            let size = if device_id.as_deref() == Some(SQUARER) {
                SQUARER_SIZE
            } else {
                SIZE
            };
            lock(&self.devices).push(device_id);
            let index = self.opened.fetch_add(1, Ordering::SeqCst);
            let fails = index >= self.fail_from;
            let open_now = Arc::clone(&self.open_now);
            let slow = Duration::from_millis(self.slow.load(Ordering::SeqCst) as u64);
            let opening = Arc::clone(&self.opening);
            let most_opening = Arc::clone(&self.most_opening);
            Box::pin(async move {
                most_opening
                    .fetch_max(opening.fetch_add(1, Ordering::SeqCst) + 1, Ordering::SeqCst);
                tokio::time::sleep(slow).await;
                opening.fetch_sub(1, Ordering::SeqCst);
                if fails {
                    return Err(camera_error(CameraProblem::Failed, "the camera is taken"));
                }
                open_now.fetch_add(1, Ordering::SeqCst);
                let stop = Arc::new(AtomicBool::new(false));
                let running = Arc::clone(&stop);
                std::thread::spawn(move || {
                    for number in 0.. {
                        if running.load(Ordering::SeqCst) {
                            return;
                        }
                        let picture = opencord_media::video::pattern::scene(
                            size.0,
                            size.1,
                            number,
                            Instant::now(),
                        );
                        let frame = RawFrame {
                            format: RawFormat::Nv12,
                            width: size.0,
                            height: size.1,
                            data: picture.data,
                            captured: picture.captured,
                        };
                        if frames.send(frame).is_err() {
                            return;
                        }
                        std::thread::sleep(Duration::from_millis(33));
                    }
                });
                Ok(OpenCamera {
                    capture: Box::new(FakeCapture { stop, open_now }),
                    mode: Mode {
                        format: RawFormat::Nv12,
                        width: size.0,
                        height: size.1,
                        fps: 30,
                    },
                })
            })
        }
    }

    /// Textures that count the pictures drawn.
    struct Counted(Arc<AtomicUsize>);

    impl FrameSink for Counted {
        fn id(&self) -> i64 {
            1
        }

        fn present(&self, _width: u32, _height: u32, _rgba: Vec<u8>) {
            self.0.fetch_add(1, Ordering::SeqCst);
        }
    }

    impl Textures for Counted {
        fn create(&self) -> Option<Arc<dyn FrameSink>> {
            Some(Arc::new(Counted(Arc::clone(&self.0))))
        }
    }

    struct Watched {
        video: Arc<Video>,
        cameras: Arc<FakeCameras>,
        drawn: Arc<AtomicUsize>,
        events: mpsc::UnboundedReceiver<MediaEvent>,
        notices: mpsc::UnboundedReceiver<MediaNotice>,
    }

    impl Watched {
        fn new(fail_from: usize) -> Self {
            let (events, events_received) = mpsc::unbounded_channel();
            let (notices, notices_received) = mpsc::unbounded_channel();
            let cameras = Arc::new(FakeCameras {
                opened: AtomicUsize::new(0),
                open_now: Arc::new(AtomicUsize::new(0)),
                fail_from,
                devices: Mutex::new(Vec::new()),
                slow: AtomicUsize::new(0),
                opening: Arc::default(),
                most_opening: Arc::default(),
            });
            let video = Arc::new(Video::with_cameras(
                Handle::current(),
                events,
                notices,
                Arc::clone(&cameras) as Arc<dyn Cameras>,
            ));
            let drawn = Arc::new(AtomicUsize::new(0));
            video.set_textures(Arc::new(Counted(Arc::clone(&drawn))));
            Self {
                video,
                cameras,
                drawn,
                events: events_received,
                notices: notices_received,
            }
        }

        /// The camera on in `server_key`'s call, the microphone's: as
        /// `start_camera` leaves it, without a voice node to publish to.
        async fn camera_on(&self, server_key: &str) {
            self.video.follow_mic(Some(server_key));
            let (camera, _) = camera::begin(&self.video, server_key.to_owned(), None, false)
                .await
                .unwrap();
            lock(&self.video.hub)
                .cameras
                .insert(server_key.to_owned(), camera);
        }

        fn drawn(&self) -> usize {
            self.drawn.load(Ordering::SeqCst)
        }

        fn open_now(&self) -> usize {
            self.cameras.open_now.load(Ordering::SeqCst)
        }

        fn notices(&mut self) -> Vec<MediaNotice> {
            std::iter::from_fn(|| self.notices.try_recv().ok()).collect()
        }

        /// `server_key`'s call gets a voice connection to no node, which
        /// answers each publish with `answer`; it reports what it is asked.
        fn connect(
            &self,
            server_key: &str,
            answer: Result<(), TrackError>,
        ) -> mpsc::UnboundedReceiver<StandInCall> {
            let (connection, asked) = VoiceConnection::stand_in(answer);
            self.video.connected(server_key, 1, Arc::new(connection));
            asked
        }
    }

    /// What a stand-in connection was asked, once it has caught up.
    async fn asked(calls: &mut mpsc::UnboundedReceiver<StandInCall>) -> Vec<StandInCall> {
        tokio::time::sleep(Duration::from_millis(100)).await;
        std::iter::from_fn(|| calls.try_recv().ok()).collect()
    }

    fn refused() -> Result<(), TrackError> {
        Err(TrackError::Refused {
            reason: 0,
            message: "no cameras here".to_owned(),
        })
    }

    /// Waits up to 5 s for `done`.
    async fn wait_for(what: &str, done: impl Fn() -> bool) {
        let give_up = Instant::now() + Duration::from_secs(5);
        while !done() {
            assert!(Instant::now() < give_up, "timed out waiting for {what}");
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    }

    fn paused(server_key: &str, camera: bool) -> MediaNotice {
        MediaNotice::PauseChanged {
            server_key: server_key.to_owned(),
            camera,
            screen: false,
        }
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn the_camera_pauses_with_its_call_and_resumes_after() {
        let mut watched = Watched::new(usize::MAX);
        watched.camera_on("a").await;
        wait_for("pictures", || watched.drawn() >= 3).await;
        watched.notices();

        watched.video.follow_mic(Some("b"));
        wait_for("the capture to close", || watched.open_now() == 0).await;
        let paused_at = watched.drawn();
        tokio::time::sleep(Duration::from_millis(300)).await;
        let drawn_while_paused = watched.drawn() - paused_at;
        let pausing = watched.notices();
        watched.video.follow_mic(Some("a"));
        wait_for("pictures again", || {
            watched.open_now() == 1 && watched.drawn() >= paused_at + 3
        })
        .await;

        assert!(
            drawn_while_paused <= 1,
            "{drawn_while_paused} drawn while paused"
        );
        assert_eq!(pausing, [paused("a", true)]);
        assert_eq!(watched.notices(), [paused("a", false)]);
        assert!(watched.video.camera_on_in("a"));
        assert_eq!(watched.video.paused("a"), (false, false));
    }

    /// Textures that keep the last picture drawn.
    #[derive(Clone, Default)]
    struct Kept(Arc<Mutex<Option<Vec<u8>>>>);

    impl FrameSink for Kept {
        fn id(&self) -> i64 {
            1
        }

        fn present(&self, _width: u32, _height: u32, rgba: Vec<u8>) {
            *lock(&self.0) = Some(rgba);
        }
    }

    impl Textures for Kept {
        fn create(&self) -> Option<Arc<dyn FrameSink>> {
            Some(Arc::new(self.clone()))
        }
    }

    impl Kept {
        /// Waits for a new picture; whether nearly all of it is green.
        async fn next_is_green(&self) -> bool {
            *lock(&self.0) = None;
            wait_for("a picture", || lock(&self.0).is_some()).await;
            let rgba = lock(&self.0).clone().unwrap();
            let pixels = rgba.as_chunks::<4>().0;
            let green = pixels
                .iter()
                .filter(|[red, green, blue, _]| *green > 120 && *red < 90 && *blue < 90)
                .count();
            green * 10 > pixels.len() * 9
        }
    }

    /// The camera's room is hidden from the first picture on, after a
    /// pause too, when the sender is another.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn a_background_chosen_before_the_camera_stays_through_a_pause() {
        let watched = Watched::new(usize::MAX);
        let kept = Kept::default();
        watched.video.set_textures(Arc::new(kept.clone()));
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("green.png");
        image::RgbImage::from_pixel(64, 36, image::Rgb([0, 200, 0]))
            .save(&path)
            .unwrap();
        let path = path.to_string_lossy().into_owned();

        let set = watched
            .video
            .set_background(CameraBackground::Picture { path })
            .await;
        watched.camera_on("a").await;
        let first = kept.next_is_green().await;
        watched.video.follow_mic(Some("b"));
        wait_for("the capture to close", || watched.open_now() == 0).await;
        watched.video.follow_mic(Some("a"));
        wait_for("the camera again", || watched.open_now() == 1).await;
        let resumed = kept.next_is_green().await;
        watched
            .video
            .set_background(CameraBackground::None)
            .await
            .unwrap();
        // One picture may have been on its way already.
        kept.next_is_green().await;
        let off = kept.next_is_green().await;

        assert!(set.is_ok(), "{set:?}");
        assert!(first, "from the first picture");
        assert!(resumed, "after a pause");
        assert!(!off, "the room again once turned off");
    }

    #[tokio::test]
    async fn a_background_picture_that_is_gone_blurs_the_room() {
        let watched = Watched::new(usize::MAX);

        let set = watched
            .video
            .set_background(CameraBackground::Picture {
                path: "/no/such/picture.jpg".to_owned(),
            })
            .await;

        assert!(
            matches!(set, Err(CoreError::InvalidInput { .. })),
            "{set:?}"
        );
        assert!(matches!(
            watched.video.background.shared().get(),
            opencord_media::video::background::Background::Blur
        ));
    }

    /// Review focus 3: a camera unplugged or taken while paused.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn a_camera_that_cannot_resume_goes_off() {
        let mut watched = Watched::new(1);
        watched.camera_on("a").await;
        watched.video.follow_mic(Some("b"));

        watched.video.follow_mic(Some("a"));
        wait_for("the camera to go off", || !watched.video.camera_on()).await;

        let notices = watched.notices();
        assert!(
            notices.contains(&MediaNotice::CameraOff {
                server_key: "a".to_owned()
            }),
            "{notices:?}"
        );
        assert_eq!(notices.last(), Some(&paused("a", false)), "{notices:?}");
        let stopped = std::iter::from_fn(|| watched.events.try_recv().ok())
            .any(|event| matches!(event, MediaEvent::CameraStopped { .. }));
        assert!(stopped, "the app hears the camera stopped");
        assert_eq!(watched.video.paused("a"), (false, false));
    }

    /// Each call keeps its own camera (the owner, 2026-12-04): turned on
    /// in b it stays on, paused, in a; back in a it resumes, and b's
    /// pauses.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn each_call_keeps_its_own_camera() {
        let mut watched = Watched::new(usize::MAX);
        let mut a = watched.connect("a", Ok(()));
        let mut b = watched.connect("b", Ok(()));
        watched.video.follow_mic(Some("a"));
        let first = watched.video.start_camera(None).await.unwrap();
        watched.video.follow_mic(Some("b"));
        wait_for("a's capture to close", || watched.open_now() == 0).await;
        watched.notices();

        let second = watched.video.start_camera(None).await.unwrap();

        let starting = watched.notices();
        assert!(
            starting.is_empty(),
            "a's server hears nothing: {starting:?}"
        );
        assert!(watched.video.camera_on_in("a"));
        assert!(watched.video.camera_on_in("b"));
        assert_eq!(watched.video.paused("a"), (true, false));
        assert_eq!(watched.video.paused("b"), (false, false));

        watched.video.follow_mic(Some("a"));
        tokio::time::sleep(Duration::from_millis(300)).await;

        assert_eq!(watched.video.paused("a"), (false, false));
        assert_eq!(watched.video.paused("b"), (true, false));
        assert_eq!(watched.open_now(), 1, "one capture: the live call's");
        let switching = watched.notices();
        assert!(
            switching.len() == 2
                && switching.contains(&paused("a", false))
                && switching.contains(&paused("b", true)),
            "{switching:?}"
        );
        assert_eq!(
            asked(&mut a).await,
            [StandInCall::Published(first.track_id)]
        );
        assert_eq!(
            asked(&mut b).await,
            [StandInCall::Published(second.track_id)]
        );
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn turning_the_camera_off_in_one_call_leaves_it_on_in_the_other() {
        let watched = Watched::new(usize::MAX);
        let mut a = watched.connect("a", Ok(()));
        let mut b = watched.connect("b", Ok(()));
        watched.video.follow_mic(Some("a"));
        let first = watched.video.start_camera(None).await.unwrap();
        watched.video.follow_mic(Some("b"));
        let second = watched.video.start_camera(None).await.unwrap();

        assert!(watched.video.stop_camera());

        assert!(!watched.video.camera_on_in("b"));
        assert!(watched.video.camera_on_in("a"));
        assert_eq!(
            asked(&mut b).await,
            [
                StandInCall::Published(second.track_id.clone()),
                StandInCall::Unpublished(second.track_id),
            ]
        );
        watched.video.follow_mic(Some("a"));
        wait_for("a's camera again", || watched.open_now() == 1).await;
        assert_eq!(
            asked(&mut a).await,
            [StandInCall::Published(first.track_id)]
        );
    }

    /// The tab is switched while the camera is still opening: it stays that
    /// call's, paused, and `camera_call` says which, so the client flags
    /// the right server.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn a_camera_started_as_the_tab_switches_stays_with_its_call() {
        let watched = Watched::new(usize::MAX);
        let _a = watched.connect("a", Ok(()));
        let _b = watched.connect("b", Ok(()));
        watched.video.follow_mic(Some("a"));
        watched.cameras.slow.store(100, Ordering::SeqCst);
        let video = Arc::clone(&watched.video);
        let starting = tokio::spawn(async move { video.start_camera(None).await });
        tokio::time::sleep(Duration::from_millis(30)).await;

        watched.video.follow_mic(Some("b"));
        let started = starting.await.unwrap().unwrap();

        assert_eq!(
            watched.video.camera_call(&started.track_id).as_deref(),
            Some("a")
        );
        assert_eq!(watched.video.paused("a"), (true, false));
        assert!(!watched.video.camera_on_in("b"));
        wait_for("its capture to close", || watched.open_now() == 0).await;
    }

    /// With a share in each call both capture the same desktop sound: only
    /// the live one goes to the echo canceller's reference.
    #[test]
    fn only_a_live_share_s_sound_reaches_the_echo_canceller() {
        let paused = AtomicBool::new(false);
        let mut heard = Vec::new();

        screen::to_echo_canceller(&paused, &[0.5, 0.5], |sound| heard.push(sound));
        paused.store(true, Ordering::SeqCst);
        screen::to_echo_canceller(&paused, &[0.25, 0.25], |sound| heard.push(sound));

        assert_eq!(heard, [vec![0.5, 0.5]]);
    }

    /// Tabs switched faster than a camera opens: the opens take turns, and
    /// both cameras stay on.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn switching_fast_between_two_cameras_leaves_both_on() {
        let watched = Watched::new(usize::MAX);
        let _a = watched.connect("a", Ok(()));
        let _b = watched.connect("b", Ok(()));
        watched.video.follow_mic(Some("a"));
        watched.video.start_camera(None).await.unwrap();
        watched.video.follow_mic(Some("b"));
        watched.video.start_camera(None).await.unwrap();
        watched.cameras.slow.store(100, Ordering::SeqCst);

        for key in ["a", "b", "a"] {
            watched.video.follow_mic(Some(key));
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
        tokio::time::sleep(Duration::from_millis(600)).await;

        assert!(watched.video.camera_on_in("a"));
        assert!(watched.video.camera_on_in("b"));
        assert_eq!(watched.video.paused("a"), (false, false));
        assert_eq!(watched.video.paused("b"), (true, false));
        assert_eq!(watched.open_now(), 1);
        assert_eq!(
            watched.cameras.most_opening.load(Ordering::SeqCst),
            1,
            "one open at a time"
        );
    }

    /// The camera on (paused) in a, it is turned on in b and fails there
    /// (`fail_from` opens, or b's node refuses it): a's stays as it was.
    async fn a_failed_start_in_b_keeps_the_camera_in_a(
        fail_from: usize,
        b_answers: Result<(), TrackError>,
    ) {
        let mut watched = Watched::new(fail_from);
        let mut a = watched.connect("a", Ok(()));
        let _b = watched.connect("b", b_answers);
        watched.video.follow_mic(Some("a"));
        let first = watched.video.start_camera(None).await.unwrap();
        watched.video.follow_mic(Some("b"));
        watched.notices();

        let started = watched.video.start_camera(None).await;

        assert!(started.is_err(), "{started:?}");
        assert!(watched.video.camera_on_in("a"));
        assert_eq!(watched.video.paused("a"), (true, false));
        let notices = watched.notices();
        assert!(notices.is_empty(), "a's server hears nothing: {notices:?}");
        assert_eq!(
            asked(&mut a).await,
            [StandInCall::Published(first.track_id)],
            "still published in a"
        );
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn a_camera_that_cannot_open_in_another_call_leaves_the_first_on() {
        a_failed_start_in_b_keeps_the_camera_in_a(1, Ok(())).await;
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn a_camera_refused_in_another_call_leaves_the_first_on() {
        a_failed_start_in_b_keeps_the_camera_in_a(usize::MAX, refused()).await;
    }

    /// A stand-in screen goes live in `server_key`'s call as `stream_key`.
    /// Keep the frame sender: dropped, the share ends by itself.
    async fn share_in(
        watched: &Watched,
        server_key: &str,
        stream_key: &str,
    ) -> (Result<screen::Live, CoreError>, SyncSender<RawFrame>) {
        let (pending, frames) = screen::Pending::stand_in((1280, 720));
        let request = crate::api::types::ScreenShareRequest {
            resolution: crate::api::types::ScreenShareResolution::P720,
            fps: 30,
            has_audio: false,
        };
        let live = watched
            .video
            .publish_screen(
                pending,
                server_key.to_owned(),
                stream_key.to_owned(),
                request,
            )
            .await;
        (live, frames)
    }

    fn keys(server_key: &str, stream_key: &str) -> Option<(String, String)> {
        Some((server_key.to_owned(), stream_key.to_owned()))
    }

    /// Each call keeps its own screen share (the owner, 2026-12-04):
    /// shared in b, a's stays live on its server, paused, and goes on when
    /// a has the microphone again.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn each_call_keeps_its_own_share() {
        let mut watched = Watched::new(usize::MAX);
        let mut a = watched.connect("a", Ok(()));
        let mut b = watched.connect("b", Ok(()));
        watched.video.follow_mic(Some("a"));
        let (first, _a_frames) = share_in(&watched, "a", "stream:1:7").await;
        let first = first.unwrap();
        watched.video.follow_mic(Some("b"));
        watched.notices();

        let (second, _b_frames) = share_in(&watched, "b", "stream:2:7").await;
        let second = second.unwrap();

        assert_eq!(second.replaced, None, "a's stream is not ended");
        let starting = watched.notices();
        assert!(starting.is_empty(), "{starting:?}");
        assert_eq!(watched.video.paused("a"), (false, true));
        assert_eq!(watched.video.paused("b"), (false, false));

        watched.video.follow_mic(Some("a"));

        assert_eq!(watched.video.paused("a"), (false, false));
        assert_eq!(watched.video.paused("b"), (false, true));
        assert_eq!(watched.video.screen_share(), keys("a", "stream:1:7"));
        assert_eq!(
            asked(&mut a).await,
            [StandInCall::Published(first.started.track_id)]
        );
        assert_eq!(
            asked(&mut b).await,
            [StandInCall::Published(second.started.track_id)]
        );
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn stopping_the_share_in_one_call_leaves_the_other() {
        let watched = Watched::new(usize::MAX);
        let _a = watched.connect("a", Ok(()));
        let _b = watched.connect("b", Ok(()));
        watched.video.follow_mic(Some("a"));
        let (first, _a_frames) = share_in(&watched, "a", "stream:1:7").await;
        first.unwrap();
        watched.video.follow_mic(Some("b"));
        let (second, _b_frames) = share_in(&watched, "b", "stream:2:7").await;
        second.unwrap();

        assert_eq!(watched.video.stop_screen(), keys("b", "stream:2:7"));

        watched.video.follow_mic(Some("a"));
        assert_eq!(watched.video.screen_share(), keys("a", "stream:1:7"));
        assert_eq!(watched.video.paused("a"), (false, false));
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn the_server_ending_a_paused_share_leaves_the_live_one() {
        let mut watched = Watched::new(usize::MAX);
        let _a = watched.connect("a", Ok(()));
        let _b = watched.connect("b", Ok(()));
        watched.video.follow_mic(Some("a"));
        let (first, _a_frames) = share_in(&watched, "a", "stream:1:7").await;
        first.unwrap();
        watched.video.follow_mic(Some("b"));
        let (second, _b_frames) = share_in(&watched, "b", "stream:2:7").await;
        second.unwrap();
        while watched.events.try_recv().is_ok() {}

        watched.video.screen_ended_by_server("a", "stream:1:7");

        assert_eq!(watched.video.screen_share(), keys("b", "stream:2:7"));
        assert_eq!(watched.video.paused("a"), (false, false));
        let ended: Vec<String> = std::iter::from_fn(|| watched.events.try_recv().ok())
            .filter_map(|event| match event {
                MediaEvent::ScreenShareStopped { server_key, .. } => Some(server_key),
                _ => None,
            })
            .collect();
        assert_eq!(ended, ["a"]);
    }

    /// Guard: a new source in the same call keeps the stream and its
    /// viewers, so there is nothing to end.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn a_new_source_in_the_same_call_keeps_its_stream() {
        let mut watched = Watched::new(usize::MAX);
        let _a = watched.connect("a", Ok(()));
        watched.video.follow_mic(Some("a"));
        let (first, _first_frames) = share_in(&watched, "a", "stream:1:7").await;
        first.unwrap();
        watched.notices();

        let (second, _second_frames) = share_in(&watched, "a", "stream:1:7").await;

        assert_eq!(second.unwrap().replaced, None);
        assert_eq!(watched.video.screen_share(), keys("a", "stream:1:7"));
        let notices = watched.notices();
        assert!(notices.is_empty(), "{notices:?}");
    }

    /// Guard: b's node refuses the share, so the one in a stays live and
    /// paused, and a's server hears nothing.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn a_share_refused_in_another_call_leaves_the_first_live() {
        let mut watched = Watched::new(usize::MAX);
        let mut a = watched.connect("a", Ok(()));
        let _b = watched.connect("b", refused());
        watched.video.follow_mic(Some("a"));
        let (first, _a_frames) = share_in(&watched, "a", "stream:1:7").await;
        let first = first.unwrap();
        watched.video.follow_mic(Some("b"));
        watched.notices();

        let (second, _b_frames) = share_in(&watched, "b", "stream:2:7").await;

        assert!(second.is_err());
        assert_eq!(watched.video.paused("a"), (false, true));
        let notices = watched.notices();
        assert!(notices.is_empty(), "{notices:?}");
        watched.video.follow_mic(Some("a"));
        assert_eq!(watched.video.screen_share(), keys("a", "stream:1:7"));
        assert_eq!(
            asked(&mut a).await,
            [StandInCall::Published(first.started.track_id)]
        );
    }

    /// The owner's rule: a camera picked while it is paused in a (the mic
    /// in b) is only saved. Nothing opens and no flag changes; when a has
    /// the mic again, the camera comes back on the one picked.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn a_camera_picked_while_paused_starts_nothing_and_resumes_on_it() {
        let mut watched = Watched::new(usize::MAX);
        let mut a = watched.connect("a", Ok(()));
        let mut b = watched.connect("b", Ok(()));
        watched.video.follow_mic(Some("a"));
        let first = watched.video.start_camera(None).await.unwrap();
        watched.video.follow_mic(Some("b"));
        wait_for("the capture to close", || watched.open_now() == 0).await;
        watched.notices();

        watched.video.choose_camera(Some("usb-camera".to_owned()));
        let picked = watched.notices();
        let opened = watched.cameras.opened.load(Ordering::SeqCst);
        watched.video.follow_mic(Some("a"));
        wait_for("the camera again", || watched.open_now() == 1).await;

        assert!(picked.is_empty(), "no flag changes anywhere: {picked:?}");
        assert_eq!(opened, 1, "nothing opens when picked");
        let in_b = asked(&mut b).await;
        assert!(in_b.is_empty(), "nothing published in b: {in_b:?}");
        assert_eq!(
            asked(&mut a).await,
            [StandInCall::Published(first.track_id)],
            "the same track in a"
        );
        assert_eq!(
            *lock(&watched.cameras.devices),
            [None, Some("usb-camera".to_owned())],
            "it resumes on the camera picked last"
        );
        assert!(watched.video.camera_on_in("a"));
    }

    /// A camera picked while paused whose pictures have another shape (4:3
    /// after 16:9) resumes on a new track in layers of its shape: the old
    /// layers would stretch it.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn a_camera_of_another_shape_resumes_on_a_track_of_its_shape() {
        let watched = Watched::new(usize::MAX);
        let mut a = watched.connect("a", Ok(()));
        watched.video.follow_mic(Some("a"));
        let first = watched.video.start_camera(None).await.unwrap();
        watched.video.follow_mic(Some("b"));
        wait_for("the capture to close", || watched.open_now() == 0).await;
        watched.video.choose_camera(Some(SQUARER.to_owned()));

        watched.video.follow_mic(Some("a"));
        wait_for("the camera again", || watched.open_now() == 1).await;
        wait_for("its pictures", || watched.drawn() >= 3).await;

        let asked = asked(&mut a).await;
        let request = lock(&watched.video.hub)
            .cameras
            .get("a")
            .map(|camera| camera.request.clone())
            .unwrap();
        assert_ne!(request.track_id, first.track_id, "a new track");
        assert_eq!(
            asked,
            [
                StandInCall::Published(first.track_id.clone()),
                StandInCall::Published(request.track_id.clone()),
                StandInCall::Unpublished(first.track_id.clone()),
            ],
            "the new one published before the old one goes"
        );
        let top = request.layers.last().unwrap();
        assert_eq!(
            top.width * SQUARER_SIZE.1,
            top.height * SQUARER_SIZE.0,
            "{top:?} is 4:3"
        );
        assert!(watched.video.camera_on_in("a"));
        // The app still shows it under the track it was told of.
        watched.video.set_wants(vec![VideoWant {
            track_id: first.track_id.clone(),
            width: 240,
            height: 180,
        }]);
        let before = watched.drawn();
        wait_for("its preview", || watched.drawn() >= before + 3).await;
    }

    /// A camera picked while paused that can't open on resume goes off
    /// the way any camera that can't resume does.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn a_picked_camera_that_cannot_open_on_resume_goes_off() {
        let mut watched = Watched::new(1);
        let _a = watched.connect("a", Ok(()));
        watched.video.follow_mic(Some("a"));
        watched.video.start_camera(None).await.unwrap();
        watched.video.follow_mic(Some("b"));
        watched.video.choose_camera(Some("usb-camera".to_owned()));

        watched.video.follow_mic(Some("a"));
        wait_for("the camera to go off", || !watched.video.camera_on()).await;

        assert_eq!(
            *lock(&watched.cameras.devices),
            [None, Some("usb-camera".to_owned())]
        );
        let notices = watched.notices();
        assert!(
            notices.contains(&MediaNotice::CameraOff {
                server_key: "a".to_owned()
            }),
            "{notices:?}"
        );
        let stopped = std::iter::from_fn(|| watched.events.try_recv().ok())
            .any(|event| matches!(event, MediaEvent::CameraStopped { .. }));
        assert!(stopped, "the app hears the camera stopped");
    }
}
