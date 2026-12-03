package dev.opencord.videoview

import kotlin.math.roundToInt
import kotlin.math.sqrt

// The screen sender's decisions, apart from MediaProjection, GL and
// MediaCodec, so the JVM tests can check them (phone P7, Task 12).

/**
 * A screen's layers as the encoders take them. The core sizes them from the
 * screen (720p's pixels at most, the screen's shape, `screen_layers`); the
 * transport's `encode` may cut the main layer's frame rate and size
 * (`fps_scale`, `size_scale`, plan §7.10), and only the main one's.
 */
internal object ScreenLayers {
  /** Encoders take even sizes; a layer is never smaller than 2×2. */
  fun even(value: Int): Int = maxOf(2, value - value % 2)

  /** The size a layer encodes at: [spec]'s, or the main layer's cut to [sizeScale] of its pixels. */
  fun size(spec: LayerSpec, main: Boolean, sizeScale: Float): Pair<Int, Int> {
    if (!main || sizeScale >= 1f || sizeScale.isNaN()) return even(spec.width) to even(spec.height)
    val side = sqrt(sizeScale.coerceIn(0.01f, 1f).toDouble())
    return even((spec.width * side).roundToInt()) to even((spec.height * side).roundToInt())
  }

  /** The frame rate a layer encodes at: the main one's cut to [fpsScale], at least 1. */
  fun fps(spec: LayerSpec, main: Boolean, fpsScale: Float): Int {
    if (!main || fpsScale >= 1f || fpsScale.isNaN()) return spec.fps
    return maxOf(1, (spec.fps * fpsScale.coerceIn(0f, 1f)).roundToInt())
  }

  /** The main layer is the last (`screen_layers` gives `l` then `h`, or `h` alone). */
  fun isMain(layer: Int, count: Int): Boolean = layer == count - 1

  /**
   * The VirtualDisplay's size: the main layer's at its ceiling, so the
   * system scales the screen once and every layer is drawn from it.
   */
  fun capture(specs: List<LayerSpec>): Pair<Int, Int>? = specs.lastOrNull()?.let { even(it.width) to even(it.height) }

  /** The dots per inch the VirtualDisplay renders at: the screen's, scaled as the capture is. */
  fun densityDpi(screenDpi: Int, screenWidth: Int, captureWidth: Int): Int {
    if (screenWidth <= 0 || captureWidth <= 0) return maxOf(1, screenDpi)
    return maxOf(1, (screenDpi.toLong() * captureWidth / screenWidth).toInt())
  }
}

/**
 * The screen's sound (Android 10 and up): what the system plays, but not
 * Opencord's own call, as 48 kHz stereo float in 10 ms blocks for the
 * core's screen-audio sender (`oc_video_push_screen_audio`).
 */
internal object ScreenSound {
  const val SAMPLE_RATE = 48_000
  const val CHANNELS = 2

  /** 10 ms: what the core's Opus sender takes in 20 ms frames, without waiting long. */
  const val BLOCK_FRAMES = 480

  /** Bytes in one block of float stereo. */
  const val BLOCK_BYTES = BLOCK_FRAMES * CHANNELS * 4

  /** AudioPlaybackCaptureConfiguration is Android 10's (API 29). */
  const val FIRST_SDK = 29

  /** Whether the sound can be offered at all on [sdk]. */
  fun offered(sdk: Int): Boolean = sdk >= FIRST_SDK

  /**
   * Whether this share captures sound: asked for, offered here, and the
   * microphone permission (playback capture needs RECORD_AUDIO) granted.
   */
  fun captures(asked: Boolean, sdk: Int, recordAudioGranted: Boolean): Boolean = asked && offered(sdk) && recordAudioGranted

  /**
   * The usages captured: media, games and the unknown (what apps play
   * that others may capture). Calls, alarms and notifications are never
   * capturable anyway. Opencord's own uid is excluded: its call plays as
   * media, and would go out again as the screen's sound.
   */
  val USAGES = intArrayOf(
    1, // AudioAttributes.USAGE_MEDIA
    14, // AudioAttributes.USAGE_GAME
    0, // AudioAttributes.USAGE_UNKNOWN
  )
}

/**
 * The person's consent to capture the screen, as the system's dialog gives
 * it, before anything else may start: Android 14 lets the voice service
 * take the mediaProjection type only after it, and the projection be made
 * only after that (phone P7, Task 12). Each consent is used once.
 *
 * The effects are given so the JVM tests can check the order.
 */
internal class ScreenConsentFlow(
  /** Shows the system's dialog; its answer comes back to [answered]. */
  private val askPerson: () -> Unit,
  /** Starts the voice service's mediaProjection type; its answer comes back to [serviceAnswered]. */
  private val startServiceType: () -> Unit,
  /** Lets the service drop the type again. */
  private val stopServiceType: () -> Unit,
  /** The screen's size when ready, null when refused or failed. */
  private val finish: (Ready?) -> Unit,
) {
  /** A consent, the projection's to take. */
  class Ready(val resultCode: Int, val data: Any?)

  enum class State { IDLE, ASKING, STARTING_SERVICE, READY }

  var state = State.IDLE
    private set

  private var pending: Ready? = null

  /** The app asks; false when a request is under way already. */
  fun begin(): Boolean {
    if (state == State.ASKING || state == State.STARTING_SERVICE) return false
    drop()
    state = State.ASKING
    askPerson()
    return true
  }

  /** The dialog's answer: RESULT_OK is -1 (Activity.RESULT_OK). */
  fun answered(resultCode: Int, data: Any?) {
    if (state != State.ASKING) return
    if (resultCode != RESULT_OK || data == null) {
      state = State.IDLE
      finish(null)
      return
    }
    pending = Ready(resultCode, data)
    state = State.STARTING_SERVICE
    startServiceType()
  }

  /** The service said whether it runs with the mediaProjection type now. */
  fun serviceAnswered(ok: Boolean) {
    if (state != State.STARTING_SERVICE) return
    val ready = pending
    if (!ok || ready == null) {
      pending = null
      state = State.IDLE
      stopServiceType()
      finish(null)
      return
    }
    state = State.READY
    finish(ready)
  }

  /** The screen sender takes the consent, once. */
  fun take(): Ready? {
    if (state != State.READY) return null
    val ready = pending
    pending = null
    state = State.IDLE
    return ready
  }

  /** Unused consent is let go (the core refused, the app gave up) and the service drops the type. */
  fun cancel() {
    // The dialog is up: its answer still comes, to the caller waiting for it.
    if (state == State.ASKING) return
    val had = state == State.READY || state == State.STARTING_SERVICE
    drop()
    if (had) stopServiceType()
  }

  private fun drop() {
    pending = null
    state = State.IDLE
  }

  companion object {
    const val RESULT_OK = -1
  }
}
