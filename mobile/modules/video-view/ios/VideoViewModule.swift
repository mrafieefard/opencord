import ExpoModulesCore

/// Video tiles on iOS (phone P7, Task 4), as VideoViewModule.kt.
public class VideoViewModule: Module {
  public func definition() -> ModuleDefinition {
    Name("VideoView")

    // When the module starts, never when the first tile mounts: a track
    // announced before registration has no view id (opencord_video.h).
    OnCreate {
      _ = Bridge.install()
      // The broadcast extension finds the app from now on (Task 13).
      ScreenSenders.shared.listen()
      ScreenSenders.shared.onBroadcast = { [weak self] width, height in
        self?.sendEvent("onScreenBroadcast", ["width": width, "height": height])
      }
    }

    // A broadcast to Opencord's extension started from Control Center, not
    // from prepareScreenShare: JavaScript goes live with it or cancels it.
    Events("onScreenBroadcast")

    // Sharing the screen (Task 13): the system's broadcast picker with
    // Opencord's extension chosen; the screen's size ({ width, height }) once
    // the extension reached the app, for the core's screenShareStart; null
    // when it didn't within a minute.
    AsyncFunction("prepareScreenShare") { (promise: Promise) in
      ScreenSenders.shared.prepare { size in
        if let size {
          promise.resolve(["width": size.0, "height": size.1])
        } else {
          promise.resolve(nil as [String: Int]?)
        }
      }
    }.runOnQueue(.main)

    // The app won't go live with the broadcast (the core refused it): it ends.
    Function("cancelScreenShare") {
      ScreenSenders.shared.cancel()
    }

    // The background takes decoders (and the camera) away: VideoLifecycle
    // stops every tile's feed as the app goes, and starts them again when
    // it is active. JavaScript's AppState says the same through setActive
    // (and also for `inactive`); whichever comes first counts.
    OnAppEntersBackground {
      VideoLifecycle.shared.post(false)
    }
    OnAppBecomesActive {
      VideoLifecycle.shared.post(true)
    }
    Function("setActive") { (active: Bool) in
      VideoLifecycle.shared.post(active)
    }

    // The camera that is on flips to the one facing the other way; its
    // track, sender and encoders stay. Nothing when no camera is on.
    Function("flipCamera") {
      CameraSenders.shared.flip()
    }

    // Where the camera's own picture shows while it is on.
    View(CameraPreviewView.self) {}

    View(VideoTileView.self) {
      Events("onWaiting")
      Prop("viewId") { (view: VideoTileView, viewId: String) in
        view.setViewId(viewId)
      }
      Prop("fit") { (view: VideoTileView, fit: String) in
        view.setFit(fit)
      }
    }
  }
}
