import Cocoa
import FlutterMacOS
import ServiceManagement

class MainFlutterWindow: NSWindow {
  private var windowChannel: WindowChannel?
  private var trayChannel: TrayChannel?
  private var mediaWindow: MediaWindowChannel?
  private var popoutWindow: PopoutWindowChannel?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    windowChannel = WindowChannel(
      window: self, messenger: flutterViewController.engine.binaryMessenger)
    trayChannel = TrayChannel(
      window: self, messenger: flutterViewController.engine.binaryMessenger)
    mediaWindow = MediaWindowChannel(main: self, engine: flutterViewController.engine)
    popoutWindow = PopoutWindowChannel(main: self, engine: flutterViewController.engine)

    super.awakeFromNib()
  }

  func openLink(_ link: String) {
    windowChannel?.openLink(link)
  }
}

/// The "dev.opencord/window" method channel (desktop UI plan §3.1): a
/// transparent, full-size title bar with the native traffic lights moved to
/// a band at the start of the app's title row. That row moves the window
/// through `performDrag`.
final class WindowChannel: NSObject, NSWindowDelegate {
  /// The traffic lights' band: as tall as the title row (`OcFloats.titleBar`),
  /// so the lights sit on its middle, and as wide as the room `AppTitleBar`
  /// keeps for them, so the rest of the row keeps its clicks.
  private let bandHeight: CGFloat = 40
  private let bandWidth: CGFloat = 78
  private let lightsInset: CGFloat = 14

  private weak var window: NSWindow?
  private let channel: FlutterMethodChannel
  private var interceptClose = false
  /// Links that arrived before the app configured the window, which is
  /// when it starts listening.
  private var configured = false
  private var pendingLinks: [String] = []

  init(window: NSWindow, messenger: FlutterBinaryMessenger) {
    self.window = window
    channel = FlutterMethodChannel(
      name: "dev.opencord/window", binaryMessenger: messenger)
    super.init()
    window.delegate = self
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    applyChrome()
  }

  private func applyChrome() {
    guard let window else { return }
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.styleMask.insert(.fullSizeContentView)
    placeTrafficLights()
  }

  /// Centers the traffic lights in the band, `lightsInset` from the left.
  /// The system resets this on some changes, so it runs again after resizes,
  /// full-screen transitions and title changes.
  private func placeTrafficLights() {
    guard let window, !window.styleMask.contains(.fullScreen),
      let close = window.standardWindowButton(.closeButton),
      let miniaturize = window.standardWindowButton(.miniaturizeButton),
      let zoom = window.standardWindowButton(.zoomButton),
      let container = close.superview?.superview
    else { return }
    let spacing = miniaturize.frame.origin.x - close.frame.origin.x
    container.frame = NSRect(
      x: 0, y: window.frame.height - bandHeight, width: bandWidth,
      height: bandHeight)
    for (index, button) in [close, miniaturize, zoom].enumerated() {
      button.setFrameOrigin(
        NSPoint(
          x: lightsInset + CGFloat(index) * spacing,
          y: (bandHeight - button.frame.height) / 2))
    }
  }

  private func status() -> [String: Any] {
    guard let window else { return [:] }
    return [
      "maximized": window.isZoomed,
      "fullscreen": window.styleMask.contains(.fullScreen),
      "tiled": false,
      "focused": window.isKeyWindow,
    ]
  }

  private func sendStatus() {
    channel.invokeMethod("status", arguments: status())
  }

  private func sendGeometry() {
    guard let window, !window.isZoomed,
      !window.styleMask.contains(.fullScreen)
    else { return }
    let frame = window.frame
    channel.invokeMethod(
      "geometry",
      arguments: [
        "width": Int(frame.width), "height": Int(frame.height),
        "x": Int(frame.minX), "y": Int(frame.minY),
      ])
  }

