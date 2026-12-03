//! The bridge between the phone's own video code and the core (phone P7,
//! design §7.2: B). Frames never leave the phone's hardware path: Kotlin
//! and Swift encode and decode, and only encoded H.264 crosses here.
//!
//! A small C interface (`mobile/modules/video-view/cpp/opencord_video.h`):
//! - native code calls the `oc_video_*` functions to register its
//!   callbacks once, say when a tile's surface comes and goes, and hand
//!   over the pictures its encoders made;
//! - Rust calls the registered callbacks to make and release tile views,
//!   decode access units, and start, steer and stop encoders.
//!
//! Callbacks are called on Rust's threads, never with one of the bridge's
//! locks held, so a callback may call straight back into `oc_video_*`.
//! Native code returns at once and does the work on its own threads.
//!
//! Never logged: frame or packet contents. Sizes, ids and error kinds are.

use std::collections::{HashMap, HashSet};
use std::ffi::{CStr, CString, c_char, c_void};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use opencord_core::api::types::{CameraProblem, CoreError, ScreenProblem};
use opencord_core::video::external::{NativeSupport, NativeVideo, SenderKind};
use opencord_media::transport::{Layer, ReceivedVideo};
use opencord_media::video::codec::annexb;

/// `support` bits in [`OcVideoCallbacks`]: what the native side can do.
pub const OC_VIDEO_RECEIVE: u32 = 1;
pub const OC_VIDEO_CAMERA: u32 = 2;
pub const OC_VIDEO_SCREEN: u32 = 4;
/// A screen share can send the screen's sound
/// ([`oc_video_push_screen_audio`]).
pub const OC_VIDEO_SCREEN_SOUND: u32 = 8;

/// `kind` in `start_sender`.
pub const OC_VIDEO_SENDER_CAMERA: i32 = 0;
pub const OC_VIDEO_SENDER_SCREEN: i32 = 1;
/// The screen and its sound, which comes through
/// [`oc_video_push_screen_audio`].
pub const OC_VIDEO_SENDER_SCREEN_WITH_SOUND: i32 = 2;

/// `oc_video_register`'s answers.
pub const OC_VIDEO_OK: i32 = 0;
pub const OC_VIDEO_ALREADY_REGISTERED: i32 = -1;
pub const OC_VIDEO_INVALID: i32 = -2;

/// One layer a sender encodes, lowest first. A layer's index in the array
/// `start_sender` gets is its number everywhere else (`encode`'s mask and
/// bitrates, `keyframe`, `oc_video_push_encoded`).
#[repr(C)]
pub struct OcLayer {
    /// The layer's name ("l", "m", "h"), NUL-terminated; borrowed for the
    /// call only.
    pub rid: *const c_char,
    pub width: u32,
    pub height: u32,
    pub fps: u32,
    /// Bits per second.
    pub max_bitrate: u32,
}

/// What native code gives Rust once, at start. Every function pointer must
/// be set. `context` is passed back to each of them as it is; it must stay
/// valid for the rest of the process and be safe to use from any thread.
#[repr(C)]
#[derive(Clone, Copy)]
pub struct OcVideoCallbacks {
    pub context: *mut c_void,
    /// `OC_VIDEO_RECEIVE | OC_VIDEO_CAMERA | OC_VIDEO_SCREEN`, as far as the
    /// native side has them.
    pub support: u32,
    /// A new tile view's id, above 0; 0 or below when none can be made.
    pub create_view: Option<unsafe extern "C" fn(context: *mut c_void) -> i64>,
    pub release_view: Option<unsafe extern "C" fn(context: *mut c_void, view_id: i64)>,
    /// One access unit in Annex B, borrowed for the call only.
    pub decode: Option<
        unsafe extern "C" fn(
            context: *mut c_void,
            view_id: i64,
            keyframe: bool,
            timestamp_90k: u32,
            data: *const u8,
            len: usize,
        ),
    >,
    /// 0 when the sender started; `layers` is borrowed for the call only.
    pub start_sender: Option<
        unsafe extern "C" fn(
            context: *mut c_void,
            sender_id: i64,
            kind: i32,
            layers: *const OcLayer,
            count: usize,
        ) -> i32,
    >,
    /// Bit `i` of `layer_mask` set: layer `i` is wanted, at `bitrates[i]`
    /// bits per second (0 for a layer not wanted). `count` is the number
    /// of layers the sender started with; `bitrates` is borrowed for the
    /// call only.
    pub encode: Option<
        unsafe extern "C" fn(
            context: *mut c_void,
            sender_id: i64,
            layer_mask: u32,
            bitrates: *const u32,
            count: usize,
            fps_scale: f32,
            size_scale: f32,
        ),
    >,
    /// Make layer `layer`'s next picture a keyframe.
    pub keyframe: Option<unsafe extern "C" fn(context: *mut c_void, sender_id: i64, layer: u8)>,
    pub stop_sender: Option<unsafe extern "C" fn(context: *mut c_void, sender_id: i64)>,
}

/// The callbacks, all present, as registered.
#[derive(Clone, Copy)]
struct Callbacks {
    context: Context,
    support: u32,
    create_view: unsafe extern "C" fn(*mut c_void) -> i64,
    release_view: unsafe extern "C" fn(*mut c_void, i64),
    decode: unsafe extern "C" fn(*mut c_void, i64, bool, u32, *const u8, usize),
    start_sender: unsafe extern "C" fn(*mut c_void, i64, i32, *const OcLayer, usize) -> i32,
    encode: unsafe extern "C" fn(*mut c_void, i64, u32, *const u32, usize, f32, f32),
    keyframe: unsafe extern "C" fn(*mut c_void, i64, u8),
    stop_sender: unsafe extern "C" fn(*mut c_void, i64),
}

