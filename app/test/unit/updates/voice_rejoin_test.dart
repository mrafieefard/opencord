import 'dart:math';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/logs/app_log.dart';
import 'package:opencord/core/mock/mock_repository.dart';
import 'package:opencord/core/mock/mock_world.dart';
import 'package:opencord/core/model/channel.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/settings/key_value_store.dart';
import 'package:opencord/features/updates/restart_note.dart';
import 'package:opencord/features/updates/voice_rejoin.dart';

final _base = DateTime(2026, 12, 1, 18);

/// The mock, recording the voice calls in their order.
class _Recording extends MockRepository {
  _Recording({super.clock}) : super(random: Random(3), simulateLife: false);

  final calls = <String>[];
  RepoException? joinError;

  @override
  Future<void> joinCall(
    String serverKey,
    int channelId, {
    required bool muted,
    required bool deafened,
  }) async {
    calls.add('join $channelId');
    if (joinError case final error?) throw error;
    await super.joinCall(
      serverKey,
      channelId,
      muted: muted,
      deafened: deafened,
    );
  }

  @override
  Future<void> setVoiceSelf({
    bool? muted,
    bool? deafened,
    bool? camera,
    bool? screensharing,
  }) async {
    calls.add('self muted=$muted deafened=$deafened');
    await super.setVoiceSelf(
      muted: muted,
      deafened: deafened,
      camera: camera,
      screensharing: screensharing,
    );
  }
}

