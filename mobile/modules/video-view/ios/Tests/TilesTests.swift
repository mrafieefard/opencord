import XCTest

@testable import VideoViewCore

/// As TileSurfaceTest.kt on Android: a tile's feed, its view id and the
/// core, through the tile registry. Main-thread work runs at once here.
final class TilesTests: XCTestCase {
  private let journal = Journal()
  private lazy var native = FakeNative(journal)
  private let tiles = Tiles(onMain: { $0() })
  // Each test's own: the app's shared one would carry tiles across tests.
  private let budget = DecoderBudget()
  private var said: [Int64: [Bool]] = [:]

  private func makeTile(_ name: String = "sink", id: Int64 = 0) -> (TileHost, FakeSink) {
    let sink = FakeSink(journal, name: name)
    let native = self.native
    let tile = TileHost(
      sink: sink, tiles: tiles, budget: budget, native: { native }, makeFormat: fakeFormat,
      onWaiting: { [unowned self] waiting in self.said[id, default: []].append(waiting) }
    )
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

  // Phone P7, Task 8, as TileSurfaceTest.kt. Fails if a fifth tile starts
  // a feed of its own (more hardware decoders than the phone has stall
  // them all), if it doesn't say it is waiting (React Native then shows a
  // blank tile, not the avatar), if the core is told it is ready before it
  // decodes, or if it isn't given the decoder another tile frees, after
  // that tile's feed stopped and the core heard it went.
  func test_a_fifth_tile_waits_for_a_decoder() {
    let made = (1...5).map { makeTile("sink\($0)", id: Int64($0)) }
    for (index, (tile, _)) in made.enumerated() {
      tile.setViewId(Int64(index + 1))
      tile.attached()
    }
    XCTAssertEqual(journal.all, ["ready 1", "ready 2", "ready 3", "ready 4"])
    XCTAssertEqual(made.filter { $0.0.feed != nil }.count, 4)
    XCTAssertNil(made[4].0.feed)
    XCTAssertTrue(made[4].0.waiting)
    XCTAssertEqual(said, [5: [true]])

    made[0].0.detached()
    XCTAssertEqual(journal.all, ["ready 1", "ready 2", "ready 3", "ready 4", "sink1 removed", "gone 1", "ready 5"])
    XCTAssertNotNil(made[4].0.feed)
    XCTAssertFalse(made[4].0.waiting)
    XCTAssertEqual(said[5], [true, false])
    XCTAssertEqual(budget.held, 4)

    // The tile that got it draws the core's pictures.
    tiles.decode(5, keyframeUnit(), keyframe: true)
    made[4].0.feed?.drain()
    XCTAssertEqual(made[4].1.enqueued.count, 1)
    for (tile, _) in made { tile.detached() }
    XCTAssertEqual(budget.held, 0)
  }

  // Phone P7, Task 8. Fails if a feed keeps running in the background (iOS
  // fails the display layer there), if the core keeps sending pictures to a
  // view whose feed stopped, or if, back in front, the tile doesn't feed
  // again and the core isn't told the view is ready (it asks the track for
  // a keyframe then: video_bridge.rs view_ready -> keyframe_needed).
  func test_the_background_stops_decoders_and_the_foreground_asks_for_keyframes() throws {
    let (tile, sink) = makeTile()
    tile.setViewId(5)
    tile.attached()
    let before = try XCTUnwrap(tile.feed)

    budget.setActive(false)
    XCTAssertTrue(before.isStopped)
    XCTAssertNil(tile.feed)
    XCTAssertEqual(journal.all, ["ready 5", "sink removed", "gone 5"])
    tiles.decode(5, keyframeUnit(), keyframe: true)
    XCTAssertEqual(sink.enqueued.count, 0)

    budget.setActive(true)
    XCTAssertEqual(journal.all, ["ready 5", "sink removed", "gone 5", "ready 5"])
    let after = try XCTUnwrap(tile.feed)
    tiles.decode(5, keyframeUnit(), keyframe: true)
    after.drain()
    XCTAssertEqual(sink.enqueued.count, 1)
  }
}
