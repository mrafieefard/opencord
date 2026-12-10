// The `opencord/web_area` channel on macOS (web apps plan Task 7): the
// protocol of lib/src/channel_platform.dart over WKWebView. Each area's
// WKWebView is drawn inside Flutter (smooth plugin pages plan Task 10):
// `create` answers a platform view of `opencord_web_area/view`, whose views
// are empty hosts, and the area's page moves into the newest host in a
// window. With no host in a window, the page is parked hidden in the Flutter
// view, at the size its last `setFrame` gave, and keeps running. Flutter
// draws over a host itself, so nothing is covered by a picture.
// With `drawnInFlutter` off, the page floats above the Flutter view, placed
// by `setFrame`, as before.
//
// The page reaches nothing on its own: its scheme's requests go to the app
// (a WKURLSchemeHandler); navigation stays in its origin (a web link becomes
// `openLink`); media capture, element fullscreen and clipboard reads are
// off; dialogs and the open panel go through the app; the bridge (the init
// script) runs first in every frame and removes WebRTC.
//
// Maps and when their entries leave: `areas` on `dispose` and with the
// plugin; an area's `tasks` when the request is answered or stopped, and
// with the area; `pending` dialogs, files, snapshots and notes are answered
// when the area goes (a note also when its script's wait and 100 ms have
// passed).

import Cocoa
import CryptoKit
import FlutterMacOS
import WebKit

private let scheme = "opencord-plugin"
private let chunk = 256 * 1024
private let viewType = "opencord_web_area/view"

/// Whether pages are drawn inside Flutter's platform views; off, they float
/// above the Flutter view (smooth plugin pages design §5's way back).
private let drawnInFlutter = true

