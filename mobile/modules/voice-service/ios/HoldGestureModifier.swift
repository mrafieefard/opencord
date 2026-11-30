import ExpoModulesCore
import ExpoUI
import SwiftUI

// A hold on a SwiftUI view, for priority speaker on the call's Mute button
// (mobile/src/features/voice/holdGesture.ts). @expo/ui's onLongPressGesture
// tells JavaScript only that a long press happened, never that the finger
// came up, and priority speaker is held exactly while the finger is down.
//
// A long press sequenced before a drag: once the press has lasted
// `minimumDuration`, the gesture's state is held; SwiftUI resets a
// @GestureState when its gesture ends, whether the finger lifted or the
// system cancelled it, so both reach JavaScript as `held: false`. It's a
// simultaneous gesture, so the button's own tap still works (JavaScript
// drops the tap that ends a hold).
internal struct HoldGestureModifier: ViewModifier, Record {
  static let type = "opencordHold"

  @Field var minimumDuration: Double = 0.5
  var eventDispatcher: EventDispatcher?

  @GestureState private var held = false

  init() {}

  init(from params: Dict, appContext: AppContext, eventDispatcher: EventDispatcher) throws {
    try self = .init(from: params, appContext: appContext)
    self.eventDispatcher = eventDispatcher
  }

  func body(content: Content) -> some View {
    content
      .simultaneousGesture(
        LongPressGesture(minimumDuration: minimumDuration)
          .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .local))
          .updating($held) { value, state, _ in
            if case .second(true, _) = value {
              state = true
            }
          }
      )
      .onChange(of: held) { now in
        // The key is the modifier's type: @expo/ui hands the payload to the
        // listener registered under it.
        eventDispatcher?([HoldGestureModifier.type: ["held": now]])
      }
  }
}
