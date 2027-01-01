//! Voice media for this device (Phase 2 plan §7, §7.14; voice tabs spec
//! §5.1): one audio engine shared by every call, from the first to the
//! last, and a session per call that keeps its connection to a voice node.
//! The focus says which calls are heard and which one gets the
//! microphone's frames. This device's camera and screen share pause with
//! their call when it stops being the microphone's, and go on when it is
//! again. The mic test runs an engine of its own while not in voice.

mod focus;
mod session;

use std::collections::{HashMap, HashSet};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError, Weak};
use std::time::Duration;

use opencord_media::audio::capture::{InputMode, Sensitivity};
use opencord_media::audio::engine::{
    AudioEngine, CallSlot, DeviceChoice, EngineEvent, EngineSettings,
};
use opencord_media::audio::processing::{NoiseSuppression, ProcessingSettings};
use opencord_media::audio::processor::ProcessorSettings;
use opencord_media::audio::{deep_filter, device};
use tokio::runtime::Handle;
use tokio::sync::mpsc;
use tokio::time::Instant;

use opencord_media::hotkeys::{self, HotkeyEvent};

use crate::api::types::{
    AudioDevice, AudioDevices, AudioSettings, CoreError, HotkeyAction, HotkeyBinding,
    HotkeySupport, MediaEvent, NoiseSuppressionMode,
};
use crate::client::Client;
use crate::ducking::Ducking;
use crate::music_listening::MusicListening;
use crate::video::Video;
use crate::voice::VoiceServer;

pub(crate) use focus::MediaNotice;
use focus::{Link, Route};
pub use focus::{MediaCall, MediaFocus};
use session::{MediaSession, SessionCommand, SessionTask};

/// A voice server update waits this long for this device's voice state to
/// name the same channel.
const PENDING_FOR: Duration = Duration::from_secs(10);
/// How often the device list is checked while in voice.
const DEVICE_POLL: Duration = Duration::from_secs(2);
/// Push-to-talk's release delay goes up to 2 s (plan §7.4).
const MAX_RELEASE: Duration = Duration::from_secs(2);
/// Manual sensitivity stays within this range of levels.
const SENSITIVITY_DBFS: (f32, f32) = (-100.0, 0.0);
/// The bitrate until the node says the channel's.
const DEFAULT_BITRATE: u32 = 64_000;

/// How the media engine is run.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct MediaOptions {
    /// Off in tests, so they never open the computer's microphone.
    pub open_devices: bool,
}

/// What to do with a voice server update.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Decision {
    Connect,
    /// It is for a channel this device is not in (yet).
    Wait,
    /// Too old to use.
    Drop,
}

fn decide(call: Option<&MediaCall>, server: &VoiceServer, age: Duration) -> Decision {
    if age > PENDING_FOR {
        return Decision::Drop;
    }
    match call {
        Some(call)
            if call.server_key == server.server_key && call.channel_id == server.channel_id =>
        {
            Decision::Connect
        }
        _ => Decision::Wait,
    }
}

pub(crate) struct Media {
    runtime: Handle,
    options: MediaOptions,
    events: mpsc::UnboundedSender<MediaEvent>,
    notices: mpsc::UnboundedSender<MediaNotice>,
    state: Arc<Mutex<State>>,
    video: Arc<Video>,
}

/// How long a preview's engine stays after its sound, so a quick next
/// preview reuses it.
const PREVIEW_TAIL: Duration = Duration::from_millis(500);

/// Closes the preview engine once its last preview has played.
struct PreviewCloser {
    state: Arc<Mutex<State>>,
}

impl PreviewCloser {
    fn close_preview(&self, preview: u64) {
        let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        let done = state
            .preview_engine
            .as_ref()
            .is_some_and(|(owner, _)| *owner == preview);
        let engine = if done {
            state.preview_engine.take()
        } else {
            None
        };
        drop(state);
        drop(engine);
    }
}

#[derive(Default)]
struct State {
    settings: AudioSettings,
    focus: MediaFocus,
    /// Voice server updates waiting for their call's voice state, by
    /// server.
    pending: HashMap<String, (VoiceServer, Instant)>,
    /// Each call's session, by server.
    sessions: HashMap<String, MediaSession>,
    /// The engine every call shares, while any session exists.
    engine: Option<SharedEngine>,
    /// The next call's slot in the engine.
    next_slot: u32,
    push_to_talk_held: bool,
    priority_held: bool,
    /// A talk key was down when the microphone moved: presses are ignored
    /// until it is let go (spec §3.5).
    talk_key_needs_release: bool,
    level_meter: bool,
    mic_test: bool,
    /// The mic test's own engine, while not in voice.
    mic_test_engine: Option<AudioEngine>,
    /// An engine for a soundboard preview while not in voice (speaker
    /// only), and which preview it is for, so a later one keeps it.
    preview_engine: Option<(u64, AudioEngine)>,
    previews: u64,
    /// The listener's choices, per server and user: volume and local mute.
    listening: HashMap<(String, i64), (f32, bool)>,
    /// The same for their screen share's sound (plan §10.5).
    stream_listening: HashMap<(String, i64), (f32, bool)>,
    /// How this person hears music, on every server (Phase 3 §19.8).
    music: MusicListening,
}

impl State {
    /// The calls heard now, by their slots.
    fn heard(&self) -> HashSet<CallSlot> {
        self.sessions
            .iter()
            .filter(|(key, _)| self.focus.call(key).is_some_and(|call| call.audible))
            .map(|(_, session)| session.slot)
            .collect()
    }

    /// A talk key is down.
    fn talk_key_held(&self) -> bool {
        self.push_to_talk_held || self.priority_held
    }
}

/// The engine every call shares, where its frames and news go, and the
/// task that looks after its devices.
struct SharedEngine {
    engine: Arc<AudioEngine>,
    route: Arc<Mutex<Route>>,
    commands: mpsc::UnboundedSender<EngineCommand>,
}

impl SharedEngine {
    fn route(&self) -> MutexGuard<'_, Route> {
        self.route.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn command(&self, command: EngineCommand) {
        if self.commands.send(command).is_err() {
            tracing::debug!(target: "opencord_core::voice", "the engine's task had ended");
        }
    }
}

impl Media {
    pub fn new(
        runtime: Handle,
        options: MediaOptions,
        events: mpsc::UnboundedSender<MediaEvent>,
        notices: mpsc::UnboundedSender<MediaNotice>,
    ) -> Self {
        Self {
            video: Arc::new(Video::new(runtime.clone(), events.clone(), notices.clone())),
            runtime,
            options,
            events,
            notices,
            state: Arc::new(Mutex::new(State::default())),
        }
    }