  private func configure(_ args: [String: Any]) -> [String: Any] {
    guard let window else { return [:] }
    interceptClose = args["interceptClose"] as? Bool ?? false
    let minWidth = args["minWidth"] as? Int ?? 940
    let minHeight = args["minHeight"] as? Int ?? 560
    window.contentMinSize = NSSize(width: minWidth, height: minHeight)
    applyChrome()

    let width = CGFloat(args["width"] as? Int ?? 1280)
    let height = CGFloat(args["height"] as? Int ?? 800)
    var frame = NSRect(x: 0, y: 0, width: width, height: height)
    if let x = args["x"] as? Int, let y = args["y"] as? Int {
      frame.origin = NSPoint(x: x, y: y)
    }
    // A position on a screen that is gone falls back to the main screen.
    let visible = NSScreen.screens.contains { $0.visibleFrame.intersects(frame) }
    if !visible || args["x"] == nil {
      let screen = NSScreen.main?.visibleFrame ?? .zero
      frame.origin = NSPoint(
        x: screen.midX - width / 2, y: screen.midY - height / 2)
    }
    window.setFrame(frame, display: true)
    if args["maximized"] as? Bool ?? false, !window.isZoomed {
      window.zoom(nil)
    }
    // Started minimized; the Dock icon brings the window back.
    if args["hidden"] as? Bool ?? false {
      window.orderOut(nil)
    }
    // After an update restart (Task 14): the window has been on screen since
    // launch, under the launcher's cover, so it isn't hidden now; it takes
    // the cover's fill in case anything shows before the first frame.
    if args["showOnFirstFrame"] as? Bool ?? false,
      let background = args["background"] as? Int
    {
      let color = Self.color(argb: background)
      window.backgroundColor = color
      (window.contentViewController as? FlutterViewController)?.backgroundColor = color
    }
    return [
      "chrome": "custom",
      "transparent": false,
      "frameMargin": 0,
      "buttonLayout": "",
      "status": status(),
    ]
  }

  private static func color(argb: Int) -> NSColor {
    NSColor(
      srgbRed: CGFloat((argb >> 16) & 0xFF) / 255,
      green: CGFloat((argb >> 8) & 0xFF) / 255,
      blue: CGFloat(argb & 0xFF) / 255,
      alpha: CGFloat((argb >> 24) & 0xFF) / 255)
  }

  /// Where the Flutter view is on the screen, in physical pixels with the
  /// origin at the top left of the first screen, as the launcher's winit
  /// window places itself: what the app captures for the update cover
  /// (Task 14). The view fills the window (`fullSizeContentView`).
  private func physicalBounds() -> [String: Any]? {
    guard let window, let content = window.contentView,
      let primary = NSScreen.screens.first
    else { return nil }
    let frame = window.convertToScreen(content.convert(content.bounds, to: nil))
    let scale = window.backingScaleFactor
    return [
      "x": Int((frame.minX * scale).rounded()),
      "y": Int(((primary.frame.maxY - frame.maxY) * scale).rounded()),
      "width": Int((frame.width * scale).rounded()),
      "height": Int((frame.height * scale).rounded()),
    ]
  }

  /// Brings the window forward and passes the link to the app (§15).
  func openLink(_ link: String) {
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    if configured {
      channel.invokeMethod("openLink", arguments: link)
    } else {
      pendingLinks.append(link)
    }
  }

  /// A double click on the title bar does what System Settings says:
  /// zoom, minimize or nothing.
  private func titleBarDoubleClick() {
    guard let window else { return }
    let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick")
    switch action {
    case "Minimize": window.miniaturize(nil)
    case "None": break
    default: window.zoom(nil)
    }
  }

