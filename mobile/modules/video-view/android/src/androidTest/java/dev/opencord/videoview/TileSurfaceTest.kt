package dev.opencord.videoview

import junit.framework.TestCase

class TileSurfaceTest : TestCase() {
  private val events = ArrayList<String>()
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
    val tile = TileSurface(tiles = registry)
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
    val tile = TileSurface(tiles = registry)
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
    val tile = TileSurface(tiles = registry)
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
    val first = TileSurface(tiles = registry)
    val second = TileSurface(tiles = registry)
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
}
