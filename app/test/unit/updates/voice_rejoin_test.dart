import 'dart:math';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/logs/app_log.dart';
import 'package:opencord/core/mock/mock_repository.dart';
import 'package:opencord/core/mock/mock_world.dart';
import 'package:opencord/core/model/channel.dart';
import 'package:opencord/core/model/voice.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/settings/key_value_store.dart';
import 'package:opencord/features/tabs/voice_tabs.dart';
import 'package:opencord/features/updates/restart_note.dart';
import 'package:opencord/features/updates/voice_rejoin.dart';

final _base = DateTime(2026, 12, 1, 18);

/// The mock, recording the voice calls in their order.
class _Recording extends MockRepository {
  _Recording({super.clock}) : super(random: Random(3), simulateLife: false);

  final calls = <String>[];

  /// Mute and deafen each join carried.
  final joinFlags = <(bool, bool)>[];
  RepoException? joinError;

  /// How long a join on a server takes (a far server).
  final joinTakes = <String, Duration>{};

  /// The call with the microphone, as each focus named it.
  final mics = <String?>[];

  @override
  void setVoiceFocus(VoiceFocus focus) {
    mics.add(focus.micServer);
    super.setVoiceFocus(focus);
  }

  @override
  Future<void> joinCall(
    String serverKey,
    int channelId, {
    required bool muted,
    required bool deafened,
  }) async {
    calls.add('join $channelId');
    joinFlags.add((muted, deafened));
    if (joinError case final error?) throw error;
    if (joinTakes[serverKey] case final takes?) {
      await Future<void>.delayed(takes);
    }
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
      // The flags go with the join itself: no moment with a live mic.
      expect(repo.calls.first, 'join $channel');
      expect(repo.joinFlags, [(true, true)]);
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

  test('each call rejoins on its own server', () {
    // Fails if only one call comes back, a call lands in the wrong tab, or
    // Hear and the front tab aren't restored.
    withApp((async, container, repo, connect) {
      final world = buildMockWorld(_base);
      int voiceIn(int server, String name) => world
          .servers[server]
          .channels
          .values
          .firstWhere((c) => c.kind == ChannelKind.voice && c.name == name)
          .id;
      final (dev, home) = (world.servers[0].key, world.servers[2].key);
      final general = voiceIn(0, 'General');
      final garage = voiceIn(2, 'Garage');
      container.listen(voiceTabsProvider, (_, _) {});
      container.read(voiceRejoinProvider).restoreTabs([
        TabNote(
          call: VoiceNote(serverKey: dev, channelId: general),
        ),
        TabNote(
          call: VoiceNote(serverKey: home, channelId: garage, muted: true),
          hear: true,
        ),
        const TabNote(text: FriendsPlace()),
      ], front: 2);

      connect();
      async.elapse(const Duration(seconds: 3));

      final calls = container.read(voiceCallsProvider);
      final tabs = container.read(voiceTabsProvider);
      expect(tabs.tabs.map((t) => t.id), [1, 2, 3]);
      expect(tabs.front, 3);
      expect(tabs.byId(3)?.text, const FriendsPlace());
      expect(
        (calls.byTab[1]?.serverKey, calls.byTab[1]?.channelId),
        (dev, general),
      );
      expect(
        (calls.byTab[2]?.serverKey, calls.byTab[2]?.channelId),
        (home, garage),
      );
      expect((calls.byTab[2]?.muted, calls.byTab[2]?.hear), (true, true));
      expect(
        logs.where((l) => l.contains('rejoined voice after the update')),
        hasLength(2),
      );
    });
  });

  test('a background call that comes back first never gets the mic', () {
    // Fails if the calls rejoin while another tab is in front, or all at
    // once: the first back is live and takes the microphone, with its own
    // flags, in a call that heard the user muted before the update.
    withApp((async, container, repo, connect) {
      final world = buildMockWorld(_base);
      int voiceIn(int server, String name) => world
          .servers[server]
          .channels
          .values
          .firstWhere((c) => c.kind == ChannelKind.voice && c.name == name)
          .id;
      final (dev, home) = (world.servers[0].key, world.servers[2].key);
      container.listen(voiceTabsProvider, (_, _) {});
      container.listen(voiceFocusSyncProvider, (_, _) {});
      // The front tab's server is far: its join takes 5 s.
      repo.joinTakes[dev] = const Duration(seconds: 5);
      container.read(voiceRejoinProvider).restoreTabs([
        TabNote(
          call: VoiceNote(serverKey: dev, channelId: voiceIn(0, 'General')),
        ),
        TabNote(
          call: VoiceNote(serverKey: home, channelId: voiceIn(2, 'Garage')),
        ),
      ]);

      connect();
      async.elapse(const Duration(seconds: 10));

      final calls = container.read(voiceCallsProvider);
      expect(calls.byTab.keys.toSet(), {1, 2}, reason: 'both came back');
      expect(calls.live?.serverKey, dev);
      expect(repo.mics, isNot(contains(home)));
    });
  });

  test('the call live before the update is live after it when the front '
      'tab has none', () {
    // Fails if the note doesn't say which call was live, or the restore
    // doesn't bring that one back first: with a text tab in front, the
    // call back first is live, here the background one.
    withApp((async, container, repo, connect) {
      final world = buildMockWorld(_base);
      int voiceIn(int server, String name) => world
          .servers[server]
          .channels
          .values
          .firstWhere((c) => c.kind == ChannelKind.voice && c.name == name)
          .id;
      final (dev, home) = (world.servers[0].key, world.servers[2].key);
      container.listen(voiceTabsProvider, (_, _) {});
      container.listen(voiceFocusSyncProvider, (_, _) {});
      repo.joinTakes[dev] = const Duration(seconds: 5);
      container.read(voiceRejoinProvider).restoreTabs([
        TabNote(
          call: VoiceNote(serverKey: dev, channelId: voiceIn(0, 'General')),
          live: true,
        ),
        TabNote(
          call: VoiceNote(serverKey: home, channelId: voiceIn(2, 'Garage')),
        ),
        const TabNote(text: FriendsPlace()),
      ], front: 2);

      connect();
      async.elapse(const Duration(seconds: 10));

      final calls = container.read(voiceCallsProvider);
      expect(calls.byTab.keys.toSet(), {1, 2}, reason: 'both came back');
      expect(container.read(voiceTabsProvider).front, 3);
      expect(calls.live?.serverKey, dev);
      expect(repo.mics, isNot(contains(home)));
    });
  });

  test('a tab closed while its call comes back loses the call', () {
    // Fails if the call still joins into the closed tab (it would be held
    // live and take the microphone), or if the hold outlives its tab.
    withApp((async, container, repo, connect) {
      final world = buildMockWorld(_base);
      int voiceIn(int server, String name) => world
          .servers[server]
          .channels
          .values
          .firstWhere((c) => c.kind == ChannelKind.voice && c.name == name)
          .id;
      final (dev, home) = (world.servers[0].key, world.servers[2].key);
      container.listen(voiceTabsProvider, (_, _) {});
      container.listen(voiceFocusSyncProvider, (_, _) {});
      repo.joinTakes[dev] = const Duration(seconds: 5);
      container.read(voiceRejoinProvider).restoreTabs([
        TabNote(
          call: VoiceNote(serverKey: dev, channelId: voiceIn(0, 'General')),
          live: true,
        ),
        TabNote(
          call: VoiceNote(serverKey: home, channelId: voiceIn(2, 'Garage')),
        ),
      ]);
      connect();
      async.elapse(const Duration(seconds: 3));
      final micsBefore = repo.mics.length;

      // The held tab (its slow join still out) is closed.
      container.read(voiceTabsProvider.notifier).close(1);
      async.elapse(const Duration(seconds: 10));

      final calls = container.read(voiceCallsProvider);
      expect(calls.onServer(dev), isNull, reason: 'no call in a closed tab');
      expect(calls.byTab.keys, [2]);
      expect(calls.live?.serverKey, home);
      expect(repo.mics.skip(micsBefore), isNot(contains(dev)));
    });
  });

  test('a tab closed before its server connects never joins, and the call '
      'held for it lets go', () {
    // Fails if the rejoin doesn't check that its tab still exists (the call
    // joins into a closed tab), or if closing the held tab keeps the hold
    // (no call is live while a text tab is in front).
    withApp((async, container, repo, connect) {
      final world = buildMockWorld(_base);
      int voiceIn(int server, String name) => world
          .servers[server]
          .channels
          .values
          .firstWhere((c) => c.kind == ChannelKind.voice && c.name == name)
          .id;
      final (dev, home) = (world.servers[0].key, world.servers[2].key);
      final general = voiceIn(0, 'General');
      container.listen(voiceTabsProvider, (_, _) {});
      container.listen(voiceFocusSyncProvider, (_, _) {});
      container.read(voiceRejoinProvider).restoreTabs([
        TabNote(
          call: VoiceNote(serverKey: dev, channelId: general),
          live: true,
        ),
        TabNote(
          call: VoiceNote(serverKey: home, channelId: voiceIn(2, 'Garage')),
        ),
        const TabNote(text: FriendsPlace()),
      ], front: 2);
      async.elapse(const Duration(milliseconds: 100));

      container.read(voiceTabsProvider.notifier).close(1);
      connect();
      async.elapse(const Duration(seconds: 10));

      expect(repo.calls, isNot(contains('join $general')));
      final calls = container.read(voiceCallsProvider);
      expect(calls.byTab.keys, [2]);
      expect(calls.live?.serverKey, home, reason: 'the hold let go');
    });
  });

  test('a server that never connects skips only its call', () {
    // Fails if one server's wait holds back or cancels the others.
    withApp((async, container, repo, connect) {
      final world = buildMockWorld(_base);
      final home = world.servers[2];
      final garage = home.channels.values
          .firstWhere((c) => c.kind == ChannelKind.voice && c.name == 'Garage')
          .id;
      container.listen(voiceTabsProvider, (_, _) {});
      var done = false;
      container
          .read(voiceRejoinProvider)
          .restoreTabs([
            const TabNote(
              call: VoiceNote(serverKey: 'nowhere.example:7710', channelId: 5),
            ),
            TabNote(
              call: VoiceNote(serverKey: home.key, channelId: garage),
            ),
          ])
          .then((_) => done = true);

      connect();
      async.elapse(const Duration(seconds: 3));
      final early = container.read(voiceCallsProvider).byTab[2]?.channelId;
      async.elapse(const Duration(seconds: 30));

      expect(early, garage);
      expect(done, isTrue);
      expect(container.read(voiceCallsProvider).byTab.keys, [2]);
      expect(
        logs.join('\n'),
        contains("nowhere.example:7710 didn't connect in 30 s"),
      );
    });
  });
}
