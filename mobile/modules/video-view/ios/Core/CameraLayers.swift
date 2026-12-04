import CoreMedia
import Foundation

// The camera sender's decisions, apart from AVFoundation and VideoToolbox,
// so XCTest checks them with fakes (phone P7, Task 10), as SenderPlan.kt on
// Android.

/// One layer as start_sender gives it (opencord_video.h's OcLayer); its index is its number.
struct LayerSpec: Equatable {
  let width: Int
  let height: Int
  let fps: Int
  let maxBitrate: Int
}

/// One layer's encoder: a VTCompressionSession in the app, a fake in the tests.
protocol LayerEncoding: AnyObject {
  associatedtype Picture

  /// Bits per second, as the transport's `encode` gives them.
  func setBitrate(_ bitrate: Int)

  /// Encodes [picture] captured at [time]; a keyframe when [forceKeyframe].
  func encode(_ picture: Picture, at time: CMTime, forceKeyframe: Bool)

  /// Stops for good: nothing it encodes reaches the core after this returns.
  func invalidate()
}

/**
 Whether a camera picture is one a layer encodes: a 15 fps layer takes
 every second picture of a 30 fps camera. A quarter of a period's slack
 keeps a camera's jitter from dropping pictures it should keep.
 */
struct FramePacer {
  private let minimum: Double
  private var last: Double?

  init(fps: Int) {
    minimum = fps <= 0 ? 0 : 0.75 / Double(fps)
  }

  mutating func due(_ seconds: Double) -> Bool {
    if let last, seconds - last < minimum { return false }
    last = seconds
    return true
  }
}

/**
 A camera sender's layers and their encoders: which layers are wanted (all,
 at their ceilings, until the transport's first `encode`), a layer that
 leaves the mask invalidated at once, keyframes asked for on the next
 picture a layer encodes. Not thread-safe: the sender's queue only.
 */
final class CameraLayers<Encoder: LayerEncoding> {
  typealias Make = (_ layer: Int, _ spec: LayerSpec, _ bitrate: Int) -> Encoder?

  let specs: [LayerSpec]
  private let make: Make
  private var wanted: [Bool]
  private var bitrates: [Int]
  private var encoders: [Encoder?]
  private var pacers: [FramePacer]
  private var keyframeWanted: [Bool]
  /// False while the camera is off (the background): encoders are let go
  /// and made again, starting with a keyframe, when it is back.
  private(set) var running = false

  init(_ specs: [LayerSpec], make: @escaping Make) {
    self.specs = specs
    self.make = make
    wanted = specs.map { _ in true }
    bitrates = specs.map(\.maxBitrate)
    encoders = specs.map { _ in nil }
    pacers = specs.map { FramePacer(fps: $0.fps) }
    keyframeWanted = specs.map { _ in false }
  }

  func encoder(_ layer: Int) -> Encoder? { layer < encoders.count ? encoders[layer] : nil }

  func isWanted(_ layer: Int) -> Bool { layer < wanted.count && wanted[layer] }

  func bitrate(_ layer: Int) -> Int { layer < bitrates.count ? bitrates[layer] : 0 }

  /// The camera runs: every wanted layer gets an encoder. False when one could not be made.
  @discardableResult
  func start() -> Bool {
    running = true
    var ok = true
    for layer in specs.indices where wanted[layer] && encoders[layer] == nil {
      ok = startEncoder(layer) && ok
    }
    return ok
  }

  /// The camera stopped (the background, or the sender's end): every encoder goes.
  func stop() {
    running = false
    for layer in specs.indices { stopEncoder(layer) }
  }

  /// The transport's `encode`: bit i of [mask] set, layer i is wanted at
  /// bitrates[i] (capped at its ceiling; 0 keeps the last). False when a
  /// layer's encoder could not be made.
  @discardableResult
  func encode(mask: UInt32, bitrates given: [Int]) -> Bool {
    var ok = true
    for layer in specs.indices {
      let now = layer < 32 && mask & (UInt32(1) << UInt32(layer)) != 0
      let asked = layer < given.count ? given[layer] : 0
      let bitrate = asked > 0 ? min(asked, specs[layer].maxBitrate) : bitrates[layer]
      if now && !wanted[layer] {
        wanted[layer] = true
        bitrates[layer] = bitrate
        if running { ok = startEncoder(layer) && ok }
      } else if !now && wanted[layer] {
        wanted[layer] = false
        stopEncoder(layer)
      } else if now && bitrate != bitrates[layer] {
        bitrates[layer] = bitrate
        encoders[layer]?.setBitrate(bitrate)
      }
    }
    return ok
  }

