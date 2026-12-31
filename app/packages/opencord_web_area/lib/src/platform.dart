import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// What a web area's page asked for, answered by the app (the core serves
/// it). Exactly one of [body] and [filePath] is set: a file is streamed
/// from disk by the native part, never read here whole. With [fileOffset]
/// and [fileLength], only that slice of the file is sent (a `206`).
class WebAreaResponse {
  const WebAreaResponse.bytes({
    required this.status,
    required this.headers,
    required Uint8List bytes,
  }) : body = bytes,
       filePath = null,
       fileOffset = null,
       fileLength = null;

  const WebAreaResponse.file({
    required this.status,
    required this.headers,
    required String path,
    int? offset,
    int? length,
  }) : filePath = path,
       fileOffset = offset,
       fileLength = length,
       body = null;

  final int status;
  final Map<String, String> headers;
  final Uint8List? body;
  final String? filePath;
  final int? fileOffset;
  final int? fileLength;
}

/// How a [WebAreaPixels]' bytes are laid out.
enum WebAreaPixelFormat {
  /// A PNG file (Windows, macOS).
  png,

  /// Rows of 32-bit pixels, blue first, alpha premultiplied (Linux: a
  /// cairo image surface's bytes on a little-endian machine).
  bgra,
}

/// A picture of a page, as the native side took it.
class WebAreaPixels {
  const WebAreaPixels({
    required this.bytes,
    required this.width,
    required this.height,
    required this.stride,
    required this.format,
  });

  final Uint8List bytes;

  /// In pixels. 0 for a PNG, which carries its size itself.
  final int width;
  final int height;

  /// Bytes from the start of one row to the next. 0 for a PNG.
  final int stride;
  final WebAreaPixelFormat format;
}

/// What a page was showing when its view went, to load it back from later
/// (smooth plugin pages design §10, §11). Its JSON ([toJson]) is what the
/// app keeps on disk; the [picture] never goes there.
class WebAreaNote {
  const WebAreaNote({
    this.engineState,
    this.url,
    this.scrollX = 0,
    this.scrollY = 0,
    this.session,
    this.picture,
  });

  /// Rebuilds a note from [toJson]'s map. Throws a [FormatException] for
  /// anything else.
  factory WebAreaNote.fromJson(Map<String, Object?> json) {
    if (json case {
      'v': 1,
      'engine': final String? engine,
      'url': final String? url,
      'sx': final num sx,
      'sy': final num sy,
      'session': final String? session,
    }) {
      return WebAreaNote(
        engineState: engine == null ? null : base64Decode(engine),
        url: url,
        scrollX: sx.toDouble(),
        scrollY: sy.toDouble(),
        session: session,
      );
    }
    throw const FormatException('not a web area note');
  }

  /// The engine's own record of the view: its address, back/forward
  /// history, scroll position and typed form text, in every frame (Linux:
  /// WebKitGTK's session state; macOS: `interactionState`). Null on
  /// Windows.
  final Uint8List? engineState;

  /// The page's address.
  final String? url;

  /// The page's scroll position, in CSS pixels; Windows puts it back.
  final double scrollX;
  final double scrollY;

  /// The page's `sessionStorage`, as a JSON list of `[key, value]` pairs.
  final String? session;

  /// A picture of the page as it was, when the engine could take one of a
  /// hidden page; kept in memory only.
  final WebAreaPixels? picture;

  Map<String, Object?> toJson() => {
    'v': 1,
    'engine': switch (engineState) {
      final state? => base64Encode(state),
      null => null,
    },
    'url': url,
    'sx': scrollX,
    'sy': scrollY,
    'session': session,
  };

  /// This note with [session] and [picture] as given, null too.
  WebAreaNote copyWith({
    required String? session,
    required WebAreaPixels? picture,
  }) => WebAreaNote(
    engineState: engineState,
    url: url,
    scrollX: scrollX,
    scrollY: scrollY,
    session: session,
    picture: picture,
  );
}

/// Where a web area's files come from.
abstract class WebAreaFiles {
  Future<WebAreaResponse> fetch(String url);
}

/// One web area: its origin, its storage, its first page and the script
/// that runs before the page's own.
class WebAreaConfig {
  const WebAreaConfig({
    required this.storageId,
    required this.origin,
    required this.entryUrl,
    required this.initScript,
    required this.devTools,
    required this.files,
    this.restore,
  });

  /// Its storage's name; the origin's host.
  final String storageId;

  /// Like `opencord-plugin://<host>`.
  final String origin;
  final String entryUrl;
  final String initScript;
  final bool devTools;
  final WebAreaFiles files;

  /// A note to load the page back from instead of [entryUrl]. One that
  /// leads off [origin] loads [entryUrl].
  final WebAreaNote? restore;
}

/// Whether a web area's native view could be made.
enum WebAreaAvailability {
  checking,
  ready,
  webkitMissing,
  webview2Missing,
  failed,
}

