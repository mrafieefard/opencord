import ExpoModulesCore
import ExpoUI

// iOS keeps a call going with the `audio` background mode (app.config.ts),
// so there is no service to run. The module also gives the call's output
// button (AudioRouteButtonView) and the hold on its Mute button for priority
// speaker (HoldGestureModifier), a SwiftUI modifier for @expo/ui's views.
public class VoiceServiceModule: Module {
  public func definition() -> ModuleDefinition {
    Name("VoiceService")

    OnCreate {
      ViewModifierRegistry.register(HoldGestureModifier.type) { params, appContext, eventDispatcher in
        return try HoldGestureModifier(from: params, appContext: appContext, eventDispatcher: eventDispatcher)
      }
    }

    OnDestroy {
      ViewModifierRegistry.unregister(HoldGestureModifier.type)
    }

    Function("start") { (_: String, _: String) in }

    Function("stop") {}

    View(AudioRouteButtonView.self) {
      Prop("tint") { (view: AudioRouteButtonView, tint: UIColor?) in
        view.tint = tint ?? .label
      }
    }
  }
}
