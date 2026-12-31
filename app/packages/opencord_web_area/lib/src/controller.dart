import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'log.dart';
import 'platform.dart';

/// How long [WebAreaController.snapshot] waits: a page paused by its own
/// dialog may never draw. Longer than the native side waits for its engine,
/// so the picture it falls back to still arrives.
const webAreaSnapshotWait = Duration(milliseconds: 400);

/// How long [WebAreaController.takeNote] waits, the page's `sessionStorage`
/// script (200 ms of it) and the picture included.
const webAreaNoteWait = Duration(milliseconds: 400);

/// How much longer than the note itself [WebAreaController.takeNote] waits
/// for its picture: an engine that has none of a hidden page (Windows)
/// mustn't hold every note back the whole [webAreaNoteWait].
const webAreaNotePictureGrace = Duration(milliseconds: 50);

/// The most `sessionStorage` a note keeps, as UTF-8 JSON; the core refuses
/// more (`SESSION_MAX_BYTES` in `views/web/notes.rs`).
const webAreaSessionMaxBytes = 1048576;

/// Something a web area tells the app.
sealed class WebAreaEvent {
  const WebAreaEvent();
}

/// The page finished loading.
class WebAreaLoaded extends WebAreaEvent {
  const WebAreaLoaded();
}

class WebAreaLoadFailed extends WebAreaEvent {
  const WebAreaLoadFailed(this.message);
  final String message;
}

/// The engine's process for the page ended.
class WebAreaGone extends WebAreaEvent {
  const WebAreaGone();
}

/// The page tried to go somewhere it may not; nothing loaded.
class WebAreaNavigationBlocked extends WebAreaEvent {
  const WebAreaNavigationBlocked(this.url);
  final String url;
}

/// A link or a new window to an `http(s)` address, refused by the native
/// side; the app may offer it.
class WebAreaOpenLink extends WebAreaEvent {
  const WebAreaOpenLink(this.url, this.sincePressMs);
  final String url;

  /// Milliseconds since the last press inside the page; null for none.
  final int? sincePressMs;
}

class WebAreaDialog extends WebAreaEvent {
  const WebAreaDialog(this.request);
  final WebAreaDialogRequest request;
}

class WebAreaChooseFiles extends WebAreaEvent {
  const WebAreaChooseFiles(this.request);
  final WebAreaFileRequest request;
}

class WebAreaFocus extends WebAreaEvent {
  const WebAreaFocus(this.focused);
  final bool focused;
}

/// One of the app's shortcuts was pressed while the page had focus: its
/// index in [WebAreaController.shortcuts].
class WebAreaShortcut extends WebAreaEvent {
  const WebAreaShortcut(this.index);
  final int index;
}

/// A message from the page's bridge.
class WebAreaMessage {
  const WebAreaMessage(this.json, this.sincePressMs);
  final String json;

  /// Milliseconds since the last press inside the page; null for none.
  final int? sincePressMs;
}

/// One plugin page. It owns the native view: a [WebArea] only places it,
/// and only [dispose] destroys it, so the page can move between widgets
/// without reloading.
class WebAreaController {
  WebAreaController(this.config, {WebAreaPlatform? platform})
    : _platform = platform ?? WebAreaPlatform.instance,
      area = _nextArea++ {
    _created = _create();
  }

  static int _nextArea = 1;

  final WebAreaConfig config;
  final WebAreaPlatform _platform;

  /// This area's id on the platform.
  final int area;
  late final Future<void> _created;
  final _messages = StreamController<WebAreaMessage>.broadcast(sync: true);
  final _events = StreamController<WebAreaEvent>.broadcast(sync: true);
  final _availability = ValueNotifier(WebAreaAvailability.checking);
  final _dialogs = <WebAreaDialogRequest>{};
  final _fileRequests = <WebAreaFileRequest>{};
  List<SingleActivator> _shortcuts = const [];
  bool _disposed = false;

  /// The [WebArea] that placed the view last: only it may hide the view
  /// when it unmounts, so moving the page to another one keeps it shown.
  Object? placedBy;

  /// Whether the first load of a page made from [WebAreaConfig.restore] is
  /// still to be logged.
  late bool _restoring = config.restore != null;

  /// What the page sends, as the bridge wrote it.
  Stream<String> get messages =>
      _messages.stream.map((message) => message.json);

  /// [messages] with how long ago the page was last pressed, for what may
  /// only follow a press (opening a link, reading the clipboard).
  Stream<WebAreaMessage> get messagesWithPress => _messages.stream;
  Stream<WebAreaEvent> get events => _events.stream;

