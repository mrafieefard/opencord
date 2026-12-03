import AVFoundation
import CoreMedia
import ExpoModulesCore
import UIKit

/// One track's video tile: an AVSampleBufferDisplayLayer decodes the
/// track's H.264 in hardware and draws it, never through Swift's own code,
/// React Native or the core. `cover` fills the tile and crops; `contain`
/// shows the whole picture, as on Android.
class VideoTileView: ExpoView {
  private let displayLayer: AVSampleBufferDisplayLayer = {
    let layer = AVSampleBufferDisplayLayer()
    layer.videoGravity = .resizeAspectFill
    return layer
  }()

  /// `{ waiting }`: the tile has no decoder (DecoderBudget: at most
  /// videoDecodersMax decode at once) and React Native draws the avatar
  /// over it, or it has one again.
  let onWaiting = EventDispatcher()

  private lazy var tile = TileHost(
    sink: DisplayLayerSink(displayLayer),
    onWaiting: { [weak self] waiting in self?.onWaiting(["waiting": waiting]) }
  )

  /// The decimal view id from the core's VideoTrackAdded; empty or not a
  /// number shows nothing.
  func setViewId(_ id: String) {
    let parsed = Int64(id) ?? 0
    tile.setViewId(parsed > 0 ? parsed : 0)
  }

  func setFit(_ fit: String) {
    displayLayer.videoGravity = fit == "contain" ? .resizeAspect : .resizeAspectFill
  }

  // In a window, the tile shows its view; out of one (scrolled away, the
  // sheet closed), the feed stops first and the core hears the view is
  // gone after.
  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window != nil {
      placeLayer()
      tile.attached()
    } else {
      tile.detached()
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    placeLayer()
  }

  // React Native lays out this view, not its layer: the layer is placed here.
  private func placeLayer() {
    if displayLayer.superlayer == nil {
      clipsToBounds = true
      layer.addSublayer(displayLayer)
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    displayLayer.frame = bounds
    CATransaction.commit()
  }
}

/// The tile's layer as its feed's sink. The layer API is deprecated from
/// iOS 18 (sampleBufferRenderer) but still works; the app supports 16.4.
private final class DisplayLayerSink: SampleSink {
  private let layer: AVSampleBufferDisplayLayer

  init(_ layer: AVSampleBufferDisplayLayer) {
    self.layer = layer
  }

  var failed: Bool { layer.status == .failed }

  func enqueue(_ sample: CMSampleBuffer) {
    layer.enqueue(sample)
  }

  func flush() {
    layer.flush()
  }

  func flushAndRemoveImage() {
    layer.flushAndRemoveImage()
  }
}
