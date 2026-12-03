package dev.opencord.videoview

/** At most this many tiles decode at once in the whole app (phone P7, Task 8). */
const val VIDEO_DECODERS_MAX = 4

/**
 * Who decodes. A tile whose surface and view id exist asks for a decoder
 * ([request]); the first [max] get one, the others wait in the order they
 * asked (the order they became visible), and a freed decoder goes to the
 * one that has waited longest ([Claimant.granted]).
 *
 * In the background ([setActive] false) nobody decodes: every holder is
 * told to stop ([Claimant.paused]) and goes back to the head of the queue,
 * in the order it held, ahead of those already waiting. Back in the
 * foreground, decoders are handed out again in that order.
 *
 * Main thread only. No Android in here, so the JVM tests run it.
 */
internal class DecoderBudget(private val max: Int = VIDEO_DECODERS_MAX) {
  /** A tile, as the budget sees it. */
  interface Claimant {
    /** A decoder is yours now: start it (or give it back with [leave]). */
    fun granted()

    /**
     * The app left the foreground: stop your decoder and tell the core.
     * You are still in the queue (don't [leave]) and will be [granted] again.
     */
    fun paused()
  }

  // Insertion-ordered: holders in the order they got a decoder, waiters in
  // the order they asked.
  private val holders = LinkedHashSet<Claimant>()
  private val waiting = LinkedHashSet<Claimant>()

  /** False while the app is in the background. */
  var active = true
    private set

  /** How many decoders are handed out now. */
  val held: Int
    get() = holders.size

  fun holds(claimant: Claimant): Boolean = claimant in holders

  fun isWaiting(claimant: Claimant): Boolean = claimant in waiting

  /**
   * True when [claimant] has a decoder now. Otherwise it waits, and is
   * [Claimant.granted] one when one is free (and the app is in front).
   */
  fun request(claimant: Claimant): Boolean {
    if (claimant in holders) return true
    if (claimant in waiting) return false
    if (active && holders.size < max && waiting.isEmpty()) {
      holders += claimant
      return true
    }
    waiting += claimant
    return false
  }

  /**
   * [claimant] needs no decoder now (its surface or view id went): its
   * decoder goes to the one that waited longest, or its place in the queue
   * is given up. Call it after the decoder has stopped.
   */
  fun leave(claimant: Claimant) {
    waiting.remove(claimant)
    if (holders.remove(claimant)) grantWaiting()
  }

  fun setActive(active: Boolean) {
    if (active == this.active) return
    this.active = active
    if (active) {
      grantWaiting()
      return
    }
    val stopped = holders.toList()
    holders.clear()
    val queue = stopped + waiting
    waiting.clear()
    waiting.addAll(queue)
    for (claimant in stopped) claimant.paused()
  }

  private fun grantWaiting() {
    while (active && holders.size < max) {
      val next = waiting.firstOrNull() ?: return
      waiting.remove(next)
      holders += next
      // It may leave at once (its surface went meanwhile); the loop then
      // goes on to the next.
      next.granted()
    }
  }
}