/// The native side's `context`. The header requires it to be usable from
/// any thread for the rest of the process.
#[derive(Clone, Copy)]
struct Context(*mut c_void);

// SAFETY: the header's contract: `context` stays valid for the process and
// is safe to use from any thread.
unsafe impl Send for Context {}
// SAFETY: as above.
unsafe impl Sync for Context {}

impl Callbacks {
    fn from_raw(raw: &OcVideoCallbacks) -> Option<Self> {
        Some(Self {
            context: Context(raw.context),
            support: raw.support,
            create_view: raw.create_view?,
            release_view: raw.release_view?,
            decode: raw.decode?,
            start_sender: raw.start_sender?,
            encode: raw.encode?,
            keyframe: raw.keyframe?,
            stop_sender: raw.stop_sender?,
        })
    }
}

pub use opencord_core::video::external::NativePicture as EncodedPicture;

/// Where what native code hands over goes: the core, on phones.
pub trait VideoSink: Send + Sync {
    fn encoded(&self, sender_id: i64, picture: EncodedPicture);
    /// The camera or the screen share ended by itself.
    fn sender_stopped(&self, sender_id: i64, reason: i32, message: String);
    /// A tile view's decoder needs a keyframe: its surface is new, or it
    /// lost a picture.
    fn keyframe_needed(&self, view_id: i64);
    /// A screen share's sound: interleaved stereo at 48 kHz.
    fn screen_audio(&self, sender_id: i64, samples: &[f32]);
}

/// The bridge's state. One lives for the process ([`bridge`]); tests make
/// their own.
#[derive(Default)]
pub struct Bridge {
    callbacks: Mutex<Option<Callbacks>>,
    sink: Mutex<Option<Arc<dyn VideoSink>>>,
    /// Tile views whose surface exists: only they are given pictures.
    ready: Mutex<HashSet<i64>>,
    /// Each running sender's layer names, in its layers' order.
    senders: Mutex<HashMap<i64, Vec<String>>>,
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

impl Bridge {
    /// Takes native code's callbacks; [`OC_VIDEO_ALREADY_REGISTERED`] the
    /// second time, [`OC_VIDEO_INVALID`] when one is missing.
    pub fn register(&self, callbacks: &OcVideoCallbacks) -> i32 {
        let Some(callbacks) = Callbacks::from_raw(callbacks) else {
            tracing::warn!("native video callbacks refused: one is missing");
            return OC_VIDEO_INVALID;
        };
        let mut registered = lock(&self.callbacks);
        if registered.is_some() {
            tracing::warn!("native video callbacks refused: already registered");
            return OC_VIDEO_ALREADY_REGISTERED;
        }
        *registered = Some(callbacks);
        tracing::info!(support = callbacks.support, "native video registered");
        OC_VIDEO_OK
    }

    /// What arrives from native code goes to `sink` from now on.
    pub fn set_sink(&self, sink: Arc<dyn VideoSink>) {
        *lock(&self.sink) = Some(sink);
    }

    fn sink(&self) -> Option<Arc<dyn VideoSink>> {
        lock(&self.sink).clone()
    }

    fn callbacks(&self) -> Option<Callbacks> {
        *lock(&self.callbacks)
    }

    /// A tile view's surface exists: it is fed from now on, from a
    /// keyframe.
    pub fn view_ready(&self, view_id: i64) {
        lock(&self.ready).insert(view_id);
        self.keyframe_needed(view_id);
    }

    /// A tile view's surface is gone: nothing more is decoded into it.
    pub fn view_gone(&self, view_id: i64) {
        lock(&self.ready).remove(&view_id);
    }

    pub fn keyframe_needed(&self, view_id: i64) {
        if let Some(sink) = self.sink() {
            sink.keyframe_needed(view_id);
        }
    }

    /// One picture in Annex B, split into NAL units for the transport.
    pub fn push_encoded(
        &self,
        sender_id: i64,
        layer: u8,
        keyframe: bool,
        size: (u16, u16),
        captured_ns: i64,
        data: &[u8],
    ) {
        let nal_units = annexb::split(data);
        if nal_units.is_empty() {
            tracing::warn!(
                sender_id,
                bytes = data.len(),
                "an encoded picture had no NAL unit"
            );
            return;
        }
        let Some(sink) = self.sink() else {
            return;
        };
        sink.encoded(
            sender_id,
            EncodedPicture {
                layer,
                keyframe,
                width: size.0,
                height: size.1,
                captured_ns,
                nal_units,
            },
        );
    }

    /// A screen share's sound, interleaved stereo at 48 kHz.
    pub fn push_screen_audio(&self, sender_id: i64, samples: &[f32]) {
        if let Some(sink) = self.sink() {
            sink.screen_audio(sender_id, samples);
        }
    }

    pub fn sender_stopped(&self, sender_id: i64, reason: i32, message: String) {
        tracing::info!(sender_id, reason, "a native video sender stopped by itself");
        if let Some(sink) = self.sink() {
            sink.sender_stopped(sender_id, reason, message);
        }
    }

    /// A new tile view's id, from native code.
    pub fn create_view(&self) -> Option<i64> {
        let callbacks = self.callbacks()?;
        // SAFETY: the registered callback, with its own context.
        let id = unsafe { (callbacks.create_view)(callbacks.context.0) };
        (id > 0).then_some(id)
    }