  /// Whether the page has the keyboard, as the native view last said.
  bool get pageFocused => _pageFocused;
  bool _pageFocused = false;
  ValueListenable<WebAreaAvailability> get availability => _availability;
  WebAreaPlatform get platform => _platform;

  /// The popups open over a [WebAreaTexture]'s page, bottom first.
  ValueListenable<List<WebAreaPopup>> get popups => _popups;
  final _popups = ValueNotifier<List<WebAreaPopup>>(const []);

  /// The pointer the page asks for over a [WebAreaTexture].
  ValueListenable<MouseCursor> get cursor => _cursor;
  final _cursor = ValueNotifier<MouseCursor>(SystemMouseCursors.basic);

  /// Sends a [WebAreaTexture]'s page a pointer event; [WebArea] calls it.
  void pointer(WebAreaPointer event) {
    if (!_ready) return;
    unawaited(
      _platform.pointer(area, event).catchError((Object error) {
        _log('pointer', error);
      }, test: (error) => error is PlatformException),
    );
  }

  /// Drops files on a [WebAreaTexture]'s page; [WebArea] calls it. Does
  /// nothing on Linux, whose native part has no `drop`.
  void drop(Offset position, List<String> paths) {
    if (!_ready || paths.isEmpty) return;
    unawaited(
      _platform.drop(area, position, paths).catchError(
        (Object error) {
          _log('drop', error);
        },
        test: (error) =>
            error is PlatformException || error is MissingPluginException,
      ),
    );
  }

  /// How the page reaches the screen: [WebAreaFloating] until the native
  /// view is made and says otherwise.
  ValueListenable<WebAreaSurface> get surface => _surface;
  final _surface = ValueNotifier<WebAreaSurface>(const WebAreaFloating());

  Future<void> _create() async {
    try {
      final surface = await _platform.create(
        area,
        config,
        _shortcuts,
        _Host(this),
      );
      if (_disposed) {
        // Closed while the view was being made (a `create` that waited for
        // the status of drawing inside Flutter, say): [dispose] saw it not
        // ready, so the view is ended here, before [dispose] goes on.
        try {
          await _platform.dispose(area);
        } on PlatformException catch (error) {
          _log('dispose', error);
        }
        return;
      }
      _surface.value = surface;
      _availability.value = WebAreaAvailability.ready;
    } on WebAreaUnavailable catch (error) {
      if (!_disposed) _availability.value = error.availability;
    }
  }

  bool get _ready =>
      !_disposed && _availability.value == WebAreaAvailability.ready;

  /// Sends the page a bridge message.
  void post(String json) {
    unawaited(_whenReady(() => _platform.post(area, json)));
  }

  Future<void> reload() => _whenReady(() => _platform.reload(area));

  /// Gives the page the keyboard. Where [followsFlutterFocus], it takes
  /// Flutter's focus, and the [WebArea] showing the page tells the page.
  /// While the page is covered, passive or not shown, nothing is taken: the
  /// wish waits until it is uncovered, and then holds only if nothing else
  /// has the focus.
  Future<void> focus() async {
    await _created;
    if (!_ready) return;
    if (!followsFlutterFocus) return giveKeyboard();
    if (focusAllowed) {
      focusWanted = false;
      focusNode.requestFocus();
    } else {
      focusWanted = true;
    }
  }

  /// Tells the native page it has the keyboard; [focus] and [WebArea] call
  /// it.
  @internal
  Future<void> giveKeyboard() => _whenReady(() => _platform.focus(area));

  /// Whether the [WebArea] showing the page lets it have the keyboard: it is
  /// drawn, uncovered and takes input. [WebArea] sets it.
  @internal
  bool focusAllowed = false;

  /// A page [followsFlutterFocus] had the keyboard, or was asked for it,
  /// while [focusAllowed] was off: [WebArea] gives it back once it is on,
  /// unless something else took the focus meanwhile.
  @internal
  bool focusWanted = false;

  /// Takes the keyboard from the page; Flutter's focus stays where it is.
  Future<void> blur() => _whenReady(() => _platform.blur(area));

  /// Flutter's focus for a page that [followsFlutterFocus]; the [WebArea]
  /// showing the page holds it. Not a stop for Tab: in the page, Tab is the
  /// page's, and it couldn't lead out again.
  final focusNode = FocusNode(debugLabel: 'web area', skipTraversal: true);

  /// Whether Flutter's focus says who has the keyboard: a page drawn inside
  /// Flutter on Linux has no window of its own for the system to focus.
  bool get followsFlutterFocus =>
      defaultTargetPlatform == TargetPlatform.linux &&
      _surface.value is WebAreaTexture;

