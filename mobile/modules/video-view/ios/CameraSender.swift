import AVFoundation
import CoreMedia
import Foundation
import UIKit
import os

/// The phone's camera as a sender (phone P7, Task 10), as CameraSender.kt:
/// an AVCaptureSession at the 16:9 preset nearest 640x360, whose video data
/// output hands its IOSurface-backed pixel buffers straight to each wanted
/// layer's VTCompressionSession (CameraLayers): 640x360 at 30 fps and
/// 320x180 at 15 (every second buffer). The interface's orientation goes
/// into the capture connection, which turns the buffers in the capture
/// hardware; the pixels are never touched here. The preview is an
/// AVCaptureVideoPreviewLayer on the same session (CameraPreviewView).
///
/// Everything runs on the sender's serial queue, the sample buffer
/// delegate's too. Its track lives as long as the sender: a flip changes
/// the session's input, the background stops the session and the encoders
/// (iOS takes the camera away there) and the foreground starts them again,
/// new encoders starting with a keyframe.
final class CameraSender: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
  private static let log = Logger(subsystem: "dev.opencord.video", category: "OpencordCamera")

  let id: Int64
  let session = AVCaptureSession()
  private let queue: DispatchQueue
  private let output = AVCaptureVideoDataOutput()
  private var layers: CameraLayers<LayerEncoder>!
  private var input: AVCaptureDeviceInput?
  private var orientation: AVCaptureVideoOrientation = .portrait
  private var active: Bool
  private var ended = false
  // The queue's: the session's runtime error. The main thread's: the orientation.
  private var observers: [NSObjectProtocol] = []
  private var orientationObserver: NSObjectProtocol?
  private let onEnded: (CameraSender) -> Void

  init(id: Int64, specs: [LayerSpec], active: Bool, onEnded: @escaping (CameraSender) -> Void) {
    self.id = id
    self.active = active
    self.onEnded = onEnded
    queue = DispatchQueue(label: "dev.opencord.camera.\(id)", qos: .userInteractive)
    super.init()
    layers = CameraLayers(specs) { [unowned self] layer, spec, bitrate in
      let portrait = self.orientation == .portrait || self.orientation == .portraitUpsideDown
      let long = max(spec.width, spec.height)
      let short = min(spec.width, spec.height)
      let id = self.id
      return LayerEncoder(
        layer: layer, width: portrait ? short : long, height: portrait ? long : short, fps: spec.fps, bitrate: bitrate
      ) { layer, keyframe, width, height, capturedNs, annexB in
        Bridge.pushEncoded(id, layer: layer, keyframe: keyframe, width: width, height: height, capturedNs: capturedNs, data: annexB)
      }
    }
  }

  // The core's (any thread).

  /// Starts; the first time, iOS asks the person for the camera first,
  /// and a refusal ends the sender with the reason.
  func start() {
    DispatchQueue.main.async { self.watchOrientation() }
    if AVCaptureDevice.authorizationStatus(for: .video) == .authorized {
      queue.async { self.configure() }
      return
    }
    AVCaptureDevice.requestAccess(for: .video) { granted in
      self.queue.async {
        if self.ended { return }
        if granted {
          self.configure()
        } else {
          self.fail("Opencord needs the camera to show you in a call. You can allow it in Settings.", reason: 0)
        }
      }
    }
  }

  func encode(mask: UInt32, bitrates: [Int]) {
    queue.async {
      if self.ended { return }
      if !self.layers.encode(mask: mask, bitrates: bitrates) { self.fail("The camera's encoder could not start.") }
    }
  }

  func keyframe(_ layer: Int) {
    queue.async { self.layers.keyframe(layer) }
  }

  /// Stops for good, without telling the core (it asked).
  func stop() {
    queue.async { self.end() }
  }

  // The app's.

  /// Flips to the camera facing the other way; the track and its encoders stay.
  func flip() {
    queue.async {
      if self.ended { return }
      let cameras = CameraSender.cameras()
      guard let next = CameraChoice.flipped(cameras.map(\.choice), from: self.input?.device.uniqueID),
        let device = cameras.first(where: { $0.choice.id == next.id })?.device
      else { return }
      self.session.beginConfiguration()
      if let old = self.input { self.session.removeInput(old) }
      if let input = try? AVCaptureDeviceInput(device: device), self.session.canAddInput(input) {
        self.session.addInput(input)
        self.input = input
        CameraSender.thirtyFps(device)
      } else if let old = self.input, self.session.canAddInput(old) {
        self.session.addInput(old)
      }
      self.orient()
      self.session.commitConfiguration()
    }
  }

  func setActive(_ active: Bool) {
    queue.async {
      if self.ended || active == self.active { return }
      self.active = active
      if active {
        self.session.startRunning()
        if !self.layers.start() { self.fail("The camera's encoder could not start.") }
      } else {
        // The track stays; nobody is told it ended.
        self.session.stopRunning()
        self.layers.stop()
      }
    }
  }

  // The sender's queue.

  private struct Camera {
    let device: AVCaptureDevice
    var choice: CameraChoice.Camera { CameraChoice.Camera(id: device.uniqueID, front: device.position == .front) }
  }

  private static func cameras() -> [Camera] {
    AVCaptureDevice.DiscoverySession(
      deviceTypes: [.builtInWideAngleCamera], mediaType: .video, position: .unspecified
    ).devices.map { Camera(device: $0) }
  }

  private func configure() {
    let cameras = CameraSender.cameras()
    guard let first = CameraChoice.first(cameras.map(\.choice)),
      let device = cameras.first(where: { $0.choice.id == first.id })?.device
    else { return fail("There is no camera.") }
    // The call's audio session is the voice service's: the camera never touches it.
    session.automaticallyConfiguresApplicationAudioSession = false
    session.beginConfiguration()
    for preset in [AVCaptureSession.Preset.iFrame960x540, .hd1280x720, .vga640x480] where session.canSetSessionPreset(preset) {
      session.sessionPreset = preset
      break
    }
    guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
      session.commitConfiguration()
      return fail("The camera could not start.")
    }
    session.addInput(input)
    self.input = input
    output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
    output.alwaysDiscardsLateVideoFrames = true
    output.setSampleBufferDelegate(self, queue: queue)
    guard session.canAddOutput(output) else {
      session.commitConfiguration()
      return fail("The camera could not start.")
    }
    session.addOutput(output)
    CameraSender.thirtyFps(device)
    orient()
    session.commitConfiguration()

    let center = NotificationCenter.default
    observers.append(
      center.addObserver(forName: .AVCaptureSessionRuntimeError, object: session, queue: nil) { [weak self] note in
        guard let self else { return }
        let error = note.userInfo?[AVCaptureSessionErrorKey] as? AVError
        self.queue.async {
          // Lost to the background (media services reset): the foreground
          // starts it again. Otherwise the camera failed.
          if !self.active { return }
          CameraSender.log.error("the camera failed: \(String(describing: error?.code.rawValue))")
          self.fail("The camera stopped working.")
        }
      })
    CameraPreviews.shared.sessionStarted(session)
    if active {
      session.startRunning()
      if !layers.start() { fail("The camera's encoder could not start.") }
    }
    CameraSender.log.info("camera \(device.localizedName) at \(self.session.sessionPreset.rawValue)")
  }

  private static func thirtyFps(_ device: AVCaptureDevice) {
    guard (try? device.lockForConfiguration()) != nil else { return }
    let thirty = CMTime(value: 1, timescale: 30)
    if device.activeFormat.videoSupportedFrameRateRanges.contains(where: { $0.maxFrameRate >= 30 }) {
      device.activeVideoMinFrameDuration = thirty
    }
    device.unlockForConfiguration()
  }

  // The interface's orientation (main thread), for the capture connection.
  private func watchOrientation() {
    let update = { [weak self] in
      guard let self else { return }
      let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
      let next = CameraSender.videoOrientation(scene?.interfaceOrientation ?? .portrait)
      self.queue.async {
        if self.ended || next == self.orientation { return }
        let wasPortrait = CameraSender.portrait(self.orientation)
        self.orientation = next
        self.session.beginConfiguration()
        self.orient()
        self.session.commitConfiguration()
        // Portrait and landscape encode at other sizes: new sessions.
        if wasPortrait != CameraSender.portrait(next), self.layers.running {
          self.layers.stop()
          if !self.layers.start() { self.fail("The camera's encoder could not start.") }
        }
      }
      CameraPreviews.shared.orient(next)
    }
    update()
    UIDevice.current.beginGeneratingDeviceOrientationNotifications()
    orientationObserver = NotificationCenter.default.addObserver(
      forName: UIDevice.orientationDidChangeNotification, object: nil, queue: .main
    ) { _ in
      // The interface turns after the device, with its animation.
      update()
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { update() }
    }
  }

  private static func portrait(_ orientation: AVCaptureVideoOrientation) -> Bool {
    orientation == .portrait || orientation == .portraitUpsideDown
  }

  private static func videoOrientation(_ interface: UIInterfaceOrientation) -> AVCaptureVideoOrientation {
    switch interface {
    case .landscapeLeft: return .landscapeLeft
    case .landscapeRight: return .landscapeRight
    case .portraitUpsideDown: return .portraitUpsideDown
    default: return .portrait
    }
  }

  // The data output's connection turns (and never mirrors) what is sent.
  private func orient() {
    guard let connection = output.connection(with: .video) else { return }
    if connection.isVideoOrientationSupported { connection.videoOrientation = orientation }
    if connection.isVideoMirroringSupported {
      connection.automaticallyAdjustsVideoMirroring = false
      connection.isVideoMirrored = false
    }
  }

  func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
    guard !ended, active, let picture = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
    layers.picture(picture, at: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
  }

  /// The camera ended by itself: the core hears why, and the sender stops.
  private func fail(_ message: String, reason: Int32 = 1) {
    if ended { return }
    end()
    Bridge.senderStopped(id, reason: reason, message: message)
  }

  private func end() {
    if ended { return }
    ended = true
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
    observers = []
    DispatchQueue.main.async {
      if let observer = self.orientationObserver {
        NotificationCenter.default.removeObserver(observer)
        UIDevice.current.endGeneratingDeviceOrientationNotifications()
        self.orientationObserver = nil
      }
    }
    output.setSampleBufferDelegate(nil, queue: nil)
    session.stopRunning()
    layers.stop()
    CameraPreviews.shared.sessionEnded(session)
    onEnded(self)
  }
}