public class OpencordWebAreaPlugin: NSObject, FlutterPlugin {
  private let channel: FlutterMethodChannel
  private weak var registrar: FlutterPluginRegistrar?
  private var areas: [Int: Area] = [:]
  private var monitor: Any?
  /// Each area's hosts now in a window, oldest first: the last one shows
  /// the page.
  private var shownHosts: [Int: [WeakHost]] = [:]

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "opencord/web_area", binaryMessenger: registrar.messenger)
    let plugin = OpencordWebAreaPlugin(channel: channel, registrar: registrar)
    registrar.addMethodCallDelegate(plugin, channel: channel)
    if drawnInFlutter {
      registrar.register(AreaHostFactory(plugin), withId: viewType)
    }
  }

  /// The Flutter view, where pages float or are parked.
  var flutterView: NSView? { registrar?.view }

  /// A host of `area` went into a window: it shows the page from now on.
  func hostShown(_ host: AreaHost) {
    var hosts = (shownHosts[host.area] ?? []).filter { $0.host != nil && $0.host !== host }
    hosts.append(WeakHost(host))
    shownHosts[host.area] = hosts
    areas[host.area]?.place(in: host)
  }

  /// A host of `area` is leaving its window: the page goes to the host shown
  /// before it, or is parked, before it would leave the window too.
  func hostLeaving(_ host: AreaHost) {
    let hosts = (shownHosts[host.area] ?? []).filter { $0.host != nil && $0.host !== host }
    shownHosts[host.area] = hosts.isEmpty ? nil : hosts
    guard let area = areas[host.area], area.container.superview === host else { return }
    if let next = hosts.last?.host {
      area.place(in: next)
    } else {
      area.park(in: flutterView)
    }
  }

  /// Whether `area`'s page takes presses: off, its host lets them through.
  func interactive(_ area: Int) -> Bool {
    areas[area]?.container.interactive ?? false
  }

  init(channel: FlutterMethodChannel, registrar: FlutterPluginRegistrar) {
    self.channel = channel
    self.registrar = registrar
    super.init()
    // Presses inside a page never reach Flutter: they're counted here, and
    // the app's shortcuts are taken before the page sees them.
    monitor = NSEvent.addLocalMonitorForEvents(
      matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
    ) { [weak self] event in
      guard let self else { return event }
      for area in self.areas.values where area.owns(event) {
        if event.type == .keyDown, area.takeShortcut(event) { return nil }
        area.pressed()
      }
      return event
    }
  }

  deinit {
    if let monitor { NSEvent.removeMonitor(monitor) }
  }

  func tell(_ method: String, _ args: [String: Any?]) {
    channel.invokeMethod(method, arguments: args.compactMapValues { $0 ?? NSNull() })
  }

  func ask(_ method: String, _ args: [String: Any?], _ reply: @escaping (Any?) -> Void) {
    channel.invokeMethod(method, arguments: args.compactMapValues { $0 ?? NSNull() }) {
      answer in
      if answer is FlutterError || (answer as? NSObject) == FlutterMethodNotImplemented {
        reply(nil)
      } else {
        reply(answer)
      }
    }
  }

  func has(_ area: Area) -> Bool { areas[area.id] === area }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "create":
      create(args, result)
    case "storageSize":
      guard let id = args["storageId"] as? String, Self.safe(id) else {
        result(FlutterError(code: "failed", message: "bad storage id", details: nil))
        return
      }
      result(Self.storageSize(id))
    case "clearStorage":
      guard let id = args["storageId"] as? String, Self.safe(id) else {
        result(FlutterError(code: "failed", message: "bad storage id", details: nil))
        return
      }
      Self.clearStorage(id) { result(nil) }
    case "dispose":
      if let id = args["area"] as? Int, let area = areas.removeValue(forKey: id) {
        shownHosts[id] = nil
        area.close()
      }
      result(nil)
    default:
      guard let id = args["area"] as? Int, let area = areas[id] else {
        result(FlutterError(code: "no_area", message: call.method, details: nil))
        return
      }
      switch call.method {
      case "setFrame":
        let frame = NSRect(
          x: Self.number(args["x"]), y: Self.number(args["y"]),
          width: Self.number(args["width"]), height: Self.number(args["height"]))
        // The clip is optional: without it the whole frame shows.
        let clip =
          args["clipWidth"] is NSNumber
          ? NSRect(
            x: Self.number(args["clipX"]), y: Self.number(args["clipY"]),
            width: Self.number(args["clipWidth"]), height: Self.number(args["clipHeight"]))
          : frame
        area.setFrame(
          frame, clip: clip, visible: args["visible"] as? Bool ?? false,
          topRadius: Self.number(args["topRadius"]),
          bottomRadius: Self.number(args["bottomRadius"]),
          interactive: args["interactive"] as? Bool ?? true)
        result(nil)
      case "setInteractive":
        area.setInteractive(args["interactive"] as? Bool ?? true)
        result(nil)
      case "post":
        area.post(args["json"] as? String ?? "null")
        result(nil)
      case "reload":
        area.web.reload()
        result(nil)
      case "focus":
        area.web.window?.makeFirstResponder(area.web)
        result(nil)
      case "setShortcuts":
        area.shortcuts = Self.shortcuts(args["shortcuts"])
        result(nil)
      case "snapshot":
        area.snapshot { png in result(png.map { FlutterStandardTypedData(bytes: $0) }) }
      case "takeNote":
        guard let script = args["script"] as? String else {
          result(FlutterError(code: "failed", message: "missing arguments", details: nil))
          return
        }
        area.takeNote(script: script, wait: (args["wait"] as? NSNumber)?.intValue ?? 0) {
          state, url, page in
          var note: [String: Any] = ["state": NSNull(), "url": NSNull(), "page": NSNull()]
          if let state { note["state"] = FlutterStandardTypedData(bytes: state) }
          if let url { note["url"] = url }
          if let page { note["page"] = page }
          result(note)
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func create(_ args: [String: Any], _ result: @escaping FlutterResult) {
    guard let id = args["area"] as? Int, areas[id] == nil,
      let storageId = args["storageId"] as? String, Self.safe(storageId),
      let origin = args["origin"] as? String,
      let entry = args["entryUrl"] as? String, let entryUrl = URL(string: entry)
    else {
      result(FlutterError(code: "failed", message: "bad arguments", details: nil))
      return
    }
    guard let parent = registrar?.view else {
      result(FlutterError(code: "failed", message: "no Flutter view", details: nil))
      return
    }
    let area = Area(
      plugin: self, id: id, storageId: storageId, origin: origin,
      initScript: args["initScript"] as? String ?? "",
      devTools: args["devTools"] as? Bool ?? false)
    area.shortcuts = Self.shortcuts(args["shortcuts"])
    areas[id] = area
    area.container.isHidden = true
    parent.addSubview(area.container)
    area.load(entryUrl, restoring: (args["restoreState"] as? FlutterStandardTypedData)?.data)
    guard drawnInFlutter else {
      result(nil)
      return
    }
    if let host = shownHosts[id]?.last?.host { area.place(in: host) }
    result(["surface": "platformView", "viewType": viewType])
  }

  // MARK: storage

  static func safe(_ id: String) -> Bool {
    !id.isEmpty && id.count <= 64
      && id.unicodeScalars.allSatisfy {
        CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "-" || $0 == "_"
      }
  }

  /// The same UUID for the same storage id, every run.
  static func storeIdentifier(_ id: String) -> UUID {
    var bytes = Array(SHA256.hash(data: Data(("opencord-web-area:" + id).utf8)).prefix(16))
    bytes[6] = (bytes[6] & 0x0F) | 0x50
    bytes[8] = (bytes[8] & 0x3F) | 0x80
    return UUID(
      uuid: (
        bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
        bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
      ))
  }

  static func store(_ id: String) -> WKWebsiteDataStore {
    if #available(macOS 14.0, *) {
      return WKWebsiteDataStore(forIdentifier: storeIdentifier(id))
    }
    // One origin per storage id, so the default store keeps them apart.
    return WKWebsiteDataStore.default()
  }

  /// WebKit's folder for a data store made `forIdentifier`.
  static func storeFolder(_ id: String) -> URL? {
    guard let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)
      .first, let bundle = Bundle.main.bundleIdentifier
    else { return nil }
    return library.appendingPathComponent("WebKit/\(bundle)/WebsiteDataStore")
      .appendingPathComponent(storeIdentifier(id).uuidString)
  }

  static func storageSize(_ id: String) -> Int? {
    guard #available(macOS 14.0, *), let folder = storeFolder(id) else { return nil }
    guard
      let walker = FileManager.default.enumerator(
        at: folder, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
    else { return 0 }
    var total = 0
    for case let url as URL in walker {
      let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
      if values?.isRegularFile == true { total += values?.fileSize ?? 0 }
    }
    return total
  }

  static func clearStorage(_ id: String, done: @escaping () -> Void) {
    if #available(macOS 14.0, *) {
      WKWebsiteDataStore.remove(forIdentifier: storeIdentifier(id)) { _ in
        DispatchQueue.main.async(execute: done)
      }
      return
    }
    let store = WKWebsiteDataStore.default()
    let types = WKWebsiteDataStore.allWebsiteDataTypes()
    store.fetchDataRecords(ofTypes: types) { records in
      let mine = records.filter { $0.displayName == id }
      store.removeData(ofTypes: types, for: mine, completionHandler: done)
    }
  }

  // MARK: arguments

  static func number(_ value: Any?) -> CGFloat {
    if let n = value as? NSNumber { return CGFloat(n.doubleValue) }
    return 0
  }

  static func shortcuts(_ value: Any?) -> [Shortcut] {
    guard let list = value as? [[String: Any]] else { return [] }
    return list.map {
      Shortcut(
        key: ($0["key"] as? NSNumber)?.int64Value ?? 0,
        control: $0["control"] as? Bool ?? false, shift: $0["shift"] as? Bool ?? false,
        alt: $0["alt"] as? Bool ?? false, meta: $0["meta"] as? Bool ?? false)
    }
  }
}

