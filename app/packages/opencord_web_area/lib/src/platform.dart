import 'dart:async';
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
  });

  /// Its storage's name; the origin's host.
  final String storageId;

  /// Like `opencord-plugin://<host>`.
  final String origin;
  final String entryUrl;
  final String initScript;
  final bool devTools;
  final WebAreaFiles files;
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
}

/// Why a native view couldn't be made.
class WebAreaUnavailable implements Exception {
  const WebAreaUnavailable(this.availability, [this.message]);

  final WebAreaAvailability availability;
  final String? message;

  @override
  String toString() => 'WebAreaUnavailable($availability, $message)';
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

  /// Makes the native view of [area], hidden until [setFrame]. Throws
  /// [WebAreaUnavailable] when the system's web view is missing.
  Future<void> create(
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
  Future<void> post(int area, String json);
  Future<void> reload(int area);
  Future<void> focus(int area);

  /// A picture of the page, or null.
  Future<WebAreaPixels?> snapshot(int area);
  Future<void> setShortcuts(int area, List<SingleActivator> shortcuts);
  Future<void> dispose(int area);
  Future<int?> sizeOf(String storageId);
  Future<void> clear(String storageId);
}
