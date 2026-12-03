package dev.opencord.videoview

import kotlin.math.abs

// The camera sender's decisions, apart from Camera2, GL and MediaCodec, so
// the JVM tests can check them (phone P7, Task 9).

/** One layer as start_sender gives it (opencord_video.h's OcLayer); its index is its number. */
internal data class LayerSpec(val width: Int, val height: Int, val fps: Int, val maxBitrate: Int)

/**
 * Which layers encode, and at what bitrate. Every layer starts wanted at
 * its ceiling, as the desktop's sender does, until the transport's first
 * `encode` says otherwise; a layer that leaves the mask stops at once.
 */
internal class SenderLayers(val specs: List<LayerSpec>) {
  sealed interface Change {
    val layer: Int

    data class Start(override val layer: Int, val bitrate: Int) : Change

    data class Stop(override val layer: Int) : Change

    data class Bitrate(override val layer: Int, val bitrate: Int) : Change
  }

  private val bitrates = IntArray(specs.size) { specs[it].maxBitrate }
  private val wanted = BooleanArray(specs.size) { true }

  fun wanted(layer: Int): Boolean = wanted.getOrElse(layer) { false }

  fun bitrate(layer: Int): Int = bitrates.getOrElse(layer) { 0 }

  /** The changes `encode(layer_mask, bitrates)` makes, lowest layer first. */
  fun encode(mask: Int, given: IntArray): List<Change> {
    val changes = ArrayList<Change>()
    for (layer in specs.indices) {
      val now = layer < 32 && mask and (1 shl layer) != 0
      // A wanted layer at 0 bps keeps its last bitrate: the transport gives
      // 0 only for layers it doesn't want.
      val bitrate = given.getOrElse(layer) { 0 }.takeIf { it > 0 }?.coerceAtMost(specs[layer].maxBitrate) ?: bitrates[layer]
      when {
        now && !wanted[layer] -> changes += Change.Start(layer, bitrate)
        !now && wanted[layer] -> changes += Change.Stop(layer)
        now && bitrate != bitrates[layer] -> changes += Change.Bitrate(layer, bitrate)
      }
      wanted[layer] = now
      if (now) bitrates[layer] = bitrate
    }
    return changes
  }
}

/**
 * Whether a camera picture is one a layer encodes: a 15 fps layer takes
 * every second picture of a 30 fps camera. A quarter of a period's slack
 * keeps a camera's jitter from dropping pictures it should keep.
 */
internal class FramePacer(fps: Int) {
  private val minimumNs = if (fps <= 0) 0L else 1_000_000_000L / fps * 3 / 4
  private var lastNs = Long.MIN_VALUE

  fun due(timestampNs: Long): Boolean {
    if (lastNs != Long.MIN_VALUE && timestampNs - lastNs < minimumNs) return false
    lastNs = timestampNs
    return true
  }

  fun reset() {
    lastNs = Long.MIN_VALUE
  }
}

internal object ParameterSets {
  private const val SPS = 7

  /**
   * Whether a keyframe needs the encoder's SPS and PPS put before it: not
   * when it starts with an SPS already (KEY_PREPEND_HEADER_TO_SYNC_FRAMES,
   * where the encoder honours it).
   */
  fun needed(keyframe: Boolean, firstNalType: Int): Boolean = keyframe && firstNalType != SPS

  /** The first NAL unit's type in Annex B at [offset], or -1. */
  fun firstNalType(bytes: (Int) -> Byte, offset: Int, size: Int): Int {
    var at = offset
    val end = offset + size
    while (at + 3 < end) {
      if (bytes(at) == 0.toByte() && bytes(at + 1) == 0.toByte()) {
        if (bytes(at + 2) == 1.toByte()) return bytes(at + 3).toInt() and 0x1F
        if (bytes(at + 2) == 0.toByte() && at + 4 < end && bytes(at + 3) == 1.toByte()) {
          return bytes(at + 4).toInt() and 0x1F
        }
      }
      at++
    }
    return -1
  }
}

/**
 * The camera's picture, upright, at the encoders' sizes.
 *
 * Camera2 sets each output's buffer transform from the sensor's
 * orientation (and mirrors the front camera), so the SurfaceTexture's own
 * matrix gives the picture upright in the device's natural orientation.
 * What is left is the display's rotation, the crop to the layer's shape
 * and the mirror: all in the matrix the GL draw samples with, never by
 * copying a picture.
 */
internal object Orientation {
  /** The display's rotation in degrees (Surface.ROTATION_* × 90). */
  fun degrees(surfaceRotation: Int): Int = (surfaceRotation and 3) * 90

  /**
   * Whether the upright picture is taller than wide: a landscape sensor
   * (every phone's) at 90 or 270 degrees is portrait in the device's
   * natural orientation, and the display's rotation turns it again.
   */
  fun portrait(sensorOrientation: Int, displayDegrees: Int, bufferWidth: Int, bufferHeight: Int): Boolean {
    val bufferPortrait = bufferHeight > bufferWidth
    val turned = ((sensorOrientation + displayDegrees) / 90) % 2 == 1
    return bufferPortrait != turned
  }

  /** A layer's size the way it is encoded: its long side across when [portrait] is false. */
  fun encodedSize(spec: LayerSpec, portrait: Boolean): Pair<Int, Int> {
    val long = maxOf(spec.width, spec.height)
    val short = minOf(spec.width, spec.height)
    return if (portrait) short to long else long to short
  }