    pub fn release_view(&self, view_id: i64) {
        lock(&self.ready).remove(&view_id);
        let Some(callbacks) = self.callbacks() else {
            return;
        };
        // SAFETY: the registered callback, with its own context.
        unsafe { (callbacks.release_view)(callbacks.context.0, view_id) };
    }

    /// Starts a native sender in `layers` (lowest first); its layers'
    /// names are kept for [`Self::encode`]. 0 when it started.
    pub fn start_sender(&self, sender_id: i64, kind: i32, layers: &[Layer]) -> i32 {
        let Some(callbacks) = self.callbacks() else {
            return OC_VIDEO_INVALID;
        };
        // A layer name never holds a NUL; one that did would be cut there.
        let rids: Vec<CString> = layers
            .iter()
            .map(|layer| CString::new(layer.rid.replace('\0', "")).unwrap_or_default())
            .collect();
        let raw: Vec<OcLayer> = layers
            .iter()
            .zip(&rids)
            .map(|(layer, rid)| OcLayer {
                rid: rid.as_ptr(),
                width: layer.width,
                height: layer.height,
                fps: layer.fps,
                max_bitrate: layer.max_bitrate,
            })
            .collect();
        lock(&self.senders).insert(
            sender_id,
            layers.iter().map(|layer| layer.rid.clone()).collect(),
        );
        // SAFETY: the registered callback, with its own context; `raw` and
        // the names it points at live until it returns.
        let started = unsafe {
            (callbacks.start_sender)(
                callbacks.context.0,
                sender_id,
                kind,
                raw.as_ptr(),
                raw.len(),
            )
        };
        if started != OC_VIDEO_OK {
            tracing::warn!(
                sender_id,
                kind,
                error = started,
                "a native video sender did not start"
            );
            lock(&self.senders).remove(&sender_id);
        }
        started
    }

    /// The layers named in `rids` are wanted, each at the bitrate beside
    /// it; the others stop.
    pub fn encode(
        &self,
        sender_id: i64,
        rids: &[String],
        bitrates: &[u32],
        fps_scale: f32,
        size_scale: f32,
    ) {
        let Some(names) = lock(&self.senders).get(&sender_id).cloned() else {
            return;
        };
        let Some(callbacks) = self.callbacks() else {
            return;
        };
        let mut mask = 0u32;
        let mut by_layer = vec![0u32; names.len()];
        for (rid, bitrate) in rids.iter().zip(bitrates) {
            if let Some(index) = names
                .iter()
                .position(|name| name == rid)
                .filter(|&at| at < 32)
            {
                mask |= 1 << index;
                by_layer[index] = *bitrate;
            }
        }
        // SAFETY: the registered callback, with its own context; the
        // bitrates live until it returns.
        unsafe {
            (callbacks.encode)(
                callbacks.context.0,
                sender_id,
                mask,
                by_layer.as_ptr(),
                by_layer.len(),
                fps_scale,
                size_scale,
            );
        }
    }

    pub fn keyframe(&self, sender_id: i64, layer: u8) {
        let Some(callbacks) = self.callbacks() else {
            return;
        };
        // SAFETY: the registered callback, with its own context.
        unsafe { (callbacks.keyframe)(callbacks.context.0, sender_id, layer) };
    }

    pub fn stop_sender(&self, sender_id: i64) {
        lock(&self.senders).remove(&sender_id);
        let Some(callbacks) = self.callbacks() else {
            return;
        };
        // SAFETY: the registered callback, with its own context.
        unsafe { (callbacks.stop_sender)(callbacks.context.0, sender_id) };
    }

    /// What the native side said it can do; nothing before it registered.
    pub fn support_bits(&self) -> u32 {
        self.callbacks().map_or(0, |callbacks| callbacks.support)
    }

    fn is_ready(&self, view_id: i64) -> bool {
        lock(&self.ready).contains(&view_id)
    }

    /// Hands one access unit to `view_id`'s decoder, in Annex B, while its
    /// surface exists.
    pub fn decode_units(
        &self,
        view_id: i64,
        keyframe: bool,
        timestamp_90k: u32,
        nal_units: &[Vec<u8>],
    ) {
        if !self.is_ready(view_id) {
            return;
        }
        let Some(callbacks) = self.callbacks() else {
            return;
        };
        let access_unit = annexb::join(nal_units);
        // SAFETY: the registered callback, with its own context; the bytes
        // live until it returns, as the header says.
        unsafe {
            (callbacks.decode)(
                callbacks.context.0,
                view_id,
                keyframe,
                timestamp_90k,
                access_unit.as_ptr(),
                access_unit.len(),
            );
        }
    }
}

/// The core's view of the native side (phone P7 Task 2): the callbacks.
impl NativeVideo for Bridge {
    fn support(&self) -> NativeSupport {
        let bits = self.support_bits();
        NativeSupport {
            receive: bits & OC_VIDEO_RECEIVE != 0,
            camera: bits & OC_VIDEO_CAMERA != 0,
            screen: bits & OC_VIDEO_SCREEN != 0,
            screen_sound: bits & OC_VIDEO_SCREEN != 0 && bits & OC_VIDEO_SCREEN_SOUND != 0,
        }
    }

    fn create_view(&self) -> Option<i64> {
        Bridge::create_view(self)
    }

    fn release_view(&self, id: i64) {
        Bridge::release_view(self, id);
    }

    fn decode(&self, view_id: i64, video: &ReceivedVideo) {
        self.decode_units(view_id, video.keyframe, video.timestamp, &video.nal_units);
    }

