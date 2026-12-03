package dev.opencord.videoview

import junit.framework.TestCase

class TileSurfaceTest : TestCase() {
  private val events = ArrayList<String>()
  private val budget = DecoderBudget()
  private var watched: TileSurface? = null
  private val bound = HashMap<Long, TileSurface>()

  private val registry = object : TileSurface.TileRegistry {
    override fun bind(viewId: Long, tile: TileSurface): TileSurface? = bound.put(viewId, tile)

    override fun unbind(viewId: Long, tile: TileSurface) {
      if (bound[viewId] === tile) bound.remove(viewId)
    }
  }

  // Records each call to the core with whether the watched tile's decoder
  // had released its codec by then.
  private val recorder = object : Bridge.Native {
    private var lastDecoder: TileDecoder? = null

    override fun viewReady(viewId: Long) {
      lastDecoder = watched?.decoder
      events += "ready $viewId"
    }

    override fun viewGone(viewId: Long) {
      events += "gone $viewId, decoder released: ${lastDecoder?.released}"
    }

    override fun requestKeyframe(viewId: Long) {
      events += "keyframe $viewId"
    }
  }

  private lateinit var previous: Bridge.Native

  override fun setUp() {
    previous = Bridge.native
    Bridge.native = recorder
  }

  override fun tearDown() {
    Bridge.native = previous
  }

  // Review focus 1. Fails if the core hears the view is gone before its
  // decoder stopped (pictures could still be drawn into a dead surface),
  // or if the tile stays bound, so the core's pictures would still reach it.
  fun test_a_released_surface_stops_its_decoder_first() {
    val output = Streams.Output()
    val surface = output.surface
    val tile = TileSurface(tiles = registry, budget = budget)
    watched = tile
    try {
      tile.setViewId(5)
      assertEquals("no surface yet: nothing", emptyList<String>(), events)
      tile.surfaceCreated(surface)
      assertEquals(listOf("ready 5"), events)
      val decoder = tile.decoder!!
      Streams.feed(decoder, Streams.encode(320, 240, 10))
      assertTrue("decoding when the surface goes", Streams.waitFor { decoder.rendered >= 1 })

      tile.surfaceDestroyed()
      assertEquals(listOf("ready 5", "gone 5, decoder released: true"), events)
      assertNull(tile.decoder)
      assertNull(bound[5])
      assertNull(decoder.obtain(true, 100))
    } finally {
      output.close()
    }
  }

  // Fails if a new view id keeps the old one's decoder, or the core isn't
  // told that the old one is gone and the new one ready.
  fun test_a_new_view_id_is_gone_then_ready() {
    val output = Streams.Output()
    val surface = output.surface
    val tile = TileSurface(tiles = registry, budget = budget)
    watched = tile
    try {
      tile.surfaceCreated(surface)
      tile.setViewId(5)
      tile.setViewId(6)
      assertEquals(listOf("ready 5", "gone 5, decoder released: true", "ready 6"), events)
      assertSame(tile, bound[6])
      assertNull(bound[5])
      tile.surfaceDestroyed()
    } finally {
      output.close()
    }
  }

  // Fails if a track the core released keeps its decoder, if the core is
  // told about a view it released itself, or if a later surface revives it.
  fun test_a_released_view_stops_without_telling_the_core() {
    val output = Streams.Output()
    val surface = output.surface
    val tile = TileSurface(tiles = registry, budget = budget)
    watched = tile
    try {
      tile.surfaceCreated(surface)
      tile.setViewId(5)
      val decoder = tile.decoder!!
      tile.released(5)
      assertTrue(decoder.released)
      assertNull(tile.decoder)
      assertEquals(listOf("ready 5"), events)
      tile.surfaceDestroyed()
      assertEquals(listOf("ready 5"), events)
      // A new surface (back from the background) doesn't revive a released id.
      tile.surfaceCreated(surface)
      assertNull(tile.decoder)
      assertEquals(listOf("ready 5"), events)
    } finally {
      output.close()
    }
  }

