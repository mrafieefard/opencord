package dev.opencord.videoview

import android.graphics.ImageFormat
import android.hardware.HardwareBuffer
import android.media.ImageReader
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.os.Handler
import android.os.HandlerThread
import android.view.Surface

/** One encoded picture in Annex B; a keyframe carries its SPS and PPS first. */
internal class AccessUnit(val bytes: ByteArray, val keyframe: Boolean, val timestamp90k: Int)

/** Test streams from the phone's own AVC encoder (the emulator's is software), and surfaces to draw into. */
internal object Streams {
  fun encode(width: Int, height: Int, pictures: Int, firstTimestamp90k: Int = 0): List<AccessUnit> {
    val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height).apply {
      setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Flexible)
      setInteger(MediaFormat.KEY_BIT_RATE, 500_000)
      setInteger(MediaFormat.KEY_FRAME_RATE, 30)
      setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
    }
    val encoder = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
    encoder.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
    encoder.start()
    val units = ArrayList<AccessUnit>()
    var config = ByteArray(0)
    var queued = 0
    var done = false
    val info = MediaCodec.BufferInfo()
    try {
      while (!done) {
        if (queued <= pictures) {
          val index = encoder.dequeueInputBuffer(10_000)
          if (index >= 0) {
            if (queued == pictures) {
              encoder.queueInputBuffer(index, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
            } else {
              val image = encoder.getInputImage(index)!!
              // A moving gradient, so pictures differ.
              for ((plane, p) in image.planes.withIndex()) {
                val buffer = p.buffer
                val w = if (plane == 0) width else width / 2
                val h = if (plane == 0) height else height / 2
                for (y in 0 until h) for (x in 0 until w) {
                  buffer.put(y * p.rowStride + x * p.pixelStride, ((x + y + queued * 4) and 0xFF).toByte())
                }
              }
              encoder.queueInputBuffer(index, 0, width * height * 3 / 2, queued * 33_333L, 0)
            }
            queued++
          }
        }
        val out = encoder.dequeueOutputBuffer(info, 10_000)
        if (out < 0) continue
        val buffer = encoder.getOutputBuffer(out)!!
        val bytes = ByteArray(info.size)
        buffer.position(info.offset)
        buffer.get(bytes)
        when {
          info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0 -> config = bytes
          info.size > 0 -> {
            val keyframe = info.flags and MediaCodec.BUFFER_FLAG_KEY_FRAME != 0
            val timestamp = firstTimestamp90k + (info.presentationTimeUs * 9 / 100).toInt()
            units += AccessUnit(if (keyframe) config + bytes else bytes, keyframe, timestamp)
          }
        }
        encoder.releaseOutputBuffer(out, false)
        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) done = true
      }
    } finally {
      encoder.stop()
      encoder.release()
    }
    return units
  }

  /**
   * A surface whose pictures are taken and dropped as they come, as the
   * screen takes a tile's: a surface nobody reads stops the decoder after a
   * few pictures. Opaque (PRIVATE) pictures may change size with the stream.
   */
  class Output : AutoCloseable {
    private val thread = HandlerThread("test-output").apply { start() }
    private val reader = ImageReader.newInstance(640, 480, ImageFormat.PRIVATE, 4, HardwareBuffer.USAGE_GPU_SAMPLED_IMAGE)
    val surface: Surface = reader.surface

    init {
      reader.setOnImageAvailableListener({ it.acquireLatestImage()?.close() }, Handler(thread.looper))
    }

    override fun close() {
      reader.close()
      thread.quitSafely()
    }
  }

  /** At about the pace pictures arrive in a call, so the pool isn't the limit. */
  fun feed(decoder: TileDecoder, units: List<AccessUnit>) {
    for (unit in units) {
      val buffer = decoder.obtain(unit.keyframe, unit.bytes.size)
      if (buffer != null) {
        buffer.put(unit.bytes)
        decoder.submit(buffer, unit.keyframe, unit.timestamp90k, unit.bytes.size)
      }
      Thread.sleep(20)
    }
  }

  fun waitFor(timeoutMs: Long = 5000, condition: () -> Boolean): Boolean {
    val end = System.currentTimeMillis() + timeoutMs
    while (System.currentTimeMillis() < end) {
      if (condition()) return true
      Thread.sleep(20)
    }
    return condition()
  }
}