/// The camera senders the core started, by id: one at a time. Started from
/// the core's thread through the bridge.
final class CameraSenders {
  static let shared = CameraSenders()

  private let lock = NSLock()
  private var senders: [Int64: CameraSender] = [:]
  private var active = true

  private init() {
    DispatchQueue.main.async {
      self.setActive(VideoLifecycle.shared.active)
      VideoLifecycle.shared.addListener { [weak self] active in self?.setActive(active) }
    }
  }

  /// Whether this phone has a camera to send (opencord_video.h's OC_VIDEO_CAMERA).
  static var hasCamera: Bool { AVCaptureDevice.default(for: .video) != nil }

  private func setActive(_ active: Bool) {
    lock.lock()
    self.active = active
    let all = Array(senders.values)
    lock.unlock()
    for sender in all { sender.setActive(active) }
  }

  /// 0 when it started (start_sender). Refused at once when the person
  /// said no before (or the device's owner forbids it); not asked yet, the
  /// sender asks as it starts (iOS shows NSCameraUsageDescription).
  func start(_ senderId: Int64, kind: Int32, layers: [LayerSpec]) -> Int32 {
    if kind != 0 || layers.isEmpty { return -1 }  // the screen: Task 13
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .denied, .restricted: return -2
    default: break
    }
    lock.lock()
    let others = Array(senders.values)
    senders.removeAll()
    let sender = CameraSender(id: senderId, specs: layers, active: active) { [weak self] ended in
      guard let self else { return }
      self.lock.lock()
      if self.senders[ended.id] === ended { self.senders[ended.id] = nil }
      self.lock.unlock()
    }
    senders[senderId] = sender
    lock.unlock()
    // The core stops a camera before it starts another; this is in case.
    for other in others { other.stop() }
    sender.start()
    return 0
  }

  func encode(_ senderId: Int64, mask: UInt32, bitrates: [Int]) {
    sender(senderId)?.encode(mask: mask, bitrates: bitrates)
  }

  func keyframe(_ senderId: Int64, layer: Int) {
    sender(senderId)?.keyframe(layer)
  }

  func stop(_ senderId: Int64) {
    lock.lock()
    let sender = senders.removeValue(forKey: senderId)
    lock.unlock()
    sender?.stop()
  }

  /// The camera that is on flips; nothing when none is.
  func flip() {
    lock.lock()
    let sender = senders.values.first
    lock.unlock()
    sender?.flip()
  }

  private func sender(_ id: Int64) -> CameraSender? {
    lock.lock()
    defer { lock.unlock() }
    return senders[id]
  }
}

/// The previews on screen, given the running camera's session. Main thread.
final class CameraPreviews {
  static let shared = CameraPreviews()

  private let views = NSHashTable<CameraPreviewView>.weakObjects()
  private var session: AVCaptureSession?
  private var orientation: AVCaptureVideoOrientation = .portrait

  func add(_ view: CameraPreviewView) {
    views.add(view)
    view.show(session, orientation: orientation)
  }

  func remove(_ view: CameraPreviewView) {
    views.remove(view)
    view.show(nil, orientation: orientation)
  }

  /// From any thread.
  func sessionStarted(_ session: AVCaptureSession) {
    DispatchQueue.main.async {
      self.session = session
      for view in self.views.allObjects { view.show(session, orientation: self.orientation) }
    }
  }

  /// From any thread.
  func sessionEnded(_ session: AVCaptureSession) {
    DispatchQueue.main.async {
      guard self.session === session else { return }
      self.session = nil
      for view in self.views.allObjects { view.show(nil, orientation: self.orientation) }
    }
  }

  func orient(_ orientation: AVCaptureVideoOrientation) {
    self.orientation = orientation
    for view in views.allObjects { view.show(session, orientation: orientation) }
  }
}
