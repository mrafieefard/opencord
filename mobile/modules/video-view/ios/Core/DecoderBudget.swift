import Foundation

/// At most this many tiles decode at once in the whole app (phone P7, Task 8).
let videoDecodersMax = 4

/// A tile, as the budget sees it.
protocol DecoderClaimant: AnyObject {
  /// A decoder is yours now: start it (or give it back with `leave`).
  func granted()
  /// The app left the foreground: stop your decoder and tell the core. You
  /// are still in the queue (don't `leave`) and will be `granted` again.
  func paused()
}

/// Who decodes, as DecoderBudget.kt. A tile in a window with a view id asks
/// for a decoder (`request`); the first `max` get one, the others wait in
/// the order they asked (the order they became visible), and a freed
/// decoder goes to the one that has waited longest (`granted`).
///
/// In the background (`setActive(false)`) nobody decodes: every holder is
/// told to stop (`paused`) and goes back to the head of the queue, in the
/// order it held, ahead of those already waiting. Back in the foreground,
/// decoders are handed out again in that order.
///
/// Main thread only (tiles are), so it takes no lock.
final class DecoderBudget {
  /// The app's decoders, shared by every tile; VideoLifecycle stops them
  /// all in the background.
  static let shared: DecoderBudget = {
    let budget = DecoderBudget()
    VideoLifecycle.shared.addListener { [weak budget] active in budget?.setActive(active) }
    budget.setActive(VideoLifecycle.shared.active)
    return budget
  }()

  private let max: Int
  // Holders in the order they got a decoder, waiters in the order they asked.
  private var holders: [DecoderClaimant] = []
  private var waiting: [DecoderClaimant] = []

  /// False while the app is in the background.
  private(set) var active = true

  init(max: Int = videoDecodersMax) {
    self.max = max
  }

  /// How many decoders are handed out now.
  var held: Int { holders.count }

  func holds(_ claimant: DecoderClaimant) -> Bool { holders.contains { $0 === claimant } }

  func isWaiting(_ claimant: DecoderClaimant) -> Bool { waiting.contains { $0 === claimant } }

  /// True when `claimant` has a decoder now. Otherwise it waits, and is
  /// `granted` one when one is free (and the app is in front).
  func request(_ claimant: DecoderClaimant) -> Bool {
    if holds(claimant) { return true }
    if isWaiting(claimant) { return false }
    if active && holders.count < max && waiting.isEmpty {
      holders.append(claimant)
      return true
    }
    waiting.append(claimant)
    return false
  }

  /// `claimant` needs no decoder now (it left its window or lost its id):
  /// its decoder goes to the one that waited longest, or its place in the
  /// queue is given up. Call it after the decoder has stopped.
  func leave(_ claimant: DecoderClaimant) {
    waiting.removeAll { $0 === claimant }
    let before = holders.count
    holders.removeAll { $0 === claimant }
    if holders.count != before { grantWaiting() }
  }

  func setActive(_ active: Bool) {
    if active == self.active { return }
    self.active = active
    if active {
      grantWaiting()
      return
    }
    let stopped = holders
    holders = []
    waiting = stopped + waiting
    for claimant in stopped { claimant.paused() }
  }

  private func grantWaiting() {
    while active && holders.count < max, let next = waiting.first {
      waiting.removeFirst()
      holders.append(next)
      // It may leave at once (it left its window meanwhile); the loop then
      // goes on to the next.
      next.granted()
    }
  }
}
