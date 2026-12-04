import Foundation
import ReplayKit
import UIKit
import os

/// The app's side of sharing the screen on iOS (phone P7, Task 13).
///
/// The screen is captured and encoded by Opencord's Broadcast Upload
/// Extension, a process of its own (mobile/modules/video-view/ios/Broadcast,
/// added by plugins/withBroadcastExtension.ts). It connects to the Unix
/// socket the app listens on in the App Group's container, says hello with
/// the screen's size, and then sends each encoded picture; the core's
/// screen sender attaches to that broadcast (ScreenBroadcast) and its wishes
/// go back the same way. The app never touches a picture but to pass it on.
///
/// The person starts the broadcast from the system's picker
/// ([prepare]) or from Control Center ([onBroadcast]); either way the app
/// then goes live through the core, or ends the broadcast ([cancel]).
final class ScreenSenders: ScreenBroadcastOutlet {
  static let shared = ScreenSenders()

  private static let log = Logger(subsystem: "dev.opencord.video", category: "OpencordScreen")

  /// The App Group and the extension, as the config plugin wrote them into the app's Info.plist.
  static let appGroup = Bundle.main.object(forInfoDictionaryKey: "OpencordAppGroup") as? String
  static let extensionId = Bundle.main.object(forInfoDictionaryKey: "OpencordBroadcastExtension") as? String

  private let lock = NSLock()
  private var listener: ScreenListener?
  private var current: (broadcast: ScreenBroadcast, connection: ScreenConnection)?
  private var waiting: ((Int, Int)?) -> Void = { _ in }
  private var isWaiting = false
  // Which prepare is waiting: a timeout answers only its own.
  private var generation = 0
  private var picker: RPSystemBroadcastPickerView?

  /// A broadcast came that the app didn't ask for (Control Center): the module tells JavaScript.
  var onBroadcast: ((Int, Int) -> Void)?

  /// Whether this build can share the screen: the extension and its App
  /// Group are there, and the socket's path fits.
  var available: Bool {
    guard let group = ScreenSenders.appGroup, ScreenSenders.extensionId != nil,
      let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    else { return false }
    // The simulator's container path is too long for sun_path: no socket, no share.
    return (try? ScreenSocket.path(in: container)) != nil
  }

  /// Listens for the extension from the module's start, so a broadcast
  /// started from Control Center finds the app.
  func listen() {
    lock.lock()
    defer { lock.unlock() }
    guard listener == nil, let group = ScreenSenders.appGroup,
      let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    else { return }
    do {
      listener = try ScreenListener.start(
        at: try ScreenSocket.path(in: container),
        connected: { [weak self] client in self?.connected(client) },
        ended: { [weak self] in
          // Listening stopped: the next prepare (or start) listens again.
          guard let self else { return }
          self.lock.lock()
          self.listener = nil
          self.lock.unlock()
        })
    } catch {
      ScreenSenders.log.error("the screen's socket can't listen: \(String(describing: error))")
    }
  }

  private func connected(_ client: ScreenSocket) {
    let connection = ScreenConnection(client)
    let broadcast = ScreenBroadcast(outlet: self) { connection.send($0) }
    lock.lock()
    let previous = current
    current = (broadcast, connection)
    lock.unlock()
    // One broadcast at a time: the newest is the person's.
    previous?.broadcast.cancel("Another screen broadcast started.")
    connection.start(
      received: { broadcast.received($0) },
      closed: { [weak self] in
        broadcast.closed()
        self?.forget(broadcast)
      })
  }

  private func forget(_ broadcast: ScreenBroadcast) {
    lock.lock()
    let gone = current?.broadcast === broadcast ? current : nil
    if gone != nil { current = nil }
    lock.unlock()
    gone?.connection.close()
  }

  // The module's.

