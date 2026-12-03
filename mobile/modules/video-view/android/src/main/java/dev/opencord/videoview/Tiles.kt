package dev.opencord.videoview

import android.os.Handler
import android.os.Looper
import android.view.Surface
import java.nio.ByteBuffer
import java.util.concurrent.ConcurrentHashMap

/**
 * The tiles showing a view id now, for the core's callbacks: one tile per
 * id (a second tile of the same track takes it over, as a plugin area's
 * second view does).
 */
internal object Tiles : Bridge.Target {
  private val shown = ConcurrentHashMap<Long, TileSurface>()
  private val main = Handler(Looper.getMainLooper())

  /**
   * The app's decoders, shared by every tile; it stops them all in the
   * background. Main thread only, as tiles are.
   */
  val budget: DecoderBudget by lazy {
    DecoderBudget().also { budget ->
      VideoLifecycle.addListener { active -> budget.setActive(active) }
      budget.setActive(VideoLifecycle.active)
    }
  }

  fun bind(viewId: Long, tile: TileSurface): TileSurface? = shown.put(viewId, tile)

  fun unbind(viewId: Long, tile: TileSurface) {
    shown.remove(viewId, tile)
  }

  override fun releaseView(viewId: Long) {
    val tile = shown[viewId] ?: return
    main.post { tile.released(viewId) }
  }

  override fun obtain(viewId: Long, keyframe: Boolean, size: Int): ByteBuffer? =
    shown[viewId]?.decoder?.obtain(keyframe, size)

  override fun submit(viewId: Long, buffer: ByteBuffer, keyframe: Boolean, timestamp90k: Int, size: Int) {
    shown[viewId]?.decoder?.submit(buffer, keyframe, timestamp90k, size)
  }
}

/**
 * One tile's surface and view id, on the main thread. While both exist the
 * tile asks the [budget] for a decoder; until it has one it is `waiting`
 * ([onWaiting]: React Native shows the avatar over it) and the core hears
 * nothing. When the surface or the id goes, the decoder is stopped
 * **first** (nothing draws into a surface that is going), then the core
 * hears that the view is gone, and only then is the decoder given to the
 * tile that waited longest.
 */
internal class TileSurface(
  private val onVideoSize: (width: Int, height: Int) -> Unit = { _, _ -> },
  private val tiles: TileRegistry = DefaultRegistry,
  private val budget: DecoderBudget = Tiles.budget,
  private val onWaiting: (waiting: Boolean) -> Unit = {},
) : DecoderBudget.Claimant {
  /** Where the bindings are kept; tests keep their own. */
  interface TileRegistry {
    fun bind(viewId: Long, tile: TileSurface): TileSurface?

    fun unbind(viewId: Long, tile: TileSurface)
  }

  private object DefaultRegistry : TileRegistry {
    override fun bind(viewId: Long, tile: TileSurface) = Tiles.bind(viewId, tile)

    override fun unbind(viewId: Long, tile: TileSurface) = Tiles.unbind(viewId, tile)
  }

  private var viewId = 0L
  private var surface: Surface? = null

  // In the budget: holding a decoder or waiting for one.
  private var asked = false

  /** What [onWaiting] last said. */
  var waiting = false
    private set

  /** Read by the core's threads (through [Tiles]). */
  @Volatile var decoder: TileDecoder? = null
    private set

  fun setViewId(id: Long) {
    if (id == viewId) return
    stop(tellCore = true)
    viewId = id
    start()
  }

  fun surfaceCreated(surface: Surface) {
    this.surface = surface
    start()
  }

  fun surfaceDestroyed() {
    stop(tellCore = true)
    surface = null
  }

  /** The core released the view (its track went) while this tile shows it. */
  fun released(id: Long) {
    if (id != viewId) return
    stop(tellCore = false)
    // Ids aren't used again: a new surface (back from the background) mustn't revive it.
    viewId = 0
  }

  /** Another tile took the view over: stop without telling the core. */
  private fun takenOver() {
    stop(tellCore = false)
  }

  override fun granted() {
    if (!canDecode()) {
      asked = false
      budget.leave(this)
      return
    }
    begin()
  }

  // The app left the foreground: the decoder stops and the core stops
  // sending pictures to the view; the tile stays in the queue and asks
  // the core for a keyframe (viewReady) when it is granted again.
  override fun paused() {
    end(tellCore = true)
    setWaiting(true)
  }

  private fun canDecode(): Boolean = viewId > 0 && surface?.isValid == true

  private fun start() {
    if (asked || decoder != null || !canDecode()) return
    asked = true
    if (budget.request(this)) begin() else setWaiting(true)
  }

  private fun begin() {
    val surface = surface ?: return
    val id = viewId
    val decoder = TileDecoder(surface, "video-tile-$id", { Bridge.native.requestKeyframe(id) }, onVideoSize)
    this.decoder = decoder
    setWaiting(false)
    tiles.bind(id, this)?.takeIf { it !== this }?.takenOver()
    // The core asks the track for a keyframe for a view that is ready.
    Bridge.native.viewReady(id)
  }

  /** Stops the decoder, first, then tells the core; the budget isn't touched. */
  private fun end(tellCore: Boolean) {
    val decoder = decoder ?: return
    val id = viewId
    this.decoder = null
    tiles.unbind(id, this)
    decoder.stop()
    if (tellCore) Bridge.native.viewGone(id)
  }

  private fun stop(tellCore: Boolean) {
    end(tellCore)
    setWaiting(false)
    if (asked) {
      asked = false
      // Last: the freed decoder may start another tile at once.
      budget.leave(this)
    }
  }

  private fun setWaiting(waiting: Boolean) {
    if (waiting == this.waiting) return
    this.waiting = waiting
    onWaiting(waiting)
  }
}