    fn start_sender(&self, id: i64, kind: SenderKind, layers: &[Layer]) -> Result<(), CoreError> {
        let code = match kind {
            SenderKind::Camera => OC_VIDEO_SENDER_CAMERA,
            SenderKind::Screen => OC_VIDEO_SENDER_SCREEN,
            SenderKind::ScreenWithSound => OC_VIDEO_SENDER_SCREEN_WITH_SOUND,
        };
        let started = Bridge::start_sender(self, id, code, layers);
        if started == OC_VIDEO_OK {
            return Ok(());
        }
        let message = format!("the phone could not start encoding ({started})");
        Err(match kind {
            SenderKind::Camera => CoreError::Camera {
                problem: CameraProblem::Failed,
                message,
            },
            SenderKind::Screen | SenderKind::ScreenWithSound => CoreError::Screen {
                problem: ScreenProblem::Failed,
                message,
            },
        })
    }

    fn encode(&self, id: i64, rids: &[String], bitrates: &[u32], fps_scale: f32, size_scale: f32) {
        Bridge::encode(self, id, rids, bitrates, fps_scale, size_scale);
    }

    fn keyframe(&self, id: i64, layer: u8) {
        Bridge::keyframe(self, id, layer);
    }

    fn stop_sender(&self, id: i64) {
        Bridge::stop_sender(self, id);
    }
}

/// What native code hands over goes to the core's client.
#[cfg(any(target_os = "android", target_os = "ios"))]
struct ClientSink(opencord_core::client::Client);

#[cfg(any(target_os = "android", target_os = "ios"))]
impl VideoSink for ClientSink {
    fn encoded(&self, sender_id: i64, picture: EncodedPicture) {
        self.0.video_push_encoded(sender_id, picture);
    }

    fn sender_stopped(&self, sender_id: i64, _reason: i32, message: String) {
        self.0.video_sender_stopped(sender_id, message);
    }

    fn keyframe_needed(&self, view_id: i64) {
        self.0.video_view_needs_keyframe(view_id);
    }

    fn screen_audio(&self, sender_id: i64, samples: &[f32]) {
        self.0.video_push_screen_audio(sender_id, samples);
    }
}

/// Joins the process's bridge and the core's client, both ways.
#[cfg(any(target_os = "android", target_os = "ios"))]
pub(crate) fn attach(client: &opencord_core::client::Client) {
    let bridge = bridge();
    client.set_native_video(Arc::clone(bridge) as Arc<dyn NativeVideo>);
    bridge.set_sink(Arc::new(ClientSink(client.clone())));
}

/// The process's bridge.
pub fn bridge() -> &'static Arc<Bridge> {
    static BRIDGE: std::sync::OnceLock<Arc<Bridge>> = std::sync::OnceLock::new();
    BRIDGE.get_or_init(|| Arc::new(Bridge::default()))
}

/// `bytes` as a slice; empty for a null pointer or a zero length.
///
/// # Safety
/// A non-null `data` must point at `len` readable bytes for `'a`.
unsafe fn borrowed<'a>(data: *const u8, len: usize) -> &'a [u8] {
    if data.is_null() || len == 0 {
        return &[];
    }
    // SAFETY: the caller's promise, checked for null above.
    unsafe { std::slice::from_raw_parts(data, len) }
}

/// A C string as text; empty for a null pointer, lossy where not UTF-8.
///
/// # Safety
/// A non-null `text` must be NUL-terminated and readable for the call.
unsafe fn text(text: *const c_char) -> String {
    if text.is_null() {
        return String::new();
    }
    // SAFETY: the caller's promise, checked for null above.
    unsafe { CStr::from_ptr(text) }
        .to_string_lossy()
        .into_owned()
}

/// Registers native code's callbacks, once at start. 0 on success; -1 when
/// already registered; -2 when `callbacks` is null or a function is missing.
/// Native code calls it when the process or its module starts, never when
/// the first tile mounts: a track announced before it gets no view.
///
/// # Safety
/// `callbacks` is null or points at a valid `OcVideoCallbacks`, borrowed for
/// the call only (it is copied). Its `context` follows the header's rules.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn oc_video_register(callbacks: *const OcVideoCallbacks) -> i32 {
    // SAFETY: the caller's promise; null is checked.
    let Some(callbacks) = (unsafe { callbacks.as_ref() }) else {
        return OC_VIDEO_INVALID;
    };
    bridge().register(callbacks)
}

/// A tile view's surface exists: its pictures may be decoded into it.
#[unsafe(no_mangle)]
pub extern "C" fn oc_video_view_ready(view_id: i64) {
    bridge().view_ready(view_id);
}

/// A tile view's surface is gone; its decoder has stopped.
#[unsafe(no_mangle)]
pub extern "C" fn oc_video_view_gone(view_id: i64) {
    bridge().view_gone(view_id);
}

/// A tile view's decoder lost a picture (or failed) and waits for a
/// keyframe.
#[unsafe(no_mangle)]
pub extern "C" fn oc_video_request_keyframe(view_id: i64) {
    bridge().keyframe_needed(view_id);
}

/// One encoded picture of one layer, in Annex B.
///
/// # Safety
/// `data` is null or points at `len` readable bytes, borrowed for the call
/// only (they are copied).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn oc_video_push_encoded(
    sender_id: i64,
    layer: u8,
    keyframe: bool,
    width: u16,
    height: u16,
    captured_ns: i64,
    data: *const u8,
    len: usize,
) {
    // SAFETY: the caller's promise.
    let data = unsafe { borrowed(data, len) };
    bridge().push_encoded(
        sender_id,
        layer,
        keyframe,
        (width, height),
        captured_ns,
        data,
    );
}