  private func handle(_ call: FlutterMethodCall, result: FlutterResult) {
    guard let window else {
      result(nil)
      return
    }
    switch call.method {
    case "configure":
      result(configure(call.arguments as? [String: Any] ?? [:]))
      configured = true
      for link in pendingLinks {
        channel.invokeMethod("openLink", arguments: link)
      }
      pendingLinks.removeAll()
      return
    case "setTitle":
      // A new title lays the title bar out again, lights included.
      if let title = call.arguments as? String {
        window.title = title
        placeTrafficLights()
      }
    case "startDrag":
      if let event = NSApp.currentEvent { window.performDrag(with: event) }
    case "toggleMaximize":
      titleBarDoubleClick()
    case "minimize":
      window.miniaturize(nil)
    case "setFullscreen":
      let wanted = call.arguments as? Bool ?? false
      if wanted != window.styleMask.contains(.fullScreen) {
        window.toggleFullScreen(nil)
      }
    case "close":
      window.performClose(nil)
    case "quit":
      interceptClose = false
      NSApp.terminate(nil)
    case "hide":
      window.orderOut(nil)
    case "show":
      window.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
    case "setUrgent":
      if call.arguments as? Bool ?? false {
        NSApp.requestUserAttention(.informationalRequest)
      }
    case "setLaunchAtLogin":
      let enabled = call.arguments as? Bool ?? false
      // Installed by the launcher (docs/updater.md): login starts the
      // launcher, so it updates first. This version's bundle goes with the
      // next update, so it can't be the login item.
      if let launcher = ProcessInfo.processInfo.environment["OPENCORD_LAUNCHER"],
        !launcher.isEmpty
      {
        setLaunchAgent(enabled: enabled, launcher: launcher)
      } else if #available(macOS 13.0, *) {
        // A login item (desktop UI plan §15); macOS 13 and later.
        do {
          if enabled {
            try SMAppService.mainApp.register()
          } else {
            try SMAppService.mainApp.unregister()
          }
        } catch {
          NSLog("Opencord could not change its login item: \(error)")
        }
      }
    case "status":
      result(status())
      return
    case "physicalBounds":
      result(physicalBounds())
      return
    case "showWindowMenu", "startResize":
      // macOS has neither a title bar menu nor custom resize handles.
      break
    default:
      result(FlutterMethodNotImplemented)
      return
    }
    result(nil)
  }

  // NSWindowDelegate

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if interceptClose {
      channel.invokeMethod("closeRequested", arguments: nil)
      return false
    }
    return true
  }

  func windowDidResize(_ notification: Notification) {
    placeTrafficLights()
    sendStatus()
    sendGeometry()
  }

  func windowDidMove(_ notification: Notification) {
    sendGeometry()
  }

  func windowDidEnterFullScreen(_ notification: Notification) {
    sendStatus()
  }

  func windowDidExitFullScreen(_ notification: Notification) {
    placeTrafficLights()
    sendStatus()
  }

  func windowDidBecomeKey(_ notification: Notification) {
    placeTrafficLights()
    sendStatus()
  }

  func windowDidResignKey(_ notification: Notification) {
    sendStatus()
  }
}

/// `~/Library/LaunchAgents/dev.opencord.opencord.plist`, starting the
/// launcher at login with `--autostart`. A login item would name this
/// version's bundle, which the next update removes.
private func setLaunchAgent(enabled: Bool, launcher: String) {
  // The real home: inside the sandbox, the usual calls name the app's
  // container. The entitlements let the app write this one folder there.
  guard let home = getpwuid(getuid())?.pointee.pw_dir else { return }
  let agents = URL(fileURLWithPath: String(cString: home))
    .appendingPathComponent("Library/LaunchAgents")
  let plist = agents.appendingPathComponent("dev.opencord.opencord.plist")
  guard enabled else {
    try? FileManager.default.removeItem(at: plist)
    return
  }
  let agent: [String: Any] = [
    "Label": "dev.opencord.opencord",
    "ProgramArguments": [launcher, "--autostart"],
    "RunAtLoad": true,
    "ProcessType": "Interactive",
  ]
  do {
    try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
    let data = try PropertyListSerialization.data(
      fromPropertyList: agent, format: .xml, options: 0)
    try data.write(to: plist, options: .atomic)
  } catch {
    NSLog("Opencord could not write its launch agent: \(error)")
  }
}

/// The "dev.opencord/tray" method channel (desktop UI plan §15): the menu
/// bar icon and its menu. The app draws the icon (a black template image,
/// which macOS tints) and lays out the menu; a click brings the window
/// forward and sends "activate", a right click shows the menu, and a
/// picked item sends "menu" with its id.
final class TrayChannel: NSObject {
  /// The menu bar's height, in points.
  private static let side: CGFloat = 18