  /// Shows the system's broadcast picker with Opencord's extension chosen;
  /// [done] gets the screen's size once the extension reached the app, or
  /// nil when it didn't within a minute. Main thread.
  func prepare(_ done: @escaping ((Int, Int)?) -> Void) {
    listen()
    lock.lock()
    if let ready = current, !ready.broadcast.isOver, let size = ready.broadcast.screenSize {
      lock.unlock()
      done((size.width, size.height))
      return
    }
    let previous = isWaiting ? waiting : nil
    waiting = done
    isWaiting = true
    generation += 1
    let mine = generation
    lock.unlock()
    previous?(nil)
    showPicker()
    DispatchQueue.main.asyncAfter(deadline: .now() + ScreenBroadcastTiming.prepareTimeout) { [weak self] in
      self?.answer(nil, only: mine)
    }
  }

  /// The app won't go live (the core refused, the person isn't in a call):
  /// the broadcast ends, and a prepare still waiting hears nil.
  func cancel() {
    lock.lock()
    let broadcast = current?.broadcast
    lock.unlock()
    answer(nil, only: nil)
    broadcast?.cancel("Screen sharing didn't start.")
  }

  /// Answers the waiting prepare; with [only], just that one.
  private func answer(_ size: (Int, Int)?, only: Int?) {
    lock.lock()
    guard isWaiting, only == nil || only == generation else {
      lock.unlock()
      return
    }
    let done = waiting
    isWaiting = false
    waiting = { _ in }
    lock.unlock()
    done(size)
  }

  /// The picker's own button, tapped for the person: the system's sheet
  /// shows with Opencord's extension chosen.
  private func showPicker() {
    guard let window = UIApplication.shared.connectedScenes
      .compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first
    else { return }
    let picker = self.picker ?? RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
    picker.preferredExtension = ScreenSenders.extensionId
    picker.showsMicrophoneButton = false
    picker.isHidden = true
    if picker.superview !== window { window.addSubview(picker) }
    self.picker = picker
    for case let button as UIButton in picker.subviews {
      button.sendActions(for: .touchUpInside)
    }
  }

  // The core's, through the bridge.

  /// start_sender: 0 when a broadcast is there to send; -2 when not.
  func start(_ senderId: Int64, kind: Int32, layers: [LayerSpec]) -> Int32 {
    lock.lock()
    let broadcast = current?.broadcast
    lock.unlock()
    guard let broadcast else {
      ScreenSenders.log.warning("no screen broadcast: the screen can't be sent")
      return -2
    }
    return broadcast.start(senderId, layers: layers)
  }

  func owns(_ senderId: Int64) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return current?.broadcast.owns(senderId) ?? false
  }

  func encode(_ senderId: Int64, mask: UInt32, bitrates: [Int]) {
    broadcast()?.encode(senderId, mask: mask, bitrates: bitrates)
  }

  func keyframe(_ senderId: Int64, layer: Int) {
    broadcast()?.keyframe(senderId, layer: layer)
  }

  func stop(_ senderId: Int64) {
    broadcast()?.stop(senderId)
  }

  private func broadcast() -> ScreenBroadcast? {
    lock.lock()
    defer { lock.unlock() }
    return current?.broadcast
  }

  // ScreenBroadcastOutlet.

  func push(_ senderId: Int64, _ picture: ScreenPicture) {
    Bridge.pushEncoded(
      senderId, layer: picture.layer, keyframe: picture.keyframe, width: picture.width, height: picture.height,
      capturedNs: picture.capturedNs, data: picture.data)
  }

  func stopped(_ senderId: Int64, reason: Int32, message: String) {
    Bridge.senderStopped(senderId, reason: reason, message: message)
  }

  func ready(_ broadcast: ScreenBroadcast, width: Int, height: Int) {
    lock.lock()
    let asked = isWaiting
    lock.unlock()
    if asked {
      DispatchQueue.main.async { self.answer((width, height), only: nil) }
    } else {
      DispatchQueue.main.async { self.onBroadcast?(width, height) }
    }
  }

  func gone(_ broadcast: ScreenBroadcast) {
    forget(broadcast)
  }
}
