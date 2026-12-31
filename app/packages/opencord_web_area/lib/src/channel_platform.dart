import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'log.dart';
import 'platform.dart';
import 'ranges.dart';

/// Web areas through the method channel `opencord/web_area`, which each
/// system's native part implements (web apps plan Task 3, "Channel
/// protocol").
///
/// Dart → native: `create` (a note to load from as `restoreState`,
/// `restoreUrl`, `restoreScrollX` and `restoreScrollY`), `setFrame`,
/// `post`, `reload`, `focus`, `blur` (Linux only: a page drawn inside
/// Flutter gives the keyboard up), `snapshot` (a PNG, or on Linux
/// `{bgra, width, height, stride}`), `takeNote` (with the note's `script`
/// and its `wait`; answered `{state, url}` and the script's
/// `{"sx", "sy", "session"}` as `page`, or on Windows inside the DevTools
/// answer as `cdp`), `setShortcuts`, `dispose`, `clearStorage`,
/// `storageSize`.
/// Native → Dart: `fetch` (the request's `Range` as `range`; a slice of a
/// file answer as `offset` and `length`), `loaded`, `dialog`,
/// `chooseFiles`, `openLink`, `message`, `loadFailed`, `processGone`,
/// `navigationBlocked`, `focus`,
/// `shortcut`. `create` fails with `webkit_missing` (Linux) or
/// `webview2_missing` (Windows) when the system's web view isn't there.
///
/// Linux only: `insideStatus` (answered `{available, reason}`), asked once
/// and kept, until the native part says it changed (native → Dart
/// `insideStatus`, `{available, reason}`, when the page compositor fails
/// to start later in the run, or, still available, when a plugin's pages
/// float as its helper failed); `create`'s `inside: true`, sent only when
/// [drawInsideFlutter] is on and the status says yes (answered
/// `{surface: texture, textureId}` when the page is drawn inside, or as
/// today when it fell back to a floating view); and the native → Dart `popups`
/// (`{area, popups: [{textureId, x, y, width, height}]}`), and `surface`
/// (`{area, surface: floating}`: a page drawn inside whose helper failed
/// before it drew, made again as a floating view).
class ChannelWebAreaPlatform extends WebAreaPlatform {
  ChannelWebAreaPlatform({
    required this.storageRoot,
    this.channel = const MethodChannel('opencord/web_area'),
  }) {
    channel.setMethodCallHandler(_handle);
  }

  /// `<data>/web-apps`: every native part keeps its web storage under it.
  final String storageRoot;
  final MethodChannel channel;
  final _hosts = <int, WebAreaHost>{};

  /// Whether pages are drawn inside Flutter where the system can (the
  /// app's switch, set at start and when it changes). Off, `create` is sent
  /// as it always was.
  bool drawInsideFlutter = false;

  /// [insideStatus]' one question, kept for the run.
  Future<WebAreaInsideStatus>? _status;

  /// The log says once per run why pages float with [drawInsideFlutter] on:
  /// it has, here or through the native part's own line.
  bool _saidWhyFloating = false;

  /// Whether `create` asks for a page inside Flutter; the log says why not
  /// when only the switch would have it.
  Future<bool> _asksInside() async {
    if (!drawInsideFlutter) return false;
    final status = await insideStatus();
    if (!status.available && !_saidWhyFloating) {
      _saidWhyFloating = true;
      webAreaLogger(
        'the switch is on, but plugin pages float: '
        '${status.reason ?? 'no reason was given.'}',
      );
    }
    return status.available;
  }

  @override
  Future<WebAreaInsideStatus> insideStatus() => _status ??= _askStatus();

  Future<WebAreaInsideStatus> _askStatus() async {
    try {
      final reply = await channel.invokeMethod<Object?>('insideStatus');
      if (reply case {
        'available': final bool available,
        'reason': final String? reason,
      }) {
        return WebAreaInsideStatus(available: available, reason: reason);
      }
      return const WebAreaInsideStatus(
        available: false,
        reason: "an answer in a form this app can't read.",
      );
    } on PlatformException catch (error) {
      return WebAreaInsideStatus(available: false, reason: error.message);
    } on MissingPluginException {
      // No native part that can (Windows, macOS).
      return const WebAreaInsideStatus(available: false);
    }
  }

