import CoreMedia
import Foundation

@testable import VideoViewCore

/// What the fakes saw, in order, from any thread.
final class Journal {
  private let lock = NSLock()
  private var entries: [String] = []

  func add(_ entry: String) {
    lock.lock()
    entries.append(entry)
    lock.unlock()
  }

  var all: [String] {
    lock.lock()
    defer { lock.unlock() }
    return entries
  }

  func count(_ entry: String) -> Int { all.filter { $0 == entry }.count }
}

/// A display layer that keeps what it gets.
final class FakeSink: SampleSink {
  let journal: Journal
  let name: String
  private let lock = NSLock()
  private var samples: [CMSampleBuffer] = []
  private var isFailed = false
  /// When set, the next enqueue signals `entered` and waits for `release`.
  private var hold: (entered: DispatchSemaphore, release: DispatchSemaphore)?

  init(_ journal: Journal = Journal(), name: String = "sink") {
    self.journal = journal
    self.name = name
  }

  var failed: Bool {
    lock.lock()
    defer { lock.unlock() }
    return isFailed
  }

  var enqueued: [CMSampleBuffer] {
    lock.lock()
    defer { lock.unlock() }
    return samples
  }

  /// The layer's decoder fails, as it does when the app is in the background.
  func fail() {
    lock.lock()
    isFailed = true
    lock.unlock()
  }

  func holdNextEnqueue() -> (entered: DispatchSemaphore, release: DispatchSemaphore) {
    let gates = (entered: DispatchSemaphore(value: 0), release: DispatchSemaphore(value: 0))
    lock.lock()
    hold = gates
    lock.unlock()
    return gates
  }

  func enqueue(_ sample: CMSampleBuffer) {
    lock.lock()
    let gates = hold
    hold = nil
    lock.unlock()
    if let gates {
      gates.entered.signal()
      gates.release.wait()
    }
    lock.lock()
    samples.append(sample)
    lock.unlock()
    journal.add("\(name) enqueue")
  }

  func flush() {
    lock.lock()
    isFailed = false
    lock.unlock()
    journal.add("\(name) flush")
  }

  func flushAndRemoveImage() {
    lock.lock()
    isFailed = false
    lock.unlock()
    journal.add("\(name) removed")
  }
}

/// The core's side of opencord_video.h, recorded.
final class FakeNative: VideoNative {
  let journal: Journal

  init(_ journal: Journal) { self.journal = journal }

  func viewReady(_ viewId: Int64) { journal.add("ready \(viewId)") }

  func viewGone(_ viewId: Int64) { journal.add("gone \(viewId)") }

  func requestKeyframe(_ viewId: Int64) { journal.add("keyframe \(viewId)") }
}

/// A monotonic clock the test moves.
final class Clock {
  private let lock = NSLock()
  private var ns: UInt64 = 5_000_000_000

  func now() -> UInt64 {
    lock.lock()
    defer { lock.unlock() }
    return ns
  }

  func advance(ms: UInt64) {
    lock.lock()
    ns += ms * 1_000_000
    lock.unlock()
  }
}

/// A format description that needs no real SPS: its width is the SPS's
/// length and its height the PPS's, so tests can tell them apart.
func fakeFormat(_ sps: [UInt8], _ pps: [UInt8]) -> CMVideoFormatDescription? {
  var format: CMVideoFormatDescription?
  CMVideoFormatDescriptionCreate(
    allocator: kCFAllocatorDefault,
    codecType: kCMVideoCodecType_H264,
    width: Int32(sps.count),
    height: Int32(pps.count),
    extensions: nil,
    formatDescriptionOut: &format
  )
  return format
}

/// A keyframe's access unit: its SPS, PPS and one slice.
func keyframeUnit(sps: [UInt8] = H264Tests.high1920x1080, pps: [UInt8] = H264Tests.pps) -> [UInt8] {
  join([start4, sps, start4, pps, start4, H264Tests.slice])
}

/// A picture that isn't a keyframe: one slice.
let pictureSlice = hex("4188840021ff")
let pictureUnit = join([start4, pictureSlice])

extension TileFeed {
  func push(_ unit: [UInt8], keyframe: Bool) {
    unit.withUnsafeBufferPointer { push(keyframe: keyframe, data: $0.baseAddress, count: $0.count) }
  }
}

extension Tiles {
  func decode(_ viewId: Int64, _ unit: [UInt8], keyframe: Bool) {
    unit.withUnsafeBufferPointer { decode(viewId, keyframe: keyframe, data: $0.baseAddress, count: $0.count) }
  }
}

/// A sample's bytes.
func bytes(of sample: CMSampleBuffer) -> [UInt8] {
  guard let block = CMSampleBufferGetDataBuffer(sample) else { return [] }
  var out = [UInt8](repeating: 0, count: CMBlockBufferGetDataLength(block))
  out.withUnsafeMutableBytes { raw in
    guard let base = raw.baseAddress else { return }
    _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: raw.count, destination: base)
  }
  return out
}

/// Whether a sample's attachment `key` is true.
func attachment(_ sample: CMSampleBuffer, _ key: CFString) -> Bool {
  guard let array = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false),
    let first = (array as NSArray).firstObject as? NSDictionary
  else { return false }
  return (first[key as String] as? Bool) == true
}