/// A page dialog (`alert`, `confirm`, `prompt`) waiting for the app. The
/// page is paused until it's answered. It's answered exactly once: later
/// answers are ignored, and one nobody answers is answered `ok: false`
/// when its area goes.
class WebAreaDialogRequest {
  WebAreaDialogRequest({
    required this.kind,
    required this.message,
    this.defaultText,
  });

  /// `alert`, `confirm` or `prompt`.
  final String kind;
  final String message;
  final String? defaultText;
  final _answer = Completer<({bool ok, String? text})>();

  Future<({bool ok, String? text})> get answered => _answer.future;
  bool get isAnswered => _answer.isCompleted;

  void answer({required bool ok, String? text}) {
    if (!_answer.isCompleted) _answer.complete((ok: ok, text: text));
  }
}

/// The engine's own file chooser asking for files. Answered exactly once,
/// as [WebAreaDialogRequest] is; one nobody answers picks nothing.
class WebAreaFileRequest {
  WebAreaFileRequest({required this.accept, required this.multiple});

  final List<String> accept;
  final bool multiple;
  final _answer = Completer<List<String>>();

  Future<List<String>> get answered => _answer.future;
  bool get isAnswered => _answer.isCompleted;

  void answer(List<String> paths) {
    if (!_answer.isCompleted) _answer.complete(List.unmodifiable(paths));
  }
}

/// What a native view tells its controller.
abstract interface class WebAreaHost {
  Future<WebAreaResponse> fetch(String url);
  void loaded();
  void loadFailed(String message);
  void processGone();
  void navigationBlocked(String url);
  void openLink(String url, int? sincePressMs);
  void message(String json, int? sincePressMs);
  Future<({bool ok, String? text})> dialog(
    String kind,
    String message,
    String? defaultText,
  );
  Future<List<String>> chooseFiles(List<String> accept, bool multiple);
  void focus(bool focused);
  void shortcut(int index);

  /// The pointer over a [WebAreaTexture]'s page changed: a name of
  /// [webAreaCursors].
  void cursor(String name);

  /// The popups (a `<select>` list, the context menu) open over a
  /// [WebAreaTexture]'s page, bottom first; empty when none is.
  void popups(List<WebAreaPopup> popups);

  /// The page reaches the screen another way from now on (Linux: a page
  /// drawn inside Flutter whose helper failed before it drew, made again
  /// as a floating view).
  void surface(WebAreaSurface surface);
}

/// A popup drawn over a [WebAreaTexture]'s page: its own texture, at
/// [rect] in the page's logical pixels (it may reach past the page, which
/// clips it).
final class WebAreaPopup {
  const WebAreaPopup(this.textureId, this.rect);
  final int textureId;
  final Rect rect;

  @override
  bool operator ==(Object other) =>
      other is WebAreaPopup &&
      other.textureId == textureId &&
      other.rect == rect;

  @override
  int get hashCode => Object.hash(textureId, rect);
}

/// Whether pages can be drawn inside Flutter here (Linux: through the
/// app's own compositor), and why not when they can't: [reason] is a
/// sentence for the settings row. [available] with a [reason]: they can, but
/// the pages of some plugins float for the rest of the run, and that is why.
final class WebAreaInsideStatus {
  const WebAreaInsideStatus({required this.available, this.reason});
  final bool available;
  final String? reason;
}

/// A `loadFailed`'s message when a page drawn inside Flutter (Linux) couldn't
/// start its sandbox: `kNoSandbox` in `linux/plugin_inside.cc`, to the letter.
const webAreaNoSandbox =
    "the page's sandbox couldn't start (this system may block unprivileged "
    'user namespaces).';

/// What sent a [WebAreaPointer].
enum WebAreaPointerKind { mouse, touch, pen }

/// What a [WebAreaPointer] did. `scroll` is a wheel's turn; `pan` and
/// `panEnd` are two fingers moving on a touchpad, and lifting off it.
enum WebAreaPointerPhase {
  hover,
  down,
  move,
  up,
  cancel,
  scroll,
  pan,
  panEnd,
  leave,
}

/// A pointer event on a [WebAreaTexture]'s page, which only gets the input
/// the app sends it.
class WebAreaPointer {
  const WebAreaPointer({
    required this.kind,
    required this.phase,
    required this.position,
    this.pointer = 0,
    this.buttons = 0,
    this.scrollDelta = Offset.zero,
  });

  final WebAreaPointerKind kind;
  final WebAreaPointerPhase phase;

  /// In logical pixels, from the page's top left.
  final Offset position;

  /// Which pointer, for touch and pen.
  final int pointer;

  /// Flutter's button bits ([kPrimaryButton], [kSecondaryButton], ...).
  final int buttons;

  /// How far the page goes, in logical pixels, for
  /// [WebAreaPointerPhase.scroll] and [WebAreaPointerPhase.pan].
  final Offset scrollDelta;
}

