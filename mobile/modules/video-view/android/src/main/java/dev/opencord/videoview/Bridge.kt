package dev.opencord.videoview

import android.util.Log
import java.nio.ByteBuffer

/**
 * Kotlin's end of the core's video bridge (opencord_video.h), through the
 * JNI shim (src/main/cpp/bridge_jni.cpp).
 *
 * The core calls [releaseView], [obtain] and [submit] on its own threads;
 * they hand the work to [target] (the mounted tiles) and return at once.
 * Tiles tell the core about their surfaces through [native].
 */
internal object Bridge {
  private const val TAG = "OpencordVideo"
  private const val CORE_LIBRARY = "opencord_mobile"
  private const val SHIM_LIBRARY = "opencord_video"

  /** opencord_video.h's support bits: this build only receives (camera: Task 9, screen: Task 12). */
  const val SUPPORT = 1 // OC_VIDEO_RECEIVE

  /** What the core's callbacks reach; tests put a fake here. */
  interface Target {
    fun releaseView(viewId: Long)

    fun obtain(viewId: Long, keyframe: Boolean, size: Int): ByteBuffer?

    fun submit(viewId: Long, buffer: ByteBuffer, keyframe: Boolean, timestamp90k: Int, size: Int)
  }

  /** The core's functions tiles call; tests put a recorder here. */
  interface Native {
    fun viewReady(viewId: Long)

    fun viewGone(viewId: Long)

    fun requestKeyframe(viewId: Long)
  }

  @Volatile var target: Target = Tiles

  @Volatile var native: Native = Core

  private var shimLoaded = false

  /** Loads the shim alone, without the core: for the shim's tests. */
  @Synchronized
  fun loadShim(): Boolean {
    if (!shimLoaded) {
      try {
        System.loadLibrary(SHIM_LIBRARY)
        shimLoaded = true
      } catch (error: UnsatisfiedLinkError) {
        Log.w(TAG, "the video shim is missing: video tiles stay empty")
      }
    }
    return shimLoaded
  }

  /**
   * Gives the core the decoders' callbacks, once for the process: as the
   * module starts, so tracks announced before the first tile mounts have a
   * view id. A JavaScript reload finds them registered already. True when
   * the core has them.
   */
  @Synchronized
  fun install(): Boolean {
    try {
      // The core is loaded already, as core-native's library; loading it
      // from Java too lets the shim find it (dlopen without loading).
      System.loadLibrary(CORE_LIBRARY)
    } catch (error: UnsatisfiedLinkError) {
      Log.w(TAG, "no core in this build: video tiles stay empty")
      return false
    }
    if (!loadShim()) return false
    val answer = nativeRegister(SUPPORT)
    // OC_VIDEO_OK, or OC_VIDEO_ALREADY_REGISTERED after a reload.
    return answer == 0 || answer == -1
  }

  // Called by the shim, on the core's threads.

  @JvmStatic
  fun releaseView(viewId: Long) = target.releaseView(viewId)

  @JvmStatic
  fun obtain(viewId: Long, keyframe: Boolean, size: Int): ByteBuffer? = target.obtain(viewId, keyframe, size)

  @JvmStatic
  fun submit(viewId: Long, buffer: ByteBuffer, keyframe: Boolean, timestamp90k: Int, size: Int) =
    target.submit(viewId, buffer, keyframe, timestamp90k, size)

  private object Core : Native {
    override fun viewReady(viewId: Long) {
      if (shimLoaded) nativeViewReady(viewId)
    }

    override fun viewGone(viewId: Long) {
      if (shimLoaded) nativeViewGone(viewId)
    }

    override fun requestKeyframe(viewId: Long) {
      if (shimLoaded) nativeRequestKeyframe(viewId)
    }
  }

  @JvmStatic private external fun nativeRegister(support: Int): Int

  @JvmStatic private external fun nativeViewReady(viewId: Long)

  @JvmStatic private external fun nativeViewGone(viewId: Long)

  @JvmStatic private external fun nativeRequestKeyframe(viewId: Long)

  // The shim's callbacks called as the core calls them, from a native
  // thread of their own: for the instrumented tests.

  @JvmStatic external fun nativeTestCreateView(): Long

  @JvmStatic external fun nativeTestReleaseView(viewId: Long)

  @JvmStatic external fun nativeTestDecode(viewId: Long, keyframe: Boolean, timestamp90k: Int, data: ByteArray)
}
