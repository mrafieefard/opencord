// A hold on a SwiftUI view, for Mute's priority speaker (ControlBar.ios.tsx).
// @expo/ui's onLongPressGesture reports only that a long press happened,
// never the finger coming up, so the voice-service module registers its own
// modifier (HoldGestureModifier.swift): a long press sequenced before a drag,
// whose state SwiftUI resets when the finger lifts or the gesture is
// cancelled. It sends `held: true` once the press has lasted
// `minimumDuration` seconds and `held: false` when it ends, however it ends.
import type { ModifierConfig } from '@expo/ui/swift-ui/modifiers';

/** The modifier's name, as HoldGestureModifier.swift registers it. */
const TYPE = 'opencordHold';

export function holdGesture(onHeld: (held: boolean) => void, minimumDuration = 0.5): ModifierConfig {
  // What @expo/ui's createModifierWithEventListener builds: the native side
  // dispatches `{ opencordHold: { held } }`, which reaches the listener
  // registered under the modifier's `$type`.
  return {
    $type: TYPE,
    minimumDuration,
    eventListener: (event: { held?: boolean }) => onHeld(event.held === true),
  };
}
