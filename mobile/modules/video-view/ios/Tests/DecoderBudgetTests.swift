import XCTest

@testable import VideoViewCore

/// As DecoderBudgetTest.kt on Android: the budget alone, with tiles that
/// record what they were told.
final class DecoderBudgetTests: XCTestCase {
  private var events: [String] = []

  private final class Tile: DecoderClaimant {
    let name: String
    let budget: DecoderBudget
    let record: (String) -> Void
    var decoding = false
    var leaveWhenGranted = false

    init(_ name: String, _ budget: DecoderBudget, _ record: @escaping (String) -> Void) {
      self.name = name
      self.budget = budget
      self.record = record
    }

    @discardableResult
    func ask() -> Bool {
      decoding = budget.request(self)
      return decoding
    }

    func go() {
      decoding = false
      budget.leave(self)
    }

    func granted() {
      record("granted \(name)")
      if leaveWhenGranted {
        budget.leave(self)
      } else {
        decoding = true
      }
    }

    func paused() {
      record("paused \(name)")
      decoding = false
    }
  }

  private func tile(_ name: String, _ budget: DecoderBudget) -> Tile {
    Tile(name, budget) { [unowned self] in self.events.append($0) }
  }

  func test_the_app_decodes_four_at_most() {
    XCTAssertEqual(videoDecodersMax, 4)
  }

  // Phone P7, Task 8. Fails if a fifth tile gets a decoder of its own, or
  // isn't given one when another tile goes.
  func test_a_fifth_tile_waits_for_a_decoder() {
    let budget = DecoderBudget()
    let tiles = (1...5).map { tile("\($0)", budget) }
    XCTAssertEqual(tiles.map { $0.ask() }, [true, true, true, true, false])
    XCTAssertEqual(budget.held, 4)
    XCTAssertTrue(budget.isWaiting(tiles[4]))

    tiles[1].go()
    XCTAssertEqual(events, ["granted 5"])
    XCTAssertTrue(tiles[4].decoding)
    XCTAssertEqual(budget.held, 4)
    XCTAssertFalse(budget.isWaiting(tiles[4]))
  }

  // Fails if a freed decoder goes to the tile that asked last, not the one
  // that became visible first.
  func test_a_freed_decoder_goes_to_the_tile_that_waited_longest() {
    let budget = DecoderBudget(max: 1)
    let first = tile("first", budget)
    let second = tile("second", budget)
    let third = tile("third", budget)
    first.ask()
    second.ask()
    third.ask()
    first.go()
    XCTAssertEqual(events, ["granted second"])
    second.go()
    XCTAssertEqual(events, ["granted second", "granted third"])
  }

  // Fails if a tile that went while waiting is still given a decoder, or a
  // tile that can't take one keeps it from the next.
  func test_a_tile_that_went_is_not_given_a_decoder() {
    let budget = DecoderBudget(max: 1)
    let holder = tile("holder", budget)
    let gone = tile("gone", budget)
    let refusing = tile("refusing", budget)
    refusing.leaveWhenGranted = true
    let last = tile("last", budget)
    holder.ask()
    gone.ask()
    refusing.ask()
    last.ask()
    gone.go()
    holder.go()
    XCTAssertEqual(events, ["granted refusing", "granted last"])
    XCTAssertTrue(budget.holds(last))
    XCTAssertEqual(budget.held, 1)
  }

  // Phone P7, Task 8. Fails if a decoder keeps running in the background,
  // if one is handed out there, or if the foreground gives decoders back to
  // other tiles than those that had them.
  func test_the_background_stops_every_decoder_and_the_foreground_gives_them_back_in_order() {
    let budget = DecoderBudget(max: 2)
    let tiles = (1...3).map { tile("\($0)", budget) }
    for tile in tiles { tile.ask() }
    budget.setActive(false)
    XCTAssertEqual(events, ["paused 1", "paused 2"])
    XCTAssertEqual(budget.held, 0)
    XCTAssertTrue(tiles.allSatisfy { budget.isWaiting($0) })

    let late = tile("late", budget)
    XCTAssertFalse(late.ask())
    budget.setActive(false)
    XCTAssertEqual(events.count, 2)

    budget.setActive(true)
    XCTAssertEqual(events, ["paused 1", "paused 2", "granted 1", "granted 2"])
    XCTAssertTrue(budget.isWaiting(tiles[2]))
    XCTAssertTrue(budget.isWaiting(late))
  }

  // Fails if a tile that left its window in the background is granted a
  // decoder in the foreground.
  func test_a_tile_that_went_in_the_background_is_not_resumed() {
    let budget = DecoderBudget(max: 2)
    let kept = tile("kept", budget)
    let gone = tile("gone", budget)
    kept.ask()
    gone.ask()
    budget.setActive(false)
    gone.go()
    budget.setActive(true)
    XCTAssertEqual(events, ["paused kept", "paused gone", "granted kept"])
    XCTAssertEqual(budget.held, 1)
  }

  // Fails if the lifecycle tells its listeners twice for one change, or
  // not at all.
  func test_the_lifecycle_tells_each_change_once() {
    let lifecycle = VideoLifecycle()
    var heard: [Bool] = []
    lifecycle.addListener { heard.append($0) }
    lifecycle.set(false)
    lifecycle.set(false)
    lifecycle.set(true)
    XCTAssertEqual(heard, [false, true])
    XCTAssertTrue(lifecycle.active)
  }
}