/// The cursors a [WebAreaTexture]'s page may ask for, by the names the
/// native part sends.
const webAreaCursors = <String, MouseCursor>{
  'basic': SystemMouseCursors.basic,
  'click': SystemMouseCursors.click,
  'text': SystemMouseCursors.text,
  'wait': SystemMouseCursors.wait,
  'progress': SystemMouseCursors.progress,
  'precise': SystemMouseCursors.precise,
  'move': SystemMouseCursors.move,
  'forbidden': SystemMouseCursors.forbidden,
  'help': SystemMouseCursors.help,
  'resizeUpDown': SystemMouseCursors.resizeUpDown,
  'resizeLeftRight': SystemMouseCursors.resizeLeftRight,
  'resizeUpLeftDownRight': SystemMouseCursors.resizeUpLeftDownRight,
  'resizeUpRightDownLeft': SystemMouseCursors.resizeUpRightDownLeft,
};

/// Why a native view couldn't be made.
class WebAreaUnavailable implements Exception {
  const WebAreaUnavailable(this.availability, [this.message]);

  final WebAreaAvailability availability;
  final String? message;

  @override
  String toString() => 'WebAreaUnavailable($availability, $message)';
}

/// How a web area's page reaches the screen, as `create` answered.
sealed class WebAreaSurface {
  const WebAreaSurface();
}

/// A native view floating above Flutter, placed by `setFrame` (Linux, and
/// any system whose own way couldn't start): covered by a picture while
/// Flutter draws over it.
final class WebAreaFloating extends WebAreaSurface {
  const WebAreaFloating();
}

/// A native view inside Flutter's own platform view of [viewType] (macOS):
/// Flutter draws over it, so it is never covered by a picture.
final class WebAreaPlatformView extends WebAreaSurface {
  const WebAreaPlatformView(this.viewType);
  final String viewType;
}

/// The page drawn into the Flutter texture [textureId] (Windows): Flutter
/// draws over it, and sends it its pointer events.
final class WebAreaTexture extends WebAreaSurface {
  const WebAreaTexture(this.textureId);
  final int textureId;
}

/// The native side of web areas: one per app. [instance] is set at start.
abstract class WebAreaPlatform {
  static WebAreaPlatform? _instance;

  /// The app's platform; set once at start ([ChannelWebAreaPlatform]) or by
  /// a test ([FakeWebAreaPlatform]).
  static WebAreaPlatform get instance =>
      _instance ?? (throw StateError('WebAreaPlatform.instance is not set'));
  static set instance(WebAreaPlatform platform) => _instance = platform;

  /// How many bytes the storage holds; null where the system can't tell.
  static Future<int?> storageSize(String storageId) =>
      instance.sizeOf(storageId);

  /// Empties the storage. Only with no open area of that storage id.
  static Future<void> clearStorage(String storageId) =>
      instance.clear(storageId);

  /// Makes the native view of [area], hidden until [setFrame] or its
  /// platform view shows it, and says how it reaches the screen. Throws
  /// [WebAreaUnavailable] when the system's web view is missing.
  Future<WebAreaSurface> create(
    int area,
    WebAreaConfig config,
    List<SingleActivator> shortcuts,
    WebAreaHost host,
  );

  /// Places the view, in logical pixels of the Flutter view. The page is
  /// laid out at [frame]; only the part inside [clip] shows (the whole
  /// frame when null), so a page scrolled half away is cut, not squeezed.
  ///
  /// The view floats above Flutter, so it does two things itself:
  /// [topRadius] and [bottomRadius] round the corners of [frame] (the one
  /// radius, where both are set), and a view that
  /// isn't [interactive] shows its running page but takes no pointer or
  /// keyboard input; presses on it reach Flutter.
  Future<void> setFrame(
    int area,
    Rect frame, {
    required bool visible,
    Rect? clip,
    double topRadius = 0,
    double bottomRadius = 0,
    bool interactive = true,
  });

  /// Whether a [WebAreaPlatformView]'s page takes pointer and keyboard
  /// input; off, presses on it reach Flutter. A floating view gets it with
  /// [setFrame].
  Future<void> setInteractive(int area, bool interactive);

  /// Sends a [WebAreaTexture]'s page a pointer event.
  Future<void> pointer(int area, WebAreaPointer event);

  /// Drops files on a [WebAreaTexture]'s page at [position] (logical, in
  /// the page).
  Future<void> drop(int area, Offset position, List<String> paths);
  Future<void> post(int area, String json);
  Future<void> reload(int area);
  Future<void> focus(int area);

  /// Takes the keyboard from [area]'s page. Only a page Flutter draws on
  /// Linux has it by Flutter's focus; elsewhere the system moves it.
  Future<void> blur(int area) async {}

  /// A picture of the page, or null.
  Future<WebAreaPixels?> snapshot(int area);

  /// A note of the page, without its picture, or null. Its `sessionStorage`
  /// is read once the page has gone hidden and had its turn to write it,
  /// within 200 ms.
  Future<WebAreaNote?> takeNote(int area);
  Future<void> setShortcuts(int area, List<SingleActivator> shortcuts);
  Future<void> dispose(int area);
  Future<int?> sizeOf(String storageId);
  Future<void> clear(String storageId);

  /// Whether this system can draw pages inside Flutter. Where it has no
  /// way to, it can't.
  Future<WebAreaInsideStatus> insideStatus() async =>
      const WebAreaInsideStatus(available: false);
}
