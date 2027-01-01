import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/providers/voice_calls.dart';
import 'package:opencord/core/settings/key_value_store.dart';
import 'package:opencord/features/popout/popout_window_service.dart';
import 'package:opencord/features/voice/voice_layout.dart';

/// Where the size of the last pop-out window is kept: the next opens as it.
const popoutSizeKey = 'ui.popoutWindow';

/// A member of a call, or the screen they share, to show in a window of its
/// own.
@immutable
class PopoutRequest {
  const PopoutRequest({
    required this.server,
    required this.channel,
    required this.userId,
    required this.name,
    this.screen = false,
  });

  final String server;
  final int channel;
  final int userId;
  final String name;

  /// The screen [name] shares, not [name] themselves.
  final bool screen;

  /// What names the window: one per member and screen in a call, so a
  /// second request for the same brings the first forward.
  String get windowId => '$server/$channel/$userId${screen ? '/screen' : ''}';

  VoiceTileId get tile => personTile(userId, screen: screen);

  String get title => screen ? "$name's screen" : name;
}

/// A pop-out window while it is open.
@immutable
class PopoutSession {
  const PopoutSession({required this.request, required this.opened});

  final PopoutRequest request;

  /// How the runner made the window.
  final PopoutOpened opened;

  /// The Flutter view the window shows.
  int get viewId => opened.viewId;

  String get id => request.windowId;
}

/// Waits until the frame after a change is drawn: a view leaves the tree
/// before the runner destroys it.
final popoutFrameProvider = Provider<Future<void> Function()>(
  (ref) =>
      () => WidgetsBinding.instance.endOfFrame,
);

/// The pop-out windows, by their ids: opened from a call's tiles, closed by
/// their own close, by the system's, or when the call ends.
class PopoutNotifier extends Notifier<Map<String, PopoutSession>> {
  static const _saveDelay = Duration(milliseconds: 500);

  late PopoutWindowService _window;
  late KeyValueStore _store;
  Timer? _save;

  /// Windows being opened, which a second request must not open again.
  final _opening = <String>{};

  @override
  Map<String, PopoutSession> build() {
    _window = ref.watch(popoutWindowServiceProvider);
    _store = ref.watch(keyValueStoreProvider);
    final subscriptions = [
      _window.closeRequests.listen(close),
      _window.resizes.listen((resized) {
        _remember(resized.size);
      }),
    ];
    // A window belongs to a call: it goes with it.
    ref.listen(voiceCallsProvider, (_, calls) {
      for (final session in [...state.values]) {
        final request = session.request;
        if (calls.inChannel(request.server, request.channel) == null) {
          close(session.id);
        }
      }
    });
    ref.onDispose(() {
      _save?.cancel();
      for (final subscription in subscriptions) {
        subscription.cancel();
      }
    });
    return const {};
  }

  /// Shows [request] in a window, opening it if needed. False when there is
  /// no window to open.
  Future<bool> open(PopoutRequest request) async {
    final id = request.windowId;
    if (state.containsKey(id)) {
      await _window.focus(id);
      return true;
    }
    if (!_opening.add(id)) return true;
    try {
      final opened = await _window.open(
        id,
        title: request.title,
        size: _readSize(),
      );
      if (opened == null) return false;
      state = {...state, id: PopoutSession(request: request, opened: opened)};
      return true;
    } finally {
      _opening.remove(id);
    }
  }

  Future<void> close(String id) async {
    if (!state.containsKey(id)) return;
    state = {
      for (final entry in state.entries)
        if (entry.key != id) entry.key: entry.value,
    };
    // The view goes first; destroying it under a View widget is an error.
    await ref.read(popoutFrameProvider)();
    await _window.close(id);
  }

  Future<void> closeAll() => Future.wait([
    for (final id in [...state.keys]) close(id),
  ]);

  void _remember(PopoutSize size) {
    _save?.cancel();
    _save = Timer(_saveDelay, () {
      _store.write(popoutSizeKey, jsonEncode(size.toJson()));
    });
  }

  PopoutSize _readSize() {
    final saved = _store.read(popoutSizeKey);
    if (saved == null) return PopoutSize.first;
    try {
      return PopoutSize.fromJson(jsonDecode(saved));
    } on FormatException {
      return PopoutSize.first;
    }
  }
}

final popoutProvider =
    NotifierProvider<PopoutNotifier, Map<String, PopoutSession>>(
      PopoutNotifier.new,
    );
