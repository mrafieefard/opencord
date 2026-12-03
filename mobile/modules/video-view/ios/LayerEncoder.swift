import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox
import os

/// One layer's H.264 encoder (phone P7, Task 10), as LayerEncoder.kt: a
/// VTCompressionSession fed the camera's IOSurface-backed pixel buffers as
/// they are (no copy), real time, Baseline, AverageBitRate from the
/// transport, a keyframe at the start and on request only. Each encoded
/// picture goes to `output` in Annex B, a keyframe with its SPS and PPS
/// first.
///
/// Told on the sender's queue; VideoToolbox calls the output on its own.
final class LayerEncoder: LayerEncoding {
  typealias Picture = CVPixelBuffer
  typealias Output = (_ layer: Int, _ keyframe: Bool, _ width: Int, _ height: Int, _ capturedNs: Int64, _ annexB: Data) -> Void

  private static let log = Logger(subsystem: "dev.opencord.video", category: "OpencordCamera")

  let layer: Int
  let width: Int
  let height: Int
  private let session: VTCompressionSession
  private let output: Output
  // `invalid` and handing a picture on are under it, so nothing reaches
  // the core once invalidate() has returned.
  private let lock = NSLock()
  private var invalid = false

  init?(layer: Int, width: Int, height: Int, fps: Int, bitrate: Int, output: @escaping Output) {
    var made: VTCompressionSession?
    let status = VTCompressionSessionCreate(
      allocator: nil,
      width: Int32(width),
      height: Int32(height),
      codecType: kCMVideoCodecType_H264,
      encoderSpecification: nil,
      imageBufferAttributes: nil,
      compressedDataAllocator: nil,
      outputCallback: nil,
      refcon: nil,
      compressionSessionOut: &made)
    guard status == noErr, let made else {
      LayerEncoder.log.error("layer \(layer)'s session could not be made: \(status)")
      return nil
    }
    self.layer = layer
    self.width = width
    self.height = height
    self.session = made
    self.output = output
    set(kVTCompressionPropertyKey_RealTime, kCFBooleanTrue)
    set(kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_Baseline_AutoLevel)
    set(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)
    set(kVTCompressionPropertyKey_AverageBitRate, NSNumber(value: bitrate))
    set(kVTCompressionPropertyKey_ExpectedFrameRate, NSNumber(value: fps))
    // An hour, as the desktop's encoder: keyframes at the start and when
    // the transport asks.
    set(kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, NSNumber(value: 3600))
    VTCompressionSessionPrepareToEncodeFrames(made)
    LayerEncoder.log.info("layer \(layer) encodes \(width)x\(height) at \(fps) fps, \(bitrate) bps")
  }

  private func set(_ key: CFString, _ value: CFTypeRef) {
    let status = VTSessionSetProperty(session, key: key, value: value)
    if status != noErr {
      LayerEncoder.log.warning("layer \(self.layer): property \(key as String) refused: \(status)")
    }
  }

  func setBitrate(_ bitrate: Int) {
    set(kVTCompressionPropertyKey_AverageBitRate, NSNumber(value: bitrate))
  }

  func encode(_ picture: CVPixelBuffer, at time: CMTime, forceKeyframe: Bool) {
    lock.lock()
    let gone = invalid
    lock.unlock()
    if gone { return }
    let properties: CFDictionary? =
      forceKeyframe ? [kVTEncodeFrameOptionKey_ForceKeyFrame as String: true] as CFDictionary : nil
    let status = VTCompressionSessionEncodeFrame(
      session,
      imageBuffer: picture,
      presentationTimeStamp: time,
      duration: .invalid,
      frameProperties: properties,
      infoFlagsOut: nil
    ) { [weak self] status, _, sample in
      guard let self, status == noErr, let sample else { return }
      self.encoded(sample)
    }
    if status != noErr {
      LayerEncoder.log.warning("layer \(self.layer) could not encode a picture: \(status)")
    }
  }

  private func encoded(_ sample: CMSampleBuffer) {
    guard let block = CMSampleBufferGetDataBuffer(sample),
      let format = CMSampleBufferGetFormatDescription(sample)
    else { return }
    let keyframe = LayerEncoder.isKeyframe(sample)
    var sets: [Data] = []
    var lengthSize: Int32 = 4
    if keyframe {
      var count = 0
      CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
        format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
        parameterSetCountOut: &count, nalUnitHeaderLengthOut: &lengthSize)
      for index in 0..<count {
        var pointer: UnsafePointer<UInt8>?
        var size = 0
        if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
          format, parameterSetIndex: index, parameterSetPointerOut: &pointer, parameterSetSizeOut: &size,
          parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let pointer
        {
          sets.append(Data(bytes: pointer, count: size))
        }
      }
    } else {
      CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
        format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
        parameterSetCountOut: nil, nalUnitHeaderLengthOut: &lengthSize)
    }
    // VideoToolbox's samples are one contiguous block in practice; a
    // fragmented one is copied out first.
    var annexB: Data?
    var lengthAt = 0
    var total = 0
    var pointer: UnsafeMutablePointer<CChar>?
    if CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: &lengthAt, totalLengthOut: &total, dataPointerOut: &pointer) == kCMBlockBufferNoErr,
      let pointer, lengthAt == total
    {
      annexB = AnnexB.from(
        lengthPrefixed: UnsafeRawBufferPointer(start: pointer, count: total), lengthSize: Int(lengthSize), parameterSets: sets)
    } else {
      total = CMBlockBufferGetDataLength(block)
      var bytes = [UInt8](repeating: 0, count: total)
      if CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: total, destination: &bytes) == kCMBlockBufferNoErr {
        annexB = bytes.withUnsafeBytes {
          AnnexB.from(lengthPrefixed: $0, lengthSize: Int(lengthSize), parameterSets: sets)
        }
      }
    }
    guard let annexB else { return }
    let time = CMSampleBufferGetPresentationTimeStamp(sample)
    let capturedNs = Int64(CMTimeConvertScale(time, timescale: 1_000_000_000, method: .default).value)
    lock.lock()
    defer { lock.unlock() }
    if invalid { return }
    output(layer, keyframe, width, height, capturedNs, annexB)
  }

  private static func isKeyframe(_ sample: CMSampleBuffer) -> Bool {
    guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]],
      let first = attachments.first
    else { return true }
    return (first[kCMSampleAttachmentKey_NotSync] as? Bool) != true
  }

  func invalidate() {
    lock.lock()
    invalid = true
    lock.unlock()
    VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
    VTCompressionSessionInvalidate(session)
  }
}
