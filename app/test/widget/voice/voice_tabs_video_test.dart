import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/model/stream.dart';
import 'package:opencord/core/model/video.dart';
import 'package:opencord/core/model/voice.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/features/tabs/voice_tabs.dart';
import 'package:opencord/features/voice/voice_tile.dart';

import '../../support/app.dart';

const _dev = 'opencord.example:7710';
const _home = 'homelab.local:7710';
const _mira = 1002;

const _kira = VideoFeed(
  trackId: 'camera-mira',
  textureId: 11,
  width: 1280,
  height: 720,
);

const _own = VideoFeed(
  trackId: 'camera-me',
  textureId: 12,
  width: 1280,
  height: 720,
  mirrored: true,
);

Future<void> _pumpFor(WidgetTester tester, [int ms = 600]) async {
  for (var waited = 0; waited < ms; waited += 50) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

int _channel(MockApp app, String server, String name) => app
    .read(serverProvider(server))
    .data!
    .channels
    .values
    .firstWhere((channel) => channel.name == name)
    .id;

/// Joins [server]'s [name] from the front tab and shows its voice view.
Future<int> _join(
  WidgetTester tester,
  MockApp app,
  String server,
  String name,
) async {
  final channel = _channel(app, server, name);
  app.read(navigationProvider.notifier).openChannel(server, channel);
  await _pumpFor(tester, 100);
  await app.read(voiceSessionProvider.notifier).join(server, channel);
  await _pumpFor(tester);
  return channel;
}

/// Two calls: General in the first tab, the homelab's Garage in a second,
/// which is left in front.
Future<({int first, int second, int general, int garage})> _twoCalls(
  WidgetTester tester,
  MockApp app, {
  Future<void> Function(int general)? inFirst,
}) async {
  final general = await _join(tester, app, _dev, 'General');
  await inFirst?.call(general);
  final first = app.read(voiceTabsProvider).front;
  final second = app.read(voiceTabsProvider.notifier).add();
  await _pumpFor(tester);
  final garage = await _join(tester, app, _home, 'Garage');
  return (first: first, second: second, general: general, garage: garage);
}

Future<void> _show(WidgetTester tester, MockApp app, int tab) async {
  app.read(voiceTabsProvider.notifier).activate(tab);
  await _pumpFor(tester);
}

Finder _tileOf(int userId) => find.byWidgetPredicate(
  (widget) =>
      widget is VoiceTileView && widget.userId == userId && !widget.screen,
);

Finder _texture(int userId, int id) => find.descendant(
  of: _tileOf(userId),
  matching: find.byWidgetPredicate(
    (widget) => widget is Texture && widget.textureId == id,
  ),
);

Set<String> _wanted(MockApp app) => {
  for (final want in app.repository.videoWants) want.trackId,
};

int _self(MockApp app, String server) =>
    app.read(serverProvider(server)).data!.self.id;

void main() {
  testWidgets('another camera is still there after a trip to another tab', (
    tester,
  ) async {
    final app = await MockApp.pump(tester);
    final calls = await _twoCalls(
      tester,
      app,
      inFirst: (general) async {
        app.repository.emit(VideoTrackAdded(_dev, general, _mira, _kira));
        await _pumpFor(tester, 100);
        expect(_texture(_mira, 11), findsOneWidget);
      },
    );

    await _show(tester, app, calls.first);

    expect(_texture(_mira, 11), findsOneWidget);
    expect(_wanted(app), contains('camera-mira'));
    await app.dispose(tester);
  });

  testWidgets('a camera that comes on while its call is in the background '
      'shows on return', (tester) async {
    final app = await MockApp.pump(tester);
    final calls = await _twoCalls(tester, app);

    app.repository.emit(VideoTrackAdded(_dev, calls.general, _mira, _kira));
    await _pumpFor(tester, 100);
    await _show(tester, app, calls.first);

    expect(_texture(_mira, 11), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets("this device's picture shows only in the call its camera is "
      'in', (tester) async {
    final app = await MockApp.pump(tester);
    final calls = await _twoCalls(tester, app);
    app.repository.emit(const OwnCameraChanged(_home, _own));
    await _pumpFor(tester, 100);
    expect(_texture(_self(app, _home), 12), findsOneWidget);

    await _show(tester, app, calls.first);

    expect(_tileOf(_self(app, _dev)), findsOneWidget);
    expect(_texture(_self(app, _dev), 12), findsNothing);
    expect(_wanted(app), isNot(contains('camera-me')));

    await _show(tester, app, calls.second);

    expect(_texture(_self(app, _home), 12), findsOneWidget);
    expect(_wanted(app), contains('camera-me'));
    await app.dispose(tester);
  });

  testWidgets('a watched stream stays watched through a trip to another tab', (
    tester,
  ) async {
    final app = await MockApp.pump(tester);
    late String key;
    final calls = await _twoCalls(
      tester,
      app,
      inFirst: (_) async {
        key = app.read(streamsProvider(_dev)).values.first.key;
        await app.read(watchingProvider.notifier).watch(key);
        await _pumpFor(tester, 100);
      },
    );
    expect(app.read(watchingProvider), isNot(contains(key)));

    await _show(tester, app, calls.first);

    expect(app.read(watchingProvider), contains(key));
    await app.dispose(tester);
  });

  testWidgets('each tab keeps its camera and screen share', (tester) async {
    final app = await MockApp.pump(tester);
    const quality = ScreenShareQuality(ScreenShareResolution.p720, 30);
    Future<void> goLive(String server) async {
      await app.read(voiceSessionProvider.notifier).toggleCamera();
      await app.read(ownScreenShareProvider.notifier).start(server, quality);
      await _pumpFor(tester);
    }

    final calls = await _twoCalls(tester, app, inFirst: (_) => goLive(_dev));
    expect(app.read(voiceSessionProvider).camera, isFalse);
    expect(app.read(ownScreenShareProvider), isNull);
    await goLive(_home);
    final homeShare = app.read(ownScreenShareProvider)!.key;

    await _show(tester, app, calls.first);

    expect(app.read(voiceSessionProvider).camera, isTrue);
    expect(app.read(voiceSessionProvider).screensharing, isTrue);
    expect(
      app.read(ownScreenShareProvider)?.key,
      startsWith('stream:${calls.general}:'),
    );

    await app.read(ownScreenShareProvider.notifier).stop();
    await _pumpFor(tester);
    expect(app.read(ownScreenShareProvider), isNull);

    await _show(tester, app, calls.second);

    expect(app.read(voiceSessionProvider).camera, isTrue);
    expect(app.read(ownScreenShareProvider)?.key, homeShare);
    await app.dispose(tester);
  });

  testWidgets('who watches a share is still known after a trip to another '
      'tab', (tester) async {
    final app = await MockApp.pump(tester);
    late String key;
    final calls = await _twoCalls(
      tester,
      app,
      inFirst: (_) async {
        await app
            .read(ownScreenShareProvider.notifier)
            .start(
              _dev,
              const ScreenShareQuality(ScreenShareResolution.p720, 30),
            );
        await _pumpFor(tester, 100);
        key = app.read(ownScreenShareProvider)!.key;
      },
    );
    // Someone starts watching while that call is in the background.
    app.repository.emit(StreamViewersChanged(_dev, key, const [_mira]));
    await _pumpFor(tester, 100);
    expect(app.read(ownStreamViewersProvider), isEmpty);

    await _show(tester, app, calls.first);

    expect(app.read(ownStreamViewersProvider), [_mira]);

    // Ended and shared again in the same stream: nobody yet.
    await app.read(ownScreenShareProvider.notifier).stop();
    await _pumpFor(tester, 100);
    await app
        .read(ownScreenShareProvider.notifier)
        .start(_dev, const ScreenShareQuality(ScreenShareResolution.p720, 30));
    await _pumpFor(tester, 100);
    expect(app.read(ownStreamViewersProvider), isEmpty);
    await app.dispose(tester);
  });

  testWidgets('a call left takes its video and watching with it', (
    tester,
  ) async {
    final app = await MockApp.pump(tester);
    final general = await _join(tester, app, _dev, 'General');
    final key = app.read(streamsProvider(_dev)).values.first.key;
    await app.read(watchingProvider.notifier).watch(key);
    app.repository.emit(VideoTrackAdded(_dev, general, _mira, _kira));
    await _pumpFor(tester, 100);

    await app.read(voiceSessionProvider.notifier).leave();
    await _pumpFor(tester);
    await _join(tester, app, _dev, 'General');

    expect(_texture(_mira, 11), findsNothing);
    expect(app.read(watchingProvider), isEmpty);
    await app.dispose(tester);
  });
}