    /// This device's camera and others' video.
    pub fn video(&self) -> &Arc<Video> {
        &self.video
    }

    /// The engine every call shares, while any call has a session.
    pub(crate) fn call_engine(&self) -> Option<Arc<AudioEngine>> {
        self.lock()
            .engine
            .as_ref()
            .map(|shared| Arc::clone(&shared.engine))
    }

    pub(crate) fn audio_settings(&self) -> AudioSettings {
        self.lock().settings.clone()
    }

    pub(crate) fn events(&self) -> &mpsc::UnboundedSender<MediaEvent> {
        &self.events
    }

    pub(crate) fn options(&self) -> MediaOptions {
        self.options
    }

    /// The calls this device is in, which are heard and which one gets
    /// the microphone, all at once: there is no moment where two calls get
    /// frames.
    pub fn on_focus(&self, client: &Client, focus: MediaFocus) {
        let mut state = self.lock();
        if state.focus == focus {
            return;
        }
        let before = std::mem::replace(&mut state.focus, focus);
        if !state.focus.calls.is_empty() {
            // The calls' engine plays previews from now on.
            state.preview_engine = None;
        }
        // Calls left: their sessions end, and any update still waiting.
        let left: Vec<String> = before
            .calls
            .iter()
            .map(|call| call.server_key.clone())
            .filter(|key| state.focus.call(key).is_none())
            .collect();
        for key in left {
            state.pending.remove(&key);
            self.end_session(&mut state, &key);
        }
        // An update for a call that never came is too old by now.
        state
            .pending
            .retain(|_, (_, at)| at.elapsed() <= PENDING_FOR);
        if let Some(shared) = &state.engine {
            shared.engine.set_muted(state.focus.muted);
            shared.engine.set_deafened(state.focus.deafened);
            for (key, session) in &state.sessions {
                let audible = state.focus.call(key).is_some_and(|call| call.audible);
                shared.engine.set_call_audible(session.slot, audible);
            }
            shared.command(EngineCommand::Heard(state.heard()));
        }
        self.move_mic(&mut state);
        let keys: Vec<String> = state
            .focus
            .calls
            .iter()
            .map(|call| call.server_key.clone())
            .collect();
        for key in keys {
            self.connect_if_ready(&mut state, client, &key);
        }
    }

    /// The microphone goes to the focus's call: frames move at once, a
    /// talk spurt going on ends, a held talk key must be let go first, and
    /// the camera and screen share follow.
    fn move_mic(&self, state: &mut State) {
        let mic = state.focus.mic_call().cloned();
        let held = state.talk_key_held();
        if let Some(shared) = &state.engine {
            let moved = shared
                .route()
                .set_mic(mic.as_ref().map(|call| call.server_key.as_str()), held);
            if moved {
                shared.engine.end_talk();
                if held {
                    shared.engine.set_push_to_talk(false);
                    shared.engine.set_priority_held(false);
                    state.talk_key_needs_release = true;
                    if let Some(call) = &mic {
                        self.notice(MediaNotice::TalkKeyNeedsRelease {
                            server_key: call.server_key.clone(),
                            channel_id: call.channel_id,
                        });
                    }
                }
            }
        }
        self.video
            .follow_mic(mic.as_ref().map(|call| call.server_key.as_str()));
    }

    fn notice(&self, notice: MediaNotice) {
        if self.notices.send(notice).is_err() {
            tracing::debug!(target: "opencord_core::voice", "media news with no client to hear it");
        }
    }

    /// A server named the voice node to use.
    pub fn on_voice_server(&self, client: &Client, server: VoiceServer) {
        let mut state = self.lock();
        let key = server.server_key.clone();
        state.pending.insert(key.clone(), (server, Instant::now()));
        self.connect_if_ready(&mut state, client, &key);
    }

    pub fn apply_settings(&self, settings: AudioSettings) {
        if settings.noise_suppression == NoiseSuppressionMode::High {
            // Loading DeepFilterNet takes a moment; not on the audio thread.
            self.runtime.spawn_blocking(|| {
                let _ = deep_filter::preload();
            });
        }
        let mut state = self.lock();
        if let Some(shared) = &state.engine {
            self.apply_to(&shared.engine, &state.settings, &settings);
            shared.command(EngineCommand::Settings(settings.clone()));
        }
        if let Some(engine) = &state.mic_test_engine {
            self.apply_to(engine, &state.settings, &settings);
        }
        state.settings = settings;
    }

    /// A soundboard sound played in a voice channel (plan §11.5): heard
    /// when this device is in that channel, the call is heard, nothing is
    /// deafened, and the player is not muted here.
    pub fn play_effect(
        &self,
        server_key: &str,
        channel_id: i64,
        user_id: i64,
        samples: Arc<[f32]>,
        gain: f32,
    ) {
        let state = self.lock();
        let here = state.focus.call(server_key).is_some_and(|call| {
            call.channel_id == channel_id && call.audible && !state.focus.deafened
        });
        let muted = state
            .listening
            .get(&(server_key.to_owned(), user_id))
            .is_some_and(|(_, muted)| *muted);
        if let Some(shared) = state.engine.as_ref().filter(|_| here && !muted) {
            shared.engine.play_sound(samples, gain);
        }
    }

    /// A sound heard only on this device, deafened or not: in the calls'
    /// engine when there is one, otherwise through an engine started for
    /// it with the microphone off.
    pub fn preview(&self, samples: Arc<[f32]>, gain: f32) {
        self.play_here(samples, gain, false);
    }

    /// [`Self::preview`] for the trim editor: it replaces the last one, and
    /// [`Self::stop_preview`] stops it.
    pub fn preview_replacing(&self, samples: Arc<[f32]>, gain: f32) {
        self.play_here(samples, gain, true);
    }

    fn play_here(&self, samples: Arc<[f32]>, gain: f32, replacing: bool) {
        let play = |engine: &AudioEngine, samples| {
            if replacing {
                engine.play_preview(samples, gain);
            } else {
                engine.play_own_sound(samples, gain);
            }
        };
        let length = Duration::from_secs_f64(samples.len() as f64 / 48_000.0);
        let mut state = self.lock();
        if let Some(shared) = &state.engine {
            play(&shared.engine, samples);
            return;
        }
        if let Some(engine) = &state.mic_test_engine {
            play(engine, samples);
            return;
        }
        state.previews += 1;
        let preview = state.previews;
        if state.preview_engine.is_none() {
            let settings = EngineSettings {
                input_device: DeviceChoice::Off,
                ..self.engine_settings(&state.settings)
            };
            match AudioEngine::start(settings, |_| {}, |_| {}) {
                Ok(engine) => state.preview_engine = Some((preview, engine)),
                Err(error) => {
                    let _ = self.events.send(MediaEvent::DeviceFailed {
                        output: true,
                        message: error.to_string(),
                    });
                    return;
                }
            }
        }
        if let Some((owner, engine)) = &mut state.preview_engine {
            *owner = preview;
            play(engine, samples);
        }
        // Closed when the last preview has played out.
        let media = self.preview_closer();
        self.runtime.spawn(async move {
            tokio::time::sleep(length + PREVIEW_TAIL).await;
            media.close_preview(preview);
        });
    }

