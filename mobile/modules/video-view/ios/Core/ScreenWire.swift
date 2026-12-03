import Foundation

// What the broadcast extension and the app say to each other over their
// Unix socket in the App Group's container (phone P7, Task 13). The
// extension (a process of its own, about 50 MB) captures and encodes the
// screen; the app hands its pictures to the core and the core's wishes back.
//
// A message is a 4-byte big-endian length of what follows, a type byte,
// then its fields, big-endian. Shared by the app and the extension (the
// config plugin compiles this file into both); pure, so XCTest checks it.

/// One encoded picture of one layer, Annex B with SPS and PPS before a keyframe.
struct ScreenPicture: Equatable {
  let layer: Int
  let keyframe: Bool
  let width: Int
  let height: Int
  /// The sample's presentation time in nanoseconds (one clock per broadcast).
  let capturedNs: Int64
  let data: Data
}

enum ScreenMessage: Equatable {
  // The extension's.
  /// The broadcast started: the screen's size in pixels as captured.
  case hello(width: Int, height: Int)
  case picture(ScreenPicture)
  /// The broadcast is over (the person stopped it, or the system did);
  /// [message] says why, empty for the usual words.
  case bye(message: String)

  // The app's.
  /// The layers to encode, lowest first, as the core's start_sender gave them.
  case layers([LayerSpec])
  /// Bit i of [mask]: layer i is wanted at bitrates[i] (0 keeps the last).
  case encode(mask: UInt32, bitrates: [Int])
  case keyframe(layer: Int)
  /// The app ends the broadcast; [message] is shown to the person.
  case finish(message: String)
}

enum ScreenWireError: Error, Equatable {
  case tooLarge(Int)
  case unknownType(UInt8)
  case truncated
}

enum ScreenWire {
  /// A message larger than this is refused: a keyframe at 720p is far below it.
  static let maxBody = 8 << 20

  private enum Kind: UInt8 {
    case hello = 1
    case picture = 2
    case bye = 3
    case layers = 10
    case encode = 11
    case keyframe = 12
    case finish = 13
  }

  /// The message with its length first, ready to write.
  static func frame(_ message: ScreenMessage) -> Data {
    var body = Data()
    switch message {
    case .hello(let width, let height):
      body.append(Kind.hello.rawValue)
      put32(&body, UInt32(clamping: width))
      put32(&body, UInt32(clamping: height))
    case .picture(let picture):
      body.reserveCapacity(picture.data.count + 24)
      body.append(Kind.picture.rawValue)
      body.append(UInt8(clamping: picture.layer))
      body.append(picture.keyframe ? 1 : 0)
      put16(&body, UInt16(clamping: picture.width))
      put16(&body, UInt16(clamping: picture.height))
      put64(&body, UInt64(bitPattern: picture.capturedNs))
      body.append(picture.data)
    case .bye(let message):
      body.append(Kind.bye.rawValue)
      body.append(Data(message.utf8))
    case .layers(let layers):
      body.append(Kind.layers.rawValue)
      body.append(UInt8(clamping: layers.count))
      for layer in layers.prefix(255) {
        put32(&body, UInt32(clamping: layer.width))
        put32(&body, UInt32(clamping: layer.height))
        put32(&body, UInt32(clamping: layer.fps))
        put32(&body, UInt32(clamping: layer.maxBitrate))
      }
    case .encode(let mask, let bitrates):
      body.append(Kind.encode.rawValue)
      put32(&body, mask)
      body.append(UInt8(clamping: bitrates.count))
      for bitrate in bitrates.prefix(255) { put32(&body, UInt32(clamping: bitrate)) }
    case .keyframe(let layer):
      body.append(Kind.keyframe.rawValue)
      body.append(UInt8(clamping: layer))
    case .finish(let message):
      body.append(Kind.finish.rawValue)
      body.append(Data(message.utf8))
    }
    var out = Data(capacity: body.count + 4)
    put32(&out, UInt32(body.count))
    out.append(body)
    return out
  }

