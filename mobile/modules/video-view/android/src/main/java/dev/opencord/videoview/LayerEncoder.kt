package dev.opencord.videoview

import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.os.Bundle
import android.os.Handler
import android.util.Log
import android.view.Surface
import java.nio.ByteBuffer

/**
 * One layer's H.264 encoder (phone P7, Task 9): the phone's own AVC encoder
 * fed through its input surface, so no picture passes through Kotlin.
 * Baseline, constant bitrate where the encoder has it, a keyframe only at
 * the start and on request (the desktop's encoder makes one an hour by
 * itself), and SPS and PPS before every keyframe.
 *
 * Made, told and stopped on the sender's thread; its pictures come out on
 * [outputs]' thread and go to [sink] as they are, with the parameter sets
 * beside a keyframe that lacks them (the shim puts them before it).
 */
internal class LayerEncoder(
  val layer: Int,
  val width: Int,
  val height: Int,
  val fps: Int,
  bitrate: Int,
  outputs: Handler,
  private val sink: Sink,
) {
  fun interface Sink {
    /** One encoded picture; [config] (SPS and PPS) goes before it when not null. */
    fun encoded(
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

    /** The encoder failed; nothing more comes from it. */
    fun failed(layer: Int) {}
  }

  private val codec: MediaCodec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
  val surface: Surface
  val pacer = FramePacer(fps)

  /** True when the encoder has constant bitrate; else variable (a ruling: the emulator's software encoder). */
  val constantBitrate: Boolean

  // The output thread's: the latest SPS and PPS.
  private var config: ByteArray? = null

  // `stopped` and pushing a picture are under this lock, so no picture
  // reaches the sink once stop() has returned.
  private val lock = Any()
  private var stopped = false

  /** How many pictures had reached the sink when the last keyframe was asked for (for the tests), or -1. */
  @Volatile var keyframeAskedAfter = -1
    private set

  /** Pictures given to the sink, and how many were keyframes (for the tests and the logs). */
  @Volatile var pictures = 0
    private set

  @Volatile var keyframes = 0
    private set

  init {
    val capabilities = codec.codecInfo.getCapabilitiesForType(MediaFormat.MIMETYPE_VIDEO_AVC)
    constantBitrate =
      capabilities.encoderCapabilities?.isBitrateModeSupported(MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_CBR) == true
    val format =
      MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height).apply {
        setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
        setInteger(MediaFormat.KEY_BIT_RATE, bitrate)
        setInteger(
          MediaFormat.KEY_BITRATE_MODE,
          if (constantBitrate) {
            MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_CBR
          } else {
            MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_VBR
          },
        )
        setInteger(MediaFormat.KEY_FRAME_RATE, fps)
        // An hour, as the desktop's: keyframes come at the start and when
        // the transport asks.
        setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 3600)
        setInteger(MediaFormat.KEY_PROFILE, MediaCodecInfo.CodecProfileLevel.AVCProfileBaseline)
        setInteger(MediaFormat.KEY_PRIORITY, 0) // real time
        // No KEY_PREPEND_HEADER_TO_SYNC_FRAMES: c2.android.avc.encoder
        // refuses the whole configuration with it (BAD_VALUE); the SPS and
        // PPS are put before each keyframe here instead.
      }
    codec.setCallback(
      object : MediaCodec.Callback() {
        override fun onInputBufferAvailable(codec: MediaCodec, index: Int) {}

        override fun onOutputBufferAvailable(codec: MediaCodec, index: Int, info: MediaCodec.BufferInfo) {
          output(codec, index, info)
        }

        override fun onError(codec: MediaCodec, error: MediaCodec.CodecException) {
          Log.w(TAG, "layer $layer's encoder failed: ${error.diagnosticInfo}")
          val wasStopped = synchronized(lock) { stopped.also { stopped = true } }
          if (!wasStopped) sink.failed(layer)
        }

        override fun onOutputFormatChanged(codec: MediaCodec, format: MediaFormat) {}
      },
      outputs,
    )
    try {
      codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
      surface = codec.createInputSurface()
      codec.start()
    } catch (error: RuntimeException) {
      codec.release()
      throw error
    }
    Log.i(TAG, "layer $layer encodes ${width}x$height at $fps fps, $bitrate bps (${codec.name}, cbr $constantBitrate)")
  }

  fun setBitrate(bitrate: Int) {
    if (synchronized(lock) { stopped }) return
    try {
      codec.setParameters(Bundle().apply { putInt(MediaCodec.PARAMETER_KEY_VIDEO_BITRATE, bitrate) })
    } catch (error: IllegalStateException) {
      Log.w(TAG, "layer $layer's bitrate could not change")
    }
  }

  /**
   * The next picture the encoder starts on is a keyframe. The request goes
   * to the codec at once: it applies to the next picture the codec takes,
   * which may be one drawn already and waiting in it (so waiting for the
   * next draw would only add a picture's delay).
   */
  fun requestKeyframe() {
    synchronized(lock) {
      if (stopped) return
      keyframeAskedAfter = pictures
    }
    try {
      codec.setParameters(Bundle().apply { putInt(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0) })
    } catch (error: IllegalStateException) {
      Log.w(TAG, "layer $layer could not ask for a keyframe")
    }
  }

  private fun output(codec: MediaCodec, index: Int, info: MediaCodec.BufferInfo) {
    try {
      val buffer = codec.getOutputBuffer(index)
      if (buffer != null && info.size > 0) {
        if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) {
          config = ByteArray(info.size).also {
            buffer.position(info.offset)
            buffer.get(it)
          }
        } else {
          val keyframe = info.flags and MediaCodec.BUFFER_FLAG_KEY_FRAME != 0
          val first = ParameterSets.firstNalType({ buffer.get(it) }, info.offset, info.size)
          val before = if (ParameterSets.needed(keyframe, first)) config else null
          synchronized(lock) {
            if (!stopped) {
              sink.encoded(layer, keyframe, width, height, info.presentationTimeUs * 1000, before, buffer, info.offset, info.size)
              pictures++
              if (keyframe) keyframes++
            }
          }
        }
      }
      codec.releaseOutputBuffer(index, false)
    } catch (error: IllegalStateException) {
      // Stopped while this picture was on its way out.
    }
  }

  /**
   * Stops and releases the codec; no picture reaches the sink after it
   * returns. The GL surface drawing into [surface] must be gone first.
   */
  fun stop() {
    synchronized(lock) { stopped = true }
    try {
      codec.stop()
    } catch (error: IllegalStateException) {
      // Failed already.
    }
    codec.release()
    surface.release()
    released = true
  }

  @Volatile var released = false
    private set

  private companion object {
    const val TAG = "OpencordCamera"
  }
}
