package dev.opencord.videoview

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class DecoderBudgetTest {
  private val events = ArrayList<String>()

  // A tile that records what it was told, and starts or stops as a real one does.
  private inner class Tile(val name: String, private val budget: DecoderBudget) : DecoderBudget.Claimant {
    var decoding = false
    var leaveWhenGranted = false

    fun ask(): Boolean = budget.request(this).also { decoding = it }

    fun go() {
      decoding = false
      budget.leave(this)
    }

    override fun granted() {
      events += "granted $name"
      if (leaveWhenGranted) budget.leave(this) else decoding = true
    }

    override fun paused() {
      events += "paused $name"
      decoding = false
    }
  }

  @Test
  fun the_app_decodes_four_at_most() {
    assertEquals(4, VIDEO_DECODERS_MAX)
  }

  // Phone P7, Task 8. Fails if a fifth tile gets a decoder of its own (the
  // phone's hardware has a few, and more stall them all), or if it isn't
  // given one when another tile goes.
  @Test
  fun a_fifth_tile_waits_for_a_decoder() {
    val budget = DecoderBudget()
    val tiles = (1..5).map { Tile("$it", budget) }
    assertEquals(listOf(true, true, true, true, false), tiles.map { it.ask() })
    assertEquals(4, budget.held)
    assertTrue(budget.isWaiting(tiles[4]))

    tiles[1].go()
    assertEquals(listOf("granted 5"), events)
    assertTrue(tiles[4].decoding)
    assertEquals(4, budget.held)
    assertFalse(budget.isWaiting(tiles[4]))
  }

  // Fails if a freed decoder goes to the tile that asked last, not the one
  // that became visible first.
  @Test
  fun a_freed_decoder_goes_to_the_tile_that_waited_longest() {
    val budget = DecoderBudget(max = 1)
    val first = Tile("first", budget)
    val second = Tile("second", budget)
    val third = Tile("third", budget)
    first.ask()
    second.ask()
    third.ask()
    first.go()
    assertEquals(listOf("granted second"), events)
    second.go()
    assertEquals(listOf("granted second", "granted third"), events)
  }

  // Fails if a tile that went while waiting is still given a decoder, or a
  // tile that can't take one (its surface went meanwhile) keeps it from
  // the next.
  @Test
  fun a_tile_that_went_is_not_given_a_decoder() {
    val budget = DecoderBudget(max = 1)
    val holder = Tile("holder", budget)
    val gone = Tile("gone", budget)
    val refusing = Tile("refusing", budget).apply { leaveWhenGranted = true }
    val last = Tile("last", budget)
    holder.ask()
    gone.ask()
    refusing.ask()
    last.ask()
    gone.go()
    holder.go()
    assertEquals(listOf("granted refusing", "granted last"), events)
    assertTrue(budget.holds(last))
    assertEquals(1, budget.held)
  }

  // Phone P7, Task 8. Fails if a decoder keeps running in the background,
  // if one is handed out there, or if the foreground gives decoders back to
  // other tiles than those that had them.
  @Test
  fun the_background_stops_every_decoder_and_the_foreground_gives_them_back_in_order() {
    val budget = DecoderBudget(max = 2)
    val tiles = (1..3).map { Tile("$it", budget) }
    tiles.forEach { it.ask() }
    budget.setActive(false)
    assertEquals(listOf("paused 1", "paused 2"), events)
    assertEquals(0, budget.held)
    assertTrue(tiles.all { budget.isWaiting(it) })

    // In the background nothing is handed out, even to a new tile.
    val late = Tile("late", budget)
    assertFalse(late.ask())
    budget.setActive(false)
    assertEquals(2, events.size)

    budget.setActive(true)
    assertEquals(listOf("paused 1", "paused 2", "granted 1", "granted 2"), events)
    assertTrue(budget.isWaiting(tiles[2]))
    assertTrue(budget.isWaiting(late))
  }

  // Fails if a tile whose surface went in the background (Android takes
  // surfaces away after pausing) is granted a decoder in the foreground.
  @Test
  fun a_tile_that_went_in_the_background_is_not_resumed() {
    val budget = DecoderBudget(max = 2)
    val kept = Tile("kept", budget)
    val gone = Tile("gone", budget)
    kept.ask()
    gone.ask()
    budget.setActive(false)
    gone.go()
    budget.setActive(true)
    assertEquals(listOf("paused kept", "paused gone", "granted kept"), events)
    assertEquals(1, budget.held)
  }
}
