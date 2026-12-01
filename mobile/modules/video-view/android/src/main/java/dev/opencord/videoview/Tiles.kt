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
 * One tile's surface and view id, on the main thread. A decoder runs while
 * both exist. When either goes, the decoder is stopped **first** (nothing
 * draws into a surface that is going), and only then the core hears that
 * the view is gone.
 */
internal class TileSurface(
  private val onVideoSize: (width: Int, height: Int) -> Unit = { _, _ -> },
  private val tiles: TileRegistry = DefaultRegistry,
) {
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

  private fun start() {
    val surface = surface ?: return
    if (viewId <= 0 || decoder != null || !surface.isValid) return
    val id = viewId
    val decoder = TileDecoder(surface, "video-tile-$id", { Bridge.native.requestKeyframe(id) }, onVideoSize)
    this.decoder = decoder
    tiles.bind(id, this)?.takeIf { it !== this }?.takenOver()
    Bridge.native.viewReady(id)
  }

  private fun stop(tellCore: Boolean) {
    val decoder = decoder ?: return
    val id = viewId
    this.decoder = null
    tiles.unbind(id, this)
    decoder.stop()
    if (tellCore) Bridge.native.viewGone(id)
  }
}
