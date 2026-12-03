package dev.opencord.videoview

import expo.modules.kotlin.modules.Module
import expo.modules.kotlin.modules.ModuleDefinition

class VideoViewModule : Module() {
  override fun definition() = ModuleDefinition {
    Name("VideoView")

    // When the module starts, never when the first tile mounts: a track
    // announced before registration has no view id (opencord_video.h).
    OnCreate { Bridge.install() }

    // The background takes decoders (and the camera) away: VideoLifecycle
    // stops them as the activity pauses, before its surfaces go, and
    // starts them again as it resumes. JavaScript's AppState says the same
    // through setActive; whichever comes first counts.
    OnActivityEntersBackground { VideoLifecycle.post(false) }
    OnActivityEntersForeground { VideoLifecycle.post(true) }
    Function("setActive") { active: Boolean -> VideoLifecycle.post(active) }

    View(VideoTileView::class) {
      Events("onWaiting")
      Prop("viewId") { view: VideoTileView, viewId: String -> view.setViewId(viewId) }
      Prop("fit") { view: VideoTileView, fit: String -> view.setFit(fit) }
    }
  }
}
