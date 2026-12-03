// The JNI shim between dev.opencord.videoview.Bridge and the core's video
// bridge (opencord_video.h; crates/opencord-mobile/src/video_bridge.rs).
//
// Rust -> Kotlin: the callbacks below, called on Rust's threads. Each thread
// is attached to the Java VM once, as a daemon, and detached when it ends.
// Every class and method is looked up in JNI_OnLoad, on the Java thread that
// loads the library: a Rust thread's FindClass would only see the system's
// classes.
//
// Kotlin -> Rust: Bridge's `native*` functions, through oc_video_* found
// with dlsym in the core the app has loaded already (the same library, so
// the same bridge the core's client uses).
//
// Frames: decode copies the access unit Rust lends it into a direct
// ByteBuffer from the tile's pool (Bridge.obtain), then hands it over
// (Bridge.submit). Nothing is allocated per frame, and nothing about a
// frame's contents is logged.
#include <android/log.h>
#include <dlfcn.h>
#include <jni.h>
#include <pthread.h>

#include <atomic>
#include <climits>
#include <cstring>
#include <thread>
#include <vector>

#include "opencord_video.h"

namespace {

constexpr const char *kTag = "OpencordVideo";
constexpr const char *kCore = "libopencord_mobile.so";

#define LOG_INFO(...) __android_log_print(ANDROID_LOG_INFO, kTag, __VA_ARGS__)
#define LOG_WARN(...) __android_log_print(ANDROID_LOG_WARN, kTag, __VA_ARGS__)

JavaVM *g_vm = nullptr;
// A global reference to dev.opencord.videoview.Bridge, for the process.
jclass g_bridge = nullptr;
jmethodID g_release_view = nullptr;
jmethodID g_obtain = nullptr;
jmethodID g_submit = nullptr;
jmethodID g_start_sender = nullptr;
jmethodID g_encode = nullptr;
jmethodID g_keyframe = nullptr;
jmethodID g_stop_sender = nullptr;
pthread_key_t g_attached;

// The ids of tile views; 0 and below mean none (opencord_video.h).
std::atomic<int64_t> g_next_view{1};

// The core's side, found in the loaded core; null where there's no core.
struct Core {
    decltype(&oc_video_register) register_callbacks = nullptr;
    decltype(&oc_video_view_ready) view_ready = nullptr;
    decltype(&oc_video_view_gone) view_gone = nullptr;
    decltype(&oc_video_request_keyframe) request_keyframe = nullptr;
    decltype(&oc_video_push_encoded) push_encoded = nullptr;
    decltype(&oc_video_sender_stopped) sender_stopped = nullptr;
    // Optional: a core older than the screen's sound (phone P7, Task 12)
    // still decodes and sends pictures; the sound is then dropped.
    decltype(&oc_video_push_screen_audio) push_screen_audio = nullptr;
};
Core g_core;
std::atomic<bool> g_core_found{false};

void detach(void *) {
    if (g_vm != nullptr) g_vm->DetachCurrentThread();
}

// This thread's JNIEnv, attaching a Rust thread the first time.
JNIEnv *env_here() {
    JNIEnv *env = nullptr;
    if (g_vm->GetEnv(reinterpret_cast<void **>(&env), JNI_VERSION_1_6) == JNI_OK) return env;
    JavaVMAttachArgs args{JNI_VERSION_1_6, "opencord-video", nullptr};
    if (g_vm->AttachCurrentThreadAsDaemon(&env, &args) != JNI_OK) {
        LOG_WARN("a native thread could not attach to the Java VM");
        return nullptr;
    }
    // Any non-null value: the destructor detaches when the thread ends.
    pthread_setspecific(g_attached, g_vm);
    return env;
}

// An exception from Kotlin must not reach Rust's stack.
bool cleared(JNIEnv *env) {
    if (!env->ExceptionCheck()) return false;
    env->ExceptionDescribe();
    env->ExceptionClear();
    return true;
}

int64_t create_view(void *) { return g_next_view.fetch_add(1); }

void release_view(void *, int64_t view_id) {
    JNIEnv *env = env_here();
    if (env == nullptr) return;
    env->CallStaticVoidMethod(g_bridge, g_release_view, static_cast<jlong>(view_id));
    cleared(env);
}

void decode(void *, int64_t view_id, bool keyframe, uint32_t timestamp_90k, const uint8_t *data,
            size_t len) {
    if (data == nullptr || len == 0 || len > static_cast<size_t>(INT_MAX)) return;
    JNIEnv *env = env_here();
    if (env == nullptr) return;
    jobject buffer = env->CallStaticObjectMethod(g_bridge, g_obtain, static_cast<jlong>(view_id),
                                                 static_cast<jboolean>(keyframe),
                                                 static_cast<jint>(len));
    if (cleared(env) || buffer == nullptr) return;  // no decoder, or it waits for a keyframe
    void *address = env->GetDirectBufferAddress(buffer);
    if (address != nullptr && env->GetDirectBufferCapacity(buffer) >= static_cast<jlong>(len)) {
        std::memcpy(address, data, len);
        // The bits of the u32 RTP clock; Kotlin reads them back unsigned.
        env->CallStaticVoidMethod(g_bridge, g_submit, static_cast<jlong>(view_id), buffer,
                                  static_cast<jboolean>(keyframe),
                                  static_cast<jint>(timestamp_90k), static_cast<jint>(len));
        cleared(env);
    }
    // This thread never returns to Java: its local references are freed here.
    env->DeleteLocalRef(buffer);
}

// A Java int[] of these values, or null (its local reference is the caller's).
jintArray ints(JNIEnv *env, const std::vector<jint> &values) {
    jintArray array = env->NewIntArray(static_cast<jsize>(values.size()));
    if (array != nullptr) {
        env->SetIntArrayRegion(array, 0, static_cast<jsize>(values.size()), values.data());
    }
    return array;
}

// The camera (Task 9; the screen is Task 12's). The layers are borrowed for
// the call: their numbers are copied into Java arrays (the rids aren't
// needed: a layer is its index).
int32_t start_sender(void *, int64_t sender_id, int32_t kind, const OcLayer *layers, size_t count) {
    if (layers == nullptr || count == 0 || count > 32) return -1;
    JNIEnv *env = env_here();
    if (env == nullptr) return -1;
    std::vector<jint> widths, heights, fps, bitrates;
    for (size_t i = 0; i < count; i++) {
        widths.push_back(static_cast<jint>(layers[i].width));
        heights.push_back(static_cast<jint>(layers[i].height));
        fps.push_back(static_cast<jint>(layers[i].fps));
        bitrates.push_back(static_cast<jint>(layers[i].max_bitrate));
    }
    jintArray w = ints(env, widths);
    jintArray h = ints(env, heights);
    jintArray f = ints(env, fps);
    jintArray b = ints(env, bitrates);
    jint answer = -1;
    if (w != nullptr && h != nullptr && f != nullptr && b != nullptr) {
        answer = env->CallStaticIntMethod(g_bridge, g_start_sender, static_cast<jlong>(sender_id),
                                          static_cast<jint>(kind), w, h, f, b);
        if (cleared(env)) answer = -1;
    }
    cleared(env);
    // This thread never returns to Java: its local references are freed here.
    env->DeleteLocalRef(w);
    env->DeleteLocalRef(h);
    env->DeleteLocalRef(f);
    env->DeleteLocalRef(b);
    return answer;
}

void encode(void *, int64_t sender_id, uint32_t layer_mask, const uint32_t *bitrates, size_t count,
            float fps_scale, float size_scale) {
    if (count > 32) return;
    JNIEnv *env = env_here();
    if (env == nullptr) return;
    std::vector<jint> values;
    for (size_t i = 0; i < count; i++) {
        values.push_back(bitrates == nullptr ? 0 : static_cast<jint>(bitrates[i]));
    }
    jintArray array = ints(env, values);
    if (array == nullptr) {
        cleared(env);
        return;
    }
    env->CallStaticVoidMethod(g_bridge, g_encode, static_cast<jlong>(sender_id),
                              static_cast<jint>(layer_mask), array, static_cast<jfloat>(fps_scale),
                              static_cast<jfloat>(size_scale));
    cleared(env);
    env->DeleteLocalRef(array);
}

void keyframe(void *, int64_t sender_id, uint8_t layer) {
    JNIEnv *env = env_here();
    if (env == nullptr) return;
    env->CallStaticVoidMethod(g_bridge, g_keyframe, static_cast<jlong>(sender_id),
                              static_cast<jint>(layer));
    cleared(env);
}

void stop_sender(void *, int64_t sender_id) {
    JNIEnv *env = env_here();
    if (env == nullptr) return;
    env->CallStaticVoidMethod(g_bridge, g_stop_sender, static_cast<jlong>(sender_id));
    cleared(env);
}

// A keyframe's parameter sets and the picture, one after the other, in this
// thread's buffer (kept between pictures: nothing is allocated per picture
// once it is big enough). Null when the buffer isn't direct or too short.
const uint8_t *joined(JNIEnv *env, jbyteArray config, jobject buffer, jint offset, jint size,
                      size_t *len) {
    if (offset < 0 || size <= 0) return nullptr;
    auto *address = static_cast<const uint8_t *>(env->GetDirectBufferAddress(buffer));
    jlong capacity = env->GetDirectBufferCapacity(buffer);
    if (address == nullptr || capacity < static_cast<jlong>(offset) + size) return nullptr;
    const uint8_t *picture = address + offset;
    if (config == nullptr) {
        *len = static_cast<size_t>(size);
        return picture;
    }
    thread_local std::vector<uint8_t> scratch;
    jsize config_len = env->GetArrayLength(config);
    scratch.resize(static_cast<size_t>(config_len) + static_cast<size_t>(size));
    env->GetByteArrayRegion(config, 0, config_len, reinterpret_cast<jbyte *>(scratch.data()));
    std::memcpy(scratch.data() + config_len, picture, static_cast<size_t>(size));
    *len = scratch.size();
    return scratch.data();
}

OcVideoCallbacks callbacks_with(uint32_t support) {
    OcVideoCallbacks callbacks{};
    callbacks.context = nullptr;
    callbacks.support = support;
    callbacks.create_view = create_view;
    callbacks.release_view = release_view;
    callbacks.decode = decode;
    callbacks.start_sender = start_sender;
    callbacks.encode = encode;
    callbacks.keyframe = keyframe;
    callbacks.stop_sender = stop_sender;
    return callbacks;
}

// Finds oc_video_* in the core the app loaded (System.loadLibrary).
bool find_core() {
    if (g_core_found.load()) return true;
    void *core = dlopen(kCore, RTLD_NOW | RTLD_NOLOAD);
    if (core == nullptr) {
        LOG_WARN("no core is loaded: video tiles stay empty");
        return false;
    }
    Core found;
    found.register_callbacks =
        reinterpret_cast<decltype(found.register_callbacks)>(dlsym(core, "oc_video_register"));
    found.view_ready = reinterpret_cast<decltype(found.view_ready)>(dlsym(core, "oc_video_view_ready"));
    found.view_gone = reinterpret_cast<decltype(found.view_gone)>(dlsym(core, "oc_video_view_gone"));
    found.request_keyframe =
        reinterpret_cast<decltype(found.request_keyframe)>(dlsym(core, "oc_video_request_keyframe"));
    found.push_encoded =
        reinterpret_cast<decltype(found.push_encoded)>(dlsym(core, "oc_video_push_encoded"));
    found.sender_stopped =
        reinterpret_cast<decltype(found.sender_stopped)>(dlsym(core, "oc_video_sender_stopped"));
    found.push_screen_audio = reinterpret_cast<decltype(found.push_screen_audio)>(
        dlsym(core, "oc_video_push_screen_audio"));
    if (found.push_screen_audio == nullptr) LOG_WARN("the core takes no screen sound");
    if (found.register_callbacks == nullptr || found.view_ready == nullptr ||
        found.view_gone == nullptr || found.request_keyframe == nullptr ||
        found.push_encoded == nullptr || found.sender_stopped == nullptr) {
        LOG_WARN("the core has no video bridge: video tiles stay empty");
        return false;
    }
    g_core = found;
    g_core_found.store(true);
    return true;
}

// A screen share's sound where AudioRecord left it (a direct buffer of
// native-order floats): `frames` stereo frames, or null when the buffer is
// not direct or holds fewer.
const float *screen_samples(JNIEnv *env, jobject buffer, jint frames) {
    if (buffer == nullptr || frames <= 0) return nullptr;
    void *address = env->GetDirectBufferAddress(buffer);
    jlong capacity = env->GetDirectBufferCapacity(buffer);
    const jlong needed = static_cast<jlong>(frames) * 2 * static_cast<jlong>(sizeof(float));
    if (address == nullptr || capacity < needed) return nullptr;
    return static_cast<const float *>(address);
}

}  // namespace

