import AVFoundation
import ExpoModulesCore
import UIKit

/// This phone's own camera while it is on (phone P7, Task 10), as
/// CameraPreviewView.kt: an AVCaptureVideoPreviewLayer on the camera
/// sender's session, filling the view and cropping. iOS mirrors the front
/// camera's preview by itself (what is sent is not mirrored). It decodes
/// nothing, so it takes nothing from the tiles' decoder budget.
final class CameraPreviewView: ExpoView {
  // A sublayer, as VideoTileView's display layer: ExpoView keeps its own layer.
  private let preview: AVCaptureVideoPreviewLayer = {
    let layer = AVCaptureVideoPreviewLayer()
    layer.videoGravity = .resizeAspectFill
    return layer
  }()

  override func layoutSubviews() {
    super.layoutSubviews()
    if preview.superlayer !== layer {
      clipsToBounds = true
      layer.addSublayer(preview)
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    preview.frame = bounds
    CATransaction.commit()
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window != nil {
      CameraPreviews.shared.add(self)
    } else {
      CameraPreviews.shared.remove(self)
    }
  }

  /// Main thread: the running camera's session, or none.
  func show(_ session: AVCaptureSession?, orientation: AVCaptureVideoOrientation) {
    if preview.session !== session { preview.session = session }
    if let connection = preview.connection, connection.isVideoOrientationSupported {
      connection.videoOrientation = orientation
    }
  }
}
