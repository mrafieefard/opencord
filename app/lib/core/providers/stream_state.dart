import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/model/stream.dart';
import 'package:opencord/core/model/voice.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/settings/key_value_store.dart';

/// Screen shares (Phase 2 V6): every stream on a server, the ones this
/// device watches, and its own.
class StreamsNotifier extends Notifier<Map<String, LiveStream>> {
  StreamsNotifier(this.serverKey);

  final String serverKey;

  @override
  Map<String, LiveStream> build() => const {};

  void apply(RepoEvent event) {
    switch (event) {
      case Ready(:final snapshot):
        state = snapshot.streams;
      case StreamStarted(:final stream) || StreamChanged(:final stream):
        state = {...state, stream.key: stream};
      case StreamEnded(:final key) when state.containsKey(key):
        state = {...state}..remove(key);
      case ChannelDeleted(:final channelId):
        state = {
          for (final MapEntry(:key, :value) in state.entries)
            if (value.channelId != channelId) key: value,
        };
      default:
        break;
    }
  }
}

final streamsProvider =
    NotifierProvider.family<StreamsNotifier, Map<String, LiveStream>, String>(
      StreamsNotifier.new,
    );

/// The streams this device watches in the live call (§9.5): nothing of a
/// stream is received until it is here. A new call starts with none; each
/// call keeps its own through a tab switch, as its server does.
class WatchingNotifier extends Notifier<Set<String>> {
  final _watched = <(String?, int?), Set<String>>{};
  var _calls = <(String?, int?)>{};
  (String?, int?) _live = (null, null);

  @override
  Set<String> build() {
    final calls = _places(ref.watch(voiceCallsProvider));
    // A call left, or moved to another channel, takes its list with it.
    _calls.difference(calls).forEach(_watched.remove);
    _calls = calls;
    _live = ref.watch(
      voiceSessionProvider.select(
        (voice) => (voice.serverKey, voice.channelId),
      ),
    );
    return _view();
  }

  static Set<(String?, int?)> _places(VoiceCallsState calls) => {
    for (final call in calls.byTab.values) (call.serverKey, call.channelId),
  };

  Set<String> _view() => _watched[_live] ?? const {};

  OpencordRepository get _repository => ref.read(repositoryProvider);

  /// A full stream fails with [RepoErrorKind.streamFull].
  Future<void> watch(String key) async {
    if (state.contains(key)) return;
    final call = _live;
    bool inCall() => _places(ref.read(voiceCallsProvider)).contains(call);
    final joined = inCall();
    await _repository.watchStream(key);
    // Left while asking: there is nothing to remember.
    if (joined && !inCall()) return;
    _watched[call] = {...?_watched[call], key};
    state = _view();
  }

  Future<void> unwatch(String key) async {
    if (!state.contains(key)) return;
    _forget(key);
    await _repository.unwatchStream(key);
  }

  /// The stream is over.
  void ended(String key) => _forget(key);

  void _forget(String key) {
    if (!_watched.values.any((keys) => keys.contains(key))) return;
    _watched.updateAll((_, keys) => {...keys}..remove(key));
    state = _view();
  }
}

final watchingProvider = NotifierProvider<WatchingNotifier, Set<String>>(
  WatchingNotifier.new,
);

/// This device's own screen share while live, and going live.
class OwnScreenShareNotifier extends Notifier<OwnScreenShare?> {
  /// This device's share in each call that has one, by server.
  final _shares = <String, OwnScreenShare>{};
  String? _live;

  @override
  OwnScreenShare? build() {
    _live = ref.watch(voiceSessionProvider.select((voice) => voice.serverKey));
    return _shares[_live];
  }

  OpencordRepository get _repository => ref.read(repositoryProvider);

  /// Goes live (or changes the source while live); remembers the quality
  /// for this server. A [RepoException] says why it could not start.
  Future<void> start(
    String serverKey,
    ScreenShareQuality quality, {
    bool audio = true,
    String? sourceId,
  }) async {
    ref.read(lastScreenQualityProvider(serverKey).notifier).set(quality);
    await _repository.startScreenShare(
      quality,
      audio: audio,
      sourceId: sourceId,
    );
  }

  Future<void> changeQuality(
    String serverKey,
    ScreenShareQuality quality, {
    bool audio = true,
  }) async {
    ref.read(lastScreenQualityProvider(serverKey).notifier).set(quality);
    await _repository.updateScreenShare(quality, audio: audio);
  }

  Future<void> stop() => _repository.stopScreenShare();

  /// The repository's news of the share in [serverKey]'s call: live,
  /// changed, or over.
  void set(String serverKey, OwnScreenShare? share) {
    if (share == null) {
      _shares.remove(serverKey);
    } else {
      _shares[serverKey] = share;
    }
    state = _shares[_live];
  }
}

final ownScreenShareProvider =
    NotifierProvider<OwnScreenShareNotifier, OwnScreenShare?>(
      OwnScreenShareNotifier.new,
    );

