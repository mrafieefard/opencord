import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/logs/app_log.dart';
import 'package:opencord/core/model/server.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/features/updates/restart_note.dart';

/// How long the start after an update waits for the call's server to
/// connect before it gives up on rejoining (design: "Rejoining voice").
const rejoinWait = Duration(seconds: 30);

/// Rejoins the call the update restart left, after the start that comes
/// from it (fresh `restart.json`, either path).
final voiceRejoinProvider = Provider<VoiceRejoin>(VoiceRejoin.new);

class VoiceRejoin {
  VoiceRejoin(this._ref);

  final Ref _ref;

  /// Waits for [voice]'s server to connect, for up to [rejoinWait], then
  /// joins the channel with mute and deafen as they were. Camera and
  /// screen share stay off, as every join leaves them. When it can't (the
  /// server doesn't connect, the channel is gone, the join is refused) it
  /// logs one line and shows nothing: the owner asked for no note.
  Future<void> rejoin(VoiceNote voice) async {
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
    // After the wait: by now the user may have joined a call of their own,
    // whose mute and channel are theirs to keep.
    if (_ref.read(voiceSessionProvider).connected) {
      appLog(
        'not rejoining voice: already in a call the user chose',
        name: 'updates',
      );
      return;
    }
    final session = _ref.read(voiceSessionProvider.notifier);
    try {
      // First: the core keeps them for the next join, which then starts
      // with them, never with a live mic it didn't have.
      await session.restoreSelf(muted: voice.muted, deafened: voice.deafened);
      await session.join(voice.serverKey, voice.channelId);
      appLog('rejoined voice after the update', name: 'updates');
    } on RepoException catch (error) {
      appLog('not rejoining voice: ${error.message}', name: 'updates');
    }
  }

  static bool _connected(ServerState state) =>
      state.connection.phase == ConnectionPhase.connected && state.data != null;
}
