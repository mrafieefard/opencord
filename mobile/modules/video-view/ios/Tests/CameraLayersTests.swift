import CoreMedia
import XCTest

@testable import VideoViewCore

/// The camera sender's layers with fake encoders (phone P7, Task 10), as
/// SenderPlanTest.kt and CameraSenderTest.kt on Android.
final class CameraLayersTests: XCTestCase {
  /// An encoder that records what it was told; pictures are numbers.
  final class FakeEncoder: LayerEncoding {
    typealias Picture = Int

    let layer: Int
    let journal: Journal
    private(set) var invalidated = false
    private(set) var encoded: [(picture: Int, keyframe: Bool)] = []

    init(_ layer: Int, _ journal: Journal) {
      self.layer = layer
      self.journal = journal
    }

    func setBitrate(_ bitrate: Int) { journal.add("bitrate \(layer) \(bitrate)") }

    func encode(_ picture: Int, at time: CMTime, forceKeyframe: Bool) {
      XCTAssertFalse(invalidated, "an invalidated session got a picture")
      encoded.append((picture, forceKeyframe))
    }

    func invalidate() {
      invalidated = true
      journal.add("invalidate \(layer)")
    }
  }

  // phone_camera_layers(640, 360): l then m.
  private let specs = [
    LayerSpec(width: 320, height: 180, fps: 15, maxBitrate: 150_000),
    LayerSpec(width: 640, height: 360, fps: 30, maxBitrate: 500_000),
  ]
  private let journal = Journal()
  private var made: [FakeEncoder] = []

  private func layers() -> CameraLayers<FakeEncoder> {
    CameraLayers(specs) { [unowned self] layer, spec, bitrate in
      self.journal.add("make \(layer) \(spec.width)x\(spec.height) \(bitrate)")
      let encoder = FakeEncoder(layer, self.journal)
      self.made.append(encoder)
      return encoder
    }
  }

  /// 30 fps camera pictures, numbered from [from].
  private func feed(_ layers: CameraLayers<FakeEncoder>, _ count: Int, from: Int = 0) {
    for n in from..<(from + count) {
      layers.picture(n, at: CMTime(value: CMTimeValue(n), timescale: 30))
    }
  }

  func test_every_wanted_layer_gets_an_encoder_at_its_ceiling() {
    let layers = layers()
    XCTAssertTrue(layers.start())
    XCTAssertEqual(journal.all, ["make 0 320x180 150000", "make 1 640x360 500000"])
  }

  // Review focus 4, Task 10's `an unwanted layer's session is invalidated`.
  // Fails if the layer that left the mask keeps its session, gets another
  // picture, or the wanted layer stops with it.
  func test_an_unwanted_layers_session_is_invalidated() {
    let layers = layers()
    layers.start()
    feed(layers, 4)
    let small = layers.encoder(0)!
    layers.encode(mask: 0b10, bitrates: [0, 400_000])
    XCTAssertTrue(small.invalidated)
    XCTAssertNil(layers.encoder(0))
    let count = small.encoded.count
    feed(layers, 4, from: 4)
    XCTAssertEqual(small.encoded.count, count, "nothing after it was invalidated")
    XCTAssertEqual(layers.encoder(1)!.encoded.count, 8)
    XCTAssertEqual(journal.all.filter { $0.hasPrefix("bitrate") }, ["bitrate 1 400000"])

    // Wanted again: a new session.
    layers.encode(mask: 0b11, bitrates: [100_000, 400_000])
    XCTAssertNotNil(layers.encoder(0))
    XCTAssertFalse(layers.encoder(0) === small)
    XCTAssertEqual(journal.all.last, "make 0 320x180 100000")
  }

  // Task 10's `force keyframe is set on request`. Fails if the picture after
  // the request isn't encoded with kVTEncodeFrameOptionKey_ForceKeyFrame
  // (forceKeyframe here), or the ones after it are too, or the other layer's.
  func test_force_keyframe_is_set_on_request() {
    let layers = layers()
    layers.start()
    feed(layers, 4)
    layers.keyframe(1)
    feed(layers, 3, from: 4)
    let main = layers.encoder(1)!.encoded
    XCTAssertEqual(main.map { $0.keyframe }, [false, false, false, false, true, false, false])
    XCTAssertFalse(layers.encoder(0)!.encoded.contains { $0.keyframe })
  }