extern "C" JNIEXPORT jint JNI_OnLoad(JavaVM *vm, void *) {
    g_vm = vm;
    JNIEnv *env = nullptr;
    if (vm->GetEnv(reinterpret_cast<void **>(&env), JNI_VERSION_1_6) != JNI_OK) return JNI_ERR;
    jclass bridge = env->FindClass("dev/opencord/videoview/Bridge");
    if (bridge == nullptr) return JNI_ERR;
    g_bridge = static_cast<jclass>(env->NewGlobalRef(bridge));
    env->DeleteLocalRef(bridge);
    g_release_view = env->GetStaticMethodID(g_bridge, "releaseView", "(J)V");
    g_obtain = env->GetStaticMethodID(g_bridge, "obtain", "(JZI)Ljava/nio/ByteBuffer;");
    g_submit = env->GetStaticMethodID(g_bridge, "submit", "(JLjava/nio/ByteBuffer;ZII)V");
    g_start_sender = env->GetStaticMethodID(g_bridge, "startSender", "(JI[I[I[I[I)I");
    g_encode = env->GetStaticMethodID(g_bridge, "encode", "(JI[IFF)V");
    g_keyframe = env->GetStaticMethodID(g_bridge, "keyframe", "(JI)V");
    g_stop_sender = env->GetStaticMethodID(g_bridge, "stopSender", "(J)V");
    if (g_release_view == nullptr || g_obtain == nullptr || g_submit == nullptr ||
        g_start_sender == nullptr || g_encode == nullptr || g_keyframe == nullptr ||
        g_stop_sender == nullptr) {
        return JNI_ERR;
    }
    if (pthread_key_create(&g_attached, detach) != 0) return JNI_ERR;
    return JNI_VERSION_1_6;
}

