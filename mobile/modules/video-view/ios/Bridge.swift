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
  /// opencord_video.h's support bits: receive, the camera where the phone
  /// has one, and the screen where the broadcast extension is in the build
  /// (Task 13; not its sound: OC_VIDEO_SCREEN_SOUND is never set here).
  static var support: UInt32 {
    // OC_VIDEO_RECEIVE | OC_VIDEO_CAMERA | OC_VIDEO_SCREEN
    1 | (CameraSenders.hasCamera ? 2 : 0) | (ScreenSenders.shared.available ? 4 : 0)
  }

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
    // The camera (Task 10, kind 0) or the screen's broadcast (Task 13,
    // kinds 1 and 2). The layers are borrowed for the call: copied here.
    callbacks.start_sender = { _, senderId, kind, layers, count in
      guard let layers, count > 0, count <= 32 else { return -1 }
      let specs = UnsafeBufferPointer(start: layers, count: count).map {
        LayerSpec(width: Int($0.width), height: Int($0.height), fps: Int($0.fps), maxBitrate: Int($0.max_bitrate))
      }
      if kind == 1 || kind == 2 { return ScreenSenders.shared.start(senderId, kind: kind, layers: specs) }
      return CameraSenders.shared.start(senderId, kind: kind, layers: specs)
    }
    // The screen's main layer cuts (fps_scale, size_scale) aren't applied
    // on iOS: the extension encodes the layers at their ceilings' sizes.
    callbacks.encode = { _, senderId, mask, bitrates, count, _, _ in
      let given = bitrates.map { UnsafeBufferPointer(start: $0, count: min(count, 32)).map { Int($0) } } ?? []
      if ScreenSenders.shared.owns(senderId) {
        ScreenSenders.shared.encode(senderId, mask: mask, bitrates: given)
      } else {
        CameraSenders.shared.encode(senderId, mask: mask, bitrates: given)
      }
    }
    callbacks.keyframe = { _, senderId, layer in
      if ScreenSenders.shared.owns(senderId) {
        ScreenSenders.shared.keyframe(senderId, layer: Int(layer))
      } else {
        CameraSenders.shared.keyframe(senderId, layer: Int(layer))
      }
    }
    callbacks.stop_sender = { _, senderId in
      ScreenSenders.shared.stop(senderId)
      CameraSenders.shared.stop(senderId)
    }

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

  /// One encoded picture of a sender's layer, in Annex B, to the core.
  static func pushEncoded(
    _ senderId: Int64, layer: Int, keyframe: Bool, width: Int, height: Int, capturedNs: Int64, data: Data
  ) {
    guard (0...255).contains(layer), !data.isEmpty else { return }
    data.withUnsafeBytes { bytes in
      oc_video_push_encoded(
        senderId, UInt8(layer), keyframe, UInt16(clamping: width), UInt16(clamping: height), capturedNs,
        bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
    }
  }

  /// The sender ended by itself: 0 the person or the system ended it, 1 it failed.
  static func senderStopped(_ senderId: Int64, reason: Int32, message: String) {
    message.withCString { oc_video_sender_stopped(senderId, reason, $0) }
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
