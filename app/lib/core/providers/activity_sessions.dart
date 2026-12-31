import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/model/plugins.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/events.dart';

/// The activity sessions running in a server's voice channels (plugins M3,
/// design §15.2), by session id. A Ready replaces them all: it holds every
/// session the server runs.
class ActivitySessionsNotifier extends Notifier<Map<int, ActivitySession>> {
  ActivitySessionsNotifier(this.serverKey);

  final String serverKey;

  @override
  Map<int, ActivitySession> build() => const {};

  void apply(RepoEvent event) {
    switch (event) {
      case Ready(:final snapshot):
        state = Map.unmodifiable(snapshot.activitySessions);
      case ActivitySessionStarted(:final session) ||
          ActivitySessionChanged(:final session):
        state = Map.unmodifiable({...state, session.id: session});
      case ActivitySessionEnded(:final sessionId)
          when state.containsKey(sessionId):
        state = Map.unmodifiable({...state}..remove(sessionId));
      case ChannelDeleted(:final channelId)
          when state.values.any((session) => session.channelId == channelId):
        state = Map.unmodifiable({
          for (final MapEntry(:key, :value) in state.entries)
            if (value.channelId != channelId) key: value,
        });
      default:
        break;
    }
  }
}

final activitySessionsProvider =
    NotifierProvider.family<
      ActivitySessionsNotifier,
      Map<int, ActivitySession>,
      String
    >(ActivitySessionsNotifier.new);

/// The ids of the activity sessions this device has opened in its call
/// (plugins M3, §15.3). Emptied when the call's server or channel changes,
/// leaving the call too, and pruned when a session ends.
///
/// While an id is in it, its view (`pluginViewProvider(ActivityPlace)`) is
/// kept, whatever page is shown, so its page goes on between the tile and
/// the large view. Who is in the call reaches the page from the plugin's
/// server script, not from here (web apps plan Task 14).
class OpenActivitiesNotifier extends Notifier<Set<int>> {
  final _kept = <int, ProviderSubscription<PluginViewController>>{};

  /// The call the ids are in.
  String? _server;
  int? _channel;

  @override
  Set<int> build() {
    final call = ref.watch(
      voiceSessionProvider.select(
        (voice) => (server: voice.serverKey, channel: voice.channelId),
      ),
    );
    _forgetAll();
    ref.onDispose(_forgetAll);
    _server = call.server;
    _channel = call.channel;
    if (call case (server: final server?, channel: final channel?)) {
      ref.listen(activitySessionsProvider(server), (_, sessions) {
        final ended = {
          for (final id in state)
            if (sessions[id]?.channelId != channel) id,
        };
        if (ended.isEmpty) return;
        ended.forEach(_forget);
        state = state.difference(ended);
      });
    }
    return const {};
  }

  /// Opens [sessionId]'s view, when it runs in this device's call.
  void open(int sessionId) {
    final server = _server;
    final channel = _channel;
    if (server == null || channel == null || state.contains(sessionId)) {
      return;
    }
    final session = ref.read(activitySessionsProvider(server))[sessionId];
    if (session == null || session.channelId != channel) return;
    _kept[sessionId] = ref.listen(
      pluginViewProvider(ActivityPlace(server, session)),
      (_, _) {},
    );
    state = {...state, sessionId};
  }

  /// Closes this device's view of [sessionId]; the session goes on.
  void close(int sessionId) {
    if (!state.contains(sessionId)) return;
    _forget(sessionId);
    state = {...state}..remove(sessionId);
  }

  void _forget(int sessionId) => _kept.remove(sessionId)?.close();

  void _forgetAll() {
    for (final sessionId in [..._kept.keys]) {
      _forget(sessionId);
    }
  }
}

final openActivitiesProvider =
    NotifierProvider<OpenActivitiesNotifier, Set<int>>(
      OpenActivitiesNotifier.new,
    );