  private weak var window: NSWindow?
  private let channel: FlutterMethodChannel
  private var item: NSStatusItem?
  private var menu = NSMenu()

  init(window: NSWindow, messenger: FlutterBinaryMessenger) {
    self.window = window
    channel = FlutterMethodChannel(name: "dev.opencord/tray", binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
  }

  private func handle(_ call: FlutterMethodCall, result: FlutterResult) {
    switch call.method {
    case "show":
      guard let args = call.arguments as? [String: Any] else {
        result(false)
        return
      }
      result(show(args))
    case "close":
      if let item { NSStatusBar.system.removeStatusItem(item) }
      item = nil
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func show(_ args: [String: Any]) -> Bool {
    let item =
      self.item
      ?? {
        let created = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        created.button?.target = self
        created.button?.action = #selector(clicked(_:))
        created.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        return created
      }()
    self.item = item
    if let icons = args["icons"] as? [[String: Any]],
      let image = Self.image(from: icons, template: args["template"] as? Bool ?? true)
    {
      item.button?.image = image
    }
    item.button?.toolTip = args["tooltip"] as? String
    menu = makeMenu(args["menu"] as? [[String: Any]] ?? [])
    return item.button?.image != nil
  }

  @objc private func clicked(_ sender: NSStatusBarButton) {
    let event = NSApp.currentEvent
    if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
      menu.popUp(
        positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
      return
    }
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    channel.invokeMethod("activate", arguments: nil)
  }

  @objc private func picked(_ sender: NSMenuItem) {
    channel.invokeMethod("menu", arguments: sender.tag)
  }

  private func makeMenu(_ items: [[String: Any]]) -> NSMenu {
    let built = NSMenu()
    built.autoenablesItems = false
    for entry in items {
      if entry["separator"] as? Bool == true {
        built.addItem(.separator())
        continue
      }
      let item = NSMenuItem(
        title: entry["label"] as? String ?? "", action: #selector(picked(_:)),
        keyEquivalent: "")
      item.target = self
      item.tag = (entry["id"] as? NSNumber)?.intValue ?? 0
      if let checked = entry["checked"] as? Bool {
        item.state = checked ? .on : .off
      }
      if let children = entry["children"] as? [[String: Any]], !children.isEmpty {
        item.action = nil
        item.submenu = makeMenu(children)
      }
      built.addItem(item)
    }
    return built
  }

  /// The app's straight RGBA pixels, one representation per size.
  private static func image(from icons: [[String: Any]], template: Bool) -> NSImage? {
    let image = NSImage(size: NSSize(width: side, height: side))
    for icon in icons {
      guard let size = (icon["size"] as? NSNumber)?.intValue, size > 0,
        let data = (icon["rgba"] as? FlutterStandardTypedData)?.data,
        data.count == size * size * 4,
        let rep = NSBitmapImageRep(
          bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
          samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
          bitmapFormat: .alphaNonpremultiplied, bytesPerRow: size * 4, bitsPerPixel: 32),
        let pixels = rep.bitmapData
      else { continue }
      data.copyBytes(to: pixels, count: data.count)
      rep.size = NSSize(width: side, height: side)
      image.addRepresentation(rep)
    }
    image.isTemplate = template
    return image.representations.isEmpty ? nil : image
  }
}

/// The media viewer's window (D86): a titled window with the real traffic
/// lights that, full screen, covers the menu bar and the Dock.
final class MediaViewerNSWindow: NSWindow {
  /// Full screen: the frame may cover the menu bar.
  var coversScreen = false

  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
    coversScreen ? frameRect : super.constrainFrameRect(frameRect, to: screen)
  }

  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { true }
}

/// The "dev.opencord/media_window" method channel (D86): the media
/// viewer's own window, a second Flutter view on the app's engine in a
/// see-through window. Full screen, as Telegram's: above the menu bar and
/// the Dock on the active Space, not macOS's own full screen. Green
/// switches between that and a normal window; picture-in-picture (D87) is a
/// small floating window with the video's shape. The app draws the rest.
final class MediaWindowChannel: NSObject, NSWindowDelegate {
  private enum Mode: String {
    case fullscreen, normal, pip
  }

  private static let minSize = NSSize(width: 480, height: 360)
  private static let defaultSize = NSSize(width: 800, height: 600)
  /// Picture-in-picture: this wide at first, at least this small, and this
  /// far in from the screen's bottom right corner.
  private static let pipWidth: CGFloat = 320
  private static let pipMinWidth: CGFloat = 160
  private static let pipMargin: CGFloat = 24

  private weak var main: NSWindow?
  private let engine: FlutterEngine
  private let channel: FlutterMethodChannel
  private var window: MediaViewerNSWindow?
  private var controller: FlutterViewController?
  private var mode = Mode.fullscreen
  private var normalFrame: NSRect?
  private var pipFrame: NSRect?
  private var pipAspect: CGFloat = 16 / 9
  private var multiView = false

  init(main: NSWindow, engine: FlutterEngine) {
    self.main = main
    self.engine = engine
    channel = FlutterMethodChannel(
      name: "dev.opencord/media_window", binaryMessenger: engine.binaryMessenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
  }

  /// A second view needs the engine's multi-view mode (see
  /// `enableEngineMultiView`); without it the viewer stays inside the app.
  private func enableMultiView() -> Bool {
    if multiView { return true }
    multiView = enableEngineMultiView(engine)
    return multiView
  }

  private func handle(_ call: FlutterMethodCall, result: FlutterResult) {
    switch call.method {
    case "open":
      result(open(call.arguments as? [String: Any] ?? [:]))
      return
    case "close":
      close()
    case "setMode":
      mode = (call.arguments as? String) == "fullscreen" ? .fullscreen : .normal
      apply()
    case "pip":
      enterPip(call.arguments as? [String: Any] ?? [:])
    case "minimize":
      window?.miniaturize(nil)
    case "focus":
      window?.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
    case "startDrag":
      if let window, mode != .fullscreen, let event = NSApp.currentEvent {
        window.performDrag(with: event)
      }
    case "startResize":
      // macOS resizes from the window's own edges.
      break
    default:
      result(FlutterMethodNotImplemented)
      return
    }
    result(nil)
  }

  private func open(_ args: [String: Any]) -> Int? {
    if let window, let controller {
      window.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
      return Int(controller.viewIdentifier)
    }
    guard enableMultiView() else { return nil }
    let viewController = FlutterViewController(engine: engine, nibName: nil, bundle: nil)
    viewController.backgroundColor = .clear
    let viewer = MediaViewerNSWindow(
      contentRect: NSRect(origin: .zero, size: Self.defaultSize),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    viewer.isReleasedWhenClosed = false
    viewer.title = "Opencord media viewer"
    viewer.titleVisibility = .hidden
    viewer.titlebarAppearsTransparent = true
    viewer.isOpaque = false
    viewer.backgroundColor = .clear
    viewer.contentMinSize = Self.minSize
    viewer.contentViewController = viewController
    viewer.delegate = self
    window = viewer
    controller = viewController

    // The normal window's frame: the remembered one if it is still on a
    // screen, else the first size, centred on the main window's screen.
    let width = CGFloat(max(args["width"] as? Int ?? 800, Int(Self.minSize.width)))
    let height = CGFloat(max(args["height"] as? Int ?? 600, Int(Self.minSize.height)))
    var frame = NSRect(x: 0, y: 0, width: width, height: height)
    if let x = args["x"] as? Int, let y = args["y"] as? Int {
      frame.origin = NSPoint(x: x, y: y)
    }
    if args["x"] == nil || !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) {
      let area = (main?.screen ?? NSScreen.main)?.visibleFrame ?? .zero
      frame.origin = NSPoint(x: area.midX - width / 2, y: area.midY - height / 2)
    }
    normalFrame = frame
    pipFrame = nil
    mode = (args["mode"] as? String) == "normal" ? .normal : .fullscreen
    apply()
    viewer.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    return Int(viewController.viewIdentifier)
  }

  /// Never `close()`: the app quits when its last window closes, and the
  /// main window may be hidden in the menu bar. Letting go of the view
  /// controller takes its view off the engine.
  private func close() {
    guard let window else { return }
    window.delegate = nil
    window.orderOut(nil)
    window.contentViewController = nil
    self.window = nil
    controller = nil
  }

  /// Picture-in-picture where it was, or at the bottom right of the main
  /// window's screen the first time, with the video's shape.
  private func enterPip(_ args: [String: Any]) {
    guard let window else { return }
    let aspect = CGFloat(args["aspect"] as? Double ?? 16 / 9)
    pipAspect = aspect > 0.1 && aspect < 10 ? aspect : 16 / 9
    let width = CGFloat(max(args["width"] as? Int ?? Int(Self.pipWidth), Int(Self.pipMinWidth)))
    var frame = NSRect(x: 0, y: 0, width: width, height: (width / pipAspect).rounded())
    if let x = args["x"] as? Int, let y = args["y"] as? Int {
      frame.origin = NSPoint(x: x, y: y)
    }
    if args["x"] == nil || !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) {
      let area = (main?.screen ?? NSScreen.main)?.visibleFrame ?? .zero
      frame.origin = NSPoint(
        x: area.maxX - Self.pipMargin - frame.width, y: area.minY + Self.pipMargin)
    }
    if mode == .normal { normalFrame = window.frame }
    pipFrame = frame
    mode = .pip
    apply()
  }

  private func apply() {
    guard let window else { return }
    let pip = mode == .pip
    // Picture-in-picture has its own close and back buttons.
    for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
      window.standardWindowButton(button)?.isHidden = pip
    }
    if pip {
      window.contentAspectRatio = NSSize(width: pipAspect, height: 1)
      window.contentMinSize = NSSize(
        width: Self.pipMinWidth, height: (Self.pipMinWidth / pipAspect).rounded())
    } else {
      // Any shape again.
      window.contentResizeIncrements = NSSize(width: 1, height: 1)
      window.contentMinSize = Self.minSize
    }
    if pip {
      // Above other apps' windows, on every Space, beside their full screen.
      window.coversScreen = false
      window.level = .floating
      window.hasShadow = true
      window.hidesOnDeactivate = false
      window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
      if let pipFrame { window.setFrame(pipFrame, display: true) }
    } else if mode == .fullscreen {
      window.coversScreen = true
      window.level = .popUpMenu
      window.hasShadow = false
      window.hidesOnDeactivate = true
      window.collectionBehavior = [.moveToActiveSpace, .fullScreenNone]
      if let screen = main?.screen ?? NSScreen.main {
        window.setFrame(screen.frame, display: true)
      }
    } else {
      window.coversScreen = false
      window.level = .normal
      window.hasShadow = true
      window.hidesOnDeactivate = false
      window.collectionBehavior = [.fullScreenNone]
      if let normalFrame { window.setFrame(normalFrame, display: true) }
    }
    sendStatus()
  }

  private func sendStatus() {
    guard let window else { return }
    let status: [String: Any] = [
      "mode": mode.rawValue,
      "focused": window.isKeyWindow,
    ]
    channel.invokeMethod("status", arguments: status)
  }

  private func sendGeometry() {
    guard let window, mode != .fullscreen else { return }
    let frame = window.frame
    if mode == .pip {
      pipFrame = frame
    } else {
      normalFrame = frame
    }
    channel.invokeMethod(
      "geometry",
      arguments: [
        "width": Int(frame.width), "height": Int(frame.height),
        "x": Int(frame.minX), "y": Int(frame.minY),
      ])
  }

  // NSWindowDelegate

  /// The red light and Cmd+W close the viewer, never the app: the app
  /// decides.
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    channel.invokeMethod("closeRequested", arguments: nil)
    return false
  }

