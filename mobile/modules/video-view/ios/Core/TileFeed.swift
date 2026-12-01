import CoreMedia
import Foundation
import os

/// Where a feed's samples go: the tile's AVSampleBufferDisplayLayer, which
/// decodes H.264 itself (VideoTileView.swift), or a fake in tests.
protocol SampleSink: AnyObject {
  /// The layer's decoder failed (`status == .failed`): it takes nothing
  /// more until it is flushed.
  var failed: Bool { get }
  func enqueue(_ sample: CMSampleBuffer)
  func flush()
  func flushAndRemoveImage()
}

/// One tile's feed, as TileDecoder.kt on Android: H.264 access units in
/// (Annex B, on the core's threads), samples out to the tile's layer (on
/// the feed's own queue). The core's threads only copy the bytes into a
/// sample and return.
///
/// Until the first keyframe, after a sample was lost (too many waiting, the
/// layer failed), the feed drops pictures and asks for a keyframe
/// (`onKeyframeNeeded`), again at most once a second while it still waits.
/// A keyframe with a new SPS or PPS (another layer, another size) makes a
/// new format description, and the layer is flushed before it.
final class TileFeed {
  /// Samples waiting for the layer; more, and the feed drops to the next
  /// keyframe (TileDecoder.kt's POOL: about a second at 30 fps).
  static let pool = 32
  static let askAgainNs: UInt64 = 1_000_000_000

  typealias MakeFormat = (_ sps: [UInt8], _ pps: [UInt8]) -> CMVideoFormatDescription?

  private static let log = Logger(subsystem: "dev.opencord.video", category: "OpencordVideo")

  private let sink: SampleSink
  private let queue: DispatchQueue
  private let now: () -> UInt64
  private let makeFormat: MakeFormat
  private let onKeyframeNeeded: () -> Void

  // Guards everything below, between the core's threads, the feed's queue
  // and the main thread.
  private let lock = NSLock()
  private var stopped = false
  private var waitingForKeyframe = true
  // When a keyframe was last asked for in this gap; nil when none was.
  private var keyframeAskedNs: UInt64?
  // Samples handed to the queue in this generation and not yet enqueued.
  private var pending = 0
  // Bumped to throw away every sample already handed to the queue.
  private var generation = 0
  private var sps: [UInt8]?
  private var pps: [UInt8]?
  private var format: CMVideoFormatDescription?
  private var formatChanged = false
  private var formatsMade = 0

  init(
    sink: SampleSink,
    label: String,
    now: @escaping () -> UInt64 = TileFeed.monotonicNs,
    makeFormat: @escaping MakeFormat = TileFeed.formatDescription,
    onKeyframeNeeded: @escaping () -> Void
  ) {
    self.sink = sink
    queue = DispatchQueue(label: label, qos: .userInteractive)
    self.now = now
    self.makeFormat = makeFormat
    self.onKeyframeNeeded = onKeyframeNeeded
  }

  static func monotonicNs() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

  /// For tests: how many format descriptions were made, and whether it stopped.
  var formatCount: Int { locked { formatsMade } }

  var isStopped: Bool { locked { stopped } }

  /// One access unit, borrowed for the call (it is copied into the sample).
  func push(keyframe: Bool, data: UnsafePointer<UInt8>?, count: Int) {
    guard let data, count > 0 else { return }
    let bytes = UnsafeBufferPointer(start: data, count: count)
    lock.lock()
    if stopped {
      lock.unlock()
      return
    }
    if !keyframe && (waitingForKeyframe || pending >= Self.pool) {
      if !waitingForKeyframe { Self.log.warning("a tile's pictures backed up: it waits for a keyframe") }
      let ask = waitLocked()
      lock.unlock()
      if ask { onKeyframeNeeded() }
      return
    }
    if keyframe && pending >= Self.pool {
      // Everything waiting before a keyframe can go.
      generation += 1
      pending = 0
    }
    guard let sample = sampleLocked(bytes, keyframe: keyframe) else {
      let ask = waitLocked()
      lock.unlock()
      if ask { onKeyframeNeeded() }
      return
    }
    if keyframe {
      waitingForKeyframe = false
      keyframeAskedNs = nil
    }
    pending += 1
    let current = generation
    let flush = formatChanged
    formatChanged = false
    lock.unlock()
    queue.async { [self] in
      enqueue(sample, keyframe: keyframe, generation: current, flushFirst: flush)
    }
  }

  /// Stops the feed, waiting until nothing is being enqueued, and clears
  /// the layer: once this returns, nothing more reaches it. Never call it on
  /// the feed's own queue.
  func stop() {
    lock.lock()
    if stopped {
      lock.unlock()
      return
    }
    stopped = true
    generation += 1
    pending = 0
    lock.unlock()
    queue.sync {}
    sink.flushAndRemoveImage()
  }

  /// For tests: waits until every sample handed to the queue was handled.
  func drain() {
    queue.sync {}
  }