    /// Stops what [`Self::preview_replacing`] is playing, if anything.
    pub fn stop_preview(&self) {
        let state = self.lock();
        if let Some(shared) = &state.engine {
            shared.engine.stop_preview();
        }
        if let Some(engine) = &state.mic_test_engine {
            engine.stop_preview();
        }
        if let Some((_, engine)) = &state.preview_engine {
            engine.stop_preview();
        }
    }

    fn preview_closer(&self) -> PreviewCloser {
        PreviewCloser {
            state: Arc::clone(&self.state),
        }
    }

    /// What changed from `old` to `new`, to a running engine.
    fn apply_to(&self, engine: &AudioEngine, old: &AudioSettings, new: &AudioSettings) {
        if new.input_device != old.input_device {
            engine.set_input_device(self.device_choice(new.input_device.as_deref()));
        }
        if new.output_device != old.output_device {
            engine.set_output_device(self.device_choice(new.output_device.as_deref()));
        }
        if input_mode(new) != input_mode(old) {
            engine.set_mode(input_mode(new));
        }
        if processing(new) != processing(old) {
            engine.set_processing(processing(new));
        }
        engine.set_input_volume(new.input_volume);
        engine.set_output_volume(new.output_volume);
    }

    /// A global hotkey went down or up: push-to-talk and the priority key
    /// act here; the toggles go to the app.
    pub fn on_hotkey(&self, event: HotkeyEvent) {
        match event {
            HotkeyEvent::Pressed(hotkeys::HotkeyAction::PushToTalk) => self.set_push_to_talk(true),
            HotkeyEvent::Released(hotkeys::HotkeyAction::PushToTalk) => {
                self.set_push_to_talk(false)
            }
            HotkeyEvent::Pressed(hotkeys::HotkeyAction::PrioritySpeaker) => {
                self.set_priority_speaker(true)
            }
            HotkeyEvent::Released(hotkeys::HotkeyAction::PrioritySpeaker) => {
                self.set_priority_speaker(false)
            }
            HotkeyEvent::Pressed(action) => {
                let _ = self.events.send(MediaEvent::HotkeyPressed {
                    action: hotkey_action_from(action),
                });
            }
            HotkeyEvent::Released(_) => {}
        }
    }

    /// Push-to-talk's key went down or up, from the global hotkey or the
    /// app. After the microphone moved while it was down, a press counts
    /// only once it has been let go.
    pub fn set_push_to_talk(&self, held: bool) {
        let mut state = self.lock();
        state.push_to_talk_held = held;
        self.talk_key_changed(&mut state);
        if state.talk_key_needs_release {
            return;
        }
        if let Some(shared) = &state.engine {
            shared.engine.set_push_to_talk(held);
        }
    }

    /// The priority speaker key went down or up; like push-to-talk, it
    /// counts again only once let go after the microphone moved.
    pub fn set_priority_speaker(&self, held: bool) {
        let mut state = self.lock();
        state.priority_held = held;
        self.talk_key_changed(&mut state);
        if state.talk_key_needs_release {
            return;
        }
        if let Some(shared) = &state.engine {
            shared.engine.set_priority_held(held);
        }
    }

    /// Both talk keys up: the next press talks again.
    fn talk_key_changed(&self, state: &mut State) {
        if state.talk_key_held() || !state.talk_key_needs_release {
            return;
        }
        state.talk_key_needs_release = false;
        if let Some(shared) = &state.engine {
            shared.route().released();
        }
    }

    /// Report the microphone's level while a meter shows it.
    pub fn set_level_meter(&self, on: bool) {
        let mut state = self.lock();
        state.level_meter = on;
        if let Some(shared) = &state.engine {
            shared.engine.set_level_meter(on);
        }
        if let Some(engine) = &state.mic_test_engine {
            engine.set_level_meter(on);
        }
    }

    /// Hear what would be sent: in voice, through the calls' engine;
    /// otherwise through one of its own.
    pub fn set_mic_test(&self, on: bool) {
        let mut state = self.lock();
        state.mic_test = on;
        if let Some(shared) = &state.engine {
            shared.engine.set_mic_test(on);
            return;
        }
        state.preview_engine = None;
        state.mic_test_engine = if on {
            self.start_mic_test(&state)
        } else {
            None
        };
    }

    fn start_mic_test(&self, state: &State) -> Option<AudioEngine> {
        let events = self.events.clone();
        let engine = AudioEngine::start(
            self.engine_settings(&state.settings),
            |_| {},
            move |event| {
                let event = match event {
                    EngineEvent::InputLevel(dbfs) => MediaEvent::InputLevel { dbfs },
                    EngineEvent::DeviceFellBack { output, device } => {
                        MediaEvent::DeviceFellBack { output, device }
                    }
                    EngineEvent::DeviceFailed { output, message } => {
                        MediaEvent::DeviceFailed { output, message }
                    }
                    EngineEvent::NoiseSuppressionFellBack => MediaEvent::NoiseSuppressionFellBack,
                    EngineEvent::Talking { .. }
                    | EngineEvent::Speaking(_)
                    | EngineEvent::SpeakingWhileMuted
                    | EngineEvent::StreamDelay { .. } => return,
                };
                let _ = events.send(event);
            },
        );
        match engine {
            Ok(engine) => {
                // It sends nowhere. Muted, the test opens the microphone as
                // if push to talk were held (spec §8.4).
                engine.set_muted(true);
                engine.set_mic_test(true);
                engine.set_level_meter(state.level_meter);
                Some(engine)
            }
            Err(error) => {
                let _ = self.events.send(MediaEvent::DeviceFailed {
                    output: false,
                    message: error.to_string(),
                });
                None
            }
        }
    }