struct Shortcut {
  let key: Int64
  let control, shift, alt, meta: Bool
}

/// Flutter's logical key id for a key press; 0 when not known.
func logicalKey(_ event: NSEvent) -> Int64 {
  switch event.keyCode {
  case 53: return 0x0010000001b  // escape
  case 48: return 0x00100000009  // tab
  case 36, 76: return 0x0010000000d  // return, enter
  case 51: return 0x00100000008  // backspace
  case 117: return 0x0010000007f  // delete
  case 125: return 0x00100000301  // down
  case 123: return 0x00100000302  // left
  case 124: return 0x00100000303  // right
  case 126: return 0x00100000304  // up
  case 119: return 0x00100000305  // end
  case 115: return 0x00100000306  // home
  case 121: return 0x00100000307  // page down
  case 116: return 0x00100000308  // page up
  default: break
  }
  let fKeys: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
  if let index = fKeys.firstIndex(of: event.keyCode) { return 0x00100000801 + Int64(index) }
  guard let text = event.charactersIgnoringModifiers?.lowercased(),
    let scalar = text.unicodeScalars.first, text.unicodeScalars.count == 1,
    scalar.value < 0x80, scalar.value >= 0x20
  else { return 0 }
  return Int64(scalar.value)
}

/// The visible part of an area's frame: a page scrolled half out of sight
/// is cropped, not reflowed.
final class ClipView: NSView {
  /// Off for a preview: the pointer finds the Flutter view instead.
  var interactive = true

  override var isFlipped: Bool { true }

  override func hitTest(_ point: NSPoint) -> NSView? {
    interactive ? super.hitTest(point) : nil
  }

