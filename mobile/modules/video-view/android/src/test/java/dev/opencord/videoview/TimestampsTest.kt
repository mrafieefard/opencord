package dev.opencord.videoview

import org.junit.Assert.assertEquals
import org.junit.Test

class TimestampsTest {
  // Fails if 90 kHz ticks aren't turned into microseconds (3000 ticks are
  // 33 333 µs), or if the 32-bit clock's wrap sends time backwards: the
  // codec would then hold or reorder pictures.
  @Test
  fun the_rtp_clock_becomes_microseconds_across_its_wrap() {
    val timestamps = Timestamps()
    val first = 0xFFFF_F000.toInt() // 4096 ticks before the wrap
    assertEquals(0L, timestamps.micros(first))
    assertEquals(33_333L, timestamps.micros(first + 3000))
    assertEquals(66_666L, timestamps.micros(first + 6000)) // past the wrap
    assertEquals(1_000_000L, timestamps.micros(first + 90_000))
  }

  @Test
  fun a_late_picture_is_earlier_not_far_ahead() {
    val timestamps = Timestamps()
    timestamps.micros(9000)
    assertEquals(-33_333L, timestamps.micros(6000))
  }
}
