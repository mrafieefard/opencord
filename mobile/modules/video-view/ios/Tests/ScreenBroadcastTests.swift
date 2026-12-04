import CoreMedia
import Foundation
import XCTest

@testable import VideoViewCore

/// Sharing the screen on iOS (phone P7, Task 13): the wire between the
/// broadcast extension and the app, and the app's side of a broadcast, with
/// a real socket pair and a fake core.
final class ScreenBroadcastTests: XCTestCase {
  final class Outlet: ScreenBroadcastOutlet {
    var pushed: [(Int64, ScreenPicture)] = []
    var stopped: [String] = []
    var ready: [String] = []
    var gone = 0

    func push(_ senderId: Int64, _ picture: ScreenPicture) { pushed.append((senderId, picture)) }

    func stopped(_ senderId: Int64, reason: Int32, message: String) { stopped.append("\(senderId) \(reason) \(message)") }

    func ready(_ broadcast: ScreenBroadcast, width: Int, height: Int) { ready.append("\(width)x\(height)") }

    func gone(_ broadcast: ScreenBroadcast) { gone += 1 }
  }

  private let layers = [
    LayerSpec(width: 296, height: 640, fps: 30, maxBitrate: 600_000),
    LayerSpec(width: 588, height: 1272, fps: 30, maxBitrate: 2_500_000),
  ]

