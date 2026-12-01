import XCTest

@testable import VideoViewCore

/// As TileSurfaceTest.kt on Android: a tile's feed, its view id and the
/// core, through the tile registry. Main-thread work runs at once here.
final class TilesTests: XCTestCase {
  private let journal = Journal()
  private lazy var native = FakeNative(journal)
  private let tiles = Tiles(onMain: { $0() })

  private func makeTile(_ name: String = "sink") -> (TileHost, FakeSink) {
    let sink = FakeSink(journal, name: name)
    let native = self.native
    let tile = TileHost(sink: sink, tiles: tiles, native: { native }, makeFormat: fakeFormat)
    return (tile, sink)
  }

  // Review Focus 1: the tile's view leaves its window (the grid scrolls,
  // the call sheet closes) while pictures arrive. Fails if the core hears
  // the view is gone before the feed stopped and the layer was cleared, or
  // if a picture still reaches the layer after.
  func test_a_removed_layer_stops_its_feed() throws {
    let (tile, sink) = makeTile()
    tile.setViewId(5)
    tile.attached()
    XCTAssertEqual(journal.all, ["ready 5"])
    tiles.decode(5, keyframeUnit(), keyframe: true)
    let feed = try XCTUnwrap(tile.feed)
    feed.drain()
    XCTAssertEqual(sink.enqueued.count, 1)

    tile.detached()
    XCTAssertEqual(journal.all, ["ready 5", "sink enqueue", "sink removed", "gone 5"])
    XCTAssertTrue(feed.isStopped)
    XCTAssertNil(tile.feed)
    tiles.decode(5, keyframeUnit(), keyframe: true)
    feed.drain()
    XCTAssertEqual(sink.enqueued.count, 1)

    // Back in a window: the same view again.
    tile.attached()
    XCTAssertEqual(journal.all.last, "ready 5")
  }

  // Fails if a second tile of the same track leaves the first one fed (two
  // layers decoding one track), or if the first one's going tells the core
  // the view is gone while the second still shows it.
  func test_a_second_tile_takes_the_view_over() {
    let (first, firstSink) = makeTile("first")
    let (second, secondSink) = makeTile("second")
    first.setViewId(7)
    first.attached()
    second.setViewId(7)
    second.attached()
    XCTAssertEqual(journal.all, ["ready 7", "first removed", "ready 7"])
    XCTAssertNil(first.feed)

    tiles.decode(7, keyframeUnit(), keyframe: true)
    second.feed?.drain()
    XCTAssertEqual(firstSink.enqueued.count, 0)
    XCTAssertEqual(secondSink.enqueued.count, 1)

    first.detached()
    XCTAssertEqual(journal.count("gone 7"), 0)
    second.detached()
    XCTAssertEqual(journal.count("gone 7"), 1)
  }

  // Fails if the core's release_view leaves the feed running, tells the
  // core what it already knows, or lets a later window revive the id.
  func test_a_released_view_stops_without_telling_the_core() {
    let (tile, _) = makeTile()
    tile.setViewId(3)
    tile.attached()
    tiles.release(3)
    XCTAssertNil(tile.feed)
    XCTAssertEqual(journal.all, ["ready 3", "sink removed"])

    tile.detached()
    tile.attached()
    XCTAssertEqual(journal.all, ["ready 3", "sink removed"])
  }

  func test_a_new_view_id_is_gone_then_ready() {
    let (tile, _) = makeTile()
    tile.setViewId(5)
    tile.attached()
    tile.setViewId(6)
    XCTAssertEqual(journal.all, ["ready 5", "sink removed", "gone 5", "ready 6"])
  }

  func test_a_tile_out_of_a_window_or_without_an_id_shows_nothing() {
    let (tile, _) = makeTile()
    tile.setViewId(5)
    XCTAssertNil(tile.feed)
    tile.setViewId(0)
    tile.attached()
    XCTAssertNil(tile.feed)
    XCTAssertEqual(journal.all, [])
    tile.setViewId(5)
    XCTAssertEqual(journal.all, ["ready 5"])
  }

  // Fails if a tile's lost keyframe request doesn't name its own view.
  func test_pictures_before_a_keyframe_ask_the_core_for_the_tiles_view() {
    let (tile, _) = makeTile()
    tile.setViewId(9)
    tile.attached()
    tiles.decode(9, pictureUnit, keyframe: false)
    XCTAssertEqual(journal.all, ["ready 9", "keyframe 9"])
  }
}