  /// Whether a platform view's page takes input; [WebArea] calls it.
  Future<void> setInteractive(bool interactive) =>
      _whenReady(() => _platform.setInteractive(area, interactive));

  /// Places the view; [WebArea] calls it on every layout change.
  Future<void> setFrame(
    Rect frame, {
    required bool visible,
    Rect? clip,
    double topRadius = 0,
    double bottomRadius = 0,
    bool interactive = true,
  }) => _whenReady(
    () => _platform.setFrame(
      area,
      frame,
      visible: visible,
      clip: clip,
      topRadius: topRadius,
      bottomRadius: bottomRadius,
      interactive: interactive,
    ),
  );

  /// A picture of the page, or null if none came within
  /// [webAreaSnapshotWait].
  Future<ui.Image?> snapshot() async {
    if (!_ready) return null;
    final WebAreaPixels? pixels;
    try {
      pixels = await _platform.snapshot(area).timeout(webAreaSnapshotWait);
    } on TimeoutException {
      return null;
    } on PlatformException catch (error) {
      _log('snapshot', error);
      return null;
    } on MissingPluginException catch (error) {
      _log('snapshot', error);
      return null;
    }
    if (pixels == null || _disposed) return null;
    try {
      return await webAreaImage(pixels);
    } on Exception catch (error) {
      // Not a picture the engine can read: the plain background, then.
      _log('snapshot', error);
      return null;
    }
  }

  /// A note of the page to load it back from later, with a picture when the
  /// engine can take one of a hidden page; null if the note didn't come
  /// within [webAreaNoteWait]. A `sessionStorage` over
  /// [webAreaSessionMaxBytes] is left out, and logged.
  Future<WebAreaNote?> takeNote() async {
    if (!_ready) return null;
    final began = Stopwatch()..start();
    // Asked at once, beside the note: a picture that isn't there soon
    // after the note is left out.
    final picture = _platform.snapshot(area).catchError(
      (Object error) {
        _log('note picture', error);
        return null;
      },
      test: (error) =>
          error is PlatformException || error is MissingPluginException,
    );
    WebAreaNote? note;
    try {
      note = await _platform.takeNote(area).timeout(webAreaNoteWait);
    } on TimeoutException {
      picture.ignore();
      return null;
    } on PlatformException catch (error) {
      picture.ignore();
      _log('note', error);
      return null;
    } on MissingPluginException catch (error) {
      picture.ignore();
      _log('note', error);
      return null;
    }
    if (note == null || _disposed) {
      picture.ignore();
      return null;
    }
    var session = note.session;
    if (session != null) {
      final bytes = utf8.encode(session).length;
      if (bytes > webAreaSessionMaxBytes) {
        webAreaLogger('note $area session-dropped ${bytes}B');
        session = null;
      }
    }
    final untilWait = webAreaNoteWait - began.elapsed;
    final left = untilWait < webAreaNotePictureGrace
        ? untilWait
        : webAreaNotePictureGrace;
    final WebAreaPixels? pixels;
    try {
      pixels = left > Duration.zero ? await picture.timeout(left) : null;
    } on TimeoutException {
      picture.ignore();
      return _taken(note.copyWith(session: session, picture: null), began);
    }
    return _taken(note.copyWith(session: session, picture: pixels), began);
  }

  WebAreaNote _taken(WebAreaNote note, Stopwatch began) {
    final bytes = utf8.encode(jsonEncode(note.toJson())).length;
    webAreaLogger('note $area taken ${bytes}B +${began.elapsedMilliseconds}ms');
    return note;
  }

  /// The app's shortcuts: the native view reports these instead of giving
  /// them to the page.
  List<SingleActivator> get shortcuts => _shortcuts;
  set shortcuts(List<SingleActivator> value) {
    _shortcuts = List.unmodifiable(value);
    unawaited(_whenReady(() => _platform.setShortcuts(area, _shortcuts)));
  }

  /// Runs [call] once the native view exists. A native error (an area the
  /// native part already dropped) is logged, never thrown: callers don't
  /// await most of these.
  Future<void> _whenReady(Future<void> Function() call) async {
    await _created;
    if (!_ready) return;
    try {
      await call();
    } on PlatformException catch (error) {
      _log('call', error);
    } on MissingPluginException catch (error) {
      _log('call', error);
    }
  }

  void _log(String what, Object error) =>
      debugPrint('web area $area: $what failed: $error');

