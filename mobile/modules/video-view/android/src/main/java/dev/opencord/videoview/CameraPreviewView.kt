package dev.opencord.videoview

import android.content.Context
import android.view.SurfaceHolder
import android.view.SurfaceView
import expo.modules.kotlin.AppContext
import expo.modules.kotlin.views.ExpoView

/**
 * This phone's own camera, while it is on (phone P7, Task 9): the camera
 * sender draws into its SurfaceView on the GPU, mirrored for the front
 * camera, filling the view and cropping. It decodes nothing, so it takes
 * nothing from the tiles' decoder budget. One preview at a time: the last
 * one whose surface appeared shows it.
 */
class CameraPreviewView(context: Context, appContext: AppContext) :
  ExpoView(context, appContext),
  SurfaceHolder.Callback {
  private val surfaceView = SurfaceView(context)

  init {
    addView(surfaceView)
    surfaceView.holder.addCallback(this)
  }

  override fun surfaceCreated(holder: SurfaceHolder) {}

  override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
    CameraSenders.attachPreview(holder.surface, width, height)
  }

  // Returns once the sender no longer draws into the surface.
  override fun surfaceDestroyed(holder: SurfaceHolder) {
    CameraSenders.detachPreview(holder.surface)
  }

  override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
    surfaceView.measure(MeasureSpec.makeMeasureSpec(r - l, MeasureSpec.EXACTLY), MeasureSpec.makeMeasureSpec(b - t, MeasureSpec.EXACTLY))
    surfaceView.layout(0, 0, r - l, b - t)
  }
}