  /// Green switches between full screen and the normal window.
  func windowShouldZoom(_ window: NSWindow, toFrame newFrame: NSRect) -> Bool {
    switch mode {
    case .fullscreen: mode = .normal
    case .normal: mode = .fullscreen
    case .pip: return false
    }
    apply()
    return false
  }

  func windowDidBecomeKey(_ notification: Notification) {
    sendStatus()
  }

  func windowDidResignKey(_ notification: Notification) {
    sendStatus()
  }

  func windowDidMove(_ notification: Notification) {
    sendGeometry()
  }

  func windowDidResize(_ notification: Notification) {
    sendGeometry()
  }
}

/// A second view needs the engine's multi-view mode. Its own switch
/// (`enableMultiView`) refuses once the main window's view is attached, so
/// the flag is set directly. False where this engine has no such flag: the
/// windows that need a second view then stay inside the app.
func enableEngineMultiView(_ engine: FlutterEngine) -> Bool {
  guard class_getInstanceVariable(type(of: engine), "_multiViewEnabled") != nil else {
    NSLog("Opencord: this Flutter engine has no multi-view flag; extra windows stay in the app")
    return false
  }
  engine.setValue(true, forKey: "multiViewEnabled")
  return true
}

/// The "dev.opencord/popout_window" method channel: a member of a call in a
/// window of its own, as many as the app asks for. Each is an ordinary
/// titled window with a Flutter view on the app's engine; the app names
/// each by an id.
final class PopoutWindowChannel: NSObject, NSWindowDelegate {
  /// The traffic lights' band, as the main window's: as tall as the title
  /// row, `AppTitleBar`'s room for them at its start.
  private static let bandHeight: CGFloat = 40
  private static let bandWidth: CGFloat = 78
  private static let lightsInset: CGFloat = 14
  private static let minSize = NSSize(width: 240, height: 160)
  private static let defaultSize = NSSize(width: 640, height: 400)
  /// Each new window sits this far down and right of the last.
  private static let cascade: CGFloat = 24