    fn engine_settings(&self, settings: &AudioSettings) -> EngineSettings {
        EngineSettings {
            input_device: self.device_choice(settings.input_device.as_deref()),
            output_device: self.device_choice(settings.output_device.as_deref()),
            processor: ProcessorSettings {
                mode: input_mode(settings),
                processing: processing(settings),
                bitrate: DEFAULT_BITRATE,
                input_volume: settings.input_volume,
                output_volume: settings.output_volume,
            },
        }
    }

    /// `server_key`'s session's slot in the engine, and the engine.
    fn session_engine<'a>(
        &self,
        state: &'a State,
        server_key: &str,
    ) -> Option<(CallSlot, &'a Arc<AudioEngine>)> {
        let session = state.sessions.get(server_key)?;
        let shared = state.engine.as_ref()?;
        Some((session.slot, &shared.engine))
    }

    pub fn set_user_volume(&self, server_key: &str, user_id: i64, volume: f32) {
        let mut state = self.lock();
        let choice = state
            .listening
            .entry((server_key.to_owned(), user_id))
            .or_insert((1.0, false));
        choice.0 = volume;
        if let Some((slot, engine)) = self.session_engine(&state, server_key) {
            engine.set_user_volume(slot, user_id, volume);
        }
    }

    /// How loud someone's screen share sound is here, 0–2, apart from
    /// their voice.
    pub fn set_stream_volume(&self, server_key: &str, user_id: i64, volume: f32) {
        let mut state = self.lock();
        let choice = state
            .stream_listening
            .entry((server_key.to_owned(), user_id))
            .or_insert((1.0, false));
        choice.0 = volume;
        if let Some((slot, engine)) = self.session_engine(&state, server_key) {
            engine.set_stream_volume(slot, user_id, volume);
        }
    }

    pub fn set_stream_mute(&self, server_key: &str, user_id: i64, muted: bool) {
        let mut state = self.lock();
        let choice = state
            .stream_listening
            .entry((server_key.to_owned(), user_id))
            .or_insert((1.0, false));
        choice.1 = muted;
        if let Some((slot, engine)) = self.session_engine(&state, server_key) {
            engine.set_stream_mute(slot, user_id, muted);
        }
    }

    /// Someone's screen share in `server_key`'s call is no longer watched
    /// here: its sound stops.
    pub fn stop_stream_audio(&self, server_key: &str, user_id: i64) {
        let state = self.lock();
        if let Some((slot, engine)) = self.session_engine(&state, server_key) {
            engine.remove_stream(slot, user_id);
        }
    }

    pub fn set_user_local_mute(&self, server_key: &str, user_id: i64, muted: bool) {
        let mut state = self.lock();
        let choice = state
            .listening
            .entry((server_key.to_owned(), user_id))
            .or_insert((1.0, false));
        choice.1 = muted;
        if let Some((slot, engine)) = self.session_engine(&state, server_key) {
            engine.set_local_mute(slot, user_id, muted);
        }
    }

    /// This person's music volume (0–2), mute and whether music is lowered
    /// while people talk, for every server (Phase 3 plan §19.8). Muted, the
    /// voice node stops sending the music.
    pub fn set_music_listening(&self, listening: MusicListening) {
        let mut state = self.lock();
        state.music = listening;
        for session in state.sessions.values() {
            if session
                .commands
                .send(SessionCommand::Music(listening))
                .is_err()
            {
                tracing::debug!(target: "opencord_core::voice", "a call's task had ended");
            }
        }
    }

    fn connect_if_ready(&self, state: &mut State, client: &Client, server_key: &str) {
        let Some((server, at)) = state.pending.remove(server_key) else {
            return;
        };
        match decide(state.focus.call(server_key), &server, at.elapsed()) {
            Decision::Drop => {}
            Decision::Wait => {
                state.pending.insert(server_key.to_owned(), (server, at));
            }
            Decision::Connect => {
                if !state.sessions.contains_key(server_key)
                    && let Some(session) = self.start_session(state, client, server_key)
                {
                    state.sessions.insert(server_key.to_owned(), session);
                    if let Some(shared) = &state.engine {
                        shared.command(EngineCommand::Heard(state.heard()));
                    }
                }
                if let Some(session) = state.sessions.get(server_key)
                    && session
                        .commands
                        .send(SessionCommand::Connect(server))
                        .is_err()
                {
                    tracing::debug!(target: "opencord_core::voice", "a call's task had ended");
                }
            }
        }
    }

    /// Starts the engine every call shares, with the focus's microphone.
    fn start_engine(&self, state: &mut State) -> Option<()> {
        // The mic test moves to the calls' engine.
        state.mic_test_engine = None;
        let (engine_events, engine_events_received) = mpsc::unbounded_channel();
        let route = Arc::new(Mutex::new(Route::new(engine_events)));
        let frames_route = Arc::clone(&route);
        let events_route = Arc::clone(&route);
        let engine = AudioEngine::start(
            self.engine_settings(&state.settings),
            move |frame| {
                frames_route
                    .lock()
                    .unwrap_or_else(PoisonError::into_inner)
                    .frame(frame);
            },
            move |event| {
                events_route
                    .lock()
                    .unwrap_or_else(PoisonError::into_inner)
                    .event(event);
            },
        );
        let engine = match engine {
            Ok(engine) => Arc::new(engine),
            Err(error) => {
                let _ = self.events.send(MediaEvent::DeviceFailed {
                    output: false,
                    message: error.to_string(),
                });
                return None;
            }
        };
        engine.set_muted(state.focus.muted);
        engine.set_deafened(state.focus.deafened);
        engine.set_push_to_talk(state.push_to_talk_held && !state.talk_key_needs_release);
        engine.set_priority_held(state.priority_held && !state.talk_key_needs_release);
        engine.set_level_meter(state.level_meter);
        engine.set_mic_test(state.mic_test);
        route
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .set_mic(
                state.focus.mic_call().map(|call| call.server_key.as_str()),
                false,
            );
        self.video.set_audio_engine(Some(Arc::clone(&engine)));
        let (commands, commands_received) = mpsc::unbounded_channel();
        let task = EngineTask {
            engine: Arc::downgrade(&engine),
            events: self.events.clone(),
            settings: state.settings.clone(),
            open_devices: self.options.open_devices,
        };
        self.runtime
            .spawn(task.run(commands_received, engine_events_received));
        state.engine = Some(SharedEngine {
            engine,
            route,
            commands,
        });
        Some(())
    }

    fn start_session(
        &self,
        state: &mut State,
        client: &Client,
        server_key: &str,
    ) -> Option<MediaSession> {
        if state.engine.is_none() {
            self.start_engine(state)?;
        }
        let shared = state.engine.as_ref()?;
        let engine = Arc::clone(&shared.engine);
        let slot = CallSlot(state.next_slot);
        state.next_slot = state.next_slot.wrapping_add(1);
        let (frames, frames_received) = mpsc::unbounded_channel();
        let (events, events_received) = mpsc::unbounded_channel();
        shared.route().link(
            server_key,
            Link {
                slot,
                frames,
                events,
            },
        );
        let audible = state
            .focus
            .call(server_key)
            .is_some_and(|call| call.audible);
        engine.set_call_audible(slot, audible);
        for ((key, user_id), (volume, muted)) in &state.listening {
            if key == server_key {
                engine.set_user_volume(slot, *user_id, *volume);
                engine.set_local_mute(slot, *user_id, *muted);
            }
        }
        for ((key, user_id), (volume, muted)) in &state.stream_listening {
            if key == server_key {
                engine.set_stream_volume(slot, *user_id, *volume);
                engine.set_stream_mute(slot, *user_id, *muted);
            }
        }
        engine.set_music_volume(slot, state.music.volume, state.music.muted);
        let (commands, commands_received) = mpsc::unbounded_channel();
        let task = SessionTask {
            client: client.clone(),
            server_key: server_key.to_owned(),
            slot,
            engine,
            events: self.events.clone(),
            video: Arc::clone(&self.video),
            music: state.music,
        };
        self.runtime
            .spawn(task.run(commands_received, frames_received, events_received));
        Some(MediaSession { slot, commands })
    }

    /// `server_key`'s call ended here: its session stops, and with the last
    /// one the engine.
    fn end_session(&self, state: &mut State, server_key: &str) {
        let Some(session) = state.sessions.remove(server_key) else {
            return;
        };
        if let Some(shared) = &state.engine {
            shared.route().unlink(server_key);
        }
        drop(session);
        if state.sessions.is_empty()
            && let Some(shared) = state.engine.take()
        {
            self.video.release_audio_engine(&shared.engine);
            // Leaving the last call ends the mic test (spec §8.4): no
            // engine of its own starts.
            state.mic_test = false;
        }
    }

    fn device_choice(&self, id: Option<&str>) -> DeviceChoice {
        device_choice(self.options.open_devices, id)
    }

    fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

