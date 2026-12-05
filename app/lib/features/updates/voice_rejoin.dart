import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/logs/app_log.dart';
import 'package:opencord/core/model/server.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/features/tabs/voice_tabs.dart';
import 'package:opencord/features/updates/restart_note.dart';

/// How long the start after an update waits for the call's server to
/// connect before it gives up on rejoining (design: "Rejoining voice").
const rejoinWait = Duration(seconds: 30);

/// Rejoins the calls the update restart left, in their tabs, after the
/// start that comes from it (fresh `restart.json`, either path).
final voiceRejoinProvider = Provider<VoiceRejoin>(VoiceRejoin.new);

class VoiceRejoin {
  VoiceRejoin(this._ref);

  final Ref _ref;

  /// Rejoins [voice] in the front tab: an older app's note, one call.
  Future<void> rejoin(VoiceNote voice) => restoreTabs([TabNote(call: voice)]);

  /// Brings back [tabs] in order (the first is the tab already open), each
  /// on its text place, with [front] in front; then rejoins each call on
  /// its own server (see [_rejoin]), all at once. Until the call that was
  /// live is back (or given up), no other call is live: one back first
  /// would take the microphone with its own flags, in a call that heard
  /// the user muted ([VoiceCallsNotifier.holdLive]). Hear comes back last.
  /// Camera and screen share stay off, as every join leaves them.
  Future<void> restoreTabs(List<TabNote> tabs, {int front = 0}) async {
    // The start after an update calls this from a widget's initState:
    // providers may change only once that build is done.
    await Future<void>.delayed(Duration.zero);
    final notifier = _ref.read(voiceTabsProvider.notifier);
    final ids = <int>[];
    for (final (index, tab) in tabs.indexed) {
      final id = index == 0
          ? _ref.read(voiceTabsProvider).front
          : notifier.add();
      if (id < 0) break;
      ids.add(id);
      _open(tab.text);
    }
    if (front >= 0 && front < ids.length) notifier.activate(ids[front]);
    final calls = _ref.read(voiceCallsProvider.notifier);
    // The note says which call was live; an older one, the front tab's.
    final marked = tabs.indexWhere((tab) => tab.live && tab.call != null);
    final live = marked >= 0 ? marked : front;
    final held = live >= 0 && live < ids.length && tabs[live].call != null;
    if (held) calls.holdLive(ids[live]);
    await Future.wait([
      for (final (index, id) in ids.indexed)
        if (tabs[index].call case final call?)
          index == live && held
              ? _rejoin(id, call).whenComplete(calls.releaseLive)
              : _rejoin(id, call),
    ]);
    for (final (index, id) in ids.indexed) {
      if (tabs[index].hear) calls.setHear(id, true);
    }
  }

  /// Opens [place] in the front tab.
  void _open(TextPlace? place) {
    final navigation = _ref.read(navigationProvider.notifier);
    switch (place) {
      case TextChannelPlace(:final serverKey, :final channelId):
        navigation.openChannel(serverKey, channelId);
      case ConversationPlace(:final peer):
        navigation.openConversation(peer);
      case FriendsPlace():
        navigation.openFriends();
      case null:
        break;
    }
  }

  /// Waits for [voice]'s server to connect, for up to [rejoinWait], then
  /// joins the channel from [tabId] with mute and deafen as they were.
  /// When it can't (the server doesn't connect, the channel is gone, the
  /// join is refused) it logs one line and shows nothing: the owner asked
  /// for no note.
  Future<void> _rejoin(int tabId, VoiceNote voice) async {
    final server = serverProvider(voice.serverKey);
    if (!_connected(_ref.read(server))) {
      final connected = Completer<void>();
      final subscription = _ref.listen<ServerState>(server, (_, next) {
        if (_connected(next) && !connected.isCompleted) connected.complete();
      });
      try {
        await connected.future.timeout(rejoinWait);
      } on TimeoutException {
        appLog(
          "not rejoining voice: ${voice.serverKey} didn't connect in "
          '${rejoinWait.inSeconds} s',
          name: 'updates',
        );
        return;
      } finally {
        subscription.close();
      }
    }
    final channel = _ref.read(server).data?.channels[voice.channelId];
    if (channel == null) {
      appLog(
        'not rejoining voice: channel ${voice.channelId} is gone',
        name: 'updates',
      );
      return;
    }
    // After the wait: the tab may be closed by now.
    if (_ref.read(voiceTabsProvider).byId(tabId) == null) {
      appLog('not rejoining voice: its tab was closed', name: 'updates');
      return;
    }
    // Or the user may have joined a call of their own, in this tab or on
    // this server, whose mute and channel are theirs.
    final calls = _ref.read(voiceCallsProvider);
    if (calls.byTab[tabId] != null || calls.onServer(voice.serverKey) != null) {
      appLog(
        'not rejoining voice: already in a call the user chose',
        name: 'updates',
      );
      return;
    }
    try {
      // The flags go with the join, so it never starts with a live mic it
      // didn't have. Under a deafen [VoiceNote.muted] is the mute to go
      // back to.
      await _ref
          .read(voiceCallsProvider.notifier)
          .join(
            tabId,
            voice.serverKey,
            voice.channelId,
            like: OwnCall(
              tabId: tabId,
              serverKey: voice.serverKey,
              channelId: voice.channelId,
              muted: voice.deafened || voice.muted,
              deafened: voice.deafened,
              mutedBeforeDeafen: voice.muted,
            ),
          );
      appLog('rejoined voice after the update', name: 'updates');
    } on RepoException catch (error) {
      appLog('not rejoining voice: ${error.message}', name: 'updates');
    }
  }

  static bool _connected(ServerState state) =>
      state.connection.phase == ConnectionPhase.connected && state.data != null;
}