  private final class Popout {
    let id: String
    let window: NSWindow
    let controller: FlutterViewController

    init(id: String, window: NSWindow, controller: FlutterViewController) {
      self.id = id
      self.window = window
      self.controller = controller
    }
  }

  private weak var main: NSWindow?
  private let engine: FlutterEngine
  private let channel: FlutterMethodChannel
  private var popouts: [String: Popout] = [:]

  init(main: NSWindow, engine: FlutterEngine) {
    self.main = main
    self.engine = engine
    channel = FlutterMethodChannel(
      name: "dev.opencord/popout_window", binaryMessenger: engine.binaryMessenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
  }

  private func handle(_ call: FlutterMethodCall, result: FlutterResult) {
    guard let args = call.arguments as? [String: Any], let id = args["id"] as? String else {
      result(FlutterMethodNotImplemented)
      return
    }
    switch call.method {
    case "open":
      result(open(id, args))
      return
    case "close":
      close(id)
    case "focus":
      popouts[id]?.window.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
    case "minimize":
      popouts[id]?.window.miniaturize(nil)
    case "toggleMaximize":
      popouts[id]?.window.zoom(nil)
    case "startDrag":
      if let window = popouts[id]?.window, let event = NSApp.currentEvent {
        window.performDrag(with: event)
      }
    case "startResize", "showWindowMenu":
      // The frame resizes from its edges; macOS has no window menu.
      break
    default:
      result(FlutterMethodNotImplemented)
      return
    }
    result(nil)
  }

  private func status(of window: NSWindow) -> [String: Any] {
    [
      "maximized": window.isZoomed,
      "fullscreen": window.styleMask.contains(.fullScreen),
      "tiled": false,
      "focused": window.isKeyWindow,
    ]
  }

  /// What the app learns of a window it opened: its view, no shadow margin
  /// (macOS draws the shadow) and the window's state.
  private func opened(_ popout: Popout) -> [String: Any] {
    [
      "view": Int(popout.controller.viewIdentifier),
      "frameMargin": 0,
      "status": status(of: popout.window),
    ]
  }

  private func sendStatus(_ window: NSWindow) {
    guard let popout = entry(of: window) else { return }
    var arguments = status(of: window)
    arguments["id"] = popout.id
    channel.invokeMethod("status", arguments: arguments)
  }

  /// The traffic lights in their band at the title row's start, as the main
  /// window's. The system resets them on some changes, so this runs again
  /// after resizes and focus changes.
  private func placeTrafficLights(_ window: NSWindow) {
    guard !window.styleMask.contains(.fullScreen),
      let close = window.standardWindowButton(.closeButton),
      let miniaturize = window.standardWindowButton(.miniaturizeButton),
      let zoom = window.standardWindowButton(.zoomButton),
      let container = close.superview?.superview
    else { return }
    let spacing = miniaturize.frame.origin.x - close.frame.origin.x
    container.frame = NSRect(
      x: 0, y: window.frame.height - Self.bandHeight, width: Self.bandWidth,
      height: Self.bandHeight)
    for (index, button) in [close, miniaturize, zoom].enumerated() {
      button.setFrameOrigin(
        NSPoint(
          x: Self.lightsInset + CGFloat(index) * spacing,
          y: (Self.bandHeight - button.frame.height) / 2))
    }
  }

  private func open(_ id: String, _ args: [String: Any]) -> [String: Any]? {
    if let popout = popouts[id] {
      popout.window.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
      return opened(popout)
    }
    guard enableEngineMultiView(engine) else { return nil }
    let controller = FlutterViewController(engine: engine, nibName: nil, bundle: nil)
    let width = CGFloat(max(args["width"] as? Int ?? 640, Int(Self.minSize.width)))
    let height = CGFloat(max(args["height"] as? Int ?? 400, Int(Self.minSize.height)))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: width, height: height),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.title = args["title"] as? String ?? "Opencord"
    // The app draws the title bar, as the main window's: a transparent,
    // full-size one with the traffic lights moved into its row.
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.styleMask.insert(.fullSizeContentView)
    window.contentMinSize = Self.minSize
    window.contentViewController = controller
    window.delegate = self
    // Centred on the main window's screen, then stepped down for each window
    // already open so none hides another.
    let area = (main?.screen ?? NSScreen.main)?.visibleFrame ?? .zero
    let step = Self.cascade * CGFloat(popouts.count)
    window.setFrameOrigin(
      NSPoint(
        x: area.midX - window.frame.width / 2 + step,
        y: area.midY - window.frame.height / 2 - step))
    let popout = Popout(id: id, window: window, controller: controller)
    popouts[id] = popout
    placeTrafficLights(window)
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    return opened(popout)
  }

