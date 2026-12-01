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
/// Tiles.kt. A feed runs while the tile is in a window and has an id. When
/// either goes, the feed is stopped **first** (nothing more reaches the
/// layer, and its picture is cleared), and only then the core hears that
/// the view is gone.
final class TileHost {
  private let sink: SampleSink
  private let tiles: Tiles
  private let native: () -> VideoNative?
  private let now: () -> UInt64
  private let makeFormat: TileFeed.MakeFormat
  private var viewId: Int64 = 0
  private var inWindow = false

  /// The running feed; nil while the tile shows nothing.
  private(set) var feed: TileFeed?

  init(
    sink: SampleSink,
    tiles: Tiles = .shared,
    native: @escaping () -> VideoNative? = { Tiles.native },
    now: @escaping () -> UInt64 = TileFeed.monotonicNs,
    makeFormat: @escaping TileFeed.MakeFormat = TileFeed.formatDescription
  ) {
    self.sink = sink
    self.tiles = tiles
    self.native = native
    self.now = now
    self.makeFormat = makeFormat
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

  private func start() {
    guard inWindow, viewId > 0, feed == nil else { return }
    let id = viewId
    let native = self.native
    let feed = TileFeed(sink: sink, label: "dev.opencord.video-tile-\(id)", now: now, makeFormat: makeFormat) {
      native()?.requestKeyframe(id)
    }
    self.feed = feed
    if let before = tiles.bind(id, self, feed), before !== self { before.takenOver() }
    native()?.viewReady(id)
  }

  private func stop(tellCore: Bool) {
    guard let feed else { return }
    let id = viewId
    self.feed = nil
    tiles.unbind(id, self)
    feed.stop()
    if tellCore { native()?.viewGone(id) }
  }
}