/// What the engine task is told.
enum EngineCommand {
    Settings(AudioSettings),
    /// The calls heard now: only their people lower other apps.
    Heard(HashSet<CallSlot>),
}

/// Looks after what the shared engine does for every call at once: the
/// devices (falling back and coming back), the microphone's level, and
/// lowering other apps while people are heard or this device talks.
struct EngineTask {
    engine: Weak<AudioEngine>,
    events: mpsc::UnboundedSender<MediaEvent>,
    settings: AudioSettings,
    open_devices: bool,
}

impl EngineTask {
    async fn run(
        mut self,
        mut commands: mpsc::UnboundedReceiver<EngineCommand>,
        mut engine_events: mpsc::UnboundedReceiver<EngineEvent>,
    ) {
        // Other apps lowered while people talk; put back when this ends.
        let mut ducking = Ducking::default();
        // Who speaks, in every call, heard or not.
        let mut speaking: HashSet<(CallSlot, i64)> = HashSet::new();
        let mut heard: HashSet<CallSlot> = HashSet::new();
        let mut devices_at = Instant::now() + DEVICE_POLL;
        let mut devices: Option<AudioDevices> = None;
        let mut fell_back = (false, false);
        loop {
            tokio::select! {
                command = commands.recv() => match command {
                    Some(EngineCommand::Settings(settings)) => {
                        self.settings = settings;
                        ducking.update(&self.settings, Instant::now());
                    }
                    Some(EngineCommand::Heard(now_heard)) => {
                        for &(call, user_id) in &speaking {
                            let (was, is) = (heard.contains(&call), now_heard.contains(&call));
                            if was != is {
                                ducking.others_speaking((call, user_id), is);
                            }
                        }
                        heard = now_heard;
                        ducking.update(&self.settings, Instant::now());
                    }
                    None => {
                        ducking.clear();
                        ducking.update(&self.settings, Instant::now());
                        return;
                    }
                },
                Some(event) = engine_events.recv() => match event {
                    EngineEvent::Talking { talking, .. } => {
                        ducking.talking(talking);
                        ducking.update(&self.settings, Instant::now());
                    }
                    EngineEvent::Speaking(changes) => {
                        for (call, user_id, now) in changes {
                            if now {
                                speaking.insert((call, user_id));
                            } else {
                                speaking.remove(&(call, user_id));
                            }
                            if heard.contains(&call) {
                                ducking.others_speaking((call, user_id), now);
                            }
                        }
                        ducking.update(&self.settings, Instant::now());
                    }
                    EngineEvent::InputLevel(dbfs) => {
                        let _ = self.events.send(MediaEvent::InputLevel { dbfs });
                    }
                    EngineEvent::SpeakingWhileMuted => {
                        let _ = self.events.send(MediaEvent::SpeakingWhileMuted);
                    }
                    EngineEvent::NoiseSuppressionFellBack => {
                        let _ = self.events.send(MediaEvent::NoiseSuppressionFellBack);
                    }
                    EngineEvent::DeviceFellBack { output, device } => {
                        if output { fell_back.1 = true } else { fell_back.0 = true }
                        let _ = self.events.send(MediaEvent::DeviceFellBack { output, device });
                    }
                    EngineEvent::DeviceFailed { output, message } => {
                        let _ = self.events.send(MediaEvent::DeviceFailed { output, message });
                    }
                    // Each call's session has these.
                    EngineEvent::StreamDelay { .. } => {}
                },
                () = sleep_until(ducking.release_at()) => {
                    ducking.update(&self.settings, Instant::now());
                }
                () = tokio::time::sleep_until(devices_at), if self.open_devices => {
                    devices_at = Instant::now() + DEVICE_POLL;
                    let Ok(now) = tokio::task::spawn_blocking(audio_devices).await else {
                        continue;
                    };
                    if devices.as_ref() == Some(&now) {
                        continue;
                    }
                    self.switch_back(&now, &mut fell_back);
                    let _ = self.events.send(MediaEvent::DevicesChanged(now.clone()));
                    devices = Some(now);
                }
            }
        }
    }

    /// A chosen device that had gone away is back: use it again.
    fn switch_back(&self, devices: &AudioDevices, fell_back: &mut (bool, bool)) {
        let Some(engine) = self.engine.upgrade() else {
            return;
        };
        let listed = |list: &[AudioDevice], id: &Option<String>| {
            id.as_ref()
                .is_some_and(|id| list.iter().any(|device| device.id == *id))
        };
        if fell_back.0 && listed(&devices.inputs, &self.settings.input_device) {
            fell_back.0 = false;
            engine.set_input_device(device_choice(
                self.open_devices,
                self.settings.input_device.as_deref(),
            ));
        }
        if fell_back.1 && listed(&devices.outputs, &self.settings.output_device) {
            fell_back.1 = false;
            engine.set_output_device(device_choice(
                self.open_devices,
                self.settings.output_device.as_deref(),
            ));
        }
    }
}

