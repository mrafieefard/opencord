import CoreMedia
import CoreVideo
import Foundation
import ReplayKit
import os

/// Opencord's Broadcast Upload Extension (phone P7, Task 13): ReplayKit
/// hands it the screen, it encodes each wanted layer with its own
/// VTCompressionSession (LayerEncoder, CameraLayers: the camera's, compiled
/// in here too) and writes the pictures to the app over the Unix socket in
/// the App Group's container (ScreenWire, ScreenSocket). It never links the
/// core: the extension has about 50 MB.
///
/// The app tells it the layers (from the core's start_sender), the
/// transport's bitrates and keyframe requests, and when to finish. The
/// person ending the broadcast (the red status bar, Stop) sends `bye`, and
/// the app ends the stream.
///
/// Built by the config plugin (plugins/withBroadcastExtension.ts) from this
/// file, LayerEncoder.swift and Core/{CameraLayers,ScreenWire,ScreenSocket}.swift.
final class SampleHandler: RPBroadcastSampleHandler {
  private static let log = Logger(subsystem: "dev.opencord.broadcast", category: "OpencordBroadcast")

  // The queue's, all of it: messages from the app and ReplayKit's samples
  // both go through it.
  private let queue = DispatchQueue(label: "dev.opencord.broadcast")
  private var connection: ScreenConnection?
  private var layers: CameraLayers<LayerEncoder>?
  private var said = false
  private var last: CVPixelBuffer?
  private var clock = ForwardClock()
  private var finishing = false

  override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
    guard let group = Bundle.main.object(forInfoDictionaryKey: "OpencordAppGroup") as? String,
      let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group),
      let path = try? ScreenSocket.path(in: container),
      let socket = try? ScreenSocket.connect(to: path)
    else {
      // The app isn't running (it listens from its start): nothing to send to.
      finish("Open Opencord and join a call to share your screen.")
      return
    }
    let connection = ScreenConnection(socket)
    self.connection = connection
    connection.start(
      received: { [weak self] message in self?.queue.async { self?.handle(message) } },
      closed: { [weak self] in self?.queue.async { self?.finish("Opencord stopped sharing your screen.") } })
  }

  override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
    guard sampleBufferType == .video, let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
    let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
    // On ReplayKit's thread, in turn with the app's messages: a picture
    // isn't kept waiting (memory), it is encoded or dropped now.
    queue.sync {
      if !said, let connection {
        said = true
        connection.send(.hello(width: CVPixelBufferGetWidth(pixels), height: CVPixelBufferGetHeight(pixels)))
      }
      last = pixels
      layers?.picture(pixels, at: clock.next(time))
    }
  }

  override func broadcastFinished() {
    queue.sync {
      layers?.stop()
      layers = nil
      last = nil
      connection?.send(.bye(message: ""))
      connection?.close()
      connection = nil
    }
  }

  // The queue's.

  private func handle(_ message: ScreenMessage) {
    switch message {
    case .layers(let specs):
      layers?.stop()
      // The encoders' output threads send on this connection, captured
      // once here: never `self.connection`, which the queue changes.
      guard let connection else { return }
      let made = CameraLayers<LayerEncoder>(specs) { layer, spec, bitrate in
        LayerEncoder(layer: layer, width: spec.width, height: spec.height, fps: spec.fps, bitrate: bitrate) {
          layer, keyframe, width, height, capturedNs, annexB in
          connection.send(
            .picture(
              ScreenPicture(
                layer: layer, keyframe: keyframe, width: width, height: height, capturedNs: capturedNs, data: annexB)))
        }
      }
      layers = made
      if !made.start() {
        finish("The screen's encoder could not start.")
        return
      }
      SampleHandler.log.info("encoding the screen in \(specs.count) layer(s)")
      again()
    case .encode(let mask, let bitrates):
      if layers?.encode(mask: mask, bitrates: bitrates) == false {
        finish("The screen's encoder could not start.")
        return
      }
      again()
    case .keyframe(let layer):
      layers?.keyframe(layer)
      // A still screen gives no next picture to make it on.
      again()
    case .finish(let message):
      finish(message)
    case .hello, .picture, .bye:
      break
    }
  }

  /// The last picture again, now: a new encoder or a keyframe needs one,
  /// and a screen that doesn't change sends none.
  private func again() {
    guard let last, let layers else { return }
    layers.picture(last, at: clock.next(CMClockGetTime(CMClockGetHostTimeClock())))
  }

  private func finish(_ message: String) {
    guard !finishing else { return }
    finishing = true
    layers?.stop()
    layers = nil
    last = nil
    let error = NSError(domain: "dev.opencord.broadcast", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    finishBroadcastWithError(error)
  }
}