  /// Destroys the native view. Dialogs and file requests still waiting are
  /// answered as cancelled.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    for (final request in _dialogs) {
      request.answer(ok: false);
    }
    for (final request in _fileRequests) {
      request.answer(const []);
    }
    _dialogs.clear();
    _fileRequests.clear();
    await _created;
    final wasReady = _availability.value == WebAreaAvailability.ready;
    await _messages.close();
    await _events.close();
    _availability.dispose();
    _surface.dispose();
    focusNode.dispose();
    _cursor.dispose();
    _popups.dispose();
    if (wasReady) await _platform.dispose(area);
  }

  void _emit(WebAreaEvent event) {
    if (!_disposed) _events.add(event);
  }
}

/// The native view's calls, for one controller.
class _Host implements WebAreaHost {
  _Host(this.controller);

  final WebAreaController controller;

  @override
  Future<WebAreaResponse> fetch(String url) =>
      controller.config.files.fetch(url);

  @override
  void loaded() {
    if (controller._restoring) {
      controller._restoring = false;
      webAreaLogger('note ${controller.area} restored');
    }
    controller._emit(const WebAreaLoaded());
  }

  @override
  void loadFailed(String message) =>
      controller._emit(WebAreaLoadFailed(message));

  @override
  void processGone() => controller._emit(const WebAreaGone());

  @override
  void navigationBlocked(String url) =>
      controller._emit(WebAreaNavigationBlocked(url));

  @override
  void openLink(String url, int? sincePressMs) =>
      controller._emit(WebAreaOpenLink(url, sincePressMs));

  @override
  void message(String json, int? sincePressMs) {
    if (!controller._disposed) {
      controller._messages.add(WebAreaMessage(json, sincePressMs));
    }
  }

  @override
  Future<({bool ok, String? text})> dialog(
    String kind,
    String message,
    String? defaultText,
  ) {
    final request = WebAreaDialogRequest(
      kind: kind,
      message: message,
      defaultText: defaultText,
    );
    if (controller._disposed || !controller._events.hasListener) {
      request.answer(ok: false);
    } else {
      controller._dialogs.add(request);
      unawaited(
        request.answered.then((_) => controller._dialogs.remove(request)),
      );
      controller._emit(WebAreaDialog(request));
    }
    return request.answered;
  }

  @override
  Future<List<String>> chooseFiles(List<String> accept, bool multiple) {
    final request = WebAreaFileRequest(accept: accept, multiple: multiple);
    if (controller._disposed || !controller._events.hasListener) {
      request.answer(const []);
    } else {
      controller._fileRequests.add(request);
      unawaited(
        request.answered.then((_) => controller._fileRequests.remove(request)),
      );
      controller._emit(WebAreaChooseFiles(request));
    }
    return request.answered;
  }

  @override
  void focus(bool focused) {
    controller._pageFocused = focused;
    controller._emit(WebAreaFocus(focused));
  }

  @override
  void shortcut(int index) {
    if (index >= 0 && index < controller._shortcuts.length) {
      controller._emit(WebAreaShortcut(index));
    }
  }

  @override
  void popups(List<WebAreaPopup> popups) {
    if (controller._disposed) return;
    controller._popups.value = List.unmodifiable(popups);
  }

  @override
  void surface(WebAreaSurface surface) {
    if (controller._disposed) return;
    // A texture's popups went with it.
    controller._popups.value = const [];
    controller._surface.value = surface;
  }

  @override
  void cursor(String name) {
    if (controller._disposed) return;
    controller._cursor.value = webAreaCursors[name] ?? SystemMouseCursors.basic;
  }
}

/// A page's picture as an image: a PNG, or raw rows (Linux). Throws when
/// the bytes aren't a picture the engine can read.
Future<ui.Image> webAreaImage(WebAreaPixels pixels) => switch (pixels.format) {
  WebAreaPixelFormat.png => _png(pixels.bytes),
  WebAreaPixelFormat.bgra => _bgra(pixels),
};

Future<ui.Image> _png(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final frame = await codec.getNextFrame();
  codec.dispose();
  return frame.image;
}

/// Raw rows: the steps of `ui.decodeImageFromPixels`, which can't report a
/// failure (its callback is just never called). Sizes that don't fit the
/// bytes make the engine's codec throw.
Future<ui.Image> _bgra(WebAreaPixels pixels) async {
  final WebAreaPixels(:bytes, :width, :height, :stride) = pixels;
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  final descriptor = ui.ImageDescriptor.raw(
    buffer,
    width: width,
    height: height,
    rowBytes: stride,
    pixelFormat: ui.PixelFormat.bgra8888,
  );
  try {
    final codec = await descriptor.instantiateCodec();
    final frame = await codec.getNextFrame();
    codec.dispose();
    return frame.image;
  } finally {
    descriptor.dispose();
    buffer.dispose();
  }
}