  /**
   * The capture size: the smallest 16:9 at least 640 wide; else the
   * smallest at least 640 wide nearest 16:9 (the crop takes the rest);
   * else the largest there is.
   */
  fun captureSize(sizes: List<Pair<Int, Int>>, minimumWidth: Int = 640): Pair<Int, Int>? {
    val landscape = sizes.map { (w, h) -> maxOf(w, h) to minOf(w, h) }.distinct()
    val big = landscape.filter { it.first >= minimumWidth }
    val sixteenNine = big.filter { (w, h) -> w * 9 == h * 16 }
    if (sixteenNine.isNotEmpty()) return sixteenNine.minByOrNull { it.first * it.second }
    if (big.isNotEmpty()) {
      return big.minWithOrNull(
        compareBy<Pair<Int, Int>> { abs(it.first.toDouble() / it.second - 16.0 / 9.0) }.thenBy { it.first * it.second },
      )
    }
    return landscape.maxByOrNull { it.first * it.second }
  }

  /**
   * The 4×4 matrix (column-major, as GLES takes it) applied to an output's
   * texture coordinate before the SurfaceTexture's matrix: it mirrors the
   * output if [mirrorOutput] (the preview of the front camera), crops the
   * upright picture of [uprightAspect] (width / height after the display's
   * rotation) to [targetAspect] from the middle, turns it by
   * [displayDegrees] back into the natural orientation, and undoes
   * Camera2's mirror of the front camera when [unmirrorFront].
   */
  fun textureTransform(
    displayDegrees: Int,
    uprightAspect: Float,
    targetAspect: Float,
    mirrorOutput: Boolean,
    unmirrorFront: Boolean,
  ): FloatArray {
    // Built right to left: the output's coordinate is moved to the middle,
    // mirrored, cropped, turned, unmirrored and moved back.
    var m = Mat4.translate(-0.5f, -0.5f)
    if (mirrorOutput) m = Mat4.scale(-1f, 1f) * m
    val (sx, sy) =
      if (uprightAspect > targetAspect) targetAspect / uprightAspect to 1f else 1f to uprightAspect / targetAspect
    m = Mat4.scale(sx, sy) * m
    m = Mat4.rotateClockwise(displayDegrees) * m
    if (unmirrorFront) m = Mat4.scale(-1f, 1f) * m
    m = Mat4.translate(0.5f, 0.5f) * m
    return m.values
  }
}

/** Just what the texture transform needs: 2D affine maps as column-major 4×4 matrices. */
internal class Mat4(val values: FloatArray) {
  operator fun times(other: Mat4): Mat4 {
    val out = FloatArray(16)
    for (column in 0 until 4) {
      for (row in 0 until 4) {
        var sum = 0f
        for (k in 0 until 4) sum += values[k * 4 + row] * other.values[column * 4 + k]
        out[column * 4 + row] = sum
      }
    }
    return Mat4(out)
  }

  /** (x, y) mapped, as a texture coordinate (z 0, w 1). */
  fun apply(x: Float, y: Float): Pair<Float, Float> =
    (values[0] * x + values[4] * y + values[12]) to (values[1] * x + values[5] * y + values[13])

  companion object {
    fun identity() = Mat4(floatArrayOf(1f, 0f, 0f, 0f, 0f, 1f, 0f, 0f, 0f, 0f, 1f, 0f, 0f, 0f, 0f, 1f))

    fun translate(x: Float, y: Float) = identity().also {
      it.values[12] = x
      it.values[13] = y
    }

    fun scale(x: Float, y: Float) = identity().also {
      it.values[0] = x
      it.values[5] = y
    }

    /**
     * Where an output point samples when the content is turned
     * counter-clockwise on screen by [degrees] (y up, as texture
     * coordinates are): the point is turned clockwise.
     */
    fun rotateClockwise(degrees: Int): Mat4 {
      val (cos, sin) =
        when (((degrees % 360) + 360) % 360) {
          90 -> 0f to 1f
          180 -> -1f to 0f
          270 -> 0f to -1f
          else -> 1f to 0f
        }
      // x' = x cos + y sin, y' = -x sin + y cos
      return identity().also {
        it.values[0] = cos
        it.values[1] = -sin
        it.values[4] = sin
        it.values[5] = cos
      }
    }
  }
}

/** Which camera a flip goes to: the next one facing the other way, else none. */
internal object CameraChoice {
  data class Camera(val id: String, val front: Boolean)

  /** The camera to start with: the front one first, as a video call's is. */
  fun first(cameras: List<Camera>): Camera? = cameras.firstOrNull { it.front } ?: cameras.firstOrNull()

  /**
   * The auto-exposure frame rates to ask for: up to 30 fps, letting the
   * camera go down to 15 in the dark rather than darken the picture; null
   * when it offers no range reaching 30.
   */
  fun fpsRange(ranges: List<Pair<Int, Int>>): Pair<Int, Int>? {
    val thirty = ranges.filter { it.second == 30 }
    return thirty.filter { it.first >= 15 }.minByOrNull { it.first } ?: thirty.maxByOrNull { it.first }
  }

  fun flipped(cameras: List<Camera>, current: String?): Camera? {
    val now = cameras.firstOrNull { it.id == current } ?: return first(cameras)
    return cameras.firstOrNull { it.front != now.front }
  }
}
