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
pthread_key_t g_attached;

// The ids of tile views; 0 and below mean none (opencord_video.h).
std::atomic<int64_t> g_next_view{1};

// The core's side, found in the loaded core; null where there's no core.
struct Core {
    decltype(&oc_video_register) register_callbacks = nullptr;
    decltype(&oc_video_view_ready) view_ready = nullptr;
    decltype(&oc_video_view_gone) view_gone = nullptr;
    decltype(&oc_video_request_keyframe) request_keyframe = nullptr;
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

// Sending is the camera's and the screen's (the plan's Tasks 9 and 12): until
// then `support` says receive only, and a sender can't start.
int32_t start_sender(void *, int64_t, int32_t, const OcLayer *, size_t) { return -1; }
void encode(void *, int64_t, uint32_t, const uint32_t *, size_t, float, float) {}
void keyframe(void *, int64_t, uint8_t) {}
void stop_sender(void *, int64_t) {}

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
    if (found.register_callbacks == nullptr || found.view_ready == nullptr ||
        found.view_gone == nullptr || found.request_keyframe == nullptr) {
        LOG_WARN("the core has no video bridge: video tiles stay empty");
        return false;
    }
    g_core = found;
    g_core_found.store(true);
    return true;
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
    if (g_release_view == nullptr || g_obtain == nullptr || g_submit == nullptr) return JNI_ERR;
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
