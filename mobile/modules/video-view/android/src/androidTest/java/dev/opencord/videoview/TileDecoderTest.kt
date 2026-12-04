package dev.opencord.videoview

import junit.framework.TestCase
import java.util.concurrent.atomic.AtomicInteger

// JUnit 3 on the platform's runner: test methods start with `test`.
class TileDecoderTest : TestCase() {
  // Fails if a keyframe with a new SPS doesn't reconfigure the codec (the
  // picture would stay the old size or the codec would fail), or if the
  // decoder draws nothing at all.
  fun test_a_size_change_reconfigures() {
    val output = Streams.Output()
    val surface = output.surface
    val asked = AtomicInteger()
    val decoder = TileDecoder(surface, "test-tile", { asked.incrementAndGet() })
    try {
      val small = Streams.encode(320, 240, 15)
      Streams.feed(decoder, small)
      assertTrue("320x240 drawn: ${small.size} units, ${decoder.rendered} drawn, ${decoder.videoWidth} wide", Streams.waitFor { decoder.rendered >= 10 && decoder.videoWidth == 320 })
      assertEquals(240, decoder.videoHeight)
      assertEquals(1, decoder.configurations)

      val before = decoder.rendered
      Streams.feed(decoder, Streams.encode(640, 480, 15, firstTimestamp90k = 90_000))
      assertTrue("640x480 drawn: ${decoder.rendered} drawn, ${decoder.videoWidth} wide", Streams.waitFor { decoder.videoWidth == 640 && decoder.rendered >= before + 10 })
      assertEquals(480, decoder.videoHeight)
      assertEquals(2, decoder.configurations)

      // The same SPS again keeps the codec.
      Streams.feed(decoder, Streams.encode(640, 480, 5, firstTimestamp90k = 180_000))
      Thread.sleep(300)
      assertEquals(2, decoder.configurations)
      assertEquals(0, asked.get())
    } finally {
      decoder.stop()
      output.close()
    }
  }

  // Fails if pictures before the first keyframe reach the codec, if the
  // keyframe is asked for more than once a second while waiting (or never
  // again, when a request was lost), or if a keyframe isn't taken when it
  // comes.
  fun test_until_a_keyframe_pictures_are_dropped_and_one_keyframe_is_asked_for() {
    val output = Streams.Output()
    val surface = output.surface
    val asked = AtomicInteger()
    val decoder = TileDecoder(surface, "test-tile", { asked.incrementAndGet() })
    try {
      assertNull(decoder.obtain(false, 100))
      assertNull(decoder.obtain(false, 100))
      assertEquals(1, asked.get())
      // The request may have been lost: still waiting a second later, it asks again.
      Thread.sleep(TileDecoder.ASK_AGAIN_NS / 1_000_000 + 100)
      assertNull(decoder.obtain(false, 100))
      assertEquals(2, asked.get())
      val units = Streams.encode(320, 240, 3)
      assertTrue(units.first().keyframe)
      Streams.feed(decoder, units)
      assertTrue(Streams.waitFor { decoder.rendered >= 2 })
      assertEquals(2, asked.get())
    } finally {
      decoder.stop()
      output.close()
    }
  }

  // Fails if the pool grows without bound, or if running out of it doesn't
  // drop pictures until a keyframe and ask for one, once.
  fun test_a_full_pool_drops_to_the_next_keyframe() {
    val output = Streams.Output()
    val surface = output.surface
    val asked = AtomicInteger()
    val decoder = TileDecoder(surface, "test-tile", { asked.incrementAndGet() })
    try {
      // Lent and never handed back (a codec that takes nothing): the pool runs out.
      repeat(TileDecoder.POOL) { assertNotNull(decoder.obtain(true, 100)) }
      assertNull("no buffer is left", decoder.obtain(true, 100))
      assertEquals(1, asked.get())
      assertNull("still waiting for a keyframe", decoder.obtain(false, 100))
      assertEquals(1, asked.get())
    } finally {
      decoder.stop()
      output.close()
    }
  }

  // Fails if stop returns before the codec is released (the surface could
  // then be drawn into after its view went), or if a stopped decoder takes
  // more pictures.
  fun test_stop_releases_the_codec_before_it_returns() {
    val output = Streams.Output()
    val surface = output.surface
    val decoder = TileDecoder(surface, "test-tile", {})
    try {
      Streams.feed(decoder, Streams.encode(320, 240, 10))
      assertTrue(Streams.waitFor { decoder.rendered >= 1 })
      decoder.stop()
      assertTrue(decoder.released)
      assertNull(decoder.obtain(true, 100))
    } finally {
      output.close()
    }
  }

  // Fails if an access unit larger than the codec's input keeps the input
  // it was given: each overflow loses one, and once they are all gone the
  // tile never draws again, whatever keyframes come.
  fun test_overflowing_access_units_give_their_inputs_back() {
    val output = Streams.Output()
    val decoder = TileDecoder(output.surface, "test-tile", { })
    try {
      val units = Streams.encode(320, 240, 2)
      val keyframe = units[0]
      // Trailing zero bytes are allowed after a NAL unit in Annex B: the
      // same picture, too large for the codec's input (the emulator's decoder gives 6 MB inputs).
      val padded = units[1].bytes + ByteArray(7_000_000)
      Streams.feed(decoder, listOf(keyframe))
      assertTrue(Streams.waitFor { decoder.rendered >= 1 })
      // More overflows than the codec has inputs, each after a keyframe.
      for (round in 1..16) {
        Streams.feed(
          decoder,
          listOf(
            AccessUnit(keyframe.bytes, true, round * 6_000),
            AccessUnit(padded, false, round * 6_000 + 3_000),
          ),
        )
      }
      val before = decoder.rendered
      Streams.feed(decoder, Streams.encode(320, 240, 10, firstTimestamp90k = 400_000))
      assertTrue("still draws after the overflows: ${decoder.rendered} drawn, $before before", Streams.waitFor { decoder.rendered >= before + 5 })
    } finally {
      decoder.stop()
      output.close()
    }
  }
}
