import 'dart:math';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/mock/mock_repository.dart';
import 'package:opencord/core/model/channel.dart';
import 'package:opencord/core/model/misc.dart';
import 'package:opencord/core/model/stream.dart';
import 'package:opencord/core/model/voice.dart';
import 'package:opencord/core/repository/repository.dart';

final base = DateTime(2026, 12, 3, 14, 30);
const p720 = ScreenShareQuality(ScreenShareResolution.p720, 30);

/// One voice channel on one server, and the user's id there.
typedef Place = ({String server, int channel, int self});

/// Two servers with voice channels the user can join: Opencord Dev (two
/// channels) and the homelab (one).
typedef Places = ({Place dev, Place devOther, Place home});

/// Runs [body] with a started mock (no simulated life) on fake time.
void withCalls(
  void Function(
    FakeAsync async,
    MockRepository repo,
    List<RepoEvent> events,
    Places places,
  )
  body,
) {
  fakeAsync((async) {
    final repo = MockRepository(
      clock: () => base.add(async.elapsed),
      random: Random(7),
      simulateLife: false,
    );
    final events = <RepoEvent>[];
    final subscription = repo.events.listen(events.add);
    repo.start();
    async.elapse(const Duration(seconds: 2));
    Place place(int server, String name) {
      final key = repo.servers[server].key;
      final snapshot = events
          .whereType<Ready>()
          .lastWhere((event) => event.serverKey == key)
          .snapshot;
      final channel = snapshot.channels.firstWhere(
        (c) => c.kind == ChannelKind.voice && c.name == name,
      );
      return (server: key, channel: channel.id, self: snapshot.self.id);
    }

    final places = (
      dev: place(0, 'General'),
      devOther: place(0, 'Pairing'),
      home: place(2, 'Garage'),
    );
    events.clear();
    body(async, repo, events, places);
    subscription.cancel();
    repo.dispose();
    async.flushTimers(flushPeriodicTimers: false);
  });
}

/// The user in [place] as its last voice update shows them, or null.
VoiceParticipant? selfIn(List<RepoEvent> events, Place place) => events
    .whereType<VoiceChanged>()
    .where((e) => e.serverKey == place.server && e.channelId == place.channel)
    .lastOrNull
    ?.participants
    .where((p) => p.userId == place.self)
    .firstOrNull;

void setFocus(FakeAsync async, MockRepository repo, VoiceFocus focus) {
  repo.setVoiceFocus(focus);
  async.flushMicrotasks();
}

void join(FakeAsync async, MockRepository repo, Place place) {
  repo.joinCall(place.server, place.channel, muted: false, deafened: false);
  async.flushMicrotasks();
}

VoiceFocus focus(String mic, Map<String, (bool, bool)> flags) => VoiceFocus(
  micServer: mic,
  calls: [
    for (final MapEntry(key: server, value: (mute, deaf)) in flags.entries)
      VoiceFocusCall(
        serverKey: server,
        selfMute: mute,
        selfDeaf: deaf,
        audible: server == mic || !deaf,
      ),
  ],
);

