package dev.opencord.videoview

import expo.modules.kotlin.modules.Module
import expo.modules.kotlin.modules.ModuleDefinition

class VideoViewModule : Module() {
  override fun definition() = ModuleDefinition {
    Name("VideoView")

    // When the module starts, never when the first tile mounts: a track
    // announced before registration has no view id (opencord_video.h).
    OnCreate { Bridge.install() }

    View(VideoTileView::class) {
      Prop("viewId") { view: VideoTileView, viewId: String -> view.setViewId(viewId) }
      Prop("fit") { view: VideoTileView, fit: String -> view.setFit(fit) }
    }
  }
}