  static Map<String, Object> _shortcut(SingleActivator activator) => {
    'key': activator.trigger.keyId,
    'control': activator.control,
    'shift': activator.shift,
    'alt': activator.alt,
    'meta': activator.meta,
  };

  @override
  Future<WebAreaSurface> create(
    int area,
    WebAreaConfig config,
    List<SingleActivator> shortcuts,
    WebAreaHost host,
  ) async {
    _hosts[area] = host;
    final inside = await _asksInside();
    try {
      final made = await channel.invokeMethod<Object?>('create', {
        'area': area,
        'storageId': config.storageId,
        'storageRoot': storageRoot,
        'origin': config.origin,
        'entryUrl': config.entryUrl,
        'initScript': config.initScript,
        'devTools': config.devTools,
        'shortcuts': shortcuts.map(_shortcut).toList(),
        'restoreState': ?config.restore?.engineState,
        'restoreUrl': ?config.restore?.url,
        'restoreScrollX': ?config.restore?.scrollX,
        'restoreScrollY': ?config.restore?.scrollY,
        if (inside) 'inside': true,
      });
      return surfaceOf(made);
    } on PlatformException catch (error) {
      _hosts.remove(area);
      throw WebAreaUnavailable(switch (error.code) {
        'webkit_missing' => WebAreaAvailability.webkitMissing,
        'webview2_missing' => WebAreaAvailability.webview2Missing,
        _ => WebAreaAvailability.failed,
      }, error.message);
    } on MissingPluginException catch (error) {
      // No native part on this system yet.
      _hosts.remove(area);
      throw WebAreaUnavailable(WebAreaAvailability.failed, error.message);
    }
  }

  /// `create`'s answer: nothing (a floating view, as Linux answers), or
  /// `{surface: platformView, viewType}` or `{surface: texture, textureId}`.
  @visibleForTesting
  static WebAreaSurface surfaceOf(Object? made) => switch (made) {
    {'surface': 'platformView', 'viewType': final String viewType} =>
      WebAreaPlatformView(viewType),
    {'surface': 'texture', 'textureId': final int textureId} => WebAreaTexture(
      textureId,
    ),
    _ => const WebAreaFloating(),
  };

  @override
  Future<void> pointer(int area, WebAreaPointer event) =>
      channel.invokeMethod<void>('pointer', {
        'area': area,
        'kind': event.kind.name,
        'phase': event.phase.name,
        'pointer': event.pointer,
        'x': event.position.dx,
        'y': event.position.dy,
        'buttons': event.buttons,
        'dx': event.scrollDelta.dx,
        'dy': event.scrollDelta.dy,
      });

  @override
  Future<void> drop(int area, Offset position, List<String> paths) =>
      channel.invokeMethod<void>('drop', {
        'area': area,
        'x': position.dx,
        'y': position.dy,
        'paths': paths,
      });

  @override
  Future<void> setInteractive(int area, bool interactive) =>
      channel.invokeMethod<void>('setInteractive', {
        'area': area,
        'interactive': interactive,
      });

  @override
  Future<void> setFrame(
    int area,
    Rect frame, {
    required bool visible,
    Rect? clip,
    double topRadius = 0,
    double bottomRadius = 0,
    bool interactive = true,
  }) {
    final shown = clip ?? frame;
    return channel.invokeMethod<void>('setFrame', {
      'area': area,
      'x': frame.left,
      'y': frame.top,
      'width': frame.width,
      'height': frame.height,
      'visible': visible,
      'clipX': shown.left,
      'clipY': shown.top,
      'clipWidth': shown.width,
      'clipHeight': shown.height,
      'topRadius': topRadius,
      'bottomRadius': bottomRadius,
      'interactive': interactive,
    });
  }

  @override
  Future<void> post(int area, String json) =>
      channel.invokeMethod<void>('post', {'area': area, 'json': json});

  @override
  Future<void> reload(int area) =>
      channel.invokeMethod<void>('reload', {'area': area});

  @override
  Future<void> focus(int area) =>
      channel.invokeMethod<void>('focus', {'area': area});

