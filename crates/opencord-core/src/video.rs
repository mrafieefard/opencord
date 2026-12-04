//! Video in the core (Phase 2 plan §7.8-7.11, §8): this device's camera,
//! and others' tracks drawn into the app's textures at the size of their
//! tiles. Cameras, encoders and decoders exist on Linux only for now.

use std::collections::HashMap;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use opencord_media::transport::{RemoteTrack, SinkWant, TrackKind, VoiceConnection, VoiceEvent};
use tokio::runtime::Handle;
use tokio::sync::mpsc;

use crate::api::types::{CameraProblem, CoreError, MediaEvent, VideoTrackKind, VideoWant};

pub mod external;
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

/// The voice connection video goes out on, while there is one.
pub(super) type Outlet = Arc<Mutex<Option<Arc<VoiceConnection>>>>;

pub struct Video {
    runtime: Handle,
    events: mpsc::UnboundedSender<MediaEvent>,
    outlet: Outlet,
    /// The call's audio engine: the shared screen sound goes to its echo
    /// canceller (plan §10.6).
    engine: Engine,
    hub: Mutex<Hub>,
    /// One phone camera or screen start at a time: two would both publish
    /// and one track would be left behind (phone P7 review I3).
    #[cfg(any(target_os = "android", target_os = "ios", test))]
    native_starts: tokio::sync::Mutex<()>,
}

pub(super) type Engine = Arc<Mutex<Option<Arc<opencord_media::audio::engine::AudioEngine>>>>;

#[derive(Default)]
struct Hub {
    textures: Option<Arc<dyn Textures>>,
    /// How long each watched stream's sound waits to play, by streamer.
    stream_delays: HashMap<i64, std::time::Duration>,
    /// The server and channel of the live connection.
    place: Option<(String, i64)>,
    tracks: HashMap<String, Remote>,
    /// Tile sizes the app asked for, by track.
    wants: HashMap<String, (u32, u32)>,
    camera: Option<camera::Camera>,
    screen: Option<screen::Share>,
    /// The phone's own codecs, once its native side is there (phone P7).
    #[cfg(any(target_os = "android", target_os = "ios", test))]
    native: Option<Arc<dyn external::NativeVideo>>,
    #[cfg(any(target_os = "android", target_os = "ios", test))]
    native_camera: Option<external::Outgoing>,
    #[cfg(any(target_os = "android", target_os = "ios", test))]
    native_screen: Option<external::Outgoing>,
    /// Native senders started and not yet in `native_camera` or
    /// `native_screen` (their track is being published), by id.
    #[cfg(any(target_os = "android", target_os = "ios", test))]
    native_pending: HashMap<i64, external::ExternalSender>,
    /// Stops the native side reported for senders the core didn't hold yet
    /// (reported from inside start_sender), by id; a few at most.
    #[cfg(any(target_os = "android", target_os = "ios", test))]
    native_stopped_early: HashMap<i64, String>,
}

impl Hub {
    /// The sender of this device's camera or screen share with `track_id`.
    fn sender_of(&self, track_id: &str) -> Option<&opencord_media::video::sender::VideoSender> {
        let camera = self
            .camera
            .as_ref()
            .filter(|camera| camera.request.track_id == track_id)
            .map(|camera| &camera.sender);
        let screen = self
            .screen
            .as_ref()
            .filter(|share| share.request.track_id == track_id)
            .map(|share| &share.sender);
        camera.or(screen)
    }
}

struct Remote {
    user_id: i64,
    /// A screen share: its pictures wait for its sound.
    screen: bool,
    texture: Option<Arc<dyn FrameSink>>,
    receiver: Option<opencord_media::video::receiver::VideoReceiver>,
    /// On phones, the native decoder in place of `receiver`.
    #[cfg(any(target_os = "android", target_os = "ios", test))]
    external: Option<external::ExternalReceiver>,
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

impl Video {
    pub fn new(runtime: Handle, events: mpsc::UnboundedSender<MediaEvent>) -> Self {
        Self {
            runtime,
            events,
            outlet: Arc::new(Mutex::new(None)),
            engine: Arc::new(Mutex::new(None)),
            hub: Mutex::new(Hub::default()),
            #[cfg(any(target_os = "android", target_os = "ios", test))]
            native_starts: tokio::sync::Mutex::new(()),
        }
    }

