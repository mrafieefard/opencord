import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/features/window/native_window.dart';
import 'package:opencord/features/window/window_frame.dart';

/// The size of a pop-out window, in logical pixels.
@immutable
class PopoutSize {
  const PopoutSize(this.width, this.height);

  /// What a window opens as the first time.
  static const first = PopoutSize(640, 400);

  /// Anything unreadable gives the first size.
  factory PopoutSize.fromJson(Object? json) {
    if (json is! Map) return first;
    final width = json['width'], height = json['height'];
    if (width is! int || height is! int || width < 1 || height < 1) {
      return first;
    }
    return PopoutSize(width, height);
  }

  final int width;
  final int height;

  Map<String, Object?> toJson() => {'width': width, 'height': height};

  @override
  bool operator ==(Object other) =>
      other is PopoutSize && other.width == width && other.height == height;

  @override
  int get hashCode => Object.hash(width, height);
}

/// What a runner answers when it opens a window.
@immutable
class PopoutOpened {
  const PopoutOpened(
    this.viewId, {
    this.frameMargin = 0,
    this.status = const WindowStatus(),
  });

  /// The Flutter view the window shows.
  final int viewId;

  /// Transparent space around the visible window for its shadow, where the
  /// desktop can draw one (Linux with a compositor); else 0.
  final double frameMargin;
  final WindowStatus status;
}

/// Windows of their own for one member of a call each, as the main window
/// is: no system frame, the app draws the title bar and the frame. Each is
/// a Flutter view on the running engine, named by an id the app chooses.
abstract interface class PopoutWindowService {
  /// Opens the window [id] with [title]; answers the new Flutter view and
  /// how the window was made, or null where there are no such windows (the
  /// member then stays in the call's view). [size] is the visible window's.
  Future<PopoutOpened?> open(
    String id, {
    required String title,
    required PopoutSize size,
  });

  Future<void> close(String id);

  /// Brings the window forward.
  Future<void> focus(String id);

  /// The system's close (the frame's ×, Alt+F4, the taskbar's Close): the
  /// id of the window that asked.
  Stream<String> get closeRequests;

  /// A window's size as it is resized.
  Stream<({String id, PopoutSize size})> get resizes;

  /// A window's state (maximized, focused, ...) as it changes.
  Stream<({String id, WindowStatus status})> get statuses;

  Future<void> minimize(String id);

  Future<void> toggleMaximize(String id);

  /// Starts moving the window with the pointer that is down.
  Future<void> startDrag(String id);

  /// Starts resizing the window by [edge] with the pointer that is down.
  Future<void> startResize(String id, ResizeEdge edge);

  /// The system's window menu, at the pointer.
  Future<void> showWindowMenu(String id);
}

/// [PopoutWindowService] over the runners' `dev.opencord/popout_window`
/// channel.
class ChannelPopoutWindow implements PopoutWindowService {
  ChannelPopoutWindow([
    this._channel = const MethodChannel('dev.opencord/popout_window'),
  ]) {
    _channel.setMethodCallHandler(_handle);
  }

  final MethodChannel _channel;
  final _close = StreamController<String>.broadcast();
  final _resizes = StreamController<({String id, PopoutSize size})>.broadcast();
  final _statuses =
      StreamController<({String id, WindowStatus status})>.broadcast();

  Future<void> _handle(MethodCall call) async {
    final arguments = call.arguments;
    if (arguments is! Map || arguments['id'] is! String) return;
    final id = arguments['id'] as String;
    switch (call.method) {
      case 'closeRequested':
        _close.add(id);
      case 'resized':
        final size = PopoutSize.fromJson(arguments);
        _resizes.add((id: id, size: size));
      case 'status':
        _statuses.add((id: id, status: WindowStatus.fromMap(arguments)));
    }
  }

  Future<T?> _invoke<T>(String method, Map<String, Object?> arguments) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<PopoutOpened?> open(
    String id, {
    required String title,
    required PopoutSize size,
  }) async {
    final opened = await _invoke<Map<Object?, Object?>>('open', {
      'id': id,
      'title': title,
      ...size.toJson(),
      'frameMargin': windowFrameMargin.round(),
      'resizeBand': windowResizeBand.round(),
      // Windows finds the engine to add the view to by its id.
      'engineId': PlatformDispatcher.instance.engineId,
    });
    final viewId = opened?['view'];
    if (viewId is! int) return null;
    return PopoutOpened(
      viewId,
      frameMargin: (opened?['frameMargin'] as int? ?? 0).toDouble(),
      status: WindowStatus.fromMap(opened?['status']),
    );
  }

  @override
  Future<void> close(String id) => _invoke<void>('close', {'id': id});

  @override
  Future<void> focus(String id) => _invoke<void>('focus', {'id': id});

  @override
  Stream<String> get closeRequests => _close.stream;

  @override
  Stream<({String id, PopoutSize size})> get resizes => _resizes.stream;

  @override
  Stream<({String id, WindowStatus status})> get statuses => _statuses.stream;

  @override
  Future<void> minimize(String id) => _invoke<void>('minimize', {'id': id});

  @override
  Future<void> toggleMaximize(String id) =>
      _invoke<void>('toggleMaximize', {'id': id});

  @override
  Future<void> startDrag(String id) => _invoke<void>('startDrag', {'id': id});

  @override
  Future<void> startResize(String id, ResizeEdge edge) =>
      _invoke<void>('startResize', {'id': id, 'edge': edge.name});

  @override
  Future<void> showWindowMenu(String id) =>
      _invoke<void>('showWindowMenu', {'id': id});
}

/// No windows of their own: tests, and where the runner has none.
class NullPopoutWindow implements PopoutWindowService {
  const NullPopoutWindow();

  @override
  Future<PopoutOpened?> open(
    String id, {
    required String title,
    required PopoutSize size,
  }) async => null;

  @override
  Future<void> close(String id) async {}

  @override
  Future<void> focus(String id) async {}

  @override
  Stream<String> get closeRequests => const Stream.empty();

  @override
  Stream<({String id, PopoutSize size})> get resizes => const Stream.empty();

  @override
  Stream<({String id, WindowStatus status})> get statuses =>
      const Stream.empty();

  @override
  Future<void> minimize(String id) async {}

  @override
  Future<void> toggleMaximize(String id) async {}

  @override
  Future<void> startDrag(String id) async {}

  @override
  Future<void> startResize(String id, ResizeEdge edge) async {}

  @override
  Future<void> showWindowMenu(String id) async {}
}

/// The pop-out windows; the channel version at startup on the desktop.
final popoutWindowServiceProvider = Provider<PopoutWindowService>(
  (ref) => const NullPopoutWindow(),
);
