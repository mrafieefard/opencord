import ExpoModulesCore

/// Video tiles on iOS (phone P7, Task 4), as VideoViewModule.kt.
public class VideoViewModule: Module {
  public func definition() -> ModuleDefinition {
    Name("VideoView")

    // When the module starts, never when the first tile mounts: a track
    // announced before registration has no view id (opencord_video.h).
    OnCreate {
      _ = Bridge.install()
    }

    View(VideoTileView.self) {
      Prop("viewId") { (view: VideoTileView, viewId: String) in
        view.setViewId(viewId)
      }
      Prop("fit") { (view: VideoTileView, fit: String) in
        view.setFit(fit)
      }
    }
  }
}