  // The feed's queue.
  private func enqueue(_ sample: CMSampleBuffer, keyframe: Bool, generation current: Int, flushFirst: Bool) {
    lock.lock()
    if stopped || current != generation {
      lock.unlock()
      return
    }
    pending -= 1
    lock.unlock()
    if sink.failed {
      // Flushing resets the layer; only a keyframe can start it again.
      sink.flush()
      if !keyframe {
        Self.log.warning("a tile's layer failed: it waits for a keyframe")
        lock.lock()
        generation += 1
        pending = 0
        let ask = !stopped && waitLocked()
        lock.unlock()
        if ask { onKeyframeNeeded() }
        return
      }
    } else if flushFirst {
      sink.flush()
    }
    sink.enqueue(sample)
  }

  // Under the lock: drop until a keyframe; whether to ask for one now.
  private func waitLocked() -> Bool {
    waitingForKeyframe = true
    let now = self.now()
    if let asked = keyframeAskedNs, now &- asked < Self.askAgainNs { return false }
    keyframeAskedNs = now
    return true
  }

  // Under the lock: the access unit as a sample, its format description
  // made or kept from its SPS and PPS; nil when it can't be shown.
  private func sampleLocked(_ bytes: UnsafeBufferPointer<UInt8>, keyframe: Bool) -> CMSampleBuffer? {
    let units = H264.units(bytes)
    if keyframe, let foundSps = H264.find(bytes, units, H264.sps) {
      let newSps = Array(bytes[foundSps])
      let newPps = H264.find(bytes, units, H264.pps).map { Array(bytes[$0]) } ?? pps
      if format == nil || newSps != sps || newPps != pps {
        guard let newPps, let made = makeFormat(newSps, newPps) else {
          Self.log.warning("a keyframe's SPS and PPS made no format description")
          return nil
        }
        formatChanged = format != nil
        format = made
        sps = newSps
        pps = newPps
        formatsMade += 1
      }
    }
    guard let format else { return nil }
    let size = H264.lengthPrefixedSize(bytes, units)
    guard size > 0 else { return nil }
    return Self.sample(bytes, units, size: size, format: format, keyframe: keyframe)
  }

  /// The SPS and PPS (without start codes) as the format description
  /// CoreMedia's samples need, with 4-byte lengths.
  static func formatDescription(sps: [UInt8], pps: [UInt8]) -> CMVideoFormatDescription? {
    guard !sps.isEmpty, !pps.isEmpty else { return nil }
    var format: CMFormatDescription?
    let status = sps.withUnsafeBufferPointer { spsBytes in
      pps.withUnsafeBufferPointer { ppsBytes -> OSStatus in
        let pointers: [UnsafePointer<UInt8>] = [spsBytes.baseAddress!, ppsBytes.baseAddress!]
        let sizes: [Int] = [spsBytes.count, ppsBytes.count]
        return CMVideoFormatDescriptionCreateFromH264ParameterSets(
          allocator: kCFAllocatorDefault,
          parameterSetCount: 2,
          parameterSetPointers: pointers,
          parameterSetSizes: sizes,
          nalUnitHeaderLength: 4,
          formatDescriptionOut: &format
        )
      }
    }
    return status == noErr ? format : nil
  }

  /// One sample: the units length-prefixed in a block of their own, shown
  /// as soon as it's decoded (a call shows the newest picture: no timing).
  static func sample(
    _ bytes: UnsafeBufferPointer<UInt8>, _ units: [Range<Int>], size: Int,
    format: CMVideoFormatDescription, keyframe: Bool
  ) -> CMSampleBuffer? {
    var block: CMBlockBuffer?
    guard CMBlockBufferCreateWithMemoryBlock(
      allocator: kCFAllocatorDefault,
      memoryBlock: nil,
      blockLength: size,
      blockAllocator: kCFAllocatorDefault,
      customBlockSource: nil,
      offsetToData: 0,
      dataLength: size,
      flags: kCMBlockBufferAssureMemoryNowFlag,
      blockBufferOut: &block
    ) == kCMBlockBufferNoErr, let block else { return nil }
    var memory: UnsafeMutablePointer<CChar>?
    guard CMBlockBufferGetDataPointer(
      block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: nil, dataPointerOut: &memory
    ) == kCMBlockBufferNoErr, let memory else { return nil }
    H264.writeLengthPrefixed(bytes, units, into: UnsafeMutableRawPointer(memory))

    var sample: CMSampleBuffer?
    var sampleSize = size
    guard CMSampleBufferCreateReady(
      allocator: kCFAllocatorDefault,
      dataBuffer: block,
      formatDescription: format,
      sampleCount: 1,
      sampleTimingEntryCount: 0,
      sampleTimingArray: nil,
      sampleSizeEntryCount: 1,
      sampleSizeArray: &sampleSize,
      sampleBufferOut: &sample
    ) == noErr, let sample else { return nil }
    if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
      CFArrayGetCount(attachments) > 0
    {
      let first = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
      CFDictionarySetValue(
        first,
        Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
        Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
      )
      if !keyframe {
        CFDictionarySetValue(
          first,
          Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
          Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
        )
      }
    }
    return sample
  }

  private func locked<T>(_ body: () -> T) -> T {
    lock.lock()
    defer { lock.unlock() }
    return body()
  }
}