// Registers the callbacks with the core, once for the process: OC_VIDEO_OK,
// OC_VIDEO_ALREADY_REGISTERED (a JavaScript reload; still registered), or
// below when there's no core to register with.
extern "C" JNIEXPORT jint JNICALL Java_dev_opencord_videoview_Bridge_nativeRegister(JNIEnv *,
                                                                                    jclass,
                                                                                    jint support) {
    if (!find_core()) return -3;
    static const OcVideoCallbacks callbacks = callbacks_with(static_cast<uint32_t>(support));
    int32_t answer = g_core.register_callbacks(&callbacks);
    LOG_INFO("native video callbacks registered: %d", answer);
    return answer;
}

extern "C" JNIEXPORT void JNICALL Java_dev_opencord_videoview_Bridge_nativeViewReady(JNIEnv *,
                                                                                     jclass,
                                                                                     jlong view_id) {
    if (g_core_found.load()) g_core.view_ready(view_id);
}

extern "C" JNIEXPORT void JNICALL Java_dev_opencord_videoview_Bridge_nativeViewGone(JNIEnv *,
                                                                                    jclass,
                                                                                    jlong view_id) {
    if (g_core_found.load()) g_core.view_gone(view_id);
}

extern "C" JNIEXPORT void JNICALL
Java_dev_opencord_videoview_Bridge_nativeRequestKeyframe(JNIEnv *, jclass, jlong view_id) {
    if (g_core_found.load()) g_core.request_keyframe(view_id);
}

