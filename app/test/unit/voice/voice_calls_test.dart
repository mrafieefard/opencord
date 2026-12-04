import 'dart:math';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/mock/mock_repository.dart';
import 'package:opencord/core/model/channel.dart';
import 'package:opencord/core/model/voice.dart';
import 'package:opencord/core/providers/voice_calls.dart';
import 'package:opencord/core/repository/repository.dart';

final _base = DateTime(2026, 12, 4, 10);

/// The mock, recording the call changes asked of it.
class _Recording extends MockRepository {
  _Recording({super.clock}) : super(random: Random(5), simulateLife: false);

  final calls = <String>[];

  /// Thrown by leaveCall after the call is left here, as the real
  /// repository does when the server can't be told.
  RepoException? leaveError;

  @override
  Future<void> joinCall(
    String serverKey,
    int channelId, {
    required bool muted,
    required bool deafened,
  }) {
    calls.add('joinCall $serverKey $channelId muted=$muted deafened=$deafened');
    return super.joinCall(
      serverKey,
      channelId,
      muted: muted,
      deafened: deafened,
    );
  }

  @override
  Future<void> leaveCall(String serverKey) async {
    calls.add('leaveCall $serverKey');
    await super.leaveCall(serverKey);
    if (leaveError case final error?) throw error;
  }

  @override
  Future<void> leaveVoice() async {
    await super.leaveVoice();
    if (leaveError case final error?) throw error;
  }
}

typedef _Place = ({String server, int channel});

/// Places on the mock: Opencord Dev's General and Pairing, the homelab's
/// Garage.
typedef _Places = ({_Place dev, _Place devOther, _Place home});

void _withCalls(
  void Function(
    FakeAsync async,
    VoiceCallsNotifier calls,
    VoiceCallsState Function() state,
    _Recording repo,
    _Places places,
  )
  body,
) {
  fakeAsync((async) {
    final repo = _Recording(clock: () => _base.add(async.elapsed));
    final ready = <Ready>[];
    final subscription = repo.events.listen((e) {
      if (e is Ready) ready.add(e);
    });
    repo.start();
    async.elapse(const Duration(seconds: 2));
    _Place place(int server, String name) {
      final key = repo.servers[server].key;
      final snapshot = ready.lastWhere((e) => e.serverKey == key).snapshot;
      final channel = snapshot.channels.firstWhere(
        (c) => c.kind == ChannelKind.voice && c.name == name,
      );
      return (server: key, channel: channel.id);
    }

    final places = (
      dev: place(0, 'General'),
      devOther: place(0, 'Pairing'),
      home: place(2, 'Garage'),
    );
    final container = ProviderContainer(
      overrides: [repositoryProvider.overrideWithValue(repo)],
    );
    body(
      async,
      container.read(voiceCallsProvider.notifier),
      () => container.read(voiceCallsProvider),
      repo,
      places,
    );
    container.dispose();
    subscription.cancel();
    repo.dispose();
    async.flushTimers(flushPeriodicTimers: false);
  });
}

void _join(FakeAsync async, VoiceCallsNotifier calls, int tab, _Place place) {
  calls.join(tab, place.server, place.channel);
  async.flushMicrotasks();
}