  /// Never `close()`: the app quits when its last window closes, and the
  /// main window may be hidden in the menu bar. Letting go of the view
  /// controller takes its view off the engine.
  private func close(_ id: String) {
    guard let popout = popouts.removeValue(forKey: id) else { return }
    popout.window.delegate = nil
    popout.window.orderOut(nil)
    popout.window.contentViewController = nil
  }

  private func entry(of window: NSWindow) -> Popout? {
    popouts.values.first { $0.window === window }
  }

  // NSWindowDelegate

  /// The red light and Cmd+W ask the app, which closes the window itself.
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if let popout = entry(of: sender) {
      channel.invokeMethod("closeRequested", arguments: ["id": popout.id])
    }
    return false
  }

  func windowDidBecomeKey(_ notification: Notification) {
    guard let window = notification.object as? NSWindow else { return }
    placeTrafficLights(window)
    sendStatus(window)
  }

  func windowDidResignKey(_ notification: Notification) {
    guard let window = notification.object as? NSWindow else { return }
    sendStatus(window)
  }

  func windowDidResize(_ notification: Notification) {
    guard let window = notification.object as? NSWindow, let popout = entry(of: window)
    else { return }
    placeTrafficLights(window)
    sendStatus(window)
    guard !window.isMiniaturized, !window.isZoomed else { return }
    channel.invokeMethod(
      "resized",
      arguments: [
        "id": popout.id, "width": Int(window.frame.width), "height": Int(window.frame.height),
      ])
  }
}