  // Fails if two tiles of one track both decode, or the first tile's going
  // tells the core the view is gone while the second still shows it.
  fun test_a_second_tile_takes_the_view_over() {
    val output1 = Streams.Output()
    val surface1 = output1.surface
    val output2 = Streams.Output()
    val surface2 = output2.surface
    val first = TileSurface(tiles = registry, budget = budget)
    val second = TileSurface(tiles = registry, budget = budget)
    try {
      first.surfaceCreated(surface1)
      first.setViewId(5)
      val firstDecoder = first.decoder!!
      second.surfaceCreated(surface2)
      second.setViewId(5)
      assertTrue(firstDecoder.released)
      assertSame(second, bound[5])
      first.surfaceDestroyed()
      assertEquals(listOf("ready 5", "ready 5"), events)
      second.surfaceDestroyed()
      assertEquals(3, events.size)
      assertTrue(events[2].startsWith("gone 5"))
    } finally {
      output1.close()
      output2.close()
    }
  }

  // Phone P7, Task 8. Fails if a fifth tile starts a decoder of its own, if
  // it doesn't say it is waiting (React Native then shows a blank tile
  // instead of the avatar), if the core is told it is ready before it
  // decodes, or if it isn't given the decoder another tile frees, after
  // that tile's decoder stopped and the core heard it went.
  fun test_a_fifth_tile_waits_for_a_decoder() {
    val outputs = (1..5).map { Streams.Output() }
    val said = HashMap<Long, MutableList<Boolean>>()
    val tiles =
      (1L..5L).map { id ->
        TileSurface(tiles = registry, budget = budget, onWaiting = { said.getOrPut(id) { ArrayList() } += it })
      }
    try {
      watched = tiles[0]
      tiles.forEachIndexed { index, tile ->
        tile.setViewId(index + 1L)
        tile.surfaceCreated(outputs[index].surface)
      }
      assertEquals(listOf("ready 1", "ready 2", "ready 3", "ready 4"), events)
      assertEquals(4, tiles.count { it.decoder != null })
      assertNull(tiles[4].decoder)
      assertTrue(tiles[4].waiting)
      assertEquals(mapOf(5L to listOf(true)), said)

      tiles[0].surfaceDestroyed()
      assertEquals(listOf("ready 1", "ready 2", "ready 3", "ready 4", "gone 1, decoder released: true", "ready 5"), events)
      assertNotNull(tiles[4].decoder)
      assertFalse(tiles[4].waiting)
      assertEquals(listOf(true, false), said[5L])
      assertEquals(4, budget.held)
      tiles.forEach { it.surfaceDestroyed() }
      assertEquals(0, budget.held)
    } finally {
      outputs.forEach { it.close() }
    }
  }

  // Phone P7, Task 8. Fails if a decoder keeps running in the background
  // (the system takes hardware codecs away there), if the core keeps
  // sending pictures to a view whose decoder stopped, or if, back in the
  // foreground, a tile doesn't decode again and the core isn't told the
  // view is ready (the core asks its track for a keyframe then:
  // video_bridge.rs view_ready -> keyframe_needed).
  fun test_the_background_stops_decoders_and_the_foreground_asks_for_keyframes() {
    val output = Streams.Output()
    val tile = TileSurface(tiles = registry, budget = budget)
    watched = tile
    try {
      tile.setViewId(5)
      tile.surfaceCreated(output.surface)
      val before = tile.decoder!!
      Streams.feed(before, Streams.encode(320, 240, 10))
      assertTrue("decoding before the background", Streams.waitFor { before.rendered >= 1 })

      budget.setActive(false)
      assertTrue(before.released)
      assertNull(tile.decoder)
      assertNull(bound[5])
      assertEquals(listOf("ready 5", "gone 5, decoder released: true"), events)

      budget.setActive(true)
      assertEquals(listOf("ready 5", "gone 5, decoder released: true", "ready 5"), events)
      val after = tile.decoder!!
      assertSame(tile, bound[5])
      Streams.feed(after, Streams.encode(320, 240, 10))
      assertTrue("decoding again in the foreground", Streams.waitFor { after.rendered >= 1 })
      tile.surfaceDestroyed()
      assertEquals(0, budget.held)
    } finally {
      output.close()
    }
  }
}