    /// `user_id`'s screen share sound plays `delay` after arriving: its
    /// pictures wait as long (plan §10.5).
    pub fn set_stream_delay(&self, user_id: i64, delay: std::time::Duration) {
        let mut hub = lock(&self.hub);
        hub.stream_delays.insert(user_id, delay);
        for remote in hub.tracks.values() {
            if remote.screen
                && remote.user_id == user_id
                && let Some(receiver) = &remote.receiver
            {
                receiver.set_hold(delay);
            }
        }
    }

    /// The call's audio engine, while there is a call.
    pub fn set_audio_engine(
        &self,
        engine: Option<Arc<opencord_media::audio::engine::AudioEngine>>,
    ) {
        *lock(&self.engine) = engine;
    }

    /// The call that had `engine` ended (a newer one may have its own).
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

    /// A voice connection is live, in this server's channel. The camera, if
    /// on, is published on it.
    pub fn connected(&self, server_key: &str, channel_id: i64, connection: Arc<VoiceConnection>) {
        *lock(&self.outlet) = Some(Arc::clone(&connection));
        let mut hub = lock(&self.hub);
        hub.place = Some((server_key.to_owned(), channel_id));
        let requests = hub
            .camera
            .iter()
            .map(|camera| camera.request.clone())
            .chain(hub.screen.iter().map(|share| share.request.clone()));
        #[cfg(any(target_os = "android", target_os = "ios", test))]
        let requests = requests.chain(
            hub.native_camera
                .iter()
                .chain(hub.native_screen.iter())
                .map(|outgoing| outgoing.request.clone()),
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

    /// The connection is gone; others' tracks with it (a new one announces
    /// them again). The camera keeps capturing.
    pub fn disconnected(&self) {
        *lock(&self.outlet) = None;
        let mut hub = lock(&self.hub);
        let removed: Vec<(String, Remote)> = hub.tracks.drain().collect();
        let place = hub.place.take();
        drop(hub);
        if let Some((server_key, channel_id)) = place {
            for (track_id, remote) in removed {
                let _ = self.events.send(MediaEvent::VideoTrackRemoved {
                    server_key: server_key.clone(),
                    channel_id,
                    user_id: remote.user_id,
                    track_id,
                });
            }
        }
    }

    /// Handles the transport's video news; `false` for everything else.
    pub fn on_event(&self, event: &VoiceEvent) -> bool {
        match event {
            VoiceEvent::Track { user_id, track } => self.track(*user_id, track),
            VoiceEvent::TrackRemoved { user_id, track_id } => {
                self.track_removed(*user_id, track_id)
            }
            VoiceEvent::Video(video) => {
                // On phones the native decoder is called outside the lock.
                #[cfg(any(target_os = "android", target_os = "ios", test))]
                if let Some(receiver) = self.external_receiver(&video.track_id) {
                    receiver.push(video);
                    return true;
                }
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
                #[cfg(any(target_os = "android", target_os = "ios", test))]
                if let Some(sender) = self.native_sender_of(track_id) {
                    sender.encode(layers, bitrates, *fps_scale, *size_scale);
                    return true;
                }
                if let Some(sender) = lock(&self.hub).sender_of(track_id) {
                    sender.encode(layers, bitrates, *fps_scale, *size_scale);
                }
            }
            // A viewer that starts watching asks for a keyframe: without
            // one the node sends it nothing.
            VoiceEvent::KeyframeRequested { track_id, layer } => {
                #[cfg(any(target_os = "android", target_os = "ios", test))]
                if let Some(sender) = self.native_sender_of(track_id) {
                    sender.keyframe(*layer);
                    return true;
                }
                if let Some(sender) = lock(&self.hub).sender_of(track_id) {
                    sender.keyframe(*layer);
                }
            }
            VoiceEvent::TrackStopped {
                track_id, message, ..
            } => {
                #[cfg(any(target_os = "android", target_os = "ios", test))]
                {
                    let screen = lock(&self.hub)
                        .native_screen
                        .as_ref()
                        .filter(|share| share.request.track_id == *track_id)
                        .map(|share| share.sender.clone());
                    if let Some(sender) = screen {
                        sender.stopped_by_itself("The screen share was stopped".to_owned());
                        return true;
                    }
                }
                if let Some(share) = lock(&self.hub)
                    .screen
                    .as_mut()
                    .filter(|share| share.request.track_id == *track_id)
                {
                    // The periodic check ends it, on the server too.
                    share.stopped = true;
                    return true;
                }
                let _ = track_id;
                if self.stop_camera() {
                    let _ = self.events.send(MediaEvent::CameraStopped {
                        message: message.clone(),
                    });
                }
            }
            _ => return false,
        }
        true
    }

    fn track(&self, user_id: i64, track: &RemoteTrack) {
        // On phones the track's view is made by the native side, outside
        // the lock; one made for a track another call added meanwhile is
        // released, outside it too.
        #[cfg(any(target_os = "android", target_os = "ios", test))]
        if let Some(native) = self.native() {
            if lock(&self.hub).tracks.contains_key(&track.track_id) {
                return;
            }
            let view = self.native_view(&native, &track.track_id);
            let mut hub = lock(&self.hub);
            if hub.tracks.contains_key(&track.track_id) {
                drop(hub);
                drop(view);
                return;
            }
            self.add_track(&mut hub, user_id, track, view);
            return;
        }
        let mut hub = lock(&self.hub);
        if hub.tracks.contains_key(&track.track_id) {
            return;
        }
        let texture = hub
            .textures
            .as_ref()
            .and_then(|textures| textures.create())
            .map(|sink| self.measured(&track.track_id, sink));
        self.add_track(&mut hub, user_id, track, texture);
    }

    /// Someone's track, drawn into `texture`, announced to the app.
    fn add_track(
        &self,
        hub: &mut Hub,
        user_id: i64,
        track: &RemoteTrack,
        texture: Option<Arc<dyn FrameSink>>,
    ) {
        let texture_id = texture.as_ref().map(|texture| texture.id());
        hub.tracks.insert(
            track.track_id.clone(),
            Remote {
                user_id,
                screen: track.kind == TrackKind::Screen,
                texture,
                receiver: None,
                #[cfg(any(target_os = "android", target_os = "ios", test))]
                external: None,
            },
        );
        if let Some((server_key, channel_id)) = hub.place.clone() {
            let (width, height) = track
                .layers
                .iter()
                .max_by_key(|layer| layer.height)
                .map_or((16, 9), |layer| (layer.width, layer.height));
            let _ = self.events.send(MediaEvent::VideoTrackAdded {
                server_key,
                channel_id,
                user_id,
                track_id: track.track_id.clone(),
                kind: video_kind(track.kind),
                texture_id,
                width,
                height,
            });
        }
        self.apply_wants(hub);
    }

    fn track_removed(&self, user_id: i64, track_id: &str) {
        let mut hub = lock(&self.hub);
        // Dropped after the lock: on phones it releases the native view.
        let Some(removed) = hub.tracks.remove(track_id) else {
            return;
        };
        if let Some((server_key, channel_id)) = hub.place.clone() {
            let _ = self.events.send(MediaEvent::VideoTrackRemoved {
                server_key,
                channel_id,
                user_id,
                track_id: track_id.to_owned(),
            });
        }
        self.apply_wants(&mut hub);
        drop(hub);
        drop(removed);
    }

    /// The tiles the app shows, and their sizes.
    pub fn set_wants(&self, wants: Vec<VideoWant>) {
        let mut hub = lock(&self.hub);
        hub.wants = wants
            .into_iter()
            .map(|want| (want.track_id, (want.width, want.height)))
            .collect();
        if let Some(camera) = &hub.camera {
            let size = hub.wants.get(&camera.request.track_id).copied();
            *lock(&camera.preview_size) = size.unwrap_or_default();
        }
        if let Some(share) = &hub.screen {
            let size = hub.wants.get(&share.request.track_id).copied();
            *lock(&share.preview_size) = size.unwrap_or_default();
        }
        self.apply_wants(&mut hub);
    }

    /// Decodes what is shown, at its size; tells the node what to send.
    fn apply_wants(&self, hub: &mut Hub) {
        #[cfg(any(target_os = "android", target_os = "ios", test))]
        let native = hub.native.clone();
        // New native decoders wait for a keyframe.
        #[cfg(any(target_os = "android", target_os = "ios", test))]
        let mut keyframes: Vec<String> = Vec::new();
        let Hub {
            tracks,
            wants,
            stream_delays,
            ..
        } = hub;
        let mut sink_wants = Vec::new();
        for (track_id, remote) in tracks.iter_mut() {
            let size = wants
                .get(track_id)
                .copied()
                .filter(|&(w, h)| w > 0 && h > 0);
            if let Some((_, height)) = size {
                sink_wants.push(SinkWant {
                    track_id: track_id.clone(),
                    max_height: height,
                });
            }
            // On phones the view decodes and scales: no receiver here.
            #[cfg(any(target_os = "android", target_os = "ios", test))]
            if let Some(native) = &native {
                match (size, remote.texture.clone()) {
                    (Some(_), Some(texture)) => {
                        if remote.external.is_none() {
                            // The view shows each keyframe's size, which
                            // the measured texture reports.
                            remote.external = Some(external::ExternalReceiver::new(
                                Arc::clone(native),
                                texture.id(),
                                move |width, height| texture.present(width, height, Vec::new()),
                            ));
                            keyframes.push(track_id.clone());
                        }
                    }
                    _ => remote.external = None,
                }
                continue;
            }
            match (size, remote.texture.clone()) {
                (Some((width, height)), Some(texture)) => {
                    let receiver = remote.receiver.get_or_insert_with(|| {
                        let outlet = Arc::clone(&self.outlet);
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
                        && let Some(delay) = stream_delays.get(&remote.user_id)
                    {
                        receiver.set_hold(*delay);
                    }
                }
                _ => remote.receiver = None,
            }
        }
        if let Some(connection) = lock(&self.outlet).as_ref() {
            connection.set_sink_wants(sink_wants);
            #[cfg(any(target_os = "android", target_os = "ios", test))]
            for track_id in &keyframes {
                connection.request_keyframe(track_id);
            }
        }
    }

    /// Turns the camera off; whether it was on.
    pub fn stop_camera(&self) -> bool {
        // The phone's: stopped outside the lock.
        #[cfg(any(target_os = "android", target_os = "ios", test))]
        if let Some(camera) = self.take_native_camera() {
            if let Some(connection) = lock(&self.outlet).as_ref() {
                connection.unpublish_track(&camera.request.track_id);
            }
            drop(camera);
            return true;
        }
        let camera = lock(&self.hub).camera.take();
        let Some(camera) = camera else {
            return false;
        };
        if let Some(connection) = lock(&self.outlet).as_ref() {
            connection.unpublish_track(&camera.request.track_id);
        }
        // Joins its threads: off the async runtime.
        std::thread::spawn(move || drop(camera));
        true
    }

    /// Publishes a picked screen and sends it, replacing any other share.
    pub(crate) async fn publish_screen(
        &self,
        pending: screen::Pending,
        server_key: String,
        stream_key: String,
        request: crate::api::types::ScreenShareRequest,
    ) -> Result<crate::api::types::ScreenShareStarted, CoreError> {
        screen::publish(self, pending, server_key, stream_key, request).await
    }

    /// A new quality for the screen share.
    pub(crate) async fn reshape_screen(
        &self,
        request: crate::api::types::ScreenShareRequest,
    ) -> Result<(), CoreError> {
        screen::reshape(self, request).await
    }

    /// Whose sound a window share sends: an app by name, or none.
    pub fn share_audio_from(&self, app: Option<String>) -> Result<(), CoreError> {
        let mut hub = lock(&self.hub);
        let share = hub.screen.as_mut().ok_or_else(|| CoreError::InvalidInput {
            message: "not sharing a screen".to_owned(),
        })?;
        screen::share_audio_from(share, app);
        Ok(())
    }

    /// Ends the screen share here; its server and stream key, if it was on.
    pub fn stop_screen(&self) -> Option<(String, String)> {
        #[cfg(any(target_os = "android", target_os = "ios", test))]
        if let Some(share) = self.take_native_screen() {
            if let Some(connection) = lock(&self.outlet).as_ref() {
                connection.unpublish_track(&share.request.track_id);
            }
            let keys = share.stream.clone();
            drop(share);
            return keys;
        }
        let share = lock(&self.hub).screen.take()?;
        if let Some(connection) = lock(&self.outlet).as_ref() {
            connection.unpublish_track(&share.request.track_id);
        }
        let keys = (share.server_key.clone(), share.stream_key.clone());
        screen::drop_later(share);
        Some(keys)
    }

    /// The live screen share's server and stream key.
    pub fn screen_share(&self) -> Option<(String, String)> {
        #[cfg(any(target_os = "android", target_os = "ios", test))]
        if let Some(keys) = lock(&self.hub)
            .native_screen
            .as_ref()
            .and_then(|share| share.stream.clone())
        {
            return Some(keys);
        }
        lock(&self.hub)
            .screen
            .as_ref()
            .map(|share| (share.server_key.clone(), share.stream_key.clone()))
    }

    /// A screen share that ended by itself (its window closed, its screen
    /// went, the node stopped it) is stopped here and reported; returns its
    /// server and stream key, for the server.
    pub fn screen_ended(&self) -> Option<(String, String)> {
        #[cfg(any(target_os = "android", target_os = "ios", test))]
        {
            let stopped = lock(&self.hub)
                .native_screen
                .as_ref()
                .and_then(|share| share.sender.stopped());
            if let Some(message) = stopped {
                let keys = self.stop_screen()?;
                let message = if message.is_empty() {
                    "The shared screen is no longer available".to_owned()
                } else {
                    message
                };
                let _ = self.events.send(MediaEvent::ScreenShareStopped { message });
                return Some(keys);
            }
        }
        let message = lock(&self.hub).screen.as_ref().and_then(screen::ended)?;
        let keys = self.stop_screen()?;
        let _ = self.events.send(MediaEvent::ScreenShareStopped {
            message: message.to_owned(),
        });
        Some(keys)
    }

    /// The server ended this device's stream (a permission or the server's
    /// maximum changed): stop sharing here too, and say so.
    pub fn screen_ended_by_server(&self, stream_key: &str) {
        let ours = self
            .screen_share()
            .is_some_and(|(_, key)| key == stream_key);
        if ours && self.stop_screen().is_some() {
            let _ = self.events.send(MediaEvent::ScreenShareStopped {
                message: "The server ended the screen share".to_owned(),
            });
        }
    }

    pub fn camera_on(&self) -> bool {
        let hub = lock(&self.hub);
        #[cfg(any(target_os = "android", target_os = "ios", test))]
        if hub.native_camera.is_some() {
            return true;
        }
        hub.camera.is_some()
    }

    /// The encoders of this device's camera and screen share, while on.
    pub fn encoders(&self) -> (Option<String>, Option<String>) {
        let hub = lock(&self.hub);
        // The phone's own hardware encoders.
        #[cfg(any(target_os = "android", target_os = "ios", test))]
        if hub.native_camera.is_some() || hub.native_screen.is_some() {
            let native = || Some("native".to_owned());
            return (
                hub.native_camera.as_ref().and_then(|_| native()),
                hub.native_screen.as_ref().and_then(|_| native()),
            );
        }
        (
            hub.camera
                .as_ref()
                .and_then(|camera| camera.sender.encoder()),
            hub.screen.as_ref().and_then(|share| share.sender.encoder()),
        )
    }

    /// Whether the camera is on but has stopped by itself (unplugged).
    pub fn camera_ended(&self) -> bool {
        #[cfg(any(target_os = "android", target_os = "ios", test))]
        if let Some(camera) = &lock(&self.hub).native_camera {
            return camera.sender.stopped().is_some();
        }
        lock(&self.hub)
            .camera
            .as_ref()
            .is_some_and(|camera| camera.sender.finished())
    }

    /// Turns the camera on and publishes it.
    pub async fn start_camera(
        &self,
        device_id: Option<String>,
    ) -> Result<crate::api::types::CameraStarted, CoreError> {
        // On phones the native side picks the camera (Task 9).
        #[cfg(any(target_os = "android", target_os = "ios", test))]
        if let Some(native) = self.native() {
            return self.start_native_camera(native).await;
        }
        camera::start(self, device_id).await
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
    use std::sync::{Arc, Mutex};
    use std::time::{Duration, Instant};

    use opencord_media::transport::{TrackError, TrackKind, TrackRequest};
    use opencord_media::video::camera::{CameraError, Capture, RawFrame};
    use opencord_media::video::codec::scale::Scaler;
    use opencord_media::video::layers::camera_layers;
    use opencord_media::video::sender::VideoSender;

    use super::{FrameSink, Video, camera_error, lock};
    use crate::api::types::{CameraProblem, CameraStarted, CoreError};

    /// How large the preview is drawn until the app says.
    const PREVIEW: (u32, u32) = (640, 360);

    pub(super) struct Camera {
        pub request: TrackRequest,
        pub sender: VideoSender,
        pub preview_size: Arc<Mutex<(u32, u32)>>,
        _capture: Capture,
    }

    pub(super) fn problem(error: CameraError) -> CoreError {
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

    async fn open(
        device_id: Option<String>,
        frames: std::sync::mpsc::SyncSender<RawFrame>,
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

    pub(super) async fn start(
        video: &Video,
        device_id: Option<String>,
    ) -> Result<CameraStarted, CoreError> {
        let Some(connection) = lock(&video.outlet).clone() else {
            return Err(camera_error(
                CameraProblem::NotInVoice,
                "not in a voice channel",
            ));
        };
        let switching = video.stop_camera();
        let (frames, captured) = std::sync::mpsc::sync_channel(4);
        let capture = open(device_id, frames, switching).await?;
        let mode = capture.mode();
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
        let outlet = Arc::clone(&video.outlet);
        let sender = VideoSender::camera(
            track_id.clone(),
            layers,
            captured,
            move |frame| {
                if let Some(connection) = lock(&outlet).as_ref() {
                    connection.send_video(frame);
                }
            },
            preview_drawer(preview, Arc::clone(&preview_size)),
        );
        let camera = Camera {
            request: request.clone(),
            sender,
            preview_size,
            _capture: capture,
        };
        if let Err(error) = connection.publish_track(request).await {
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
        lock(&video.hub).camera = Some(camera);
        Ok(CameraStarted {
            track_id,
            texture_id,
            width: mode.width,
            height: mode.height,
        })
    }

    /// Draws each camera picture into the preview at the size its tile
    /// asked for.
    pub(super) fn preview_drawer(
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
}