  @override
  Future<void> blur(int area) async {
    // Elsewhere the system moves the keyboard, and the native part knows no
    // such call.
    if (defaultTargetPlatform != TargetPlatform.linux) return;
    await channel.invokeMethod<void>('blur', {'area': area});
  }

  @override
  Future<WebAreaPixels?> snapshot(int area) async {
    final reply = await channel.invokeMethod<Object?>('snapshot', {
      'area': area,
    });
    return switch (reply) {
      // Windows and macOS.
      Uint8List() => WebAreaPixels(
        bytes: reply,
        width: 0,
        height: 0,
        stride: 0,
        format: WebAreaPixelFormat.png,
      ),
      // Linux: the cairo surface's own rows.
      {
        'bgra': final Uint8List bytes,
        'width': final int width,
        'height': final int height,
        'stride': final int stride,
      } =>
        WebAreaPixels(
          bytes: bytes,
          width: width,
          height: height,
          stride: stride,
          format: WebAreaPixelFormat.bgra,
        ),
      null => null,
      _ => _unread(reply),
    };
  }

  static WebAreaPixels? _unread(Object reply) {
    debugPrint('web area: a picture in a form this app can\'t read');
    return null;
  }

  /// How long [_noteScript] waits for the page to go hidden (smooth plugin
  /// pages design §10).
  static const _noteScriptWait = Duration(milliseconds: 200);

  /// The note's script, an async function's body run with `wait` (ms) where
  /// no page script reaches it (an isolated world, where the engine has
  /// one). Once the page has gone hidden and a task later (its own
  /// `visibilitychange` handlers have run, and what they wrote is in), it
  /// reads the scroll position and `sessionStorage`; a page not hidden
  /// within `wait` is read then. The task is a message, not a timer: an
  /// engine may hold a hidden page's timers back for a second.
  static const _noteScript = r'''
return await new Promise((resolve) => {
  let late = 0;
  const read = () => {
    clearTimeout(late);
    document.removeEventListener('visibilitychange', seen);
    let session = null;
    try {
      session = JSON.stringify(Array.from({length: sessionStorage.length}, (_, i) => {
        const k = sessionStorage.key(i);
        return [k, sessionStorage.getItem(k)];
      }));
    } catch (error) {
      // No storage for this page: the note has no session.
    }
    resolve(JSON.stringify({sx: scrollX, sy: scrollY, session}));
  };
  const nextTask = () => {
    const channel = new MessageChannel();
    channel.port1.onmessage = read;
    channel.port2.postMessage(0);
  };
  function seen() {
    if (document.visibilityState === 'hidden') nextTask();
  }
  if (document.visibilityState === 'hidden') {
    nextTask();
    return;
  }
  late = setTimeout(read, wait);
  document.addEventListener('visibilitychange', seen);
});
''';

  @override
  Future<WebAreaNote?> takeNote(int area) async {
    final reply = await channel.invokeMethod<Object?>('takeNote', {
      'area': area,
      'script': _noteScript,
      'wait': _noteScriptWait.inMilliseconds,
    });
    switch (reply) {
      case null:
        return null;
      case {'state': final Uint8List? state, 'url': final String? url}:
        final page = _pageOf(reply);
        return WebAreaNote(
          engineState: state,
          url: url,
          scrollX: page.sx,
          scrollY: page.sy,
          session: page.session,
        );
      default:
        debugPrint('web area: a note in a form this app can\'t read');
        return null;
    }
  }

  /// What the note's script read: `{"sx", "sy", "session"}` as JSON in
  /// `page`, or (Windows) as the value of the DevTools answer in `cdp`.
  /// Anything unreadable is no scroll and no session.
  static ({double sx, double sy, String? session}) _pageOf(
    Map<Object?, Object?> reply,
  ) {
    try {
      var text = reply['page'];
      if (reply['cdp'] case final String cdp) {
        if (jsonDecode(cdp) case {'result': {'value': final String value}}) {
          text = value;
        }
      }
      if (text is String) {
        if (jsonDecode(text) case {
          'sx': final num sx,
          'sy': final num sy,
          'session': final String? session,
        }) {
          return (sx: sx.toDouble(), sy: sy.toDouble(), session: session);
        }
      }
    } on FormatException {
      // The engine's answer wasn't JSON: a note without the page's part.
    }
    return (sx: 0, sy: 0, session: null);
  }

