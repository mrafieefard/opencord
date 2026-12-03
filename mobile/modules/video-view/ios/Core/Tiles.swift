import CoreMedia
import Foundation

/// The core's functions a tile calls (opencord_video.h, through
/// Bridge.swift); tests put a recorder here.
protocol VideoNative: AnyObject {
  func viewReady(_ viewId: Int64)
  func viewGone(_ viewId: Int64)
  func requestKeyframe(_ viewId: Int64)
}

/// The tiles showing a view id now, for the core's callbacks: one tile per
/// id (a second tile of the same track takes it over), as Tiles.kt.
final class Tiles {
  static let shared = Tiles()

  /// The core, once Bridge.install() registered with it; nil before (and in
  /// tests), when tiles tell no one.
  static var native: VideoNative?

  private struct Shown {
    let tile: TileHost
    let feed: TileFeed
  }

  private let lock = NSLock()
  private var shown: [Int64: Shown] = [:]
  private let onMain: (@escaping () -> Void) -> Void

  /// `onMain` runs tiles' work on the main thread (tests run it at once).
  init(onMain: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) }) {
    self.onMain = onMain
  }

  /// Shows `viewId` in `tile`; the tile that showed it before, if any.
  func bind(_ viewId: Int64, _ tile: TileHost, _ feed: TileFeed) -> TileHost? {
    lock.lock()
    defer { lock.unlock() }
    let before = shown[viewId]?.tile
    shown[viewId] = Shown(tile: tile, feed: feed)
    return before
  }

  /// Forgets `viewId` if `tile` still shows it.
  func unbind(_ viewId: Int64, _ tile: TileHost) {
    lock.lock()
    defer { lock.unlock() }
    if shown[viewId]?.tile === tile { shown[viewId] = nil }
  }

  /// The core's decode: the view's feed takes the access unit, or nothing does.
  func decode(_ viewId: Int64, keyframe: Bool, data: UnsafePointer<UInt8>?, count: Int) {
    lock.lock()
    let feed = shown[viewId]?.feed
    lock.unlock()
    feed?.push(keyframe: keyframe, data: data, count: count)
  }

  /// The core's release_view: the view's track went.
  func release(_ viewId: Int64) {
    lock.lock()
    let tile = shown[viewId]?.tile
    lock.unlock()
    guard let tile else { return }
    onMain { tile.released(viewId) }
  }
}

/// One tile's layer and view id, on the main thread, as TileSurface in
/// Tiles.kt. While the tile is in a window and has an id it asks the
/// `budget` for a decoder (here a feed into its display layer, which
/// decodes in hardware); until it has one it is `waiting` (`onWaiting`:
/// React Native shows the avatar over it) and the core hears nothing. When
/// the window or the id goes, the feed is stopped **first** (nothing more
/// reaches the layer, and its picture is cleared), then the core hears that
/// the view is gone, and only then is the decoder given to the tile that
/// waited longest.
final class TileHost: DecoderClaimant {
  private let sink: SampleSink
  private let tiles: Tiles
  private let budget: DecoderBudget
  private let native: () -> VideoNative?
  private let now: () -> UInt64
  private let makeFormat: TileFeed.MakeFormat
  private let onWaiting: (Bool) -> Void
  private var viewId: Int64 = 0
  private var inWindow = false
  // In the budget: holding a decoder or waiting for one.
  private var asked = false

  /// What `onWaiting` last said.
  private(set) var waiting = false

  /// The running feed; nil while the tile shows nothing.
  private(set) var feed: TileFeed?

  init(
    sink: SampleSink,
    tiles: Tiles = .shared,
    budget: DecoderBudget = .shared,
    native: @escaping () -> VideoNative? = { Tiles.native },
    now: @escaping () -> UInt64 = TileFeed.monotonicNs,
    makeFormat: @escaping TileFeed.MakeFormat = TileFeed.formatDescription,
    onWaiting: @escaping (Bool) -> Void = { _ in }
  ) {
    self.sink = sink
    self.tiles = tiles
    self.budget = budget
    self.native = native
    self.now = now
    self.makeFormat = makeFormat
    self.onWaiting = onWaiting
  }

  /// The view id from the core's VideoTrackAdded; 0 shows nothing.
  func setViewId(_ id: Int64) {
    if id == viewId { return }
    stop(tellCore: true)
    viewId = id
    start()
  }

  /// The tile's view went into a window.
  func attached() {
    inWindow = true
    start()
  }

  /// The tile's view left its window (or is going).
  func detached() {
    stop(tellCore: true)
    inWindow = false
  }

  /// The core released the view (its track went) while this tile shows it.
  func released(_ id: Int64) {
    if id != viewId { return }
    stop(tellCore: false)
    // Ids aren't used again: coming back to a window mustn't revive it.
    viewId = 0
  }

  /// Another tile took the view over: stop without telling the core.
  private func takenOver() {
    stop(tellCore: false)
  }

  func granted() {
    guard canDecode else {
      asked = false
      budget.leave(self)
      return
    }
    begin()
  }

  // The app left the foreground: the feed stops and the core stops sending
  // pictures to the view; the tile stays in the queue and the core asks for
  // a keyframe (viewReady) when it is granted again.
  func paused() {
    end(tellCore: true)
    setWaiting(true)
  }

  private var canDecode: Bool { inWindow && viewId > 0 }

  private func start() {
    guard !asked, feed == nil, canDecode else { return }
    asked = true
    if budget.request(self) {
      begin()
    } else {
      setWaiting(true)
    }
  }

  private func begin() {
    let id = viewId
    let native = self.native
    let feed = TileFeed(sink: sink, label: "dev.opencord.video-tile-\(id)", now: now, makeFormat: makeFormat) {
      native()?.requestKeyframe(id)
    }
    self.feed = feed
    setWaiting(false)
    if let before = tiles.bind(id, self, feed), before !== self { before.takenOver() }
    // The core asks the track for a keyframe for a view that is ready.
    native()?.viewReady(id)
  }

  /// Stops the feed, first, then tells the core; the budget isn't touched.
  private func end(tellCore: Bool) {
    guard let feed else { return }
    let id = viewId
    self.feed = nil
    tiles.unbind(id, self)
    feed.stop()
    if tellCore { native()?.viewGone(id) }
  }

  private func stop(tellCore: Bool) {
    end(tellCore: tellCore)
    setWaiting(false)
    if asked {
      asked = false
      // Last: the freed decoder may start another tile at once.
      budget.leave(self)
    }
  }

  private func setWaiting(_ waiting: Bool) {
    if waiting == self.waiting { return }
    self.waiting = waiting
    onWaiting(waiting)
  }
}
