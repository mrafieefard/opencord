package dev.opencord.videoview

import java.nio.ByteBuffer

/**
 * What a tile's decoder reads in an access unit (Annex B): where its SPS and
 * PPS are, and the picture size an SPS gives. Reads with absolute gets, so
 * nothing is allocated for a picture that carries no new SPS.
 */
internal object H264 {
  const val SPS = 7
  const val PPS = 8

  /**
   * The first NAL unit of [type] in `buffer[0, size)`, without its start
   * code, packed as `start shl 32 or end`; -1 when there's none.
   */
  fun find(buffer: ByteBuffer, size: Int, type: Int): Long {
    var at = nextStart(buffer, 0, size)
    while (at >= 0) {
      val payload = at + startLength(buffer, at)
      val next = nextStart(buffer, payload, size)
      if (payload < size && (buffer.get(payload).toInt() and 0x1F) == type) {
        var end = if (next < 0) size else next
        // A four-byte start code's leading zero belongs to it, not to this unit.
        while (end > payload && buffer.get(end - 1).toInt() == 0) end--
        return (payload.toLong() shl 32) or end.toLong()
      }
      at = next
    }
    return -1
  }

  fun start(found: Long): Int = (found ushr 32).toInt()

  fun end(found: Long): Int = (found and 0xFFFFFFFFL).toInt()

  /** True when `buffer[start, end)` holds exactly [bytes]. */
  fun same(buffer: ByteBuffer, start: Int, end: Int, bytes: ByteArray?): Boolean {
    if (bytes == null || bytes.size != end - start) return false
    for (i in bytes.indices) if (buffer.get(start + i) != bytes[i]) return false
    return true
  }

  fun copy(buffer: ByteBuffer, start: Int, end: Int): ByteArray = ByteArray(end - start) { buffer.get(start + it) }

  /** The picture's width and height from an SPS (its NAL header first); null when it can't be read. */
  fun size(sps: ByteArray): Pair<Int, Int>? =
    try {
      readSize(Bits(unescape(sps)))
    } catch (_: IndexOutOfBoundsException) {
      null
    }

  // The next 00 00 01 at or after `from`; a 00 00 00 01 is found at its first zero.
  private fun nextStart(buffer: ByteBuffer, from: Int, size: Int): Int {
    var i = from
    while (i + 2 < size) {
      if (buffer.get(i).toInt() == 0 && buffer.get(i + 1).toInt() == 0) {
        val third = buffer.get(i + 2).toInt()
        if (third == 1) return i
        if (third == 0 && i + 3 < size && buffer.get(i + 3).toInt() == 1) return i
      }
      i++
    }
    return -1
  }

  private fun startLength(buffer: ByteBuffer, at: Int): Int = if (buffer.get(at + 2).toInt() == 1) 3 else 4

  // Drops the emulation prevention bytes (00 00 03 -> 00 00).
  private fun unescape(nal: ByteArray): ByteArray {
    val out = ByteArray(nal.size)
    var n = 0
    var zeros = 0
    for (byte in nal) {
      if (zeros >= 2 && byte.toInt() == 3) {
        zeros = 0
        continue
      }
      zeros = if (byte.toInt() == 0) zeros + 1 else 0
      out[n++] = byte
    }
    return out.copyOf(n)
  }

  private val HIGH_PROFILES = setOf(100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135)

  // H.264 §7.3.2.1.1, up to the frame cropping.
  private fun readSize(bits: Bits): Pair<Int, Int>? {
    bits.skip(8) // the NAL header
    val profile = bits.read(8)
    bits.skip(16) // constraint flags, level
    bits.ue() // seq_parameter_set_id
    var chromaFormat = 1
    var separateColourPlanes = false
    if (profile in HIGH_PROFILES) {
      chromaFormat = bits.ue()
      if (chromaFormat == 3) separateColourPlanes = bits.read(1) == 1
      bits.ue() // bit_depth_luma_minus8
      bits.ue() // bit_depth_chroma_minus8
      bits.skip(1) // qpprime_y_zero_transform_bypass_flag
      if (bits.read(1) == 1) {
        for (i in 0 until if (chromaFormat == 3) 12 else 8) {
          if (bits.read(1) == 1) skipScalingList(bits, if (i < 6) 16 else 64)
        }
      }
    }
    bits.ue() // log2_max_frame_num_minus4
    when (bits.ue()) { // pic_order_cnt_type
      0 -> bits.ue()
      1 -> {
        bits.skip(1)
        bits.se()
        bits.se()
        repeat(bits.ue()) { bits.se() }
      }
    }
    bits.ue() // max_num_ref_frames
    bits.skip(1) // gaps_in_frame_num_value_allowed_flag
    val widthInMbs = bits.ue() + 1
    val heightInMapUnits = bits.ue() + 1
    val frameMbsOnly = bits.read(1)
    if (frameMbsOnly == 0) bits.skip(1) // mb_adaptive_frame_field_flag
    bits.skip(1) // direct_8x8_inference_flag
    var cropX = 0
    var cropY = 0
    if (bits.read(1) == 1) {
      val left = bits.ue()
      val right = bits.ue()
      val top = bits.ue()
      val bottom = bits.ue()
      val arrayType = if (separateColourPlanes) 0 else chromaFormat
      val unitX = if (arrayType == 0 || arrayType == 3) 1 else 2
      val unitY = (if (arrayType == 1) 2 else 1) * (2 - frameMbsOnly)
      cropX = unitX * (left + right)
      cropY = unitY * (top + bottom)
    }
    val width = widthInMbs * 16 - cropX
    val height = (2 - frameMbsOnly) * heightInMapUnits * 16 - cropY
    return if (width > 0 && height > 0) width to height else null
  }

  private fun skipScalingList(bits: Bits, size: Int) {
    var last = 8
    var next = 8
    for (j in 0 until size) {
      if (next != 0) next = (last + bits.se() + 256) % 256
      last = if (next == 0) last else next
    }
  }

  private class Bits(private val bytes: ByteArray) {
    private var at = 0

    fun read(count: Int): Int {
      var value = 0
      repeat(count) {
        val bit = (bytes[at ushr 3].toInt() ushr (7 - (at and 7))) and 1
        value = (value shl 1) or bit
        at++
      }
      return value
    }

    fun skip(count: Int) {
      at += count
    }

    fun ue(): Int {
      var zeros = 0
      while (read(1) == 0) {
        zeros++
        if (zeros > 31) throw IndexOutOfBoundsException("exp-Golomb code too long")
      }
      return (1 shl zeros) - 1 + read(zeros)
    }

    fun se(): Int {
      val code = ue()
      return if (code and 1 == 1) (code + 1) / 2 else -(code / 2)
    }
  }
}

/**
 * The RTP clock (90 kHz, 32 bits, wrapping about every 13 hours) as
 * microseconds that only go on, for MediaCodec's presentation times.
 */
internal class Timestamps {
  private var last = 0
  private var ticks = 0L
  private var started = false

  fun micros(timestamp90k: Int): Long {
    if (started) {
      // The bits' difference as a signed 32-bit number: the wrap is a step forward.
      ticks += timestamp90k - last
    } else {
      started = true
    }
    last = timestamp90k
    return ticks * 100 / 9
  }
}
