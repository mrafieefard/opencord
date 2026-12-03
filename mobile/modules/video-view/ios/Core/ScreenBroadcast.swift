import Foundation

// The app's side of one broadcast extension's connection (phone P7, Task
// 13), apart from sockets and the core, so XCTest checks it with fakes.

/// Where a broadcast's news goes: the core (through the bridge) and the module.
protocol ScreenBroadcastOutlet: AnyObject {
  /// One picture for the core's sender [senderId].
  func push(_ senderId: Int64, _ picture: ScreenPicture)
  /// The share ended by itself (oc_video_sender_stopped): 0 the person or the system ended it, 1 it failed.
  func stopped(_ senderId: Int64, reason: Int32, message: String)
  /// The extension said hello: the broadcast can go live at this size.
  func ready(_ broadcast: ScreenBroadcast, width: Int, height: Int)
  /// The extension went away before the app went live with it.
  func gone(_ broadcast: ScreenBroadcast)
}

/**
 One broadcast, from the extension's hello to its end. The core's sender
 attaches to it ([start]); the extension's pictures then go to the core as
 that sender's, and the core's wishes (layers, bitrates, keyframes) to the
 extension. The extension finishing (the person tapped the red status bar
 or Stop, or the system ended it) ends the stream: the core hears it once.

 Called from the socket's thread and the core's: every entry holds the lock,
 and none calls out with it held.
 */
final class ScreenBroadcast {
  /// What the core passes on when the extension says nothing more.
  static let stoppedWords = "Screen sharing was stopped."
  static let lostWords = "The screen broadcast stopped."

  private let send: (ScreenMessage) -> Void
  private weak var outlet: ScreenBroadcastOutlet?
  private let lock = NSLock()
  private var size: (width: Int, height: Int)?
  private var senderId: Int64?
  private var over = false

  init(outlet: ScreenBroadcastOutlet, send: @escaping (ScreenMessage) -> Void) {
    self.outlet = outlet
    self.send = send
  }

  /// The screen's size the extension gave, once it did.
  var screenSize: (width: Int, height: Int)? {
    lock.lock()
    defer { lock.unlock() }
    return size
  }

  var isOver: Bool {
    lock.lock()
    defer { lock.unlock() }
    return over
  }

  // The extension's.

  func received(_ message: ScreenMessage) {
    switch message {
    case .hello(let width, let height):
      lock.lock()
      let first = size == nil && !over
      if first { size = (width, height) }
      lock.unlock()
      if first { outlet?.ready(self, width: width, height: height) }
    case .picture(let picture):
      lock.lock()
      let id = over ? nil : senderId
      lock.unlock()
      if let id { outlet?.push(id, picture) }
    case .bye(let message):
      end(reason: 0, message: message.isEmpty ? ScreenBroadcast.stoppedWords : message)
    case .layers, .encode, .keyframe, .finish:
      // The app's own: never sent this way.
      break
    }
  }

  /// The socket closed: without a bye first, the extension died.
  func closed() {
    end(reason: 1, message: ScreenBroadcast.lostWords)
  }

  // The core's.

  /// start_sender: 0 when the extension is there and said hello; -2 when
  /// there is no broadcast to send (opencord_video.h).
  func start(_ senderId: Int64, layers: [LayerSpec]) -> Int32 {
    lock.lock()
    guard !over, size != nil, self.senderId == nil, !layers.isEmpty else {
      lock.unlock()
      return -2
    }
    self.senderId = senderId
    lock.unlock()
    send(.layers(layers))
    return 0
  }

  func owns(_ senderId: Int64) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return !over && self.senderId == senderId
  }

  func encode(_ senderId: Int64, mask: UInt32, bitrates: [Int]) {
    if owns(senderId) { send(.encode(mask: mask, bitrates: bitrates)) }
  }

  func keyframe(_ senderId: Int64, layer: Int) {
    if owns(senderId) { send(.keyframe(layer: layer)) }
  }

  /// The core stopped it: the extension ends the broadcast, and the core
  /// isn't told it ended by itself.
  func stop(_ senderId: Int64) {
    lock.lock()
    guard !over, self.senderId == senderId else {
      lock.unlock()
      return
    }
    over = true
    self.senderId = nil
    lock.unlock()
    send(.finish(message: "You stopped sharing your screen."))
  }

  /// The app won't go live with it (the core refused, the person isn't in
  /// a call): the extension ends the broadcast and shows [message].
  func cancel(_ message: String) {
    lock.lock()
    guard !over else {
      lock.unlock()
      return
    }
    over = true
    let id = senderId
    senderId = nil
    lock.unlock()
    send(.finish(message: message))
    if let id { outlet?.stopped(id, reason: 0, message: message) }
  }

  private func end(reason: Int32, message: String) {
    lock.lock()
    guard !over else {
      lock.unlock()
      return
    }
    over = true
    let id = senderId
    senderId = nil
    lock.unlock()
    if let id {
      outlet?.stopped(id, reason: reason, message: message)
    } else {
      outlet?.gone(self)
    }
  }
}

/// How long the app waits for the extension after the picker shows.
enum ScreenBroadcastTiming {
  static let prepareTimeout: TimeInterval = 60
}