// One encoded picture to the core, on the encoder's output thread. The
// picture is read where MediaCodec left it (a direct buffer); only a
// keyframe without its parameter sets is copied, to put them first.
extern "C" JNIEXPORT void JNICALL Java_dev_opencord_videoview_Bridge_nativePushEncoded(
    JNIEnv *env, jclass, jlong sender_id, jint layer, jboolean keyframe, jint width, jint height,
    jlong captured_ns, jbyteArray config, jobject buffer, jint offset, jint size) {
    if (!g_core_found.load() || layer < 0 || layer > 255) return;
    size_t len = 0;
    const uint8_t *data = joined(env, config, buffer, offset, size, &len);
    if (data == nullptr) return;
    g_core.push_encoded(sender_id, static_cast<uint8_t>(layer), keyframe == JNI_TRUE,
                        static_cast<uint16_t>(width), static_cast<uint16_t>(height), captured_ns,
                        data, len);
}

extern "C" JNIEXPORT void JNICALL Java_dev_opencord_videoview_Bridge_nativeSenderStopped(
    JNIEnv *env, jclass, jlong sender_id, jint reason, jstring message) {
    if (!g_core_found.load()) return;
    const char *chars = message == nullptr ? nullptr : env->GetStringUTFChars(message, nullptr);
    g_core.sender_stopped(sender_id, reason, chars);
    if (chars != nullptr) env->ReleaseStringUTFChars(message, chars);
}

