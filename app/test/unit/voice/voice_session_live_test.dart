import 'dart:math';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/mock/mock_repository.dart';
import 'package:opencord/core/model/channel.dart';
import 'package:opencord/core/model/misc.dart';
import 'package:opencord/core/model/voice.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/providers/voice_reconnect.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/settings/key_value_store.dart';

final _base = DateTime(2026, 12, 4, 12);

/// The mock, recording each focus it is given.
class _Recording extends MockRepository {
  _Recording({super.clock}) : super(random: Random(9), simulateLife: false);

  final focuses = <VoiceFocus>[];

  @override
  void setVoiceFocus(VoiceFocus focus) {
    focuses.add(focus);
    super.setVoiceFocus(focus);
  }
}

typedef _Place = ({String server, int channel});

class _App {
  _App(this.async, this.container, this.repo, this.events, this.dev, this.home);

  final FakeAsync async;
  final ProviderContainer container;
  final _Recording repo;
  final List<RepoEvent> events;
  final _Place dev;
  final _Place home;

  VoiceSessionNotifier get session =>
      container.read(voiceSessionProvider.notifier);
  VoiceCallsNotifier get calls => container.read(voiceCallsProvider.notifier);

  void run(Future<void> Function() action) {
    action();
    async.flushMicrotasks();
  }

  /// Joins [place] from [tab], brought to the front first.
  void joinFrom(int tab, _Place place) {
    calls.setFront(tab);
    run(() => session.join(place.server, place.channel));
  }

  /// The user in [place] as its last voice update shows them.
  VoiceParticipant? selfIn(_Place place, int self) => events
      .whereType<VoiceChanged>()
      .where((e) => e.serverKey == place.server && e.channelId == place.channel)
      .lastOrNull
      ?.participants
      .where((p) => p.userId == self)
      .firstOrNull;
}

void _withApp(void Function(_App app) body) {
  fakeAsync((async) {
    final repo = _Recording(clock: () => _base.add(async.elapsed));
    final events = <RepoEvent>[];
    final subscription = repo.events.listen(events.add);
    final container = ProviderContainer(
      overrides: [
        repositoryProvider.overrideWithValue(repo),
        keyValueStoreProvider.overrideWithValue(MemoryKeyValueStore()),
        clockProvider.overrideWithValue(() => _base.add(async.elapsed)),
      ],
    );
    container.read(eventPumpProvider);
    container.listen(voiceFocusSyncProvider, (_, _) {});
    container.listen(voiceReconnectProvider, (_, _) {});
    container.listen(voiceConnectionProvider, (_, _) {});
    repo.start();
    async.elapse(const Duration(seconds: 2));
    _Place place(int server, String name) {
      final key = repo.servers[server].key;
      final snapshot = events
          .whereType<Ready>()
          .lastWhere((e) => e.serverKey == key)
          .snapshot;
      final channel = snapshot.channels.firstWhere(
        (c) => c.kind == ChannelKind.voice && c.name == name,
      );
      return (server: key, channel: channel.id);
    }

    final app = _App(
      async,
      container,
      repo,
      events,
      place(0, 'General'),
      place(2, 'Garage'),
    );
    body(app);
    container.dispose();
    subscription.cancel();
    repo.dispose();
    async.flushTimers(flushPeriodicTimers: false);
  });
}

void main() {
  test('the voice session is the live call', () {
    _withApp((app) {
      app.joinFrom(1, app.dev);
      app.joinFrom(2, app.home);
      final second = app.container.read(voiceSessionProvider);

      app.calls.setFront(1);
      final first = app.container.read(voiceSessionProvider);
      app.calls.setFront(3);

      expect(
        (second.serverKey, second.channelId),
        (app.home.server, app.home.channel),
      );
      expect(
        (first.serverKey, first.channelId),
        (app.dev.server, app.dev.channel),
      );
      // A tab without a call: the last live call stays live.
      expect(
        app.container.read(voiceSessionProvider).serverKey,
        app.dev.server,
      );
    });
  });

  test('mute in a tab without a call mutes the live call', () {
    _withApp((app) {
      app.joinFrom(1, app.dev);
      app.calls.setFront(2);

      app.run(app.session.toggleMute);

      final self = app.container
          .read(serverProvider(app.dev.server))
          .data!
          .self
          .id;
      expect(app.container.read(voiceSessionProvider).muted, isTrue);
      expect(app.container.read(voiceCallsProvider).byTab[1]?.muted, isTrue);
      expect(app.container.read(voiceCallsProvider).muted, isFalse);
      expect(app.selfIn(app.dev, self)?.muted, isTrue);
    });
  });

  test("the session shows the live call's camera; a background call keeps "
      'its own', () {
    _withApp((app) {
      app.joinFrom(1, app.dev);
      app.run(app.session.toggleCamera);
      final on = app.container.read(voiceSessionProvider).camera;

      app.joinFrom(2, app.home);

      expect(on, isTrue);
      expect(app.container.read(voiceSessionProvider).camera, isFalse);
      expect(app.container.read(voiceCallsProvider).byTab[1]?.camera, isTrue);
    });
  });

  test('the focus is sent once per change', () {
    _withApp((app) {
      app.joinFrom(1, app.dev);
      final afterJoin = app.repo.focuses.length;

      // State changes that leave the focus as it was send nothing.
      app.calls.cameraChanged(app.dev.server, on: true);
      app.calls.setFront(1);
      final unchanged = app.repo.focuses.length;
      app.run(app.session.toggleMute);

      expect(afterJoin, greaterThan(0));
      expect(app.repo.focuses.last.micServer, app.dev.server);
      expect(unchanged, afterJoin);
      expect(app.repo.focuses, hasLength(afterJoin + 1));
      expect(app.repo.focuses.last.calls.single.selfMute, isTrue);
    });
  });

  test("a background call reconnecting doesn't show the reconnect bar", () {
    _withApp((app) {
      app.joinFrom(1, app.dev);
      app.joinFrom(2, app.home);

      app.repo.debugVoiceConnection(
        const VoiceConnectionStatus(VoiceConnectionPhase.reconnecting),
        serverKey: app.dev.server,
      );
      app.async.flushMicrotasks();
      final reconnecting = app.container.read(voiceCallsProvider).byTab[1];
      app.repo.debugRejoinRefused(
        'Too many sessions.',
        serverKey: app.dev.server,
      );
      app.async.flushMicrotasks();

      expect(reconnecting?.reconnecting, isTrue);
      expect(
        app.container.read(voiceConnectionProvider)?.phase,
        VoiceConnectionPhase.connected,
      );
      expect(app.container.read(voiceReconnectProvider), isNull);
      expect(
        app.container.read(voiceSessionProvider).serverKey,
        app.home.server,
      );
      expect(app.container.read(voiceCallsProvider).byTab[1], isNull);
    });
  });
}