/// The camera or the screen share ended by itself (unplugged, the system
/// stopped the projection); `message` says why, for the person.
///
/// # Safety
/// `message` is null or a NUL-terminated string, borrowed for the call
/// only.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn oc_video_sender_stopped(
    sender_id: i64,
    reason: i32,
    message: *const c_char,
) {
    // SAFETY: the caller's promise.
    let message = unsafe { text(message) };
    bridge().sender_stopped(sender_id, reason, message);
}

/// A screen share's sound: `frames` frames of interleaved stereo at 48 kHz
/// (`2 × frames` floats), as captured.
///
/// # Safety
/// `samples` is null or points at `2 × frames` readable floats, borrowed
/// for the call only (they are copied).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn oc_video_push_screen_audio(
    sender_id: i64,
    samples: *const f32,
    frames: usize,
) {
    if samples.is_null() || frames == 0 {
        return;
    }
    let Some(len) = frames.checked_mul(2) else {
        return;
    };
    // SAFETY: the caller's promise, checked for null above.
    let samples = unsafe { std::slice::from_raw_parts(samples, len) };
    bridge().push_screen_audio(sender_id, samples);
}

#[cfg(test)]
mod tests {
    use std::sync::mpsc;
    use std::time::Duration;

    use super::*;

    /// What a sink was given.
    #[derive(Default)]
    struct Recorded {
        encoded: Mutex<Vec<(i64, EncodedPicture)>>,
        stopped: Mutex<Vec<(i64, i32, String)>>,
        keyframes: Mutex<Vec<i64>>,
        sound: Mutex<Vec<(i64, Vec<f32>)>>,
    }

    impl VideoSink for Recorded {
        fn encoded(&self, sender_id: i64, picture: EncodedPicture) {
            lock(&self.encoded).push((sender_id, picture));
        }

        fn sender_stopped(&self, sender_id: i64, reason: i32, message: String) {
            lock(&self.stopped).push((sender_id, reason, message));
        }

        fn keyframe_needed(&self, view_id: i64) {
            lock(&self.keyframes).push(view_id);
        }

        fn screen_audio(&self, sender_id: i64, samples: &[f32]) {
            lock(&self.sound).push((sender_id, samples.to_vec()));
        }
    }

    /// Callbacks that do nothing; `context` is unused.
    unsafe extern "C" fn create_view(_: *mut c_void) -> i64 {
        1
    }
    unsafe extern "C" fn release_view(_: *mut c_void, _: i64) {}
    unsafe extern "C" fn decode(_: *mut c_void, _: i64, _: bool, _: u32, _: *const u8, _: usize) {}
    unsafe extern "C" fn start_sender(
        _: *mut c_void,
        _: i64,
        _: i32,
        _: *const OcLayer,
        _: usize,
    ) -> i32 {
        0
    }
    unsafe extern "C" fn encode(
        _: *mut c_void,
        _: i64,
        _: u32,
        _: *const u32,
        _: usize,
        _: f32,
        _: f32,
    ) {
    }
    unsafe extern "C" fn keyframe(_: *mut c_void, _: i64, _: u8) {}
    unsafe extern "C" fn stop_sender(_: *mut c_void, _: i64) {}