  /// One message's body (after its length).
  static func parse(_ body: Data) throws -> ScreenMessage {
    var reader = Reader(body)
    let type = try reader.byte()
    guard let kind = Kind(rawValue: type) else { throw ScreenWireError.unknownType(type) }
    switch kind {
    case .hello:
      return .hello(width: Int(try reader.u32()), height: Int(try reader.u32()))
    case .picture:
      let layer = Int(try reader.byte())
      let keyframe = try reader.byte() != 0
      let width = Int(try reader.u16())
      let height = Int(try reader.u16())
      let captured = Int64(bitPattern: try reader.u64())
      return .picture(
        ScreenPicture(layer: layer, keyframe: keyframe, width: width, height: height, capturedNs: captured, data: reader.rest()))
    case .bye:
      return .bye(message: String(decoding: reader.rest(), as: UTF8.self))
    case .layers:
      let count = Int(try reader.byte())
      var layers: [LayerSpec] = []
      for _ in 0..<count {
        layers.append(
          LayerSpec(
            width: Int(try reader.u32()), height: Int(try reader.u32()), fps: Int(try reader.u32()),
            maxBitrate: Int(try reader.u32())))
      }
      return .layers(layers)
    case .encode:
      let mask = try reader.u32()
      let count = Int(try reader.byte())
      var bitrates: [Int] = []
      for _ in 0..<count { bitrates.append(Int(try reader.u32())) }
      return .encode(mask: mask, bitrates: bitrates)
    case .keyframe:
      return .keyframe(layer: Int(try reader.byte()))
    case .finish:
      return .finish(message: String(decoding: reader.rest(), as: UTF8.self))
    }
  }

  private static func put16(_ data: inout Data, _ value: UInt16) {
    data.append(UInt8(value >> 8))
    data.append(UInt8(value & 0xFF))
  }

  private static func put32(_ data: inout Data, _ value: UInt32) {
    for shift in stride(from: 24, through: 0, by: -8) { data.append(UInt8((value >> UInt32(shift)) & 0xFF)) }
  }

  private static func put64(_ data: inout Data, _ value: UInt64) {
    for shift in stride(from: 56, through: 0, by: -8) { data.append(UInt8((value >> UInt64(shift)) & 0xFF)) }
  }

  private struct Reader {
    private let bytes: [UInt8]
    private var at = 0

    init(_ data: Data) { bytes = [UInt8](data) }

    mutating func byte() throws -> UInt8 {
      guard at < bytes.count else { throw ScreenWireError.truncated }
      defer { at += 1 }
      return bytes[at]
    }

    mutating func u16() throws -> UInt16 { UInt16(try byte()) << 8 | UInt16(try byte()) }

    mutating func u32() throws -> UInt32 {
      var value: UInt32 = 0
      for _ in 0..<4 { value = value << 8 | UInt32(try byte()) }
      return value
    }

    mutating func u64() throws -> UInt64 {
      var value: UInt64 = 0
      for _ in 0..<8 { value = value << 8 | UInt64(try byte()) }
      return value
    }

    mutating func rest() -> Data {
      defer { at = bytes.count }
      return at < bytes.count ? Data(bytes[at...]) : Data()
    }
  }
}

/// Messages out of a stream of bytes that arrive in pieces of any size.
struct ScreenFrameReader {
  private var buffer = Data()

  /// The messages [bytes] completes, in order; what is left waits for more.
  mutating func append(_ bytes: Data) throws -> [ScreenMessage] {
    buffer.append(bytes)
    var messages: [ScreenMessage] = []
    while buffer.count >= 4 {
      let start = buffer.startIndex
      let length =
        Int(buffer[start]) << 24 | Int(buffer[start + 1]) << 16 | Int(buffer[start + 2]) << 8 | Int(buffer[start + 3])
      guard length > 0, length <= ScreenWire.maxBody else { throw ScreenWireError.tooLarge(length) }
      guard buffer.count >= 4 + length else { break }
      let body = buffer.subdata(in: (start + 4)..<(start + 4 + length))
      buffer.removeSubrange(start..<(start + 4 + length))
      messages.append(try ScreenWire.parse(body))
    }
    return messages
  }
}