async fn sleep_until(at: Option<Instant>) {
    match at {
        Some(at) => tokio::time::sleep_until(at).await,
        None => std::future::pending().await,
    }
}

fn device_choice(open_devices: bool, id: Option<&str>) -> DeviceChoice {
    match (open_devices, id) {
        (false, _) => DeviceChoice::Off,
        (true, None) => DeviceChoice::Default,
        (true, Some(id)) => DeviceChoice::Id(id.to_owned()),
    }
}

fn input_mode(settings: &AudioSettings) -> InputMode {
    if settings.push_to_talk {
        let release_delay = Duration::from_millis(u64::from(settings.push_to_talk_release_ms));
        InputMode::PushToTalk {
            release_delay: release_delay.min(MAX_RELEASE),
        }
    } else if settings.automatic_sensitivity {
        InputMode::VoiceActivity(Sensitivity::Automatic)
    } else {
        let (lowest, highest) = SENSITIVITY_DBFS;
        InputMode::VoiceActivity(Sensitivity::Manual {
            threshold_dbfs: settings.sensitivity_dbfs.clamp(lowest, highest),
        })
    }
}

pub(crate) fn processing(settings: &AudioSettings) -> ProcessingSettings {
    ProcessingSettings {
        echo_cancellation: settings.echo_cancellation,
        noise_suppression: match settings.noise_suppression {
            NoiseSuppressionMode::Off => NoiseSuppression::Off,
            NoiseSuppressionMode::Standard => NoiseSuppression::Standard,
            NoiseSuppressionMode::High => NoiseSuppression::High,
        },
        automatic_gain: settings.automatic_gain,
    }
}

/// The app's hotkeys, checked, as the hotkeys module takes them.
pub(crate) fn hotkey_bindings(
    bindings: &[HotkeyBinding],
) -> Result<Vec<hotkeys::HotkeyBinding>, CoreError> {
    bindings
        .iter()
        .map(|binding| {
            Ok(hotkeys::HotkeyBinding {
                action: hotkey_action_to(binding.action),
                accelerator: binding.accelerator.parse().map_err(
                    |error: hotkeys::AcceleratorError| CoreError::InvalidInput {
                        message: error.to_string(),
                    },
                )?,
            })
        })
        .collect()
}

fn hotkey_action_to(action: HotkeyAction) -> hotkeys::HotkeyAction {
    match action {
        HotkeyAction::PushToTalk => hotkeys::HotkeyAction::PushToTalk,
        HotkeyAction::PrioritySpeaker => hotkeys::HotkeyAction::PrioritySpeaker,
        HotkeyAction::ToggleMute => hotkeys::HotkeyAction::ToggleMute,
        HotkeyAction::ToggleDeafen => hotkeys::HotkeyAction::ToggleDeafen,
        HotkeyAction::ToggleInputMode => hotkeys::HotkeyAction::ToggleInputMode,
        HotkeyAction::ToggleMusicMute => hotkeys::HotkeyAction::ToggleMusicMute,
    }
}

fn hotkey_action_from(action: hotkeys::HotkeyAction) -> HotkeyAction {
    match action {
        hotkeys::HotkeyAction::PushToTalk => HotkeyAction::PushToTalk,
        hotkeys::HotkeyAction::PrioritySpeaker => HotkeyAction::PrioritySpeaker,
        hotkeys::HotkeyAction::ToggleMute => HotkeyAction::ToggleMute,
        hotkeys::HotkeyAction::ToggleDeafen => HotkeyAction::ToggleDeafen,
        hotkeys::HotkeyAction::ToggleInputMode => HotkeyAction::ToggleInputMode,
        hotkeys::HotkeyAction::ToggleMusicMute => HotkeyAction::ToggleMusicMute,
    }
}

pub(crate) fn hotkey_support_from(support: hotkeys::HotkeySupport) -> HotkeySupport {
    match support {
        hotkeys::HotkeySupport::Global { method, mouse } => HotkeySupport::Global { method, mouse },
        hotkeys::HotkeySupport::FocusedOnly {
            reason,
            settings_url,
        } => HotkeySupport::FocusedOnly {
            reason,
            settings_url,
        },
    }
}