  private func picture(bytes: Int, keyframe: Bool = true) -> ScreenPicture {
    var data = Data([0, 0, 0, 1, 0x67, 0x42])
    data.append(Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }))
    return ScreenPicture(layer: 1, keyframe: keyframe, width: 588, height: 1272, capturedNs: 123_456_789_012, data: data)
  }

  // Fails if a picture larger than the socket's buffer arrives cut, joined
  // to the next, or changed: the app would hand the core a broken frame.
  func test_a_picture_crosses_the_socket_whole() throws {
    let (extensionEnd, appEnd) = try ScreenSocket.pair()
    let sending = ScreenConnection(extensionEnd)
    let receiving = ScreenConnection(appEnd)
    let big = picture(bytes: 300_000)
    let small = picture(bytes: 10, keyframe: false)
    let arrived = expectation(description: "three messages")
    let closed = expectation(description: "closed")
    let lock = NSLock()
    var received: [ScreenMessage] = []
    receiving.start(
      received: { message in
        lock.lock()
        received.append(message)
        let count = received.count
        lock.unlock()
        if count == 3 { arrived.fulfill() }
      },
      closed: { closed.fulfill() })

    let writer = Thread {
      sending.send(.hello(width: 1170, height: 2532))
      sending.send(.picture(big))
      sending.send(.picture(small))
    }
    writer.start()

    wait(for: [arrived], timeout: 10)
    lock.lock()
    XCTAssertEqual(received, [.hello(width: 1170, height: 2532), .picture(big), .picture(small)])
    lock.unlock()
    sending.close()
    wait(for: [closed], timeout: 5)
  }

  // Fails if any message changes on its way through the wire.
  func test_every_message_round_trips() throws {
    let messages: [ScreenMessage] = [
      .hello(width: 1179, height: 2556),
      .picture(picture(bytes: 3)),
      .bye(message: ""),
      .bye(message: "Écran arrêté"),
      .layers(layers),
      .encode(mask: 0b10, bitrates: [0, 1_800_000]),
      .keyframe(layer: 1),
      .finish(message: "You stopped sharing your screen."),
    ]
    var reader = ScreenFrameReader()
    var all = Data()
    for message in messages { all.append(ScreenWire.frame(message)) }
    // In pieces of 5 bytes: whole messages come out only when complete.
    var out: [ScreenMessage] = []
    var at = 0
    while at < all.count {
      let end = min(at + 5, all.count)
      out += try reader.append(all.subdata(in: at..<end))
      at = end
    }
    XCTAssertEqual(out, messages)
  }

  // Fails if a length beyond any picture is trusted (a broken stream would
  // make the app wait for gigabytes) or an unknown type is passed on.
  func test_a_broken_stream_is_refused() {
    var reader = ScreenFrameReader()
    XCTAssertThrowsError(try reader.append(Data([0x7F, 0xFF, 0xFF, 0xFF, 1])))
    var other = ScreenFrameReader()
    XCTAssertThrowsError(try other.append(Data([0, 0, 0, 1, 99])))
  }

  // Fails if the extension finishing (the person tapped the red status bar
  // or Stop) doesn't end the stream: the core must hear it once, with the
  // extension's words or the usual ones, and nothing after.
  func test_the_extension_finishing_ends_the_stream() {
    let outlet = Outlet()
    var sent: [ScreenMessage] = []
    let broadcast = ScreenBroadcast(outlet: outlet) { sent.append($0) }

    XCTAssertEqual(broadcast.start(7, layers: layers), -2, "no hello yet")
    broadcast.received(.hello(width: 1170, height: 2532))
    XCTAssertEqual(outlet.ready, ["1170x2532"])
    XCTAssertEqual(broadcast.start(7, layers: layers), 0)
    XCTAssertEqual(sent, [.layers(layers)])
    broadcast.received(.picture(picture(bytes: 4)))
    broadcast.received(.bye(message: ""))
    broadcast.closed()
    broadcast.received(.picture(picture(bytes: 4)))

    XCTAssertEqual(outlet.stopped, ["7 0 Screen sharing was stopped."])
    XCTAssertEqual(outlet.pushed.count, 1)
    XCTAssertEqual(outlet.pushed.first?.0, 7)
    XCTAssertEqual(outlet.gone, 0)
  }

  // Fails if an extension that died (no bye) leaves the stream on, or one
  // that ended before going live is reported as a stream ending.
  func test_an_extension_lost_ends_the_stream_as_a_failure_and_one_never_live_is_only_gone() {
    let outlet = Outlet()
    let live = ScreenBroadcast(outlet: outlet) { _ in }
    live.received(.hello(width: 1170, height: 2532))
    _ = live.start(8, layers: layers)
    live.closed()
    XCTAssertEqual(outlet.stopped, ["8 1 The screen broadcast stopped."])

    let early = ScreenBroadcast(outlet: outlet) { _ in }
    early.received(.hello(width: 1170, height: 2532))
    early.received(.bye(message: ""))
    XCTAssertEqual(outlet.gone, 1)
    XCTAssertEqual(outlet.stopped.count, 1)
    XCTAssertEqual(early.start(9, layers: layers), -2, "an ended broadcast can't go live")
  }

  // Fails if the core's wishes don't reach the extension, reach it for
  // another sender, or the core's own stop is reported back as ending by itself.
  func test_the_cores_wishes_reach_the_extension_and_its_stop_ends_quietly() {
    let outlet = Outlet()
    var sent: [ScreenMessage] = []
    let broadcast = ScreenBroadcast(outlet: outlet) { sent.append($0) }
    broadcast.received(.hello(width: 1170, height: 2532))
    _ = broadcast.start(7, layers: layers)

    broadcast.encode(7, mask: 0b10, bitrates: [0, 1_000_000])
    broadcast.keyframe(7, layer: 1)
    broadcast.keyframe(99, layer: 0)
    broadcast.stop(7)
    broadcast.closed()

    XCTAssertEqual(
      sent,
      [
        .layers(layers), .encode(mask: 0b10, bitrates: [0, 1_000_000]), .keyframe(layer: 1),
        .finish(message: "You stopped sharing your screen."),
      ])
    XCTAssertTrue(outlet.stopped.isEmpty)
  }

  // Fails if the socket's path is used when Darwin's sun_path can't hold it
  // (bind would cut it and the two sides would miss each other).
  func test_a_socket_path_too_long_is_refused() {
    let short = URL(fileURLWithPath: "/private/var/mobile/Containers/Shared/AppGroup/0C2D0E52-7C4B-4F6B-9B2A-6E3F1A2B3C4D")
    XCTAssertNoThrow(try ScreenSocket.path(in: short))
    let long = URL(fileURLWithPath: "/" + String(repeating: "a", count: 100))
    XCTAssertThrowsError(try ScreenSocket.path(in: long))
  }

  // Fails if a broken-off accept (EINTR) or a peer gone before it was taken
  // (ECONNABORTED) stops the app listening: no broadcast could reach it
  // again until it restarted.
  func test_accept_goes_on_past_an_interruption_or_a_gone_peer() {
    XCTAssertTrue(ScreenSocket.acceptGoesOn(EINTR))
    XCTAssertTrue(ScreenSocket.acceptGoesOn(ECONNABORTED))
    XCTAssertFalse(ScreenSocket.acceptGoesOn(EBADF))
    XCTAssertFalse(ScreenSocket.acceptGoesOn(EINVAL))
  }

  // Fails if the listener doesn't hand over a connection, or doesn't say
  // when it stopped listening (the app keeps a dead listener and never
  // listens again).
  func test_a_listener_hands_over_connections_and_says_when_it_ends() throws {
    let path = "/tmp/oc-\(getpid()).sock"
    let connected = expectation(description: "connected")
    let ended = expectation(description: "ended")
    let listener = try ScreenListener.start(
      at: path, connected: { _ in connected.fulfill() }, ended: { ended.fulfill() })
    let client = try ScreenSocket.connect(to: path)
    wait(for: [connected], timeout: 5)

    listener.close()
    wait(for: [ended], timeout: 5)
    client.close()
    unlink(path)
  }

  // Fails if a picture drawn again now (a keyframe on a still screen) can
  // be followed by one stamped earlier: an encoder session takes times in
  // order only.
  func test_presentation_times_only_go_forward() {
    var clock = ForwardClock()
    let now = CMTime(value: 10_000, timescale: 1_000)
    let earlier = CMTime(value: 9_990, timescale: 1_000)
    let later = CMTime(value: 10_050, timescale: 1_000)

    XCTAssertEqual(clock.next(now), now)
    XCTAssertEqual(clock.next(earlier), CMTime(value: 10_001, timescale: 1_000))
    XCTAssertEqual(clock.next(later), later)
  }
}
