package dev.opencord.videoview

import android.content.Context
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

  /** opencord_video.h's OC_VIDEO_RECEIVE; the camera's and the screen's bits are added (CameraSenders, ScreenSenders). */
  const val RECEIVE = 1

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

  /** The core's sender callbacks reach this; tests put a fake here. */
  interface Senders {
    /** 0 when it started (opencord_video.h's start_sender). */
    fun startSender(senderId: Long, kind: Int, layers: List<LayerSpec>): Int

    fun encode(senderId: Long, mask: Int, bitrates: IntArray, fpsScale: Float, sizeScale: Float)

    fun keyframe(senderId: Long, layer: Int)

    fun stopSender(senderId: Long)
  }

  /** The core's functions senders call; tests put a recorder here. */
  interface Sending {
    /** One encoded picture in Annex B: [config] (SPS and PPS), when given, goes first. */
    fun pushEncoded(
      senderId: Long,
      layer: Int,
      keyframe: Boolean,
      width: Int,
      height: Int,
      capturedNs: Long,
      config: ByteArray?,
      buffer: ByteBuffer,
      offset: Int,
      size: Int,
    )

    /** The sender ended by itself: 0 the person or the system ended it, 1 it failed. */
    fun senderStopped(senderId: Long, reason: Int, message: String)

    /** A screen share's sound: [frames] frames of 48 kHz float stereo from the start of [samples] (direct, native order). */
    fun pushScreenAudio(senderId: Long, samples: ByteBuffer, frames: Int) {}
  }

  @Volatile var target: Target = Tiles

  @Volatile var native: Native = Core

  @Volatile var senders: Senders = SenderRouter

  @Volatile var sending: Sending = CoreSending

  // Read on the core's and the encoders' threads, set on the module's.
  @Volatile private var shimLoaded = false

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
  fun install(context: Context? = null): Boolean {
    if (context != null) {
      CameraSenders.context = context.applicationContext
      ScreenSenders.context = context.applicationContext
    }
    try {
      // The core is loaded already, as core-native's library; loading it
      // from Java too lets the shim find it (dlopen without loading).
      System.loadLibrary(CORE_LIBRARY)
    } catch (error: UnsatisfiedLinkError) {
      Log.w(TAG, "no core in this build: video tiles stay empty")
      return false
    }
    if (!loadShim()) return false
    val support =
      RECEIVE or (CameraSenders.context?.let { CameraSenders.support(it) or ScreenSenders.support() } ?: 0)
    val answer = nativeRegister(support)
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

  @JvmStatic
  fun startSender(senderId: Long, kind: Int, widths: IntArray, heights: IntArray, fps: IntArray, bitrates: IntArray): Int {
    val layers = widths.indices.map { LayerSpec(widths[it], heights[it], fps[it], bitrates[it]) }
    return try {
      senders.startSender(senderId, kind, layers)
    } catch (error: RuntimeException) {
      Log.w(TAG, "a sender could not start: $error")
      -1
    }
  }

  @JvmStatic
  fun encode(senderId: Long, mask: Int, bitrates: IntArray, fpsScale: Float, sizeScale: Float) =
    senders.encode(senderId, mask, bitrates, fpsScale, sizeScale)

  @JvmStatic
  fun keyframe(senderId: Long, layer: Int) = senders.keyframe(senderId, layer)

  @JvmStatic
  fun stopSender(senderId: Long) = senders.stopSender(senderId)

  private object CoreSending : Sending {
    override fun pushEncoded(
      senderId: Long,
      layer: Int,
      keyframe: Boolean,
      width: Int,
      height: Int,
      capturedNs: Long,
      config: ByteArray?,
      buffer: ByteBuffer,
      offset: Int,
      size: Int,
    ) {
      if (shimLoaded) nativePushEncoded(senderId, layer, keyframe, width, height, capturedNs, config, buffer, offset, size)
    }

    override fun senderStopped(senderId: Long, reason: Int, message: String) {
      if (shimLoaded) nativeSenderStopped(senderId, reason, message)
    }

    override fun pushScreenAudio(senderId: Long, samples: ByteBuffer, frames: Int) {
      if (shimLoaded) nativePushScreenAudio(senderId, samples, frames)
    }
  }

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

  @JvmStatic private external fun nativePushEncoded(
    senderId: Long,
    layer: Int,
    keyframe: Boolean,
    width: Int,
    height: Int,
    capturedNs: Long,
    config: ByteArray?,
    buffer: ByteBuffer,
    offset: Int,
    size: Int,
  )

  @JvmStatic private external fun nativeSenderStopped(senderId: Long, reason: Int, message: String)

  @JvmStatic private external fun nativePushScreenAudio(senderId: Long, samples: ByteBuffer, frames: Int)

  /** What nativePushScreenAudio hands the core for these samples, as floats (for the shim's tests). */
  @JvmStatic external fun nativeTestScreenAudio(samples: ByteBuffer, frames: Int): FloatArray

  // The shim's callbacks called as the core calls them, from a native
  // thread of their own: for the instrumented tests.

  @JvmStatic external fun nativeTestCreateView(): Long

  @JvmStatic external fun nativeTestReleaseView(viewId: Long)

  @JvmStatic external fun nativeTestDecode(viewId: Long, keyframe: Boolean, timestamp90k: Int, data: ByteArray)

  /** start_sender as the core calls it, with these layers (rids "l", "m", "h" by index). */
  @JvmStatic external fun nativeTestStartSender(senderId: Long, kind: Int, widths: IntArray, heights: IntArray, fps: IntArray, bitrates: IntArray): Int

  @JvmStatic external fun nativeTestEncode(senderId: Long, mask: Int, bitrates: IntArray, fpsScale: Float, sizeScale: Float)

  @JvmStatic external fun nativeTestKeyframe(senderId: Long, layer: Int)

  @JvmStatic external fun nativeTestStopSender(senderId: Long)

  /** The bytes nativePushEncoded hands the core for this picture: [config] then the buffer's [size] from [offset]. */
  @JvmStatic external fun nativeTestJoin(config: ByteArray?, buffer: ByteBuffer, offset: Int, size: Int): ByteArray
}