  // Fails if a 15 fps layer takes more than every second picture of a 30 fps
  // camera (Task 10: 320x180 at 15 fps = every second buffer).
  func test_the_small_layer_takes_every_second_picture() {
    let layers = layers()
    layers.start()
    feed(layers, 30)
    XCTAssertEqual(layers.encoder(0)!.encoded.map { $0.picture }, Array(stride(from: 0, to: 30, by: 2)))
    XCTAssertEqual(layers.encoder(1)!.encoded.count, 30)
  }

  // Review focus 2: fails if the background leaves a session running, or
  // the foreground doesn't make the wanted layers' sessions again (and
  // only those).
  func test_stopping_invalidates_every_session_and_starting_makes_the_wanted_ones_again() {
    let layers = layers()
    layers.start()
    layers.encode(mask: 0b10, bitrates: [0, 500_000])
    let main = layers.encoder(1)!
    layers.stop()
    XCTAssertTrue(main.invalidated)
    XCTAssertNil(layers.encoder(1))
    // Asked for while stopped: remembered, made when the camera is back.
    layers.encode(mask: 0b11, bitrates: [150_000, 500_000])
    XCTAssertNil(layers.encoder(0))
    layers.start()
    XCTAssertNotNil(layers.encoder(0))
    XCTAssertNotNil(layers.encoder(1))
    XCTAssertFalse(layers.encoder(1) === main)
  }

  func test_a_bitrate_is_capped_at_the_layers_ceiling_and_a_mask_beyond_the_layers_ignored() {
    let layers = layers()
    layers.start()
    layers.encode(mask: 0b111, bitrates: [150_000, 9_000_000, 1])
    XCTAssertEqual(layers.bitrate(1), 500_000)
    XCTAssertFalse(journal.all.contains { $0.hasPrefix("bitrate") })
  }

  func test_a_length_prefixed_sample_becomes_annex_b_with_its_parameter_sets_first() {
    let sample: [UInt8] = [0, 0, 0, 3, 0x65, 1, 2, 0, 0, 0, 2, 0x65, 3]
    let sps = Data([0x67, 0x42])
    let pps = Data([0x68, 0xCE])
    let out = sample.withUnsafeBytes { AnnexB.from(lengthPrefixed: $0, parameterSets: [sps, pps]) }
    XCTAssertEqual(
      out.map { [UInt8]($0) },
      [0, 0, 0, 1, 0x67, 0x42, 0, 0, 0, 1, 0x68, 0xCE, 0, 0, 0, 1, 0x65, 1, 2, 0, 0, 0, 1, 0x65, 3])
    let delta = sample.withUnsafeBytes { AnnexB.from(lengthPrefixed: $0) }
    XCTAssertEqual(delta.map { [UInt8]($0) }, [0, 0, 0, 1, 0x65, 1, 2, 0, 0, 0, 1, 0x65, 3])
    let cut: [UInt8] = [0, 0, 0, 9, 0x65]
    XCTAssertNil(cut.withUnsafeBytes { AnnexB.from(lengthPrefixed: $0) })
  }

  // `switching cameras keeps the track` (the choice): fails if a flip picks
  // a camera facing the same way, or none when there is another.
  func test_a_flip_goes_to_the_camera_facing_the_other_way() {
    let cameras = [CameraChoice.Camera(id: "back", front: false), CameraChoice.Camera(id: "front", front: true)]
    XCTAssertEqual(CameraChoice.first(cameras)?.id, "front")
    XCTAssertEqual(CameraChoice.flipped(cameras, from: "front")?.id, "back")
    XCTAssertEqual(CameraChoice.flipped(cameras, from: "back")?.id, "front")
    XCTAssertNil(CameraChoice.flipped([CameraChoice.Camera(id: "back", front: false)], from: "back"))
  }
}