// The screen's sound to the core, on the sender's sound thread, read where
// AudioRecord wrote it: no copy here (the core copies what it keeps).
extern "C" JNIEXPORT void JNICALL Java_dev_opencord_videoview_Bridge_nativePushScreenAudio(
    JNIEnv *env, jclass, jlong sender_id, jobject buffer, jint frames) {
    if (!g_core_found.load() || g_core.push_screen_audio == nullptr) return;
    const float *samples = screen_samples(env, buffer, frames);
    if (samples == nullptr) return;
    g_core.push_screen_audio(sender_id, samples, static_cast<size_t>(frames));
}

// For the instrumented tests: calls the callbacks the core would get, as
// the core does, from a thread of their own that the Java VM doesn't know.
extern "C" JNIEXPORT jlong JNICALL
Java_dev_opencord_videoview_Bridge_nativeTestCreateView(JNIEnv *, jclass) {
    const OcVideoCallbacks callbacks = callbacks_with(OC_VIDEO_RECEIVE);
    int64_t id = 0;
    std::thread([&] { id = callbacks.create_view(callbacks.context); }).join();
    return id;
}

extern "C" JNIEXPORT void JNICALL
Java_dev_opencord_videoview_Bridge_nativeTestReleaseView(JNIEnv *, jclass, jlong view_id) {
    const OcVideoCallbacks callbacks = callbacks_with(OC_VIDEO_RECEIVE);
    std::thread([&] { callbacks.release_view(callbacks.context, view_id); }).join();
}

extern "C" JNIEXPORT void JNICALL Java_dev_opencord_videoview_Bridge_nativeTestDecode(
    JNIEnv *env, jclass, jlong view_id, jboolean keyframe, jint timestamp_90k, jbyteArray data) {
    const OcVideoCallbacks callbacks = callbacks_with(OC_VIDEO_RECEIVE);
    jsize len = env->GetArrayLength(data);
    jbyte *bytes = env->GetByteArrayElements(data, nullptr);
    std::thread([&] {
        callbacks.decode(callbacks.context, view_id, keyframe == JNI_TRUE,
                         static_cast<uint32_t>(timestamp_90k),
                         reinterpret_cast<const uint8_t *>(bytes), static_cast<size_t>(len));
    }).join();
    env->ReleaseByteArrayElements(data, bytes, JNI_ABORT);
}

