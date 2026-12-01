@_implementationOnly import OpencordVideoC
import Foundation
import os

/// Swift's end of the core's video bridge (opencord_video.h), as Bridge.kt.
/// The core is linked into the app (CoreNative's xcframework), so Swift
/// calls oc_video_* directly and hands the core C function pointers.
///
/// The core calls these callbacks on its own threads; they hand the work to
/// the mounted tiles (Tiles) and return at once.
enum Bridge {
  /// opencord_video.h's support bits: this build only receives (camera:
  /// Task 10, screen: Task 13).
  static let support: UInt32 = 1  // OC_VIDEO_RECEIVE

  private static let log = Logger(subsystem: "dev.opencord.video", category: "OpencordVideo")
  private static let lock = NSLock()
  private static var installed = false
  // Apart from `lock`: the core may make a view while install() runs.
  private static let idLock = NSLock()
  private static var lastViewId: Int64 = 0

  /// Gives the core the tiles' callbacks, once for the process: as the
  /// module starts, so tracks announced before the first tile mounts have a
  /// view id. A JavaScript reload finds them registered already. True when
  /// the core has them.
  @discardableResult
  static func install() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    if installed { return true }
    Tiles.native = Core.shared

    var callbacks = OcVideoCallbacks()
    callbacks.context = nil
    callbacks.support = support
    callbacks.create_view = { _ in Bridge.createView() }
    callbacks.release_view = { _, viewId in Tiles.shared.release(viewId) }
    callbacks.decode = { _, viewId, keyframe, _, data, count in
      Tiles.shared.decode(viewId, keyframe: keyframe, data: data, count: count)
    }
    // Sending is Tasks 10 and 13: no sender starts yet.
    callbacks.start_sender = { _, _, _, _, _ in -1 }
    callbacks.encode = { _, _, _, _, _, _, _ in }
    callbacks.keyframe = { _, _, _ in }
    callbacks.stop_sender = { _, _ in }

    let answer = oc_video_register(&callbacks)
    // OC_VIDEO_OK, or OC_VIDEO_ALREADY_REGISTERED (a second module instance).
    installed = answer == 0 || answer == -1
    if installed {
      log.info("native video callbacks registered: \(answer)")
    } else {
      log.error("the core refused the video callbacks: \(answer)")
    }
    return installed
  }

  /// A new tile view's id: no UIKit call, the tile gets it as a prop later.
  private static func createView() -> Int64 {
    idLock.lock()
    defer { idLock.unlock() }
    lastViewId += 1
    return lastViewId
  }

  /// The core's functions, for the tiles.
  private final class Core: VideoNative {
    static let shared = Core()

    func viewReady(_ viewId: Int64) { oc_video_view_ready(viewId) }

    func viewGone(_ viewId: Int64) { oc_video_view_gone(viewId) }

    func requestKeyframe(_ viewId: Int64) { oc_video_request_keyframe(viewId) }
  }
}