void main() {
  late List<String> logs;

  setUp(() {
    logs = [];
    appLogSink = (level, area, message) => logs.add(message);
  });

  tearDown(() => appLogSink = null);

  /// The app's providers over the recording mock, whose servers connect
  /// only once [connect] is called.
  void withApp(
    void Function(
      FakeAsync async,
      ProviderContainer container,
      _Recording repo,
      void Function() connect,
    )
    body,
  ) {
    fakeAsync((async) {
      final repo = _Recording(clock: () => _base.add(async.elapsed));
      final container = ProviderContainer(
        overrides: [
          repositoryProvider.overrideWithValue(repo),
          keyValueStoreProvider.overrideWithValue(MemoryKeyValueStore()),
          clockProvider.overrideWithValue(() => _base.add(async.elapsed)),
        ],
      );
      container.read(eventPumpProvider);
      body(async, container, repo, repo.start);
      container.dispose();
      repo.dispose();
      async.flushTimers(flushPeriodicTimers: false);
    });
  }

  /// The first server's key and its first voice channel.
  (String, int) firstVoice(ProviderContainer container, _Recording repo) {
    final server = repo.servers.first.key;
    final channel = container
        .read(serverProvider(server))
        .data!
        .channels
        .values
        .firstWhere((c) => c.kind == ChannelKind.voice);
    return (server, channel.id);
  }

  test('it_rejoins_the_channel_after_the_server_connects', () {
    // Fails if `rejoin` doesn't wait for the server's connection (the core
    // refuses a join on a server it isn't on), or never joins once it has.
    withApp((async, container, repo, connect) {
      final world = buildMockWorld(_base).servers.first;
      final channel = world.channels.values
          .firstWhere((c) => c.kind == ChannelKind.voice)
          .id;
      var done = false;
      container
          .read(voiceRejoinProvider)
          .rejoin(VoiceNote(serverKey: world.key, channelId: channel))
          .then((_) => done = true);
      async.elapse(const Duration(seconds: 10));
      expect(done, isFalse);
      expect(repo.calls, isEmpty);

      connect();
      async.elapse(const Duration(seconds: 2));
      expect(done, isTrue);
      final session = container.read(voiceSessionProvider);
      expect((session.serverKey, session.channelId), (world.key, channel));
      expect(repo.calls.where((c) => c.startsWith('join')), ['join $channel']);
      expect(logs.join('\n'), contains('rejoined voice'));
    });
  });

  test('it_gives_up_after_30_s_quietly', () {
    // Fails if `rejoin` waits longer than `rejoinWait`, forever, or joins
    // without a connection.
    withApp((async, container, repo, connect) {
      final server = repo.servers.first.key;
      var done = false;
      container
          .read(voiceRejoinProvider)
          .rejoin(VoiceNote(serverKey: server, channelId: 1))
          .then((_) => done = true);
      async.elapse(const Duration(seconds: 29));
      expect(done, isFalse);
      async.elapse(const Duration(seconds: 2));
      expect(done, isTrue);
      expect(repo.calls, isEmpty);
      expect(container.read(voiceSessionProvider).connected, isFalse);
      expect(logs.join('\n'), contains("didn't connect in 30 s"));
    });
  });

  test('a_missing_channel_shows_nothing', () {
    // Fails if `rejoin` tries to join a channel the server no longer has,
    // or throws instead of logging.
    withApp((async, container, repo, connect) {
      connect();
      async.elapse(const Duration(seconds: 2));
      final server = repo.servers.first.key;
      Object? failed;
      container
          .read(voiceRejoinProvider)
          .rejoin(VoiceNote(serverKey: server, channelId: 999999))
          .catchError((Object error) => failed = error);
      async.elapse(const Duration(seconds: 1));
      expect(failed, isNull);
      expect(repo.calls, isEmpty);
      expect(container.read(voiceSessionProvider).connected, isFalse);
      expect(logs.join('\n'), contains('is gone'));
    });
  });

  test('a_refused_join_shows_nothing', () {
    // Fails if `rejoin` lets the join's error through (it would surface as
    // an uncaught error) instead of logging it.
    withApp((async, container, repo, connect) {
      connect();
      async.elapse(const Duration(seconds: 2));
      final (server, channel) = firstVoice(container, repo);
      repo.joinError = const RepoException(
        RepoErrorKind.forbidden,
        'You may not join this channel',
      );
      Object? failed;
      container
          .read(voiceRejoinProvider)
          .rejoin(VoiceNote(serverKey: server, channelId: channel))
          .catchError((Object error) => failed = error);
      async.elapse(const Duration(seconds: 1));
      expect(failed, isNull);
      expect(container.read(voiceSessionProvider).connected, isFalse);
      expect(logs.join('\n'), contains('You may not join this channel'));
    });
  });

  test('mute_and_deafen_are_kept', () {
    // Fails if `rejoin` joins before it sets mute and deafen (a live mic
    // in the channel, however briefly), or loses the mute under a deafen.
    withApp((async, container, repo, connect) {
      connect();
      async.elapse(const Duration(seconds: 2));
      final (server, channel) = firstVoice(container, repo);
      container
          .read(voiceRejoinProvider)
          .rejoin(
            VoiceNote(
              serverKey: server,
              channelId: channel,
              muted: true,
              deafened: true,
            ),
          );
      async.elapse(const Duration(seconds: 1));
      expect(repo.calls.first, 'self muted=true deafened=true');
      expect(repo.calls.indexOf('join $channel'), greaterThan(0));
      final session = container.read(voiceSessionProvider);
      expect(session.connected, isTrue);
      expect((session.muted, session.deafened), (true, true));
      expect(session.camera, isFalse);
      expect(session.screensharing, isFalse);

      // Undeafening goes back to the mute from before the restart.
      container.read(voiceSessionProvider.notifier).toggleDeafen();
      async.elapse(const Duration(milliseconds: 10));
      expect(container.read(voiceSessionProvider).muted, isTrue);
    });
  });

  test('a_call_the_user_joined_meanwhile_is_left_alone', () {
    // Fails if `rejoin` doesn't check for a call once its wait ends: it
    // would change the mute of the call the user chose in the meantime and
    // move them out of it.
    withApp((async, container, repo, connect) {
      connect();
      async.elapse(const Duration(seconds: 2));
      final server = repo.servers.first.key;
      final voice = container
          .read(serverProvider(server))
          .data!
          .channels
          .values
          .where((c) => c.kind == ChannelKind.voice)
          .toList();
      expect(voice.length, greaterThan(1), reason: 'two voice channels');
      final (chosen, noted) = (voice[0].id, voice[1].id);
      container.read(voiceSessionProvider.notifier).join(server, chosen);
      async.elapse(const Duration(milliseconds: 500));
      repo.calls.clear();

      container
          .read(voiceRejoinProvider)
          .rejoin(VoiceNote(serverKey: server, channelId: noted, muted: true));
      async.elapse(const Duration(seconds: 1));
      final session = container.read(voiceSessionProvider);
      expect((session.serverKey, session.channelId), (server, chosen));
      expect(session.muted, isFalse);
      expect(repo.calls, isEmpty);
      expect(logs.join('\n'), contains('already in a call'));
    });
  });

  test('unmuted_stays_unmuted', () {
    // Fails if `rejoin` mutes someone who wasn't.
    withApp((async, container, repo, connect) {
      connect();
      async.elapse(const Duration(seconds: 2));
      final (server, channel) = firstVoice(container, repo);
      container
          .read(voiceRejoinProvider)
          .rejoin(VoiceNote(serverKey: server, channelId: channel));
      async.elapse(const Duration(seconds: 1));
      final session = container.read(voiceSessionProvider);
      expect((session.muted, session.deafened), (false, false));
    });
  });
}