extern "C" JNIEXPORT jint JNICALL Java_dev_opencord_videoview_Bridge_nativeTestStartSender(
    JNIEnv *env, jclass, jlong sender_id, jint kind, jintArray widths, jintArray heights,
    jintArray fps, jintArray bitrates) {
    const OcVideoCallbacks callbacks = callbacks_with(OC_VIDEO_RECEIVE | OC_VIDEO_CAMERA);
    static const char *const kRids[] = {"l", "m", "h"};
    jsize count = env->GetArrayLength(widths);
    std::vector<jint> w(count), h(count), f(count), b(count);
    env->GetIntArrayRegion(widths, 0, count, w.data());
    env->GetIntArrayRegion(heights, 0, count, h.data());
    env->GetIntArrayRegion(fps, 0, count, f.data());
    env->GetIntArrayRegion(bitrates, 0, count, b.data());
    std::vector<OcLayer> layers;
    for (jsize i = 0; i < count; i++) {
        layers.push_back(OcLayer{kRids[i % 3], static_cast<uint32_t>(w[i]), static_cast<uint32_t>(h[i]),
                                 static_cast<uint32_t>(f[i]), static_cast<uint32_t>(b[i])});
    }
    int32_t answer = 0;
    std::thread([&] {
        answer = callbacks.start_sender(callbacks.context, sender_id, kind, layers.data(),
                                        layers.size());
    }).join();
    return answer;
}

extern "C" JNIEXPORT void JNICALL Java_dev_opencord_videoview_Bridge_nativeTestEncode(
    JNIEnv *env, jclass, jlong sender_id, jint mask, jintArray bitrates, jfloat fps_scale,
    jfloat size_scale) {
    const OcVideoCallbacks callbacks = callbacks_with(OC_VIDEO_RECEIVE | OC_VIDEO_CAMERA);
    jsize count = env->GetArrayLength(bitrates);
    std::vector<jint> values(count);
    env->GetIntArrayRegion(bitrates, 0, count, values.data());
    std::vector<uint32_t> unsigned_values(values.begin(), values.end());
    std::thread([&] {
        callbacks.encode(callbacks.context, sender_id, static_cast<uint32_t>(mask),
                         unsigned_values.data(), unsigned_values.size(), fps_scale, size_scale);
    }).join();
}

extern "C" JNIEXPORT void JNICALL
Java_dev_opencord_videoview_Bridge_nativeTestKeyframe(JNIEnv *, jclass, jlong sender_id, jint layer) {
    const OcVideoCallbacks callbacks = callbacks_with(OC_VIDEO_RECEIVE | OC_VIDEO_CAMERA);
    std::thread([&] {
        callbacks.keyframe(callbacks.context, sender_id, static_cast<uint8_t>(layer));
    }).join();
}

extern "C" JNIEXPORT void JNICALL
Java_dev_opencord_videoview_Bridge_nativeTestStopSender(JNIEnv *, jclass, jlong sender_id) {
    const OcVideoCallbacks callbacks = callbacks_with(OC_VIDEO_RECEIVE | OC_VIDEO_CAMERA);
    std::thread([&] { callbacks.stop_sender(callbacks.context, sender_id); }).join();
}

extern "C" JNIEXPORT jbyteArray JNICALL Java_dev_opencord_videoview_Bridge_nativeTestJoin(
    JNIEnv *env, jclass, jbyteArray config, jobject buffer, jint offset, jint size) {
    size_t len = 0;
    const uint8_t *data = joined(env, config, buffer, offset, size, &len);
    jbyteArray out = env->NewByteArray(data == nullptr ? 0 : static_cast<jsize>(len));
    if (out != nullptr && data != nullptr) {
        env->SetByteArrayRegion(out, 0, static_cast<jsize>(len), reinterpret_cast<const jbyte *>(data));
    }
    return out;
}

// What nativePushScreenAudio would hand the core, as floats (empty when it
// would hand nothing).
extern "C" JNIEXPORT jfloatArray JNICALL Java_dev_opencord_videoview_Bridge_nativeTestScreenAudio(
    JNIEnv *env, jclass, jobject buffer, jint frames) {
    const float *samples = screen_samples(env, buffer, frames);
    jsize count = samples == nullptr ? 0 : static_cast<jsize>(frames) * 2;
    jfloatArray out = env->NewFloatArray(count);
    if (out != nullptr && count > 0) env->SetFloatArrayRegion(out, 0, count, samples);
    return out;
}