void main() {
  test("the front tab's call is live", () {
    _withCalls((async, calls, state, repo, places) {
      _join(async, calls, 1, places.dev);
      calls.setFront(2);
      _join(async, calls, 2, places.home);
      final second = state().live;
      calls.setFront(1);

      expect(second?.serverKey, places.home.server);
      expect(state().live?.serverKey, places.dev.server);
    });
  });

  test('a tab without a call keeps the last live call live', () {
    _withCalls((async, calls, state, repo, places) {
      _join(async, calls, 1, places.dev);

      calls.setFront(2);

      expect(state().live?.tabId, 1);
      expect(state().live?.serverKey, places.dev.server);
    });
  });

  test('leaving the live call makes the one before it live', () {
    _withCalls((async, calls, state, repo, places) {
      _join(async, calls, 1, places.dev);
      calls.setFront(2);
      _join(async, calls, 2, places.home);
      calls.setFront(3);
      final before = state().live;

      calls.leave(2);
      async.flushMicrotasks();

      expect(before?.serverKey, places.home.server);
      expect(state().live?.serverKey, places.dev.server);
      expect(repo.calls.last, 'leaveCall ${places.home.server}');
    });
  });

  test("a call left while its server can't be told is gone here too", () {
    // Fails if the call stays when leaveCall throws: the core and the
    // repository forgot it before they sent the leave, so the app would
    // show a call that no longer exists.
    _withCalls((async, calls, state, repo, places) {
      _join(async, calls, 1, places.dev);
      calls.setFront(2);
      _join(async, calls, 2, places.home);
      repo.leaveError = const RepoException(
        RepoErrorKind.notConnected,
        'Not connected to that server.',
      );

      Object? thrown;
      calls.leave(2).catchError((Object error) => thrown = error);
      async.flushMicrotasks();

      expect(thrown, isA<RepoException>(), reason: 'the app still hears why');
      expect(state().byTab.keys, [1]);
      expect(state().live?.serverKey, places.dev.server);
    });
  });

  test("every call left while a server can't be told is gone here too", () {
    // Fails if leaveAll keeps the calls when leaveVoice throws.
    _withCalls((async, calls, state, repo, places) {
      _join(async, calls, 1, places.dev);
      calls.setFront(2);
      _join(async, calls, 2, places.home);
      repo.leaveError = const RepoException(
        RepoErrorKind.notConnected,
        'Not connected to that server.',
      );

      Object? thrown;
      calls.leaveAll().catchError((Object error) => thrown = error);
      async.flushMicrotasks();

      expect(thrown, isA<RepoException>());
      expect(state().byTab, isEmpty);
      expect(state().live, isNull);
    });
  });

  test("while a call is held, no other call is live but the front tab's", () {
    // Fails if the held tab doesn't block the most-recent rule, if it
    // blocks the front tab's own call, or if releasing it leaves another
    // call ahead of it.
    _withCalls((async, calls, state, repo, places) {
      calls.setFront(3);
      calls.holdLive(1);
      _join(async, calls, 2, places.home);
      final whileHeld = state().live;
      _join(async, calls, 1, places.dev);
      final heldBack = state().live?.tabId;
      calls.releaseLive();
      final released = state().live?.tabId;
      calls.setFront(2);
      final front = state().live?.tabId;

      expect(whileHeld, isNull, reason: 'the call back first waits');
      expect(heldBack, 1);
      expect(released, 1, reason: 'the held call stays live');
      expect(front, 2);
    });
  });

  test('closing the held tab lets the hold go at once', () {
    // Fails if the hold outlives its tab: with a text tab in front, no call
    // would be live until the closed tab's rejoin gave up (up to 30 s).
    _withCalls((async, calls, state, repo, places) {
      calls.setFront(3);
      calls.holdLive(1);
      _join(async, calls, 2, places.home);

      calls.removeTab(1);

      expect(state().heldLive, isNull);
      expect(state().live?.serverKey, places.home.server);
    });
  });

  test('deafening the live call silences heard calls', () {
    _withCalls((async, calls, state, repo, places) {
      _join(async, calls, 1, places.dev);
      calls.setFront(2);
      _join(async, calls, 2, places.home);
      calls.setHear(1, true);
      final heard = state().hears(state().byTab[1]!);

      calls.toggleDeafen();
      async.flushMicrotasks();

      expect(heard, isTrue);
      expect(state().live?.deafened, isTrue);
      expect(state().hears(state().byTab[1]!), isFalse);
      expect(state().hears(state().byTab[2]!), isFalse);
    });
  });

  test('focusOf: live own flags, heard mute only, others mute and deaf', () {
    const live = OwnCall(
      tabId: 2,
      serverKey: 'live',
      channelId: 20,
      muted: true,
    );
    const heard = OwnCall(
      tabId: 1,
      serverKey: 'heard',
      channelId: 10,
      hear: true,
    );
    const other = OwnCall(tabId: 3, serverKey: 'other', channelId: 30);
    const state = VoiceCallsState(
      byTab: {1: heard, 2: live, 3: other},
      frontTab: 2,
      liveOrder: [2],
    );

    final focus = focusOf(state);

    expect(
      focus,
      const VoiceFocus(
        micServer: 'live',
        calls: [
          VoiceFocusCall(
            serverKey: 'heard',
            selfMute: true,
            selfDeaf: false,
            audible: true,
          ),
          VoiceFocusCall(
            serverKey: 'live',
            selfMute: true,
            selfDeaf: false,
            audible: true,
          ),
          VoiceFocusCall(
            serverKey: 'other',
            selfMute: true,
            selfDeaf: true,
            audible: false,
          ),
        ],
      ),
    );
  });

  test('joining on a server with a call in another tab moves it there', () {
    _withCalls((async, calls, state, repo, places) {
      _join(async, calls, 1, places.dev);
      calls.toggleMute();
      calls.setHear(1, true);
      calls.setFront(2);
      repo.calls.clear();

      late bool moved;
      calls
          .join(2, places.devOther.server, places.devOther.channel)
          .then((value) => moved = value);
      async.flushMicrotasks();

      expect(moved, isTrue);
      expect(state().byTab[1], isNull);
      final call = state().byTab[2];
      expect(call?.channelId, places.devOther.channel);
      expect((call?.muted, call?.hear), (true, true));
      expect(repo.calls, [
        'joinCall ${places.devOther.server} ${places.devOther.channel} '
            'muted=true deafened=false',
      ]);
    });
  });

  test('mute in a tab without a call mutes the live call', () {
    _withCalls((async, calls, state, repo, places) {
      _join(async, calls, 1, places.dev);
      calls.setFront(2);

      calls.toggleMute();
      async.flushMicrotasks();

      expect(state().byTab[1]?.muted, isTrue);
      expect(state().muted, isFalse);
    });
  });

  test('a background call reconnecting leaves the live call alone', () {
    _withCalls((async, calls, state, repo, places) {
      _join(async, calls, 1, places.dev);
      calls.setFront(2);
      _join(async, calls, 2, places.home);

      calls.connectionChanged(places.dev.server, true);

      expect(state().live?.serverKey, places.home.server);
      expect(state().live?.reconnecting, isFalse);
      expect(state().byTab[1]?.reconnecting, isTrue);
    });
  });

  test('a call that loses the live spot keeps its camera on', () {
    _withCalls((async, calls, state, repo, places) {
      _join(async, calls, 1, places.dev);
      calls.cameraChanged(places.dev.server, on: true);

      calls.setFront(2);
      _join(async, calls, 2, places.home);

      expect(state().live?.serverKey, places.home.server);
      expect(state().byTab[1]?.camera, isTrue);
    });
  });

  test('leaving the last call keeps its mute for the next join', () {
    _withCalls((async, calls, state, repo, places) {
      _join(async, calls, 1, places.dev);
      calls.toggleMute();

      calls.leave(1);
      async.flushMicrotasks();
      _join(async, calls, 1, places.home);

      expect(state().muted, isTrue);
      expect(state().byTab[1]?.muted, isTrue);
    });
  });
}
