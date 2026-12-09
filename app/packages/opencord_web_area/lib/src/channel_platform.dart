import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'platform.dart';
import 'ranges.dart';

/// Web areas through the method channel `opencord/web_area`, which each
/// system's native part implements (web apps plan Task 3, "Channel
/// protocol").
///
/// Dart → native: `create`, `setFrame`, `post`, `reload`, `focus`,
/// `snapshot` (a PNG, or on Linux `{bgra, width, height, stride}`),
/// `setShortcuts`, `dispose`, `clearStorage`, `storageSize`.
/// Native → Dart: `fetch` (the request's `Range` as `range`; a slice of a
/// file answer as `offset` and `length`), `loaded`, `dialog`,
/// `chooseFiles`, `openLink`, `message`, `loadFailed`, `processGone`,
/// `navigationBlocked`, `focus`,
/// `shortcut`. `create` fails with `webkit_missing` (Linux) or
/// `webview2_missing` (Windows) when the system's web view isn't there.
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

  static Map<String, Object> _shortcut(SingleActivator activator) => {
    'key': activator.trigger.keyId,
    'control': activator.control,
    'shift': activator.shift,
    'alt': activator.alt,
    'meta': activator.meta,
  };

  @override
  Future<void> create(
    int area,
    WebAreaConfig config,
    List<SingleActivator> shortcuts,
    WebAreaHost host,
  ) async {
    _hosts[area] = host;
    try {
      await channel.invokeMethod<void>('create', {
        'area': area,
        'storageId': config.storageId,
        'storageRoot': storageRoot,
        'origin': config.origin,
        'entryUrl': config.entryUrl,
        'initScript': config.initScript,
        'devTools': config.devTools,
        'shortcuts': shortcuts.map(_shortcut).toList(),
      });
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

  Future<Object?> _handle(MethodCall call) async {
    final arguments = (call.arguments as Map<Object?, Object?>?) ?? const {};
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
      default:
        throw MissingPluginException(call.method);
    }
    return null;
  }
}