    fn quiet(context: *mut c_void) -> OcVideoCallbacks {
        OcVideoCallbacks {
            context,
            support: OC_VIDEO_RECEIVE,
            create_view: Some(create_view),
            release_view: Some(release_view),
            decode: Some(decode),
            start_sender: Some(start_sender),
            encode: Some(encode),
            keyframe: Some(keyframe),
            stop_sender: Some(stop_sender),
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
            .expect("the bridge deadlocked: a lock was held across a callback");
    }

    #[test]
    fn a_pushed_frame_reaches_the_sink_split_into_nal_units() {
        let bridge = Bridge::default();
        let sink = Arc::new(Recorded::default());
        bridge.set_sink(sink.clone());
        // What an encoder writes for a keyframe: SPS, PPS and the slice,
        // behind four- and three-byte start codes.
        let stream = [
            0, 0, 0, 1, 0x67, 0x42, 0xc0, 0x1e, //
            0, 0, 0, 1, 0x68, 0xce, 0x3c, 0x80, //
            0, 0, 1, 0x65, 0x88, 0x84, 0x00, 0x33,
        ];

        bridge.push_encoded(7, 1, true, (640, 360), 123_456_789, &stream);

        let encoded = lock(&sink.encoded);
        assert_eq!(
            *encoded,
            vec![(
                7,
                EncodedPicture {
                    layer: 1,
                    keyframe: true,
                    width: 640,
                    height: 360,
                    captured_ns: 123_456_789,
                    nal_units: vec![
                        vec![0x67, 0x42, 0xc0, 0x1e],
                        vec![0x68, 0xce, 0x3c, 0x80],
                        vec![0x65, 0x88, 0x84, 0x00, 0x33],
                    ],
                }
            )]
        );
    }

    #[test]
    fn a_picture_with_no_nal_unit_is_not_handed_on() {
        let bridge = Bridge::default();
        let sink = Arc::new(Recorded::default());
        bridge.set_sink(sink.clone());

        bridge.push_encoded(7, 0, false, (320, 180), 1, &[]);
        bridge.push_encoded(7, 0, false, (320, 180), 1, &[9, 9, 9]);

        assert!(lock(&sink.encoded).is_empty());
    }

    /// The bridge a re-entering callback calls back into, through its
    /// `context`.
    unsafe fn bridge_of<'a>(context: *mut c_void) -> &'a Bridge {
        // SAFETY: the tests below pass a `Bridge` that outlives the calls.
        unsafe { &*(context as *const Bridge) }
    }

    /// Calls back into every part of the bridge while being called by it.
    unsafe extern "C" fn reentering_decode(
        context: *mut c_void,
        view_id: i64,
        _: bool,
        _: u32,
        _: *const u8,
        _: usize,
    ) {
        // SAFETY: `context` is the test's bridge.
        let bridge = unsafe { bridge_of(context) };
        bridge.view_gone(view_id);
        bridge.view_ready(view_id);
        bridge.keyframe_needed(view_id);
        bridge.push_encoded(9, 0, true, (2, 2), 0, &[0, 0, 1, 0x65, 1]);
        bridge.sender_stopped(9, 0, String::new());
        let _ = bridge.register(&quiet(context));
    }

    #[test]
    fn callbacks_are_called_without_a_lock_held() {
        let bridge = Arc::new(Bridge::default());
        let sink = Arc::new(Recorded::default());
        bridge.set_sink(sink.clone());
        let context = Arc::as_ptr(&bridge) as *mut c_void;
        let callbacks = OcVideoCallbacks {
            decode: Some(reentering_decode),
            ..quiet(context)
        };
        assert_eq!(bridge.register(&callbacks), OC_VIDEO_OK);
        bridge.view_ready(3);
        let units = vec![vec![0x65, 1, 2]];

        within_five_seconds({
            let bridge = Arc::clone(&bridge);
            move || bridge.decode_units(3, true, 90_000, &units)
        });

        assert_eq!(lock(&sink.encoded).len(), 1, "the re-entering push arrived");
        assert_eq!(lock(&sink.stopped).len(), 1);
    }

    #[test]
    fn register_twice_is_refused() {
        let bridge = Bridge::default();
        let context = std::ptr::null_mut();

        assert_eq!(bridge.register(&quiet(context)), OC_VIDEO_OK);
        assert_eq!(
            bridge.register(&quiet(context)),
            OC_VIDEO_ALREADY_REGISTERED
        );
    }

    #[test]
    fn callbacks_with_one_missing_are_refused() {
        let bridge = Bridge::default();
        let callbacks = OcVideoCallbacks {
            keyframe: None,
            ..quiet(std::ptr::null_mut())
        };

        assert_eq!(bridge.register(&callbacks), OC_VIDEO_INVALID);
        // Refused callbacks don't take the place of good ones.
        assert_eq!(bridge.register(&quiet(std::ptr::null_mut())), OC_VIDEO_OK);
        // SAFETY: a null pointer is allowed.
        assert_eq!(
            unsafe { oc_video_register(std::ptr::null()) },
            OC_VIDEO_INVALID
        );
    }

    #[test]
    fn a_null_message_is_an_empty_string() {
        // SAFETY: null is allowed; the other is a NUL-terminated literal.
        let (null, words) = unsafe {
            (
                text(std::ptr::null()),
                text(c"The system stopped the share".as_ptr()),
            )
        };
        assert_eq!(null, "");
        assert_eq!(words, "The system stopped the share");

        let bridge = Bridge::default();
        let sink = Arc::new(Recorded::default());
        bridge.set_sink(sink.clone());
        bridge.sender_stopped(4, 2, null);
        assert_eq!(*lock(&sink.stopped), vec![(4, 2, String::new())]);
    }

    #[test]
    fn a_null_or_empty_buffer_is_an_empty_slice() {
        // SAFETY: null with any length, and a zero length, are allowed.
        unsafe {
            assert!(borrowed(std::ptr::null(), 16).is_empty());
            assert!(borrowed([1u8].as_ptr(), 0).is_empty());
        }
    }

    #[test]
    fn a_new_surface_asks_for_a_keyframe_and_only_ready_views_are_fed() {
        let bridge = Bridge::default();
        let sink = Arc::new(Recorded::default());
        bridge.set_sink(sink.clone());

        bridge.view_ready(5);
        bridge.keyframe_needed(6);

        assert_eq!(*lock(&sink.keyframes), vec![5, 6]);
        assert!(bridge.is_ready(5));
        bridge.view_gone(5);
        assert!(!bridge.is_ready(5));
    }

    /// What the recording callbacks were asked, in order.
    #[derive(Debug, Clone, PartialEq)]
    enum Call {
        CreateView,
        ReleaseView(i64),
        Start(i64, i32, Vec<(String, u32, u32, u32, u32)>),
        Encode(i64, u32, Vec<u32>, f32, f32),
        Keyframe(i64, u8),
        Stop(i64),
        Decode(i64, bool, u32, Vec<u8>),
    }

    unsafe fn calls_of<'a>(context: *mut c_void) -> &'a Mutex<Vec<Call>> {
        // SAFETY: the tests below pass a `Mutex<Vec<Call>>` that outlives
        // the calls.
        unsafe { &*(context as *const Mutex<Vec<Call>>) }
    }

    unsafe extern "C" fn recording_create_view(context: *mut c_void) -> i64 {
        // SAFETY: the test's record.
        lock(unsafe { calls_of(context) }).push(Call::CreateView);
        41
    }
    unsafe extern "C" fn recording_release_view(context: *mut c_void, view_id: i64) {
        // SAFETY: the test's record.
        lock(unsafe { calls_of(context) }).push(Call::ReleaseView(view_id));
    }
    unsafe extern "C" fn recording_start_sender(
        context: *mut c_void,
        sender_id: i64,
        kind: i32,
        layers: *const OcLayer,
        count: usize,
    ) -> i32 {
        // SAFETY: the bridge passes `count` layers, alive for the call.
        let layers = unsafe { std::slice::from_raw_parts(layers, count) };
        let layers = layers
            .iter()
            .map(|layer| {
                (
                    // SAFETY: NUL-terminated, alive for the call.
                    unsafe { text(layer.rid) },
                    layer.width,
                    layer.height,
                    layer.fps,
                    layer.max_bitrate,
                )
            })
            .collect();
        // SAFETY: the test's record.
        lock(unsafe { calls_of(context) }).push(Call::Start(sender_id, kind, layers));
        if sender_id == 666 { 1 } else { 0 }
    }
    unsafe extern "C" fn recording_encode(
        context: *mut c_void,
        sender_id: i64,
        layer_mask: u32,
        bitrates: *const u32,
        count: usize,
        fps_scale: f32,
        size_scale: f32,
    ) {
        // SAFETY: the bridge passes `count` bitrates, alive for the call.
        let bitrates = unsafe { std::slice::from_raw_parts(bitrates, count) }.to_vec();
        // SAFETY: the test's record.
        lock(unsafe { calls_of(context) }).push(Call::Encode(
            sender_id, layer_mask, bitrates, fps_scale, size_scale,
        ));
    }
    unsafe extern "C" fn recording_decode(
        context: *mut c_void,
        view_id: i64,
        keyframe: bool,
        timestamp_90k: u32,
        data: *const u8,
        len: usize,
    ) {
        // SAFETY: the bridge passes `len` bytes, alive for the call.
        let data = unsafe { borrowed(data, len) }.to_vec();
        // SAFETY: the test's record.
        lock(unsafe { calls_of(context) }).push(Call::Decode(
            view_id,
            keyframe,
            timestamp_90k,
            data,
        ));
    }
    unsafe extern "C" fn recording_keyframe(context: *mut c_void, sender_id: i64, layer: u8) {
        // SAFETY: the test's record.
        lock(unsafe { calls_of(context) }).push(Call::Keyframe(sender_id, layer));
    }
    unsafe extern "C" fn recording_stop_sender(context: *mut c_void, sender_id: i64) {
        // SAFETY: the test's record.
        lock(unsafe { calls_of(context) }).push(Call::Stop(sender_id));
    }

    /// A bridge whose callbacks write into the returned record.
    fn recording(support: u32) -> (Bridge, Arc<Mutex<Vec<Call>>>) {
        let calls = Arc::new(Mutex::new(Vec::new()));
        let bridge = Bridge::default();
        let callbacks = OcVideoCallbacks {
            context: Arc::as_ptr(&calls) as *mut c_void,
            support,
            create_view: Some(recording_create_view),
            release_view: Some(recording_release_view),
            decode: Some(recording_decode),
            start_sender: Some(recording_start_sender),
            encode: Some(recording_encode),
            keyframe: Some(recording_keyframe),
            stop_sender: Some(recording_stop_sender),
        };
        assert_eq!(bridge.register(&callbacks), OC_VIDEO_OK);
        (bridge, calls)
    }

    fn layer(rid: &str, width: u32, height: u32, fps: u32, max_bitrate: u32) -> Layer {
        Layer {
            rid: rid.to_owned(),
            width,
            height,
            fps,
            max_bitrate,
        }
    }

    #[test]
    fn a_started_sender_gets_its_layers_and_encode_names_them_by_index() {
        let (bridge, calls) = recording(OC_VIDEO_RECEIVE | OC_VIDEO_CAMERA);
        // A phone camera's layers, lowest first.
        let layers = [
            layer("l", 320, 180, 15, 150_000),
            layer("m", 640, 360, 30, 500_000),
        ];

        assert_eq!(bridge.start_sender(12, OC_VIDEO_SENDER_CAMERA, &layers), 0);
        // The transport names the layers it wants in its own order.
        bridge.encode(12, &["m".to_owned()], &[420_000], 1.0, 1.0);
        bridge.encode(
            12,
            &["m".to_owned(), "l".to_owned()],
            &[400_000, 120_000],
            1.0,
            0.5,
        );
        bridge.keyframe(12, 1);
        bridge.stop_sender(12);
        // A stopped sender's layers are forgotten: nothing is wanted.
        bridge.encode(12, &["m".to_owned()], &[420_000], 1.0, 1.0);

        assert_eq!(
            *lock(&calls),
            vec![
                Call::Start(
                    12,
                    OC_VIDEO_SENDER_CAMERA,
                    vec![
                        ("l".to_owned(), 320, 180, 15, 150_000),
                        ("m".to_owned(), 640, 360, 30, 500_000),
                    ]
                ),
                Call::Encode(12, 0b10, vec![0, 420_000], 1.0, 1.0),
                Call::Encode(12, 0b11, vec![120_000, 400_000], 1.0, 0.5),
                Call::Keyframe(12, 1),
                Call::Stop(12),
            ]
        );
        assert_eq!(bridge.support_bits(), OC_VIDEO_RECEIVE | OC_VIDEO_CAMERA);
    }

    #[test]
    fn a_sender_the_native_side_refused_is_not_kept() {
        let (bridge, calls) = recording(OC_VIDEO_RECEIVE);

        assert_eq!(
            bridge.start_sender(
                666,
                OC_VIDEO_SENDER_SCREEN,
                &[layer("h", 1280, 720, 30, 2_000_000)]
            ),
            1
        );
        bridge.encode(666, &["h".to_owned()], &[1_000_000], 1.0, 1.0);

        assert_eq!(
            lock(&calls).len(),
            1,
            "only the refused start: {:?}",
            lock(&calls)
        );
    }

    #[test]
    fn views_are_made_and_released_by_native_code() {
        let (bridge, calls) = recording(OC_VIDEO_RECEIVE);

        let view = bridge.create_view();
        bridge.view_ready(41);
        bridge.release_view(41);

        assert_eq!(view, Some(41));
        assert!(!bridge.is_ready(41), "a released view is fed no more");
        assert_eq!(*lock(&calls), vec![Call::CreateView, Call::ReleaseView(41)]);
        assert_eq!(Bridge::default().create_view(), None, "nothing registered");
    }

    #[test]
    fn the_bridge_is_the_cores_native_video() {
        let (bridge, calls) = recording(OC_VIDEO_RECEIVE | OC_VIDEO_CAMERA);
        let native: &dyn NativeVideo = &bridge;
        let video = |keyframe: bool, timestamp: u32| ReceivedVideo {
            user_id: 9,
            track_id: "camera-9".to_owned(),
            layer: 1,
            keyframe,
            size: keyframe.then_some((640, 360)),
            timestamp,
            nal_units: vec![vec![0x67, 1], vec![0x68, 2], vec![0x65, 3]],
            arrived: std::time::Instant::now(),
        };

        let view = native.create_view().unwrap();
        // Before its surface exists, a view is given nothing.
        native.decode(view, &video(true, 3_000));
        bridge.view_ready(view);
        native.decode(view, &video(true, 6_000));
        let layers = [
            layer("l", 320, 180, 15, 150_000),
            layer("m", 640, 360, 30, 500_000),
        ];
        let started = native.start_sender(30, SenderKind::Camera, &layers);
        native.encode(30, &["l".to_owned()], &[100_000], 1.0, 1.0);
        native.keyframe(30, 0);
        native.stop_sender(30);
        let refused = native.start_sender(666, SenderKind::Screen, &layers);
        native.release_view(view);

        assert!(started.is_ok());
        assert!(
            matches!(
                refused,
                Err(CoreError::Screen {
                    problem: ScreenProblem::Failed,
                    ..
                })
            ),
            "{refused:?}"
        );
        assert_eq!(
            native.support(),
            NativeSupport {
                receive: true,
                camera: true,
                screen: false,
                screen_sound: false,
            }
        );
        let start = |id: i64, kind: i32| {
            Call::Start(
                id,
                kind,
                vec![
                    ("l".to_owned(), 320, 180, 15, 150_000),
                    ("m".to_owned(), 640, 360, 30, 500_000),
                ],
            )
        };
        assert_eq!(
            *lock(&calls),
            vec![
                Call::CreateView,
                Call::Decode(
                    41,
                    true,
                    6_000,
                    vec![
                        0, 0, 0, 1, 0x67, 1, 0, 0, 0, 1, 0x68, 2, 0, 0, 0, 1, 0x65, 3
                    ]
                ),
                start(30, OC_VIDEO_SENDER_CAMERA),
                Call::Encode(30, 0b01, vec![100_000, 0], 1.0, 1.0),
                Call::Keyframe(30, 0),
                Call::Stop(30),
                start(666, OC_VIDEO_SENDER_SCREEN),
                Call::ReleaseView(41),
            ]
        );
    }

    #[test]
    fn a_screen_with_sound_is_its_own_kind_and_sound_needs_the_screen() {
        let (bridge, calls) = recording(OC_VIDEO_RECEIVE | OC_VIDEO_SCREEN | OC_VIDEO_SCREEN_SOUND);
        let native: &dyn NativeVideo = &bridge;
        let layers = [layer("h", 720, 1280, 30, 2_500_000)];

        native
            .start_sender(5, SenderKind::ScreenWithSound, &layers)
            .unwrap();

        assert!(native.support().screen_sound);
        assert!(matches!(
            lock(&calls).first(),
            Some(Call::Start(5, OC_VIDEO_SENDER_SCREEN_WITH_SOUND, _))
        ));
        // Sound without the screen means nothing.
        let (alone, _) = recording(OC_VIDEO_RECEIVE | OC_VIDEO_SCREEN_SOUND);
        assert!(!NativeVideo::support(&alone).screen_sound);
    }

    #[test]
    fn the_screens_sound_reaches_the_sink_whole_frames_only() {
        let bridge = Bridge::default();
        let sink = Arc::new(Recorded::default());
        bridge.set_sink(sink.clone());
        let samples = [0.25f32, -0.25, 0.5, -0.5];

        bridge.push_screen_audio(9, &samples);

        assert_eq!(*lock(&sink.sound), vec![(9, samples.to_vec())]);
        // Through the C function: frames are stereo pairs; null is nothing.
        // SAFETY: four readable floats for two frames; null with zero.
        unsafe {
            oc_video_push_screen_audio(9, samples.as_ptr(), 0);
            oc_video_push_screen_audio(9, std::ptr::null(), 2);
        }
    }

    #[test]
    fn the_header_declares_every_export() {
        let header = include_str!("../../../mobile/modules/video-view/cpp/opencord_video.h");
        for name in [
            "oc_video_register",
            "oc_video_view_ready",
            "oc_video_view_gone",
            "oc_video_request_keyframe",
            "oc_video_push_encoded",
            "oc_video_sender_stopped",
            "oc_video_push_screen_audio",
            "OC_VIDEO_SCREEN_SOUND",
            "OC_VIDEO_SENDER_SCREEN_WITH_SOUND",
            "OcVideoCallbacks",
            "OcLayer",
            "OC_VIDEO_RECEIVE",
            "OC_VIDEO_SENDER_SCREEN",
            "OC_VIDEO_ALREADY_REGISTERED",
        ] {
            assert!(header.contains(name), "{name} is missing from the header");
        }
    }
}
