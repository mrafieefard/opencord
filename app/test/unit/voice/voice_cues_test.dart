import 'dart:math';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/mock/mock_repository.dart';
import 'package:opencord/core/model/channel.dart';
import 'package:opencord/core/model/voice.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/providers/voice_cues.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/settings/key_value_store.dart';

const _out = CueScene();
const _in = CueScene(serverKey: 's', channelId: 1, others: {2, 3});

CueScene _with({
  int channelId = 1,
  bool muted = false,
  bool deafened = false,
  Set<int> others = const {2, 3},
  Set<int> live = const {},
}) => CueScene(
  serverKey: 's',
  channelId: channelId,
  muted: muted,
  deafened: deafened,
  others: others,
  live: live,
);

void main() {
  test('joining, moving and leaving', () {
    expect(cuesBetween(_out, _in), [VoiceCue.join]);
    expect(cuesBetween(_in, _with(channelId: 2)), [VoiceCue.join]);
    expect(cuesBetween(_in, _out), [VoiceCue.leave]);
    expect(cuesBetween(_out, _out), isEmpty);
    expect(cuesBetween(_in, _in), isEmpty);
  });

  test('muting and deafening, deafen first when both change', () {
    expect(cuesBetween(_in, _with(muted: true)), [VoiceCue.mute]);
    expect(cuesBetween(_with(muted: true), _in), [VoiceCue.unmute]);
    expect(cuesBetween(_in, _with(muted: true, deafened: true)), [
      VoiceCue.deafen,
    ]);
    expect(cuesBetween(_with(muted: true, deafened: true), _in), [
      VoiceCue.undeafen,
    ]);
  });

  test('others coming, going and going live', () {
    expect(cuesBetween(_in, _with(others: {2, 3, 4})), [VoiceCue.userJoin]);
    expect(cuesBetween(_in, _with(others: {2})), [VoiceCue.userLeave]);
    expect(cuesBetween(_in, _with(live: {2})), [VoiceCue.streamStart]);
    expect(cuesBetween(_with(live: {2}), _in), [VoiceCue.streamStop]);
  });

  test('deafened, others coming, going and going live are still heard', () {
    final deaf = _with(deafened: true, muted: true);
    expect(
      cuesBetween(deaf, _with(deafened: true, muted: true, others: {2, 3, 4})),
      [VoiceCue.userJoin],
    );
    expect(cuesBetween(deaf, _with(deafened: true, muted: true, others: {2})), [
      VoiceCue.userLeave,
    ]);
    expect(cuesBetween(deaf, _with(deafened: true, muted: true, live: {2})), [
      VoiceCue.streamStart,
    ]);
  });

  group('focusCue', () {
    EarScene ear(Set<String> heard, [String talkTo = '']) =>
        EarScene(heard: heard, talkTo: talkTo);

    test('starting to hear a call plays undeafen', () {
      expect(
        focusCue(ear({'a'}, 'a'), ear({'a', 'b'}, 'a')),
        VoiceCue.undeafen,
      );
      // A switch to a call not heard before: one goes quiet, one is heard.
      expect(focusCue(ear({'a'}, 'a'), ear({'b'}, 'b')), VoiceCue.undeafen);
    });

    test('a call going quiet with nothing new plays deafen', () {
      expect(focusCue(ear({'a', 'b'}, 'a'), ear({'a'}, 'a')), VoiceCue.deafen);
      expect(focusCue(ear({'a', 'b'}, 'b'), ear({'a'}, 'a')), VoiceCue.deafen);
    });

    test('only the mic reaching a call plays unmute', () {
      expect(focusCue(ear({'a', 'b'}), ear({'a', 'b'}, 'b')), VoiceCue.unmute);
      expect(
        focusCue(ear({'a', 'b'}, 'a'), ear({'a', 'b'}, 'b')),
        VoiceCue.unmute,
      );
      expect(focusCue(ear({'a', 'b'}, 'a'), ear({'a', 'b'})), VoiceCue.mute);
    });

    test('nothing changing plays nothing', () {
      expect(focusCue(ear({'a'}, 'a'), ear({'a'}, 'a')), isNull);
      expect(focusCue(ear({}), ear({})), isNull);
    });
  });

  group('playing', () {
    final base = DateTime(2026, 12, 4, 13);

    /// The app's providers over the mock, with the sounds kept alive; [body]
    /// gets the Opencord Dev voice channels General and Pairing and the
    /// homelab's Garage.
    void withApp(
      void Function(
        FakeAsync async,
        ProviderContainer container,
        MockRepository repo,
        List<(String, int)> places,
      )
      body,
    ) {
      fakeAsync((async) {
        final repo = MockRepository(
          clock: () => base.add(async.elapsed),
          random: Random(4),
          simulateLife: false,
        );
        final ready = <Ready>[];
        final subscription = repo.events.listen((e) {
          if (e is Ready) ready.add(e);
        });
        final container = ProviderContainer(
          overrides: [
            repositoryProvider.overrideWithValue(repo),
            keyValueStoreProvider.overrideWithValue(MemoryKeyValueStore()),
            clockProvider.overrideWithValue(() => base.add(async.elapsed)),
          ],
        );
        container.read(eventPumpProvider);
        container.listen(voiceCuesProvider, (_, _) {});
        container.listen(voiceFocusSyncProvider, (_, _) {});
        repo.start();
        async.elapse(const Duration(seconds: 2));
        (String, int) place(int server, String name) {
          final key = repo.servers[server].key;
          final snapshot = ready.lastWhere((e) => e.serverKey == key).snapshot;
          return (
            key,
            snapshot.channels
                .firstWhere(
                  (c) => c.kind == ChannelKind.voice && c.name == name,
                )
                .id,
          );
        }

        body(async, container, repo, [
          place(0, 'General'),
          place(0, 'Pairing'),
          place(2, 'Garage'),
        ]);
        container.dispose();
        subscription.cancel();
        repo.dispose();
        async.flushTimers(flushPeriodicTimers: false);
      });
    }

    void join(
      FakeAsync async,
      ProviderContainer container,
      int tab,
      (String, int) place,
    ) {
      container.read(voiceCallsProvider.notifier).setFront(tab);
      container.read(voiceCallsProvider.notifier).join(tab, place.$1, place.$2);
      async.elapse(Duration.zero);
    }

    test('joining on a server with a call elsewhere plays only join', () {
      withApp((async, container, repo, places) {
        join(async, container, 1, places[0]);
        repo.cuesPlayed.clear();

        join(async, container, 2, places[1]);

        expect(repo.cuesPlayed, [VoiceCue.join]);
      });
    });

    test('switching to a tab whose call was deafened plays undeafen only', () {
      withApp((async, container, repo, places) {
        join(async, container, 1, places[0]);
        join(async, container, 2, places[2]);
        repo.cuesPlayed.clear();

        container.read(voiceCallsProvider.notifier).setFront(1);
        async.elapse(Duration.zero);

        expect(repo.cuesPlayed, [VoiceCue.undeafen]);
      });
    });

    test('a muted group stays silent', () {
      withApp((async, container, repo, places) {
        container
            .read(cuePrefsProvider.notifier)
            .set(CueGroup.deafen, on: false);
        join(async, container, 1, places[0]);
        join(async, container, 2, places[2]);
        repo.cuesPlayed.clear();

        container.read(voiceCallsProvider.notifier).setFront(1);
        async.elapse(Duration.zero);
        container.read(voiceCallsProvider.notifier).setHear(2, true);
        async.elapse(Duration.zero);

        expect(repo.cuesPlayed, isEmpty);
      });
    });
  });
}
