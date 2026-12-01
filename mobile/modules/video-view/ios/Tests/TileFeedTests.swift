import CoreMedia
import XCTest

@testable import VideoViewCore

final class TileFeedTests: XCTestCase {
  private let journal = Journal()
  private lazy var sink = FakeSink(journal)
  private let clock = Clock()
  private var asked = 0

  private func makeFeed(makeFormat: @escaping TileFeed.MakeFormat = fakeFormat) -> TileFeed {
    TileFeed(sink: sink, label: "test-feed", now: clock.now, makeFormat: makeFormat) { [unowned self] in
      self.asked += 1
    }
  }

  // Fails if CoreMedia isn't given the SPS and PPS without start codes, or
  // with another length size than the samples' 4 bytes: the layer would
  // then decode nothing.
  func test_a_keyframe_builds_a_format_description() throws {
    let format = try XCTUnwrap(TileFeed.formatDescription(sps: H264Tests.high1920x1080, pps: H264Tests.pps))
    XCTAssertEqual(CMFormatDescriptionGetMediaSubType(format), kCMVideoCodecType_H264)
    var count = 0
    var lengthSize: Int32 = 0
    XCTAssertEqual(
      CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
        format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
        parameterSetCountOut: &count, nalUnitHeaderLengthOut: &lengthSize
      ),
      0
    )
    XCTAssertEqual(count, 2)
    XCTAssertEqual(lengthSize, 4)
    // Not checked on a Mac before it was written: CoreMedia is expected to
    // apply the SPS's cropping (1088 coded rows, 1080 shown).
    let size = CMVideoFormatDescriptionGetPresentationDimensions(format, usePixelAspectRatio: false, useCleanAperture: true)
    XCTAssertEqual(size.width, 1920)
    XCTAssertEqual(size.height, 1080)

    // Through a feed: the keyframe's sample carries that format and only
    // its slice, shown at once; the next picture is marked as not a keyframe.
    let feed = makeFeed(makeFormat: TileFeed.formatDescription)
    feed.push(keyframeUnit(), keyframe: true)
    feed.push(pictureUnit, keyframe: false)
    feed.drain()
    XCTAssertEqual(sink.enqueued.count, 2)
    let first = sink.enqueued[0]
    let firstFormat = try XCTUnwrap(CMSampleBufferGetFormatDescription(first))
    XCTAssertTrue(CMFormatDescriptionEqual(firstFormat, otherFormatDescription: format))
    XCTAssertEqual(bytes(of: first), join([[0, 0, 0, 6], H264Tests.slice]))
    XCTAssertTrue(attachment(first, kCMSampleAttachmentKey_DisplayImmediately))
    XCTAssertFalse(attachment(first, kCMSampleAttachmentKey_NotSync))
    XCTAssertEqual(bytes(of: sink.enqueued[1]), join([[0, 0, 0, 6], pictureSlice]))
    XCTAssertTrue(attachment(sink.enqueued[1], kCMSampleAttachmentKey_NotSync))
    XCTAssertEqual(asked, 0)
  }

  // Fails if pictures before the first keyframe reach the layer, or if a
  // lost keyframe request is never made again (the tile would stay empty).
  func test_until_a_keyframe_pictures_are_dropped_and_a_keyframe_is_asked_for_again_each_second() {
    let feed = makeFeed()
    feed.push(pictureUnit, keyframe: false)
    XCTAssertEqual(asked, 1)
    clock.advance(ms: 500)
    feed.push(pictureUnit, keyframe: false)
    XCTAssertEqual(asked, 1, "asked again within a second")
    clock.advance(ms: 600)
    feed.push(pictureUnit, keyframe: false)
    XCTAssertEqual(asked, 2, "a request can be lost: ask again after a second")
    feed.drain()
    XCTAssertEqual(sink.enqueued.count, 0)

    feed.push(keyframeUnit(), keyframe: true)
    feed.push(pictureUnit, keyframe: false)
    feed.drain()
    XCTAssertEqual(sink.enqueued.count, 2)
    XCTAssertEqual(asked, 2)
  }

  // Fails if a failed layer is fed on (it shows nothing until flushed) or
  // if it starts again from a picture that isn't a keyframe.
  func test_a_failed_layer_is_flushed_and_waits_for_a_keyframe() {
    let feed = makeFeed()
    feed.push(keyframeUnit(), keyframe: true)
    feed.drain()
    sink.fail()
    feed.push(pictureUnit, keyframe: false)
    feed.drain()
    XCTAssertEqual(journal.all, ["sink enqueue", "sink flush"])
    XCTAssertEqual(asked, 1)
    feed.push(pictureUnit, keyframe: false)
    feed.drain()
    XCTAssertEqual(sink.enqueued.count, 1, "a picture after the failure, before a keyframe")

    feed.push(keyframeUnit(), keyframe: true)
    feed.drain()
    XCTAssertEqual(sink.enqueued.count, 2)
  }

  // Fails if a keyframe with another SPS (a layer switch: another size)
  // keeps the old format, or if the layer isn't flushed before it.
  func test_a_new_sps_makes_a_new_format_and_the_layer_is_flushed_first() {
    let feed = makeFeed()
    feed.push(keyframeUnit(), keyframe: true)
    feed.push(keyframeUnit(), keyframe: true)
    feed.drain()
    XCTAssertEqual(feed.formatCount, 1, "the same SPS keeps its format")
    XCTAssertEqual(journal.all, ["sink enqueue", "sink enqueue"])

    feed.push(keyframeUnit(sps: H264Tests.main640x360), keyframe: true)
    feed.drain()
    XCTAssertEqual(feed.formatCount, 2)
    XCTAssertEqual(journal.all, ["sink enqueue", "sink enqueue", "sink flush", "sink enqueue"])
    let last = sink.enqueued[2]
    let dimensions = CMVideoFormatDescriptionGetDimensions(CMSampleBufferGetFormatDescription(last)!)
    XCTAssertEqual(Int(dimensions.width), H264Tests.main640x360.count)
  }

  // Fails if pictures pile up without limit behind a slow layer, or if the
  // keyframe that ends the gap waits behind the pictures it replaces.
  func test_too_many_waiting_pictures_drop_to_the_next_keyframe() {
    let feed = makeFeed()
    let gates = sink.holdNextEnqueue()
    feed.push(keyframeUnit(), keyframe: true)
    gates.entered.wait()  // the layer is busy with the keyframe
    for _ in 0..<TileFeed.pool {
      feed.push(pictureUnit, keyframe: false)
    }
    XCTAssertEqual(asked, 0)
    feed.push(pictureUnit, keyframe: false)
    XCTAssertEqual(asked, 1, "one too many: wait for a keyframe")
    feed.push(keyframeUnit(), keyframe: true)
    gates.release.signal()
    feed.drain()
    XCTAssertEqual(sink.enqueued.count, 2, "the first keyframe and the one after the gap, nothing between")
  }

  // Fails if a stopped feed still reaches its layer or leaves its picture.
  func test_a_stopped_feed_takes_nothing() {
    let feed = makeFeed()
    feed.push(keyframeUnit(), keyframe: true)
    feed.drain()
    feed.stop()
    XCTAssertEqual(journal.all, ["sink enqueue", "sink removed"])
    feed.push(keyframeUnit(), keyframe: true)
    feed.drain()
    XCTAssertEqual(sink.enqueued.count, 1)
    XCTAssertTrue(feed.isStopped)
  }
}