  /// The transport wants a keyframe of [layer]: the next picture it encodes is one.
  func keyframe(_ layer: Int) {
    if layer < keyframeWanted.count { keyframeWanted[layer] = true }
  }

  /// One camera picture: each running layer whose pace it fits encodes it.
  func picture(_ picture: Encoder.Picture, at time: CMTime) {
    let seconds = time.seconds
    for layer in specs.indices {
      guard let encoder = encoders[layer], pacers[layer].due(seconds) else { continue }
      let force = keyframeWanted[layer]
      keyframeWanted[layer] = false
      encoder.encode(picture, at: time, forceKeyframe: force)
    }
  }

  private func startEncoder(_ layer: Int) -> Bool {
    guard encoders[layer] == nil else { return true }
    guard let encoder = make(layer, specs[layer], bitrates[layer]) else { return false }
    encoders[layer] = encoder
    pacers[layer] = FramePacer(fps: specs[layer].fps)
    // A new encoder's first picture is a keyframe by itself.
    keyframeWanted[layer] = false
    return true
  }

  private func stopEncoder(_ layer: Int) {
    guard let encoder = encoders[layer] else { return }
    encoders[layer] = nil
    encoder.invalidate()
  }
}

enum AnnexB {
  private static let startCode: [UInt8] = [0, 0, 0, 1]

  /**
   An encoded sample's units (each after a [lengthSize]-byte big-endian
   length, as VideoToolbox writes them) in Annex B, with [parameterSets]
   (SPS, then PPS) first. Nil when a length runs past the end.
   */
  static func from(lengthPrefixed sample: UnsafeRawBufferPointer, lengthSize: Int = 4, parameterSets: [Data] = []) -> Data? {
    guard (1...4).contains(lengthSize) else { return nil }
    var out = Data()
    out.reserveCapacity(sample.count + parameterSets.reduce(0) { $0 + $1.count + 4 } + 16)
    for set in parameterSets {
      out.append(contentsOf: startCode)
      out.append(set)
    }
    var at = 0
    while at + lengthSize <= sample.count {
      var length = 0
      for i in 0..<lengthSize { length = length << 8 | Int(sample[at + i]) }
      at += lengthSize
      guard length > 0, at + length <= sample.count else { return nil }
      out.append(contentsOf: startCode)
      out.append(contentsOf: UnsafeRawBufferPointer(rebasing: sample[at..<(at + length)]))
      at += length
    }
    return at == sample.count ? out : nil
  }
}

/// Which camera a flip goes to, as CameraChoice in SenderPlan.kt.
enum CameraChoice {
  struct Camera: Equatable {
    let id: String
    let front: Bool
  }

  /// The camera to start with: the front one first, as a video call's is.
  static func first(_ cameras: [Camera]) -> Camera? { cameras.first(where: \.front) ?? cameras.first }

  static func flipped(_ cameras: [Camera], from current: String?) -> Camera? {
    guard let now = cameras.first(where: { $0.id == current }) else { return first(cameras) }
    return cameras.first { $0.front != now.front }
  }
}

/**
 Presentation times that only go forward, as Android's screen sender keeps
 them: a picture drawn again now (a keyframe on a still screen) must not be
 followed by a captured one stamped earlier.
 */
struct ForwardClock {
  private var last: CMTime?
  /// At least this much after the last time.
  private let step = CMTime(value: 1, timescale: 1_000)

  mutating func next(_ time: CMTime) -> CMTime {
    var out = time
    if let last, CMTimeCompare(out, CMTimeAdd(last, step)) < 0 { out = CMTimeAdd(last, step) }
    last = out
    return out
  }
}