  /// Rounds the corners at the top and the bottom of the screen, whichever
  /// way up the layer counts; a radius of 0 leaves that pair square. A
  /// layer has one radius for the corners it rounds.
  func roundCorners(top: CGFloat, bottom: CGFloat) {
    guard let layer else { return }
    let minY: CACornerMask = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
    let maxY: CACornerMask = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
    var corners: CACornerMask = []
    if top > 0 { corners.formUnion(layer.contentsAreFlipped() ? minY : maxY) }
    if bottom > 0 { corners.formUnion(layer.contentsAreFlipped() ? maxY : minY) }
    layer.maskedCorners = corners
    layer.cornerRadius = max(top, bottom)
  }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.masksToBounds = true
  }

  required init?(coder: NSCoder) { fatalError("not from a nib") }
}

/// The view of one `opencord_web_area/view` platform view: empty until the
/// area's page moves in. It tells the plugin when it goes into a window and
/// when it leaves one; Flutter takes it out of the window as soon as a frame
/// no longer draws it, before disposing of it.
final class AreaHost: NSView {
  let area: Int
  private weak var plugin: OpencordWebAreaPlugin?

  init(area: Int, plugin: OpencordWebAreaPlugin) {
    self.area = area
    self.plugin = plugin
    super.init(frame: .zero)
  }

  required init?(coder: NSCoder) { fatalError("not from a nib") }

  override var isFlipped: Bool { true }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil, window != nil { plugin?.hostLeaving(self) }
    super.viewWillMove(toWindow: newWindow)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { plugin?.hostShown(self) }
  }

  /// Presses on a passive page, or where no page is, go to Flutter.
  override func hitTest(_ point: NSPoint) -> NSView? {
    guard plugin?.interactive(area) ?? false else { return nil }
    let hit = super.hitTest(point)
    return hit === self ? nil : hit
  }
}

struct WeakHost {
  weak var host: AreaHost?
  init(_ host: AreaHost) { self.host = host }
}

/// Makes the hosts of `opencord_web_area/view`, from `{area: <id>}`.
final class AreaHostFactory: NSObject, FlutterPlatformViewFactory {
  private weak var plugin: OpencordWebAreaPlugin?

  init(_ plugin: OpencordWebAreaPlugin) {
    self.plugin = plugin
    super.init()
  }

  func create(withViewIdentifier viewId: Int64, arguments args: Any?) -> NSView {
    let area = ((args as? [String: Any])?["area"] as? NSNumber)?.intValue ?? -1
    guard let plugin else { return NSView(frame: .zero) }
    return AreaHost(area: area, plugin: plugin)
  }

  func createArgsCodec() -> (FlutterMessageCodec & NSObjectProtocol)? {
    FlutterStandardMessageCodec.sharedInstance()
  }
}

/// The area's view, telling when it takes and loses the keyboard.
final class AreaWebView: WKWebView {
  var onFocus: ((Bool) -> Void)?

  override func becomeFirstResponder() -> Bool {
    let took = super.becomeFirstResponder()
    if took { onFocus?(true) }
    return took
  }

  override func resignFirstResponder() -> Bool {
    let gave = super.resignFirstResponder()
    if gave { onFocus?(false) }
    return gave
  }
}

