package dev.opencord.videoview

import android.content.Context
import android.view.SurfaceHolder
import android.view.SurfaceView
import expo.modules.kotlin.AppContext
import expo.modules.kotlin.viewevent.EventDispatcher
import expo.modules.kotlin.views.ExpoView

/**
 * One track's video tile: the phone's decoder draws into its SurfaceView,
 * never through Kotlin, React Native or the core. `cover` fills the tile and
 * crops (the codec's scaling); `contain` sizes the surface to the picture's
 * shape inside the tile.
 *
 * Only [VIDEO_DECODERS_MAX] tiles decode at once (DecoderBudget); a tile
 * without a decoder sends `onWaiting` and React Native draws the avatar
 * over it until it gets one.
 */
class VideoTileView(context: Context, appContext: AppContext) :
  ExpoView(context, appContext),
  SurfaceHolder.Callback {
  private val surfaceView = SurfaceView(context)
  private val onWaiting by EventDispatcher<Map<String, Any>>()
  private val tile =
    TileSurface(
      onVideoSize = { width, height -> post { videoSized(width, height) } },
      onWaiting = { waiting -> onWaiting(mapOf("waiting" to waiting)) },
    )
  private var contain = false
  private var videoWidth = 0
  private var videoHeight = 0

  init {
    addView(surfaceView)
    surfaceView.holder.addCallback(this)
  }

  /** The decimal view id from the core's VideoTrackAdded; empty or not a number shows nothing. */
  fun setViewId(id: String) {
    tile.setViewId(id.toLongOrNull()?.takeIf { it > 0 } ?: 0L)
  }

  fun setFit(fit: String) {
    val contain = fit == "contain"
    if (contain == this.contain) return
    this.contain = contain
    layoutSurface()
  }

  override fun surfaceCreated(holder: SurfaceHolder) {
    tile.surfaceCreated(holder.surface)
  }

  override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {}

  // Called on the main thread before the surface is released: the decoder
  // stops here, first, and the core hears the view is gone after.
  override fun surfaceDestroyed(holder: SurfaceHolder) {
    tile.surfaceDestroyed()
  }

  override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
    layoutSurface()
  }

  private fun videoSized(width: Int, height: Int) {
    if (width == videoWidth && height == videoHeight) return
    videoWidth = width
    videoHeight = height
    layoutSurface()
  }

  // React Native lays out this view, not its child: the surface is placed here.
  private fun layoutSurface() {
    val width = this.width
    val height = this.height
    if (width <= 0 || height <= 0) return
    var childWidth = width
    var childHeight = height
    if (contain && videoWidth > 0 && videoHeight > 0) {
      if (width.toLong() * videoHeight > height.toLong() * videoWidth) {
        childWidth = (height.toLong() * videoWidth / videoHeight).toInt()
      } else {
        childHeight = (width.toLong() * videoHeight / videoWidth).toInt()
      }
    }
    val left = (width - childWidth) / 2
    val top = (height - childHeight) / 2
    surfaceView.measure(
      MeasureSpec.makeMeasureSpec(childWidth, MeasureSpec.EXACTLY),
      MeasureSpec.makeMeasureSpec(childHeight, MeasureSpec.EXACTLY),
    )
    surfaceView.layout(left, top, left + childWidth, top + childHeight)
  }
}