/// Who watches this device's own stream; only the streamer hears it.
class OwnStreamViewersNotifier extends Notifier<List<int>> {
  /// Who watches this device's share in each call, by server: told only on
  /// a change, so kept through a tab switch.
  final _viewers = <String, ({String key, List<int> ids})>{};
  String? _key;

  @override
  List<int> build() {
    _key = ref.watch(ownScreenShareProvider.select((share) => share?.key));
    return _view();
  }

  List<int> _view() =>
      _viewers.values.where((own) => own.key == _key).firstOrNull?.ids ??
      const [];

  void apply(StreamViewersChanged event) {
    _viewers[event.serverKey] = (
      key: event.key,
      ids: List.unmodifiable(event.viewerIds),
    );
    final next = _view();
    if (!listEquals(next, state)) state = next;
  }

  /// The share in [serverKey]'s call is over; one starting again in the
  /// same stream has nobody watching yet.
  void ended(String serverKey) => _viewers.remove(serverKey);
}

final ownStreamViewersProvider =
    NotifierProvider<OwnStreamViewersNotifier, List<int>>(
      OwnStreamViewersNotifier.new,
    );

/// The quality last chosen on a server (§9.1); null when never chosen.
class LastScreenQualityNotifier extends Notifier<ScreenShareQuality?> {
  LastScreenQualityNotifier(this.serverKey);

  final String serverKey;

  String get _key => 'screenQuality.$serverKey';

  @override
  ScreenShareQuality? build() {
    final saved = ref.watch(keyValueStoreProvider).read(_key);
    final parts = saved?.split('@');
    if (parts == null || parts.length != 2) return null;
    final resolution = ScreenShareResolution.values
        .where((resolution) => resolution.name == parts[0])
        .firstOrNull;
    final fps = int.tryParse(parts[1]);
    if (resolution == null || !ScreenShareQuality.frameRates.contains(fps)) {
      return null;
    }
    return ScreenShareQuality(resolution, fps!);
  }

  void set(ScreenShareQuality quality) {
    state = quality;
    ref
        .read(keyValueStoreProvider)
        .write(_key, '${quality.resolution.name}@${quality.fps}');
  }
}

final lastScreenQualityProvider =
    NotifierProvider.family<
      LastScreenQualityNotifier,
      ScreenShareQuality?,
      String
    >(LastScreenQualityNotifier.new);

/// What the share dialog starts at (§9.1): the last choice on this server
/// while the server still allows it, else the server's maximum.
ScreenShareQuality startingQuality(
  VoiceSettings settings,
  ScreenShareQuality? last,
) {
  final maximum = ScreenShareQuality(
    settings.screenShareMaxResolution,
    settings.screenShareMaxFps,
  );
  if (last != null &&
      last.within(
        settings.screenShareMaxResolution,
        settings.screenShareMaxFps,
      )) {
    return last;
  }
  return maximum;
}

/// Whether this system can share a screen's sound (§10.1); asked once.
final screenAudioSupportProvider = FutureProvider<ScreenAudioSupport>(
  (ref) => ref.watch(repositoryProvider).screenAudioSupport(),
);

/// Whether the last share sent its sound: the share dialog starts there.
/// On until turned off, where sharing sound works (§10.1).
class ShareSoundNotifier extends Notifier<bool> {
  static const _key = 'ui.shareSound';

  @override
  bool build() => ref.watch(keyValueStoreProvider).read(_key) != 'off';

  void set(bool on) {
    state = on;
    ref.read(keyValueStoreProvider).write(_key, on ? null : 'off');
  }
}

final shareSoundProvider = NotifierProvider<ShareSoundNotifier, bool>(
  ShareSoundNotifier.new,
);

/// The apps a window share's sound came from before, most recent first:
/// one of them playing again is chosen again (§10.4).
class SoundFromNotifier extends Notifier<List<String>> {
  static const _key = 'ui.shareSoundFrom';
  static const _kept = 10;

  @override
  List<String> build() {
    final saved = ref.watch(keyValueStoreProvider).read(_key);
    if (saved == null) return const [];
    try {
      final list = jsonDecode(saved);
      return list is List ? [...list.whereType<String>()] : const [];
    } on FormatException {
      return const [];
    }
  }

  void chose(String app) {
    state = [app, ...state.where((other) => other != app)].take(_kept).toList();
    ref.read(keyValueStoreProvider).write(_key, jsonEncode(state));
  }
}

final soundFromProvider = NotifierProvider<SoundFromNotifier, List<String>>(
  SoundFromNotifier.new,
);

/// Which app a window share's sound starts from (§10.4): the one chosen
/// before, if playing; else the only one playing; else none, so no app is
/// shared by surprise. A plugin's page plays as Opencord (a floating one, on
/// Linux, as the app's id): only a choice shares it.
String? preselectedSoundFrom(
  List<ScreenAudioApp> playing,
  List<String> before,
) {
  for (final app in before) {
    if (playing.any((other) => other.name == app)) return app;
  }
  const pages = {'Opencord', 'dev.opencord.opencord'};
  final others = playing.where((app) => !pages.contains(app.name));
  return others.length == 1 ? others.single.name : null;
}
