import 'dart:async';

import 'package:opencord/features/popout/popout_window_service.dart';
import 'package:opencord/features/window/native_window.dart';

/// A [PopoutWindowService] that records what the app asks of it, as
/// `method:id`, and lets a test play the runner's part.
class FakePopoutWindow implements PopoutWindowService {
  final calls = <String>[];
  final titles = <String, String>{};
  final sizes = <PopoutSize>[];

  /// What the next [open] answers; null means there is no window.
  int? nextViewId = 7;

  final _close = StreamController<String>.broadcast();
  final _resizes = StreamController<({String id, PopoutSize size})>.broadcast();

  void requestClose(String id) => _close.add(id);

  void resize(String id, PopoutSize size) => _resizes.add((id: id, size: size));

  @override
  Future<PopoutOpened?> open(
    String id, {
    required String title,
    required PopoutSize size,
  }) async {
    calls.add('open:$id');
    titles[id] = title;
    sizes.add(size);
    final viewId = nextViewId;
    return viewId == null ? null : PopoutOpened(viewId);
  }

  @override
  Future<void> close(String id) async => calls.add('close:$id');

  @override
  Future<void> focus(String id) async => calls.add('focus:$id');

  @override
  Stream<String> get closeRequests => _close.stream;

  @override
  Stream<({String id, PopoutSize size})> get resizes => _resizes.stream;

  final _statuses =
      StreamController<({String id, WindowStatus status})>.broadcast();

  void report(String id, WindowStatus status) =>
      _statuses.add((id: id, status: status));

  @override
  Stream<({String id, WindowStatus status})> get statuses => _statuses.stream;

  @override
  Future<void> minimize(String id) async => calls.add('minimize:$id');

  @override
  Future<void> toggleMaximize(String id) async =>
      calls.add('toggleMaximize:$id');

  @override
  Future<void> startDrag(String id) async => calls.add('startDrag:$id');

  @override
  Future<void> startResize(String id, ResizeEdge edge) async =>
      calls.add('startResize:$id:${edge.name}');

  @override
  Future<void> showWindowMenu(String id) async =>
      calls.add('showWindowMenu:$id');
}
