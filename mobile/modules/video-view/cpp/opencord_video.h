/*
 * The native video bridge (phone P7, design §7.2: B), implemented in Rust by
 * crates/opencord-mobile/src/video_bridge.rs, in the same library as the core.
 *
 * Frames never cross it: the phone's hardware encoders and decoders do the
 * work, and only encoded H.264 (Annex B) passes. Kotlin reaches it through a
 * JNI shim; Swift calls it directly.
 *
 * Threads: Rust calls the callbacks on its own threads, never with one of its
 * locks held, so a callback may call straight back into oc_video_*. A
 * callback returns at once and hands its work to native threads.
 *
 * Pointers: every pointer argument, either way, is borrowed for the call only.
 * The callee copies what it keeps. Null is allowed where a length is given
 * (it means no bytes) and for oc_video_sender_stopped's message.
 */
#ifndef OPENCORD_VIDEO_H
#define OPENCORD_VIDEO_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* `support` bits: what the native side can do. */
#define OC_VIDEO_RECEIVE 1u
#define OC_VIDEO_CAMERA 2u
#define OC_VIDEO_SCREEN 4u
/* A screen share can send the screen's sound (oc_video_push_screen_audio);
 * only with OC_VIDEO_SCREEN. */
#define OC_VIDEO_SCREEN_SOUND 8u

/* `kind` in start_sender. */
#define OC_VIDEO_SENDER_CAMERA 0
#define OC_VIDEO_SENDER_SCREEN 1
/* The screen and its sound: the sender also captures what the phone plays
 * and hands it over with oc_video_push_screen_audio. */
#define OC_VIDEO_SENDER_SCREEN_WITH_SOUND 2

/* oc_video_register's answers. */
#define OC_VIDEO_OK 0
#define OC_VIDEO_ALREADY_REGISTERED (-1)
#define OC_VIDEO_INVALID (-2)

/*
 * One layer a sender encodes, lowest first. A layer's index in the array
 * start_sender gets is its number everywhere else: encode's mask and
 * bitrates, keyframe, and oc_video_push_encoded's `layer`.
 */
typedef struct OcLayer {
    const char *rid; /* "l", "m" or "h", NUL-terminated */
    uint32_t width;
    uint32_t height;
    uint32_t fps;
    uint32_t max_bitrate; /* bits per second */
} OcLayer;

/*
 * Given to Rust once, at start (copied). Every function must be set.
 * `context` is passed back to each callback as it is: it must stay valid for
 * the rest of the process and be safe to use from any thread.
 */
typedef struct OcVideoCallbacks {
    void *context;
    uint32_t support; /* OC_VIDEO_RECEIVE | OC_VIDEO_CAMERA | OC_VIDEO_SCREEN | OC_VIDEO_SCREEN_SOUND */

    /* A new tile view's id, above 0 (the app's tile gets it as its viewId);
     * 0 or below when none can be made. */
    int64_t (*create_view)(void *context);
    /* The view's track is gone: forget the id. */
    void (*release_view)(void *context, int64_t view_id);
    /* One access unit in Annex B for the view's decoder; called only while
     * the view's surface is ready (oc_video_view_ready). timestamp_90k is
     * the RTP clock (90 kHz). */
    void (*decode)(void *context, int64_t view_id, bool keyframe, uint32_t timestamp_90k,
                   const uint8_t *data, size_t len);

    /* Start encoding the camera or the screen in these layers; 0 when it
     * started. Its pictures come back through oc_video_push_encoded with
     * this sender_id. */
    int32_t (*start_sender)(void *context, int64_t sender_id, int32_t kind,
                            const OcLayer *layers, size_t count);
    /* Bit i of layer_mask set: layer i is wanted, at bitrates[i] bits per
     * second; a layer not in the mask stops encoding (bitrates[i] is 0).
     * `count` is the number of layers the sender started with. fps_scale
     * and size_scale (0..1] cut a screen's main layer. */
    void (*encode)(void *context, int64_t sender_id, uint32_t layer_mask,
                   const uint32_t *bitrates, size_t count, float fps_scale, float size_scale);
    /* Make layer `layer`'s next picture a keyframe. */
    void (*keyframe)(void *context, int64_t sender_id, uint8_t layer);
    /* Stop and release the sender. */
    void (*stop_sender)(void *context, int64_t sender_id);
} OcVideoCallbacks;

/* Registers the callbacks, once: OC_VIDEO_OK, OC_VIDEO_ALREADY_REGISTERED
 * the second time, OC_VIDEO_INVALID when null or a function is missing.
 * Call it when the process or the module starts, never lazily when the
 * first tile mounts: a track announced before it has no view (its
 * texture_id is null until the track is announced again), and the camera
 * can't start. */
int32_t oc_video_register(const OcVideoCallbacks *callbacks);

/* A tile view's surface exists: its pictures are decoded into it from now
 * on, starting from a keyframe Rust asks the sender for. */
void oc_video_view_ready(int64_t view_id);

/* A tile view's surface is gone. Stop its decoder first, then call this. */
void oc_video_view_gone(int64_t view_id);

/* A tile view's decoder lost a picture or failed, and waits for a keyframe. */
void oc_video_request_keyframe(int64_t view_id);

/*
 * One encoded picture of one layer, in Annex B; a keyframe carries its SPS
 * and PPS before it. captured_ns is when it was captured, on any monotonic
 * clock the sender keeps to (Android: System.nanoTime(); iOS: the sample's
 * host time): only the differences between one sender's pictures count, and
 * every layer of one picture gives the same value.
 */
void oc_video_push_encoded(int64_t sender_id, uint8_t layer, bool keyframe, uint16_t width,
                           uint16_t height, int64_t captured_ns, const uint8_t *data,
                           size_t len);

/* The camera or the screen share ended by itself (unplugged, the system
 * stopped the projection). `message` says why, for the person; null or ""
 * for the usual words. `reason` is 0 when the person or the system ended
 * it, 1 when it failed. */
void oc_video_sender_stopped(int64_t sender_id, int32_t reason, const char *message);

/* A screen share's sound (a sender started with
 * OC_VIDEO_SENDER_SCREEN_WITH_SOUND): `frames` frames of interleaved stereo
 * float at 48 kHz (2 × frames floats), as captured, in order. Returns at
 * once; blocks the encoder can't keep up with are dropped. */
void oc_video_push_screen_audio(int64_t sender_id, const float *samples, size_t frames);

#ifdef __cplusplus
}
#endif

#endif /* OPENCORD_VIDEO_H */
