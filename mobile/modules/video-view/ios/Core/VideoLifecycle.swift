import Foundation

/// Whether the app is in front, for everything that decodes or captures
/// video (phone P7, Task 8), as VideoLifecycle.kt. In the background iOS
/// takes the hardware decoders (a display layer fails) and the camera away,
/// so every tile's feed stops (DecoderBudget listens) and so does the
/// camera sender (Task 10 adds its listener); the track itself stays, and a
/// screen share (its own extension) keeps going.
///
/// Told by the module's app events (background, active) and by
/// JavaScript's AppState (`setActive`), whichever comes first; telling it
/// the same twice does nothing.
final class VideoLifecycle {
  static let shared = VideoLifecycle()

  /// Called on the main thread when the app goes to the background or comes back.
  typealias Listener = (_ active: Bool) -> Void

  private var listeners: [Listener] = []

  /// False while the app is in the background. Main thread only.
  private(set) var active = true

  init() {}

  /// Main thread only. Listeners are kept for the process.
  func addListener(_ listener: @escaping Listener) {
    listeners.append(listener)
  }

  /// From any thread: the change reaches the listeners on the main thread.
  func post(_ active: Bool) {
    if Thread.isMainThread {
      set(active)
    } else {
      DispatchQueue.main.async { self.set(active) }
    }
  }

  /// Main thread only.
  func set(_ active: Bool) {
    if active == self.active { return }
    self.active = active
    for listener in listeners { listener(active) }
  }
}