/// Microphones and speakers the system offers now. Listing can take a
/// moment; call it off the UI thread.
pub fn audio_devices() -> AudioDevices {
    let list = device::devices();
    let convert = |devices: Vec<device::DeviceInfo>| {
        devices
            .into_iter()
            .map(|device| AudioDevice {
                id: device.id,
                name: device.name,
            })
            .collect()
    };
    AudioDevices {
        inputs: convert(list.inputs),
        outputs: convert(list.outputs),
        default_input: list.default_input,
        default_output: list.default_output,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use opencord_media::audio::capture::EncodedFrame;

    fn server(key: &str, channel_id: i64) -> VoiceServer {
        VoiceServer {
            server_key: key.to_owned(),
            user_id: 1,
            session_id: "s".to_owned(),
            channel_id,
            endpoint: String::new(),
            certificate_fingerprint: vec![0; 32],
            token: vec![1],
        }
    }

    fn call(key: &str, channel_id: i64) -> MediaCall {
        MediaCall {
            server_key: key.to_owned(),
            channel_id,
            audible: true,
        }
    }

    #[test]
    fn a_voice_server_for_this_devices_channel_connects() {
        let decision = decide(Some(&call("a", 5)), &server("a", 5), Duration::ZERO);

        assert_eq!(decision, Decision::Connect);
    }

    #[test]
    fn a_voice_server_waits_for_the_voice_state_that_matches_it() {
        let elsewhere = decide(Some(&call("a", 5)), &server("a", 6), Duration::ZERO);
        let other_server = decide(Some(&call("b", 5)), &server("a", 5), Duration::ZERO);
        let not_in_voice = decide(None, &server("a", 5), Duration::ZERO);

        assert_eq!(elsewhere, Decision::Wait);
        assert_eq!(other_server, Decision::Wait);
        assert_eq!(not_in_voice, Decision::Wait);
    }

    #[test]
    fn an_old_voice_server_is_dropped() {
        let decision = decide(
            Some(&call("a", 5)),
            &server("a", 5),
            PENDING_FOR + Duration::from_millis(1),
        );

        assert_eq!(decision, Decision::Drop);
    }

    #[test]
    fn devices_stay_closed_when_media_must_not_open_them() {
        assert_eq!(device_choice(false, Some("pipewire:x")), DeviceChoice::Off);
        assert_eq!(device_choice(true, None), DeviceChoice::Default);
        assert_eq!(
            device_choice(true, Some("pipewire:x")),
            DeviceChoice::Id("pipewire:x".to_owned())
        );
    }

    #[test]
    fn push_to_talk_keeps_its_release_delay_within_two_seconds() {
        let settings = |ms| AudioSettings {
            push_to_talk: true,
            push_to_talk_release_ms: ms,
            ..AudioSettings::default()
        };

        assert_eq!(
            input_mode(&settings(350)),
            InputMode::PushToTalk {
                release_delay: Duration::from_millis(350)
            }
        );
        assert_eq!(
            input_mode(&settings(10_000)),
            InputMode::PushToTalk {
                release_delay: Duration::from_secs(2)
            }
        );
    }

    #[test]
    fn voice_activity_is_automatic_or_at_a_level() {
        let manual = AudioSettings {
            automatic_sensitivity: false,
            sensitivity_dbfs: -52.0,
            ..AudioSettings::default()
        };
        let out_of_range = AudioSettings {
            sensitivity_dbfs: 12.0,
            ..manual.clone()
        };

        assert_eq!(
            input_mode(&AudioSettings::default()),
            InputMode::VoiceActivity(Sensitivity::Automatic)
        );
        assert_eq!(
            input_mode(&manual),
            InputMode::VoiceActivity(Sensitivity::Manual {
                threshold_dbfs: -52.0
            })
        );
        assert_eq!(
            input_mode(&out_of_range),
            InputMode::VoiceActivity(Sensitivity::Manual {
                threshold_dbfs: 0.0
            })
        );
    }

    #[test]
    fn the_processing_follows_the_settings() {
        let settings = AudioSettings {
            echo_cancellation: false,
            noise_suppression: NoiseSuppressionMode::High,
            automatic_gain: false,
            ..AudioSettings::default()
        };

        assert_eq!(
            processing(&settings),
            ProcessingSettings {
                echo_cancellation: false,
                noise_suppression: NoiseSuppression::High,
                automatic_gain: false,
            }
        );
        assert_eq!(
            processing(&AudioSettings::default()),
            ProcessingSettings::default()
        );
    }

    /// Media with its devices closed, a client to hand it, and what media
    /// tells the app and the client.
    struct Harness {
        media: Media,
        client: Client,
        notices: mpsc::UnboundedReceiver<MediaNotice>,
        _events: mpsc::UnboundedReceiver<MediaEvent>,
        _dir: tempfile::TempDir,
    }

    fn harness() -> Harness {
        let dir = tempfile::tempdir().unwrap();
        let (client, _) = Client::new(dir.path(), Handle::current()).unwrap();
        let (events, events_received) = mpsc::unbounded_channel();
        let (notices, notices_received) = mpsc::unbounded_channel();
        let media = Media::new(
            Handle::current(),
            MediaOptions {
                open_devices: false,
            },
            events,
            notices,
        );
        Harness {
            media,
            client,
            notices: notices_received,
            _events: events_received,
            _dir: dir,
        }
    }

    /// Calls a (channel 1) and b (channel 2), by their keys: addresses
    /// nothing listens on, so their connections fail quietly.
    const A: &str = "127.0.0.1:9";
    const B: &str = "127.0.0.1:13";

    fn channel_of(key: &str) -> i64 {
        if key == A { 1 } else { 2 }
    }

    fn focus(keys: &[&str], mic: Option<&str>) -> MediaFocus {
        MediaFocus {
            calls: keys
                .iter()
                .map(|key| MediaCall {
                    server_key: (*key).to_owned(),
                    channel_id: channel_of(key),
                    audible: Some(*key) == mic,
                })
                .collect(),
            mic: mic.map(str::to_owned),
            muted: false,
            deafened: false,
        }
    }

    impl Harness {
        /// In `keys`' calls, each with its session, `mic` the
        /// microphone's.
        fn join(&self, keys: &[&str], mic: Option<&str>) {
            self.media.on_focus(&self.client, focus(keys, mic));
            for key in keys {
                self.media
                    .on_voice_server(&self.client, server(key, channel_of(key)));
            }
        }

        fn refocus(&self, keys: &[&str], mic: Option<&str>) {
            self.media.on_focus(&self.client, focus(keys, mic));
        }

        /// Stands in for `key`'s session where the engine's frames and
        /// news arrive.
        fn listen(&self, key: &str) -> Ends {
            let state = self.media.lock();
            let slot = state.sessions[key].slot;
            let (frames, frames_received) = mpsc::unbounded_channel();
            let (events, events_received) = mpsc::unbounded_channel();
            state.engine.as_ref().unwrap().route().link(
                key,
                Link {
                    slot,
                    frames,
                    events,
                },
            );
            Ends {
                frames: frames_received,
                events: events_received,
            }
        }

        /// A frame from the microphone, as the engine hands it over.
        fn speak(&self, position: u64, marker: bool) {
            let state = self.media.lock();
            state.engine.as_ref().unwrap().route().frame(EncodedFrame {
                payload: vec![1, 2, 3],
                position,
                marker,
                audio_level: 30,
            });
        }

        /// News from the engine, as it hands it over.
        fn engine_says(&self, event: EngineEvent) {
            let state = self.media.lock();
            state.engine.as_ref().unwrap().route().event(event);
        }

        fn notices(&mut self) -> Vec<MediaNotice> {
            std::iter::from_fn(|| self.notices.try_recv().ok()).collect()
        }
    }

    struct Ends {
        frames: mpsc::UnboundedReceiver<EncodedFrame>,
        events: mpsc::UnboundedReceiver<EngineEvent>,
    }

    impl Ends {
        fn frames(&mut self) -> Vec<u64> {
            std::iter::from_fn(|| self.frames.try_recv().ok())
                .map(|frame| frame.position)
                .collect()
        }

        fn events(&mut self) -> Vec<EngineEvent> {
            std::iter::from_fn(|| self.events.try_recv().ok()).collect()
        }
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn frames_reach_only_the_mic_call() {
        let h = harness();
        h.join(&[A, B], Some(A));
        let (mut a, mut b) = (h.listen(A), h.listen(B));

        h.speak(0, true);
        h.speak(960, false);
        h.refocus(&[A, B], Some(B));
        h.speak(1_920, true);
        h.speak(2_880, false);

        assert_eq!(a.frames(), [0, 960]);
        assert_eq!(b.frames(), [1_920, 2_880]);
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn a_held_talk_key_needs_a_fresh_press_after_the_mic_moves() {
        let mut h = harness();
        h.join(&[A, B], Some(A));
        let (mut a, mut b) = (h.listen(A), h.listen(B));
        h.media.set_push_to_talk(true);
        h.speak(0, true);

        h.refocus(&[A, B], Some(B));
        h.speak(960, true);
        // The key still down (a repeat): still nothing.
        h.media.set_push_to_talk(true);
        h.speak(1_920, true);
        let while_held = (a.frames(), b.frames());
        h.media.set_push_to_talk(false);
        h.media.set_push_to_talk(true);
        h.speak(2_880, true);

        assert_eq!(while_held, (vec![0], vec![]), "nothing while held");
        assert_eq!(b.frames(), [2_880], "a fresh press talks in the new call");
        assert_eq!(a.frames(), Vec::<u64>::new());
        let asked: Vec<MediaNotice> = h
            .notices()
            .into_iter()
            .filter(|notice| matches!(notice, MediaNotice::TalkKeyNeedsRelease { .. }))
            .collect();
        assert_eq!(
            asked,
            [MediaNotice::TalkKeyNeedsRelease {
                server_key: B.to_owned(),
                channel_id: 2,
            }]
        );
    }

    /// Review focus 2: leaving or closing the live call while push to
    /// talk is held.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn leaving_the_mic_call_while_talking_sends_nothing_to_the_next() {
        let h = harness();
        h.join(&[A, B], Some(A));
        let mut b = h.listen(B);
        h.media.set_push_to_talk(true);
        h.speak(0, true);

        h.refocus(&[B], Some(B));
        h.speak(960, true);
        h.speak(1_920, false);
        let while_held = b.frames();
        h.media.set_push_to_talk(false);
        h.media.set_push_to_talk(true);
        h.speak(2_880, true);

        assert_eq!(while_held, Vec::<u64>::new());
        assert_eq!(b.frames(), [2_880]);
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn the_old_mic_call_stops_showing_speaking() {
        let h = harness();
        h.join(&[A, B], Some(A));
        let (mut a, mut b) = (h.listen(A), h.listen(B));
        let talking = |now| EngineEvent::Talking {
            talking: now,
            priority: false,
        };
        h.engine_says(talking(true));
        let before = a.events();

        h.refocus(&[A, B], Some(B));

        assert_eq!(before, [talking(true)]);
        assert_eq!(a.events(), [talking(false)], "a hears this device stopped");
        assert_eq!(b.events(), [], "b hears of talking only when it starts");
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn the_engine_lives_from_the_first_call_to_the_last() {
        let h = harness();
        assert!(h.media.call_engine().is_none());
        h.join(&[A, B], Some(A));
        let engine = h.media.call_engine().expect("an engine for the calls");

        h.refocus(&[B], Some(B));
        let after_one = h.media.call_engine();
        h.refocus(&[], None);

        assert!(
            after_one.is_some_and(|after| Arc::ptr_eq(&after, &engine)),
            "the same engine while a call is left"
        );
        assert!(h.media.call_engine().is_none(), "none after the last");
    }

    #[tokio::test]
    async fn hotkeys_hold_push_to_talk_and_the_priority_key_and_tell_the_app_of_toggles() {
        use opencord_media::hotkeys::{HotkeyAction as Action, HotkeyEvent};
        let (events, mut received) = mpsc::unbounded_channel();
        let (notices, _notices) = mpsc::unbounded_channel();
        let media = Media::new(
            Handle::current(),
            MediaOptions {
                open_devices: false,
            },
            events,
            notices,
        );

        media.on_hotkey(HotkeyEvent::Pressed(Action::PushToTalk));
        media.on_hotkey(HotkeyEvent::Pressed(Action::PrioritySpeaker));
        let held = {
            let state = media.lock();
            (state.push_to_talk_held, state.priority_held)
        };
        media.on_hotkey(HotkeyEvent::Released(Action::PushToTalk));
        media.on_hotkey(HotkeyEvent::Pressed(Action::ToggleMute));
        media.on_hotkey(HotkeyEvent::Released(Action::ToggleMute));
        media.on_hotkey(HotkeyEvent::Pressed(Action::ToggleDeafen));

        assert_eq!(held, (true, true));
        assert!(!media.lock().push_to_talk_held);
        assert_eq!(
            received.try_recv().unwrap(),
            MediaEvent::HotkeyPressed {
                action: HotkeyAction::ToggleMute
            }
        );
        assert_eq!(
            received.try_recv().unwrap(),
            MediaEvent::HotkeyPressed {
                action: HotkeyAction::ToggleDeafen
            }
        );
        assert!(
            received.try_recv().is_err(),
            "releases of toggles say nothing"
        );
    }

    #[test]
    fn a_hotkey_with_a_key_it_cannot_use_is_refused() {
        let bindings = vec![HotkeyBinding {
            action: HotkeyAction::PushToTalk,
            accelerator: "CTRL+Hyper_L".to_owned(),
        }];

        let refused = hotkey_bindings(&bindings);

        assert_eq!(
            refused,
            Err(CoreError::InvalidInput {
                message: "\"Hyper_L\" is not a key a hotkey can use".to_owned()
            })
        );
        assert_eq!(
            hotkey_bindings(&[HotkeyBinding {
                action: HotkeyAction::ToggleDeafen,
                accelerator: "CTRL+SHIFT+d".to_owned(),
            }])
            .unwrap()
            .len(),
            1
        );
    }

    #[test]
    fn a_hotkey_can_be_a_mouse_button() {
        let bound = hotkey_bindings(&[HotkeyBinding {
            action: HotkeyAction::PushToTalk,
            accelerator: "CTRL+Mouse4".to_owned(),
        }])
        .unwrap();

        assert_eq!(
            bound[0].accelerator.button,
            Some(hotkeys::MouseButton::Back)
        );
        assert!(bound[0].accelerator.ctrl);
        assert!(
            hotkey_bindings(&[HotkeyBinding {
                action: HotkeyAction::PushToTalk,
                accelerator: "Mouse1".to_owned(),
            }])
            .is_err(),
            "the left button would fire on every click"
        );
        assert_eq!(
            hotkey_support_from(hotkeys::HotkeySupport::Global {
                method: "the portal".to_owned(),
                mouse: false,
            }),
            HotkeySupport::Global {
                method: "the portal".to_owned(),
                mouse: false,
            }
        );
    }
}
