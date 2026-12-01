package dev.opencord.videoview

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.nio.ByteBuffer

class H264Test {
  private fun hex(text: String) = ByteArray(text.length / 2) { text.substring(it * 2, it * 2 + 2).toInt(16).toByte() }

  // SPSs from x264 (ffmpeg's testsrc, one picture each).
  private val baseline320x180 = hex("6742c00dd901419f9f0110000003001000000303c0f142a480")
  private val high1920x1080 = hex("67640028acd940780227e5c044000003000400000300f03c60c658")
  private val main640x360 = hex("674d401eeca05017fcb80880000003008000001e078b16cb")
  private val high444p1280x720 = hex("67f4001f919b280a00b76022000003000200000300781e30632c")

  // Fails if cropping (1088 -> 1080, 368 -> 360, 192 -> 180), the high
  // profiles' chroma fields or the emulation prevention bytes are misread:
  // the codec would be configured for the wrong size.
  @Test
  fun an_sps_gives_the_pictures_size() {
    assertEquals(320 to 180, H264.size(baseline320x180))
    assertEquals(1920 to 1080, H264.size(high1920x1080))
    assertEquals(640 to 360, H264.size(main640x360))
    assertEquals(1280 to 720, H264.size(high444p1280x720))
  }

  @Test
  fun a_cut_sps_has_no_size() {
    assertNull(H264.size(high1920x1080.copyOf(5)))
  }

  // Fails if a start code's length or a unit's end is wrong: the SPS
  // compared for a size change would then never match itself.
  @Test
  fun the_sps_and_pps_are_found_in_an_access_unit() {
    val pps = hex("68ebe3cb22c0")
    val slice = hex("6588840021ff")
    val unit = byteArrayOf(0, 0, 0, 1) + main640x360 + byteArrayOf(0, 0, 1) + pps + byteArrayOf(0, 0, 0, 1) + slice
    val buffer = ByteBuffer.allocateDirect(unit.size + 16).put(unit)

    val sps = H264.find(buffer, unit.size, H264.SPS)
    assertEquals(4, H264.start(sps))
    assertTrue(H264.same(buffer, H264.start(sps), H264.end(sps), main640x360))
    val foundPps = H264.find(buffer, unit.size, H264.PPS)
    assertTrue(H264.same(buffer, H264.start(foundPps), H264.end(foundPps), pps))
    assertFalse(H264.same(buffer, H264.start(sps), H264.end(sps), baseline320x180))
    // Only the bytes given count, not what the buffer holds after them.
    assertEquals(-1L, H264.find(buffer, 4 + main640x360.size, H264.PPS))
  }

  @Test
  fun a_picture_without_an_sps_has_none() {
    val unit = byteArrayOf(0, 0, 0, 1) + hex("4188840021ff")
    assertEquals(-1L, H264.find(ByteBuffer.wrap(unit), unit.size, H264.SPS))
  }
}