  @override
  Future<void> setShortcuts(int area, List<SingleActivator> shortcuts) =>
      channel.invokeMethod<void>('setShortcuts', {
        'area': area,
        'shortcuts': shortcuts.map(_shortcut).toList(),
      });

  @override
  Future<void> dispose(int area) async {
    _hosts.remove(area);
    await channel.invokeMethod<void>('dispose', {'area': area});
  }

  @override
  Future<int?> sizeOf(String storageId) => channel.invokeMethod<int>(
    'storageSize',
    {'storageId': storageId, 'storageRoot': storageRoot},
  );

  @override
  Future<void> clear(String storageId) => channel.invokeMethod<void>(
    'clearStorage',
    {'storageId': storageId, 'storageRoot': storageRoot},
  );

  /// The `popups` event's list; an entry in another form is left out.
  static List<WebAreaPopup> _popupsOf(Object? list) => [
    if (list is List)
      for (final entry in list)
        if (entry case {
          'textureId': final int id,
          'x': final num x,
          'y': final num y,
          'width': final num width,
          'height': final num height,
        })
          WebAreaPopup(
            id,
            Rect.fromLTWH(
              x.toDouble(),
              y.toDouble(),
              width.toDouble(),
              height.toDouble(),
            ),
          ),
  ];

  Future<Object?> _handle(MethodCall call) async {
    final arguments = (call.arguments as Map<Object?, Object?>?) ?? const {};
    // A native line for the app's log, from any area or none (why a page
    // couldn't be drawn inside Flutter, say).
    if (call.method == 'log') {
      webAreaLogger('native: ${arguments['message']}');
      return null;
    }
    // The status changed in this run (Linux: the page compositor couldn't
    // start, or a plugin's helper failed): the next question, the settings row's or a page's, gets it.
    if (call.method == 'insideStatus') {
      // Its own line said why, with more detail.
      if (arguments['available'] != true) _saidWhyFloating = true;
      _status = Future.value(
        WebAreaInsideStatus(
          available: arguments['available'] == true,
          reason: arguments['reason'] as String?,
        ),
      );
      return null;
    }
    final host = _hosts[arguments['area']];
    if (host == null) {
      // An area disposed while the native side was still talking.
      throw PlatformException(code: 'no_area', message: call.method);
    }
    String text(String key) => arguments[key] as String? ?? '';
    int? press() => (arguments['sincePressMs'] as num?)?.toInt();
    switch (call.method) {
      case 'fetch':
        // `range`: the request's `Range` header, when it has one. `media`:
        // a media element asks (Linux only).
        final response = await answerRange(
          await host.fetch(text('url')),
          arguments['range'] as String?,
          media: arguments['media'] == true,
        );
        return {
          'status': response.status,
          'headers': response.headers,
          'body': ?response.body,
          'file': ?response.filePath,
          'offset': ?response.fileOffset,
          'length': ?response.fileLength,
        };
      case 'loaded':
        host.loaded();
      case 'dialog':
        final answer = await host.dialog(
          text('kind'),
          text('message'),
          arguments['defaultText'] as String?,
        );
        return {'ok': answer.ok, 'text': answer.text};
      case 'chooseFiles':
        final accept = (arguments['accept'] as List<Object?>? ?? const [])
            .whereType<String>()
            .toList();
        final paths = await host.chooseFiles(
          accept,
          arguments['multiple'] == true,
        );
        return {'paths': paths};
      case 'openLink':
        host.openLink(text('url'), press());
      case 'message':
        host.message(text('json'), press());
      case 'loadFailed':
        host.loadFailed(text('message'));
      case 'processGone':
        host.processGone();
      case 'navigationBlocked':
        host.navigationBlocked(text('url'));
      case 'focus':
        host.focus(arguments['focused'] == true);
      case 'shortcut':
        host.shortcut((arguments['index'] as num?)?.toInt() ?? -1);
      case 'cursor':
        host.cursor(text('name'));
      case 'popups':
        host.popups(_popupsOf(arguments['popups']));
      case 'surface':
        host.surface(surfaceOf(arguments));
      default:
        throw MissingPluginException(call.method);
    }
    return null;
  }
}