final class Area: NSObject, WKURLSchemeHandler, WKNavigationDelegate, WKUIDelegate,
  WKScriptMessageHandler
{
  let id: Int
  let origin: String
  let storageId: String
  var shortcuts: [Shortcut] = []
  private(set) var web: AreaWebView!
  let container = ClipView(frame: .zero)
  private weak var plugin: OpencordWebAreaPlugin?
  private var lastPress: Date?
  private var closed = false
  /// Requests WebKit still waits for, by identity; gone when stopped.
  private var tasks = Set<ObjectIdentifier>()
  /// What Dart or WebKit still waits for, answered when the area goes.
  private var pending: [UUID: () -> Void] = [:]
  /// Whether a note's page off the origin is being replaced by the entry
  /// page: the engine's way there is refused without telling the app.
  private var leavingNote = false

  init(
    plugin: OpencordWebAreaPlugin, id: Int, storageId: String, origin: String,
    initScript: String, devTools: Bool
  ) {
    self.plugin = plugin
    self.id = id
    self.origin = origin
    self.storageId = storageId
    super.init()
    let config = WKWebViewConfiguration()
    config.websiteDataStore = OpencordWebAreaPlugin.store(storageId)
    config.setURLSchemeHandler(WeakSchemeHandler(self), forURLScheme: scheme)
    config.preferences.javaScriptCanOpenWindowsAutomatically = false
    if #available(macOS 12.3, *) {
      config.preferences.isElementFullscreenEnabled = false
    }
    config.preferences.isFraudulentWebsiteWarningEnabled = false
    config.mediaTypesRequiringUserActionForPlayback = []
    let content = WKUserContentController()
    // The bridge, and with it the WebRTC lock, before anything of the
    // page, in every frame.
    content.addUserScript(
      WKUserScript(source: initScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
    content.add(WeakHandler(self), name: "opencord")
    config.userContentController = content
    web = AreaWebView(frame: .zero, configuration: config)
    web.onFocus = { [weak self] focused in
      guard let self else { return }
      self.plugin?.tell("focus", ["area": self.id, "focused": focused])
    }
    web.navigationDelegate = self
    web.uiDelegate = self
    web.allowsBackForwardNavigationGestures = false
    web.allowsMagnification = false
    if #available(macOS 13.3, *) {
      web.isInspectable = devTools
    }
    container.addSubview(web)
  }

  func close() {
    closed = true
    let waiting = pending
    pending.removeAll()
    for answer in waiting.values { answer() }
    tasks.removeAll()
    web.stopLoading()
    web.configuration.userContentController.removeScriptMessageHandler(forName: "opencord")
    giveBackKeys()
    web.removeFromSuperview()
    container.removeFromSuperview()
  }

  private var alive: Bool { !closed && (plugin?.has(self) ?? false) }

  /// Loads the page from a note's `interactionState` when its page is under
  /// the origin, and the entry page otherwise.
  func load(_ entryUrl: URL, restoring state: Data?) {
    if let state {
      // Setting it restores the history and goes to its current page.
      web.interactionState = state
      if underOrigin(web.backForwardList.currentItem?.url) { return }
      leavingNote = web.backForwardList.currentItem != nil
    }
    web.load(URLRequest(url: entryUrl))
  }

  /// Whether `url` is a page of the origin: `<origin>/…`.
  private func underOrigin(_ url: URL?) -> Bool {
    url?.absoluteString.hasPrefix(origin + "/") ?? false
  }

  private func sameOrigin(_ url: URL?) -> Bool {
    guard let text = url?.absoluteString, text.hasPrefix(origin) else { return false }
    let rest = text.dropFirst(origin.count)
    return rest.isEmpty || rest.first == "/" || rest.first == "?" || rest.first == "#"
  }

  private var sincePress: Int? {
    lastPress.map { Int(Date().timeIntervalSince($0) * 1000) }
  }

  // MARK: placing

  /// Moves the page into `host`, filling it: Flutter places, clips and
  /// rounds the host.
  func place(in host: AreaHost) {
    guard !closed, container.superview !== host else { return }
    container.removeFromSuperview()
    container.frame = host.bounds
    container.autoresizingMask = [.width, .height]
    web.frame = container.bounds
    web.autoresizingMask = [.width, .height]
    container.roundCorners(top: 0, bottom: 0)
    container.isHidden = false
    // MUTATION M3: host.addSubview(container)
  }

  /// Parks the page hidden in `parent`, still running, at the size it had.
  func park(in parent: NSView?) {
    guard !closed else { return }
    giveBackKeys()
    container.isHidden = true
    container.removeFromSuperview()
    container.autoresizingMask = []
    web.autoresizingMask = []
    parent?.addSubview(container)
  }

  private var hosted: Bool { container.superview is AreaHost }

  /// Off, the page takes no pointer or keyboard input, and an earlier press
  /// stops counting as one in the page.
  func setInteractive(_ interactive: Bool) {
    if container.interactive && !interactive {
      giveBackKeys()
      lastPress = nil
    }
    container.interactive = interactive
  }

  /// `frame` and `clip` in Flutter's logical pixels, which are points,
  /// from the view's top left. A page drawn inside Flutter only takes the
  /// frame's size while it's parked (a page loading hidden is laid out at
  /// its real size); its host places it otherwise.
  func setFrame(
    _ frame: NSRect, clip: NSRect, visible: Bool, topRadius: CGFloat, bottomRadius: CGFloat,
    interactive: Bool
  ) {
    if drawnInFlutter {
      guard !hosted else { return }
      container.frame = NSRect(origin: container.frame.origin, size: frame.size)
      web.frame = NSRect(origin: .zero, size: frame.size)
      return
    }
    guard let parent = container.superview else { return }
    let shown = frame.intersection(clip)
    let any = !shown.isNull && shown.width > 0 && shown.height > 0
    let visiblePart = any ? shown : NSRect(x: frame.minX, y: frame.minY, width: 1, height: 1)
    let top =
      parent.isFlipped ? visiblePart.minY : parent.bounds.height - visiblePart.maxY
    container.frame = NSRect(
      x: visiblePart.minX, y: top, width: visiblePart.width, height: visiblePart.height)
    // The container is flipped: the page sits at its offset from the top.
    web.frame = NSRect(
      x: frame.minX - visiblePart.minX, y: frame.minY - visiblePart.minY,
      width: frame.width, height: frame.height)
    if !(visible && any) { giveBackKeys() }
    container.isHidden = !(visible && any)
    // A frame cut short at an end shows no corner of its own there.
    container.roundCorners(
      top: visiblePart.minY - frame.minY < 0.5 ? topRadius : 0,
      bottom: frame.maxY - visiblePart.maxY < 0.5 ? bottomRadius : 0)
    // A preview keeps no keyboard, and an earlier press stops counting as
    // one in the page.
    if container.interactive && !interactive {
      giveBackKeys()
      lastPress = nil
    }
    container.interactive = interactive
  }

  /// A hidden or removed view keeps no keyboard: hand it to Flutter's,
  /// which holds this area.
  private func giveBackKeys() {
    guard let window = web.window, let responder = window.firstResponder as? NSView,
      responder === web || responder.isDescendant(of: web), let flutter = plugin?.flutterView
    else { return }
    window.makeFirstResponder(flutter)
  }

  func owns(_ event: NSEvent) -> Bool {
    guard !container.isHidden, event.window === web.window, let window = web.window else {
      return false
    }
    if event.type == .keyDown {
      guard let responder = window.firstResponder as? NSView else { return false }
      return responder === web || responder.isDescendant(of: web)
    }
    // A press on a preview is the app's, not the page's; so is one on
    // anything Flutter draws over the page (a menu), which the window's hit
    // test gives to Flutter.
    guard container.interactive, let content = window.contentView else { return false }
    let point = content.superview?.convert(event.locationInWindow, from: nil)
      ?? event.locationInWindow
    guard let hit = content.hitTest(point) else { return false }
    return hit === web || hit.isDescendant(of: web)
  }

  func pressed() { lastPress = Date() }

  /// True when the key is one of the app's, which the page never sees.
  func takeShortcut(_ event: NSEvent) -> Bool {
    let key = logicalKey(event)
    guard key != 0 else { return false }
    let flags = event.modifierFlags
    for (index, s) in shortcuts.enumerated()
    where s.key == key && s.control == flags.contains(.control)
      && s.shift == flags.contains(.shift) && s.alt == flags.contains(.option)
      && s.meta == flags.contains(.command)
    {
      plugin?.tell("shortcut", ["area": id, "index": index])
      return true
    }
    return false
  }

  // MARK: the page

  func post(_ json: String) {
    // `json` is JSON from the app, and JSON is a JavaScript expression.
    web.evaluateJavaScript(
      "window.__opencordReceive && window.__opencordReceive(\(json));", completionHandler: nil)
  }

  func snapshot(_ done: @escaping (Data?) -> Void) {
    let key = UUID()
    var answered = false
    let finish: (Data?) -> Void = { [weak self] png in
      guard !answered else { return }
      answered = true
      self?.pending.removeValue(forKey: key)
      done(png)
    }
    pending[key] = { finish(nil) }
    web.takeSnapshot(with: nil) { image, _ in
      guard let image, let tiff = image.tiffRepresentation,
        let bitmap = NSBitmapImageRep(data: tiff)
      else {
        finish(nil)
        return
      }
      finish(bitmap.representation(using: .png, properties: [:]))
    }
    // A page paused by its own dialog can't draw: no picture, the app
    // shows the background.
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { finish(nil) }
  }

  /// A note of the page: its `interactionState`, its address and what
  /// `script` (an async function's body, run with `wait` in a world no page
  /// script reaches) gives. Without the script's answer `wait` + 100 ms in:
  /// a page paused by its own dialog runs no script. The state is read
  /// once the script has answered: WebKit writes a page's scroll position
  /// and form text into its history item only as the page goes hidden,
  /// which the script waits for.
  func takeNote(
    script: String, wait: Int, _ done: @escaping (Data?, String?, String?) -> Void
  ) {
    let key = UUID()
    var answered = false
    let finish: (String?) -> Void = { [weak self] page in
      guard !answered else { return }
      answered = true
      self?.pending.removeValue(forKey: key)
      done(self?.web.interactionState as? Data, self?.web.url?.absoluteString, page)
    }
    pending[key] = { finish(nil) }
    web.callAsyncJavaScript(
      script, arguments: ["wait": wait], in: nil, in: .defaultClient
    ) { answer in
      if case .success(let value) = answer, let page = value as? String {
        finish(page)
      } else {
        finish(nil)
      }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(max(0, wait) + 100)) {
      finish(nil)
    }
  }

  // MARK: WKURLSchemeHandler

  func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
    let key = ObjectIdentifier(task)
    tasks.insert(key)
    guard let url = task.request.url else {
      tasks.remove(key)
      task.didFailWithError(URLError(.badURL))
      return
    }
    var ask: [String: Any?] = ["area": id, "url": url.absoluteString]
    // The page's `Range`: Dart answers a piece of a file with it.
    if let range = task.request.value(forHTTPHeaderField: "Range") {
      ask["range"] = range
    }
    plugin?.ask("fetch", ask) { [weak self] reply in
      guard let self, self.alive, self.tasks.contains(key) else { return }
      self.answer(task, url: url, reply: reply as? [String: Any])
    }
  }

  func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
    tasks.remove(ObjectIdentifier(task))
  }

  private func answer(_ task: WKURLSchemeTask, url: URL, reply: [String: Any]?) {
    let key = ObjectIdentifier(task)
    guard let reply else {
      tasks.remove(key)
      task.didFailWithError(URLError(.cannotLoadFromNetwork))
      return
    }
    let status = (reply["status"] as? NSNumber)?.intValue ?? 500
    let headers = reply["headers"] as? [String: String] ?? [:]
    guard
      let response = HTTPURLResponse(
        url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)
    else {
      tasks.remove(key)
      task.didFailWithError(URLError(.badServerResponse))
      return
    }
    if let path = reply["file"] as? String {
      // A piece (`offset`, `length`) is only that slice: WebKit keeps what
      // the page hasn't read, so a big file goes in pieces (Dart's rule).
      let offset = (reply["offset"] as? NSNumber)?.uint64Value
      let length = (reply["length"] as? NSNumber)?.intValue
      stream(task, response: response, path: path, offset: offset, length: length)
      return
    }
    task.didReceive(response)
    if let body = reply["body"] as? FlutterStandardTypedData {
      task.didReceive(body.data)
    }
    tasks.remove(key)
    task.didFinish()
  }

  /// A file in chunks, read off the main thread: a big file never sits in
  /// memory whole.
  private func stream(
    _ task: WKURLSchemeTask, response: HTTPURLResponse, path: String,
    offset: UInt64? = nil, length: Int? = nil
  ) {
    let key = ObjectIdentifier(task)
    guard let handle = FileHandle(forReadingAtPath: path) else {
      tasks.remove(key)
      task.didFailWithError(URLError(.fileDoesNotExist))
      return
    }
    if let offset {
      do {
        try handle.seek(toOffset: offset)
      } catch {
        try? handle.close()
        tasks.remove(key)
        task.didFailWithError(URLError(.cannotOpenFile))
        return
      }
    }
    task.didReceive(response)
    let queue = DispatchQueue(label: "opencord.web_area.file")
    var left = length ?? Int.max
    func next() {
      queue.async {
        let data =
          left > 0 ? ((try? handle.read(upToCount: min(chunk, left))) ?? Data()) : Data()
        left -= data.count
        DispatchQueue.main.async { [weak self] in
          guard let self, self.alive, self.tasks.contains(key) else {
            try? handle.close()
            return
          }
          if data.isEmpty {
            try? handle.close()
            self.tasks.remove(key)
            task.didFinish()
            return
          }
          task.didReceive(data)
          next()
        }
      }
    }
    next()
  }

  // MARK: WKNavigationDelegate

  func webView(
    _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
    decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
  ) {
    // A frame shows the page's own files or a website over https: nothing
    // else, and no document the page writes itself (`srcdoc`), which the
    // content policy has no say over.
    if sameOrigin(action.request.url)
      || (action.targetFrame?.isMainFrame == false && action.request.url?.scheme == "https")
    {
      decisionHandler(.allow)
      return
    }
    decisionHandler(.cancel)
    // A note's page off the origin, which the entry page replaces.
    if leavingNote && action.targetFrame?.isMainFrame != false { return }
    // Off-origin: a web link in the page itself is offered to the app;
    // anything in a frame, or not on the web, is only reported.
    let text = action.request.url?.absoluteString ?? ""
    let web = text.hasPrefix("https://") || text.hasPrefix("http://")
    if web && (action.targetFrame?.isMainFrame ?? true) {
      plugin?.tell("openLink", ["area": id, "url": text, "sincePressMs": sincePress])
    } else {
      plugin?.tell("navigationBlocked", ["area": id, "url": text])
    }
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
    decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
  ) {
    // Downloads are refused: only what the page can show.
    decisionHandler(response.canShowMIMEType ? .allow : .cancel)
  }

  func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
    leavingNote = false
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    plugin?.tell("loaded", ["area": id])
  }

  func webView(
    _ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error
  ) {
    failed(error)
  }

  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: Error
  ) {
    failed(error)
  }

  private func failed(_ error: Error) {
    let ns = error as NSError
    // A navigation this area cancelled isn't a failure of the page.
    if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
    if ns.domain == "WebKitErrorDomain" && ns.code == 102 { return }
    plugin?.tell("loadFailed", ["area": id, "message": error.localizedDescription])
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    plugin?.tell("processGone", ["area": id])
  }

  // MARK: WKUIDelegate

  func webView(
    _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
    for action: WKNavigationAction, windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    let text = action.request.url?.absoluteString ?? ""
    if text.hasPrefix("https://") || text.hasPrefix("http://") {
      plugin?.tell("openLink", ["area": id, "url": text, "sincePressMs": sincePress])
    } else {
      plugin?.tell("navigationBlocked", ["area": id, "url": text])
    }
    return nil
  }

  @available(macOS 12.0, *)
  func webView(
    _ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
    initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
    decisionHandler: @escaping (WKPermissionDecision) -> Void
  ) {
    decisionHandler(.deny)
  }

  private func dialog(
    _ kind: String, _ message: String, _ defaultText: String?,
    _ done: @escaping (Bool, String?) -> Void
  ) {
    let key = UUID()
    var answered = false
    let finish: (Bool, String?) -> Void = { [weak self] ok, text in
      guard !answered else { return }
      answered = true
      self?.pending.removeValue(forKey: key)
      done(ok, text)
    }
    pending[key] = { finish(false, nil) }
    plugin?.ask(
      "dialog",
      ["area": id, "kind": kind, "message": message, "defaultText": defaultText]
    ) { reply in
      let map = reply as? [String: Any]
      finish(map?["ok"] as? Bool ?? false, map?["text"] as? String)
    }
  }

  func webView(
    _ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
    initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void
  ) {
    dialog("alert", message, nil) { _, _ in completionHandler() }
  }

  func webView(
    _ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
    initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void
  ) {
    dialog("confirm", message, nil) { ok, _ in completionHandler(ok) }
  }

  func webView(
    _ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
    defaultText: String?, initiatedByFrame frame: WKFrameInfo,
    completionHandler: @escaping (String?) -> Void
  ) {
    dialog("prompt", prompt, defaultText ?? "") { ok, text in
      completionHandler(ok ? (text ?? "") : nil)
    }
  }

  func webView(
    _ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
    initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void
  ) {
    let key = UUID()
    var answered = false
    let finish: ([URL]?) -> Void = { [weak self] urls in
      guard !answered else { return }
      answered = true
      self?.pending.removeValue(forKey: key)
      completionHandler(urls)
    }
    pending[key] = { finish(nil) }
    plugin?.ask(
      "chooseFiles",
      ["area": id, "accept": [String](), "multiple": parameters.allowsMultipleSelection]
    ) { reply in
      let paths = (reply as? [String: Any])?["paths"] as? [String] ?? []
      finish(paths.isEmpty ? nil : paths.map { URL(fileURLWithPath: $0) })
    }
  }

  // MARK: WKScriptMessageHandler

  func userContentController(
    _ controller: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    // Only the page itself, from its own origin.
    let source = message.frameInfo.securityOrigin
    let from = "\(source.protocol)://\(source.host)"
    guard message.frameInfo.isMainFrame, from == origin,
      let json = message.body as? String
    else { return }
    plugin?.tell("message", ["area": id, "json": json, "sincePressMs": sincePress])
  }
}

/// WebKit keeps its scheme handler for as long as the web view lives, and the
/// area keeps the web view: handed to WebKit itself, neither would ever go,
/// and a closed page would keep running.
final class WeakSchemeHandler: NSObject, WKURLSchemeHandler {
  weak var target: WKURLSchemeHandler?

  init(_ target: WKURLSchemeHandler) { self.target = target }

  func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
    guard let target else {
      task.didFailWithError(URLError(.cancelled))
      return
    }
    target.webView(webView, start: task)
  }

  func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
    target?.webView(webView, stop: task)
  }
}

/// The content controller keeps its handlers: this keeps it from keeping
/// the area.
final class WeakHandler: NSObject, WKScriptMessageHandler {
  weak var target: WKScriptMessageHandler?
  init(_ target: WKScriptMessageHandler) { self.target = target }
  func userContentController(
    _ controller: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    target?.userContentController(controller, didReceive: message)
  }
}
