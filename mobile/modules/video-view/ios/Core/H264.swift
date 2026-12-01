import Foundation

/// What a tile's feed reads in an access unit (Annex B, as the core hands it
/// over): its NAL units, where the SPS and PPS are, and the same units
/// length-prefixed, the way CoreMedia's H.264 samples carry them. The same
/// reading as H264.kt on Android.
enum H264 {
  static let sps: UInt8 = 7
  static let pps: UInt8 = 8
  static let accessUnitDelimiter: UInt8 = 9

  /// The NAL units of `bytes`, without their start codes (00 00 01 or
  /// 00 00 00 01). A four-byte start code's leading zero belongs to it, not
  /// to the unit before it; an empty unit is left out.
  static func units(_ bytes: UnsafeBufferPointer<UInt8>) -> [Range<Int>] {
    var found: [Range<Int>] = []
    var at = nextStart(bytes, from: 0)
    while let start = at {
      let payload = start + startLength(bytes, at: start)
      let next = nextStart(bytes, from: payload)
      var end = next ?? bytes.count
      while end > payload && bytes[end - 1] == 0 { end -= 1 }
      if end > payload { found.append(payload..<end) }
      at = next
    }
    return found
  }

  static func unitType(_ bytes: UnsafeBufferPointer<UInt8>, _ unit: Range<Int>) -> UInt8 {
    bytes[unit.lowerBound] & 0x1F
  }

  /// The first of `units` of this type, or nil.
  static func find(_ bytes: UnsafeBufferPointer<UInt8>, _ units: [Range<Int>], _ type: UInt8) -> Range<Int>? {
    units.first { unitType(bytes, $0) == type }
  }

  /// Whether a unit goes into a sample: the SPS and PPS go into the format
  /// description instead, and access unit delimiters nowhere.
  static func inSample(_ type: UInt8) -> Bool {
    type != sps && type != pps && type != accessUnitDelimiter
  }

  /// How many bytes the sample's units take length-prefixed.
  static func lengthPrefixedSize(_ bytes: UnsafeBufferPointer<UInt8>, _ units: [Range<Int>]) -> Int {
    var size = 0
    for unit in units where inSample(unitType(bytes, unit)) {
      size += 4 + unit.count
    }
    return size
  }

  /// Writes each of the sample's units as its length (4 bytes, big-endian)
  /// and then the unit as it is (emulation prevention bytes stay), into
  /// `out`, which holds at least `lengthPrefixedSize` bytes.
  static func writeLengthPrefixed(
    _ bytes: UnsafeBufferPointer<UInt8>, _ units: [Range<Int>], into out: UnsafeMutableRawPointer
  ) {
    guard let base = bytes.baseAddress else { return }
    var at = 0
    for unit in units where inSample(unitType(bytes, unit)) {
      let length = UInt32(unit.count)
      out.storeBytes(of: UInt8(truncatingIfNeeded: length >> 24), toByteOffset: at, as: UInt8.self)
      out.storeBytes(of: UInt8(truncatingIfNeeded: length >> 16), toByteOffset: at + 1, as: UInt8.self)
      out.storeBytes(of: UInt8(truncatingIfNeeded: length >> 8), toByteOffset: at + 2, as: UInt8.self)
      out.storeBytes(of: UInt8(truncatingIfNeeded: length), toByteOffset: at + 3, as: UInt8.self)
      at += 4
      (out + at).copyMemory(from: UnsafeRawPointer(base + unit.lowerBound), byteCount: unit.count)
      at += unit.count
    }
  }

  /// An access unit's sample bytes, length-prefixed (for tests: the feed
  /// writes straight into the sample's memory).
  static func lengthPrefixed(_ annexB: [UInt8]) -> [UInt8] {
    annexB.withUnsafeBufferPointer { bytes in
      let found = units(bytes)
      var out = [UInt8](repeating: 0, count: lengthPrefixedSize(bytes, found))
      out.withUnsafeMutableBytes { raw in
        if let address = raw.baseAddress { writeLengthPrefixed(bytes, found, into: address) }
      }
      return out
    }
  }

  // The next 00 00 01 at or after `from`; a 00 00 00 01 is found at its first zero.
  private static func nextStart(_ bytes: UnsafeBufferPointer<UInt8>, from: Int) -> Int? {
    var i = from
    while i + 2 < bytes.count {
      if bytes[i] == 0 && bytes[i + 1] == 0 {
        if bytes[i + 2] == 1 { return i }
        if bytes[i + 2] == 0 && i + 3 < bytes.count && bytes[i + 3] == 1 { return i }
      }
      i += 1
    }
    return nil
  }

  private static func startLength(_ bytes: UnsafeBufferPointer<UInt8>, at: Int) -> Int {
    bytes[at + 2] == 1 ? 3 : 4
  }
}