void main() {
  test('joinCall keeps a call on another server', () {
    withCalls((async, repo, events, places) {
      join(async, repo, places.dev);
      join(async, repo, places.home);

      expect(selfIn(events, places.dev), isNotNull);
      expect(selfIn(events, places.home), isNotNull);
    });
  });

  test('joinCall on a server with a call moves it', () {
    withCalls((async, repo, events, places) {
      join(async, repo, places.dev);
      join(async, repo, places.home);

      repo.joinCall(
        places.devOther.server,
        places.devOther.channel,
        muted: true,
        deafened: false,
      );
      async.flushMicrotasks();

      expect(selfIn(events, places.dev), isNull);
      expect(selfIn(events, places.devOther)?.muted, isTrue);
      expect(selfIn(events, places.home), isNotNull);
    });
  });

  test('joinVoice still leaves every call', () {
    withCalls((async, repo, events, places) {
      join(async, repo, places.dev);
      join(async, repo, places.home);

      repo.joinVoice(places.devOther.server, places.devOther.channel);
      async.flushMicrotasks();

      expect(selfIn(events, places.dev), isNull);
      expect(selfIn(events, places.home), isNull);
      expect(selfIn(events, places.devOther), isNotNull);
    });
  });

  test('leaveCall leaves only that server', () {
    withCalls((async, repo, events, places) {
      join(async, repo, places.dev);
      join(async, repo, places.home);

      repo.leaveCall(places.home.server);
      async.flushMicrotasks();

      expect(selfIn(events, places.home), isNull);
      expect(selfIn(events, places.dev), isNotNull);
    });
  });

  test('setVoiceFocus shows a heard call muted and the others deafened', () {
    withCalls((async, repo, events, places) {
      join(async, repo, places.dev);
      join(async, repo, places.home);
      final (dev, home) = (places.dev.server, places.home.server);

      setFocus(
        async,
        repo,
        focus(dev, {dev: (false, false), home: (true, false)}),
      );
      final live = selfIn(events, places.dev);
      final heard = selfIn(events, places.home);
      setFocus(
        async,
        repo,
        focus(dev, {dev: (false, false), home: (true, true)}),
      );
      final deaf = selfIn(events, places.home);

      expect((live?.muted, live?.deafened), (false, false));
      expect((heard?.muted, heard?.deafened), (true, false));
      expect((deaf?.muted, deaf?.deafened), (true, true));
    });
  });

  test(
    'setVoiceFocus pauses the camera of a call without the mic and resumes it',
    () {
      withCalls((async, repo, events, places) {
        join(async, repo, places.dev);
        join(async, repo, places.home);
        final (dev, home) = (places.dev.server, places.home.server);
        final devLive = focus(dev, {dev: (false, false), home: (true, true)});
        final homeLive = focus(home, {dev: (true, true), home: (false, false)});
        setFocus(async, repo, devLive);
        repo.setVoiceSelf(camera: true);
        repo.startScreenShare(p720);
        async.flushMicrotasks();

        setFocus(async, repo, homeLive);
        final paused = selfIn(events, places.dev);
        final pausesAsOff = [
          ...events.whereType<OwnCameraChanged>().where((e) => e.feed == null),
          ...events.whereType<OwnScreenShareChanged>().where(
            (e) => e.share == null,
          ),
        ];
        setFocus(async, repo, devLive);
        final resumed = selfIn(events, places.dev);

        expect(paused?.camera, isTrue);
        expect(paused?.cameraPaused, isTrue);
        expect(paused?.screensharing, isTrue);
        expect(paused?.screenPaused, isTrue);
        expect(pausesAsOff, isEmpty);
        expect(resumed?.cameraPaused, isFalse);
        expect(resumed?.screenPaused, isFalse);
        expect(selfIn(events, places.home)?.cameraPaused, isFalse);
      });
    },
  );

  test("own camera and screen events carry their call's server key", () {
    withCalls((async, repo, events, places) {
      join(async, repo, places.dev);
      join(async, repo, places.home);
      final (dev, home) = (places.dev.server, places.home.server);
      setFocus(
        async,
        repo,
        focus(home, {dev: (true, true), home: (false, false)}),
      );
      repo.setVoiceSelf(camera: true);
      repo.startScreenShare(p720);
      async.flushMicrotasks();

      repo.debugCameraStopped('The camera was unplugged.');
      repo.stopScreenShare();
      async.flushMicrotasks();

      final own = [
        ...events.whereType<OwnCameraChanged>(),
        ...events.whereType<CameraStopped>(),
        ...events.whereType<OwnScreenShareChanged>(),
      ];
      expect(events.whereType<CameraStopped>(), hasLength(1));
      expect(events.whereType<OwnScreenShareChanged>(), hasLength(2));
      expect(own.map((e) => e.serverKey).toSet(), {home});
      expect(selfIn(events, places.home)?.camera, isFalse);
    });
  });

  // One camera and one screen share per device, as in the core.
  List<(String, bool)> ownCamera(List<RepoEvent> events) => [
    for (final event in events.whereType<OwnCameraChanged>())
      (event.serverKey, event.feed != null),
  ];

  List<(String, bool)> ownShare(List<RepoEvent> events) => [
    for (final event in events.whereType<OwnScreenShareChanged>())
      (event.serverKey, event.share != null),
  ];

  test('the camera turned on in another call goes off in the first', () {
    withCalls((async, repo, events, places) {
      join(async, repo, places.dev);
      join(async, repo, places.home);
      final (dev, home) = (places.dev.server, places.home.server);
      setFocus(
        async,
        repo,
        focus(dev, {dev: (false, false), home: (true, true)}),
      );
      repo.setVoiceSelf(camera: true);
      async.flushMicrotasks();
      setFocus(
        async,
        repo,
        focus(home, {dev: (true, true), home: (false, false)}),
      );

      repo.setVoiceSelf(camera: true);
      async.flushMicrotasks();

      final first = selfIn(events, places.dev);
      expect((first?.camera, first?.cameraPaused), (false, false));
      expect(selfIn(events, places.home)?.camera, isTrue);
      expect(ownCamera(events), [(dev, false)]);
    });
  });

  test('a screen share started in another call ends the one in the first', () {
    withCalls((async, repo, events, places) {
      join(async, repo, places.dev);
      join(async, repo, places.home);
      final (dev, home) = (places.dev.server, places.home.server);
      setFocus(
        async,
        repo,
        focus(dev, {dev: (false, false), home: (true, true)}),
      );
      repo.startScreenShare(p720);
      async.flushMicrotasks();
      setFocus(
        async,
        repo,
        focus(home, {dev: (true, true), home: (false, false)}),
      );

      repo.startScreenShare(p720);
      async.flushMicrotasks();

      final first = selfIn(events, places.dev);
      expect((first?.screensharing, first?.screenPaused), (false, false));
      expect(selfIn(events, places.home)?.screensharing, isTrue);
      expect(ownShare(events), [(dev, true), (dev, false), (home, true)]);
      expect(events.whereType<StreamEnded>().map((e) => e.serverKey), [dev]);
      expect(events.whereType<StreamStarted>().map((e) => e.serverKey), [
        dev,
        home,
      ]);
    });
  });

  test('a camera or screen share that cannot start in another call leaves '
      'the first one on', () {
    withCalls((async, repo, events, places) {
      join(async, repo, places.dev);
      join(async, repo, places.home);
      final (dev, home) = (places.dev.server, places.home.server);
      setFocus(
        async,
        repo,
        focus(dev, {dev: (false, false), home: (true, true)}),
      );
      repo.setVoiceSelf(camera: true);
      repo.startScreenShare(p720);
      async.flushMicrotasks();
      setFocus(
        async,
        repo,
        focus(home, {dev: (true, true), home: (false, false)}),
      );
      repo
        ..cameraError = const RepoException(
          RepoErrorKind.cameraDenied,
          'Camera access was denied.',
        )
        ..screenError = const RepoException(
          RepoErrorKind.screenCancelled,
          'Nothing was picked.',
        );

      final failed = <Object>[];
      repo.setVoiceSelf(camera: true).catchError(failed.add);
      repo.startScreenShare(p720).catchError(failed.add);
      async.flushMicrotasks();

      expect(failed, [isA<RepoException>(), isA<RepoException>()]);
      final first = selfIn(events, places.dev);
      expect((first?.camera, first?.cameraPaused), (true, true));
      expect((first?.screensharing, first?.screenPaused), (true, true));
      final second = selfIn(events, places.home);
      expect((second?.camera, second?.screensharing), (false, false));
      expect(ownCamera(events), isEmpty);
      expect(ownShare(events), [(dev, true)]);
    });
  });

  test('a camera picked while it is paused in another call is only saved', () {
    withCalls((async, repo, events, places) {
      join(async, repo, places.dev);
      join(async, repo, places.home);
      final (dev, home) = (places.dev.server, places.home.server);
      setFocus(
        async,
        repo,
        focus(dev, {dev: (false, false), home: (true, true)}),
      );
      repo.setVoiceSelf(camera: true);
      async.flushMicrotasks();
      setFocus(
        async,
        repo,
        focus(home, {dev: (true, true), home: (false, false)}),
      );
      final before = events.length;

      repo.chooseCamera('usb-camera');
      async.flushMicrotasks();

      expect(events.skip(before), isEmpty, reason: 'no flag changes');
      expect(repo.cameraDevice, 'usb-camera');
      final first = selfIn(events, places.dev);
      expect((first?.camera, first?.cameraPaused), (true, true));
      expect(selfIn(events, places.home)?.camera, isFalse);
    });
  });

  test('debugTalkKeyNeedsRelease names the mic call', () {
    withCalls((async, repo, events, places) {
      join(async, repo, places.dev);
      join(async, repo, places.home);
      final (dev, home) = (places.dev.server, places.home.server);
      setFocus(
        async,
        repo,
        focus(home, {dev: (true, true), home: (false, false)}),
      );

      repo.debugTalkKeyNeedsRelease();
      async.flushMicrotasks();

      final released = events.whereType<TalkKeyNeedsRelease>().single;
      expect(
        (released.serverKey, released.channelId),
        (home, places.home.channel),
      );
    });
  });
}
