import XCTest

@testable import VideoViewCore

/// As H264Test.kt on Android, plus the length-prefixed samples iOS needs.
final class H264Tests: XCTestCase {
  // From x264 (ffmpeg's testsrc, one picture each), as H264Test.kt.
  static let high1920x1080 = hex("67640028acd940780227e5c044000003000400000300f03c60c658")
  static let main640x360 = hex("674d401eeca05017fcb80880000003008000001e078b16cb")
  static let pps = hex("68ebe3cb22c0")
  static let slice = hex("6588840021ff")

  // Fails if a start code's length or a unit's end is wrong: the SPS
  // compared for a new format would then never match itself.
  func test_the_sps_and_pps_are_found_in_an_access_unit() {
    let unit = join([start4, Self.main640x360, start3, Self.pps, start4, Self.slice])
    unit.withUnsafeBufferPointer { bytes in
      let units = H264.units(bytes)
      XCTAssertEqual(units.count, 3)
      let sps = H264.find(bytes, units, H264.sps)
      XCTAssertEqual(sps?.lowerBound, 4)
      XCTAssertEqual(sps.map { Array(bytes[$0]) }, Self.main640x360)
      XCTAssertEqual(H264.find(bytes, units, H264.pps).map { Array(bytes[$0]) }, Self.pps)
    }
  }

  func test_a_picture_without_an_sps_has_none() {
    let unit = join([start4, hex("4188840021ff")])
    unit.withUnsafeBufferPointer { bytes in
      XCTAssertNil(H264.find(bytes, H264.units(bytes), H264.sps))
    }
  }

  // Fails if a unit keeps its start code, the next four-byte start code's
  // leading zero, the SPS, PPS or delimiter, if lengths aren't big-endian,
  // or if emulation prevention bytes (00 00 03) are taken out.
  func test_annex_b_becomes_length_prefixed() {
    let delimiter = hex("09f0")
    let second = hex("4188000003010203")
    let unit = join([start4, delimiter, start4, Self.high1920x1080, start4, Self.pps, start4, Self.slice, start3, second])
    XCTAssertEqual(H264.lengthPrefixed(unit), join([[0, 0, 0, 6], Self.slice, [0, 0, 0, 8], second]))
  }

  func test_a_long_units_length_is_big_endian() {
    let long = join([[0x65], [UInt8](repeating: 0x11, count: 299)])
    XCTAssertEqual(H264.lengthPrefixed(join([start3, long])), join([[0, 0, 1, 44], long]))
  }

  func test_nothing_but_parameter_sets_is_an_empty_sample() {
    let unit = join([start4, Self.main640x360, start4, Self.pps])
    XCTAssertEqual(H264.lengthPrefixed(unit), [])
    XCTAssertEqual(H264.lengthPrefixed([]), [])
    XCTAssertEqual(H264.lengthPrefixed([0, 0, 0, 1]), [])
  }
}

let start3: [UInt8] = [0, 0, 1]
let start4: [UInt8] = [0, 0, 0, 1]

func join(_ parts: [[UInt8]]) -> [UInt8] {
  Array(parts.joined())
}

func hex(_ text: String) -> [UInt8] {
  var bytes: [UInt8] = []
  var index = text.startIndex
  while index < text.endIndex {
    let next = text.index(index, offsetBy: 2)
    bytes.append(UInt8(text[index..<next], radix: 16)!)
    index = next
  }
  return bytes
}
