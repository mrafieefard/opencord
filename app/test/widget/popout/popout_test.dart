// Members of a call in windows of their own: the button and menu on a tile
// that open one, and what the window shows and when it goes.

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/model/sound.dart';
import 'package:opencord/core/model/video.dart';
import 'package:opencord/features/soundboard/soundboard_ring.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/features/popout/popout_session.dart';
import 'package:opencord/features/popout/popout_window.dart';
import 'package:opencord/features/popout/popout_window_service.dart';
import 'package:opencord/features/popout/popout_chrome.dart';
import 'package:opencord/features/window/native_window.dart';
import 'package:opencord/features/window/window_mode.dart';
import 'package:opencord/features/window/window_providers.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_theme.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/features/voice/voice_tile.dart';
import 'package:opencord/ui/widgets/oc_menu.dart';

import '../../support/app.dart';
import '../../support/fake_popout_window.dart';
import '../../support/fake_view.dart';
import '../../support/floating_scenes.dart';

const _dev = 'opencord.example:7710';
const _tomas = 1006;

Finder _tile(int userId) => find.byWidgetPredicate(
  (widget) =>
      widget is VoiceTileView && widget.userId == userId && !widget.screen,
);

Future<void> _settle(WidgetTester tester) async {
  for (var waited = 0; waited < 700; waited += 50) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

int _voiceChannel(MockApp app) => app
    .read(serverProvider(_dev))
    .data!
    .channels
    .values
    .firstWhere((channel) => channel.name == 'General')
    .id;

Future<(MockApp, FakePopoutWindow)> _onStage(
  WidgetTester tester, {
  int? viewId = 7,
}) async {
  final window = FakePopoutWindow()..nextViewId = viewId;
  final app = await MockApp.pump(
    tester,
    size: const Size(1280, 800),
    overrides: [popoutWindowServiceProvider.overrideWithValue(window)],
  );
  await openVoicePage(SceneDriver(tester));
  return (app, window);
}

PopoutRequest _request(MockApp app, {int userId = _tomas}) => PopoutRequest(
  server: _dev,
  channel: _voiceChannel(app),
  userId: userId,
  name: 'Tomás Ruiz',
);

void main() {
  testWidgets('a tile’s menu starts with opening it in a window', (
    tester,
  ) async {
    final (app, window) = await _onStage(tester);
    await tester.tapAt(
      tester.getCenter(_tile(_tomas)),
      buttons: kSecondaryMouseButton,
      kind: PointerDeviceKind.mouse,
    );
    await _settle(tester);

    final panel = tester.widget<OcMenuPanel>(find.byType(OcMenuPanel));
    expect((panel.entries.first as OcMenuItem).label, 'Open in new window');
    expect(panel.entries[1], isA<OcMenuDivider>());
    expect(
      panel.entries.whereType<OcMenuItem>().map((item) => item.label),
      containsAll(['Profile', 'Message']),
    );

    await tester.tap(find.text('Open in new window'));
    await _settle(tester);
    expect(window.calls, ['open:${_request(app).windowId}']);
    await app.dispose(tester);
  });

  testWidgets('opening the same member again brings its window forward', (
    tester,
  ) async {
    final (app, window) = await _onStage(tester);
    final popouts = app.read(popoutProvider.notifier);
    final request = _request(app);

    expect(await popouts.open(request), isTrue);
    expect(await popouts.open(request), isTrue);

    expect(window.calls, [
      'open:${request.windowId}',
      'focus:${request.windowId}',
    ]);
    expect(app.read(popoutProvider), hasLength(1));
    await app.dispose(tester);
  });

  testWidgets('their camera and their screen are windows of their own', (
    tester,
  ) async {
    final (app, window) = await _onStage(tester);
    final popouts = app.read(popoutProvider.notifier);
    final person = _request(app);
    final screen = PopoutRequest(
      server: person.server,
      channel: person.channel,
      userId: person.userId,
      name: person.name,
      screen: true,
    );

    await popouts.open(person);
    await popouts.open(screen);

    expect(window.calls, hasLength(2));
    expect(window.titles[screen.windowId], "Tomás Ruiz's screen");
    expect(app.read(popoutProvider), hasLength(2));
    await app.dispose(tester);
  });

  testWidgets('where there is no window, the member stays and it says so', (
    tester,
  ) async {
    final (app, _) = await _onStage(tester, viewId: null);
    await tester.tapAt(
      tester.getCenter(_tile(_tomas)),
      buttons: kSecondaryMouseButton,
      kind: PointerDeviceKind.mouse,
    );
    await _settle(tester);
    await tester.tap(find.text('Open in new window'));
    await _settle(tester);

    expect(app.read(popoutProvider), isEmpty);
    expect(find.textContaining("can't open a window"), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('the system’s close closes the window and the app drops it', (
    tester,
  ) async {
    final (app, window) = await _onStage(tester);
    final request = _request(app);
    await app.read(popoutProvider.notifier).open(request);

    window.requestClose(request.windowId);
    await _settle(tester);

    expect(app.read(popoutProvider), isEmpty);
    expect(window.calls.last, 'close:${request.windowId}');
    await app.dispose(tester);
  });

  testWidgets('windows go with the call', (tester) async {
    final (app, window) = await _onStage(tester);
    final request = _request(app);
    await app.read(popoutProvider.notifier).open(request);
    expect(app.read(voiceCallsProvider).byTab, isNotEmpty);

    await app.read(voiceSessionProvider.notifier).leave();
    await _settle(tester);

    expect(app.read(popoutProvider), isEmpty);
    expect(window.calls.last, 'close:${request.windowId}');
    await app.dispose(tester);
  });

  testWidgets('its tile says it is in another window, and brings it back', (
    tester,
  ) async {
    final (app, window) = await _onStage(tester);
    final request = _request(app);
    final words = find.descendant(
      of: _tile(_tomas),
      matching: find.text('In another window'),
    );
    expect(words, findsNothing);

    await app.read(popoutProvider.notifier).open(request);
    await _settle(tester);
    expect(words, findsOneWidget);
    // Nothing else of theirs says so.
    expect(find.text('In another window'), findsOneWidget);

    await tester.tap(find.text('Bring back'), kind: PointerDeviceKind.mouse);
    await _settle(tester);

    expect(app.read(popoutProvider), isEmpty);
    expect(window.calls.last, 'close:${request.windowId}');
    expect(words, findsNothing);
    await app.dispose(tester);
  });

  testWidgets('a popped-out tile’s menu shows its window or closes it', (
    tester,
  ) async {
    final (app, window) = await _onStage(tester);
    final request = _request(app);
    await app.read(popoutProvider.notifier).open(request);
    await _settle(tester);
    Future<void> menu() async {
      await tester.tapAt(
        tester.getTopLeft(_tile(_tomas)) + const Offset(20, 20),
        buttons: kSecondaryMouseButton,
        kind: PointerDeviceKind.mouse,
      );
      await _settle(tester);
    }

    await menu();
    expect(find.text('Open in new window'), findsNothing);
    await tester.tap(find.text('Show its window'));
    await _settle(tester);
    expect(window.calls.last, 'focus:${request.windowId}');

    await menu();
    await tester.tap(find.text('Close its window'));
    await _settle(tester);
    expect(window.calls.last, 'close:${request.windowId}');
    expect(app.read(popoutProvider), isEmpty);
    await app.dispose(tester);
  });

  testWidgets('a tile in another window shows no speaking or sound', (
    tester,
  ) async {
    Future<void> pump(VoidCallback? onBringBack) => tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(OcColors.light),
        home: Center(
          child: SizedBox(
            width: 320,
            height: 200,
            child: VoiceTileView(
              userId: _tomas,
              name: 'Tomás Ruiz',
              speaking: true,
              sound: SoundPlay(
                channelId: 1,
                userId: _tomas,
                soundRef: 'horn',
                name: 'Horn',
                emoji: '📣',
                duration: const Duration(seconds: 2),
                startedAt: DateTime(2026),
              ),
              onBringBack: onBringBack,
            ),
          ),
        ),
      ),
    );
    BoxDecoration? ring() =>
        tester
                .widget<Container>(
                  find
                      .descendant(
                        of: find.byType(SoundboardRing),
                        matching: find.byType(Container),
                      )
                      .first,
                )
                .foregroundDecoration
            as BoxDecoration?;
    bool ringed() =>
        tester.widget<SoundboardRing>(find.byType(SoundboardRing)).playing;

    await pump(null);
    expect(ringed(), isTrue);
    expect(find.text('📣'), findsOneWidget);

    // Speaking alone draws the border, so its absence below means something.
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(OcColors.light),
        home: const Center(
          child: SizedBox(
            width: 320,
            height: 200,
            child: VoiceTileView(
              userId: _tomas,
              name: 'Tomás Ruiz',
              speaking: true,
            ),
          ),
        ),
      ),
    );
    expect(ring(), isNotNull);

    await pump(() {});
    expect(ringed(), isFalse);
    expect(find.text('📣'), findsNothing);
    expect(ring(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('the next window opens at the size the last had', (tester) async {
    final (app, window) = await _onStage(tester);
    final popouts = app.read(popoutProvider.notifier);
    final request = _request(app);
    await popouts.open(request);
    window.resize(request.windowId, const PopoutSize(900, 500));
    await tester.pump(const Duration(seconds: 1));
    unawaited(popouts.close(request.windowId));
    await _settle(tester);

    await popouts.open(request);

    expect(window.sizes, [PopoutSize.first, const PopoutSize(900, 500)]);
    await app.dispose(tester);
  });

  group('the window', () {
    Future<MockApp> pumpWindow(
      WidgetTester tester,
      PopoutSession session,
    ) async {
      final window = FakePopoutWindow();
      return MockApp.pump(
        tester,
        size: const Size(1280, 800),
        overrides: [popoutWindowServiceProvider.overrideWithValue(window)],
        otherView: (
          FakeFlutterView(
            2,
            display: tester.view.display,
            platformDispatcher: tester.platformDispatcher,
          ),
          Builder(builder: (_) => PopoutWindow(session: session)),
        ),
      );
    }

    testWidgets('shows the member’s tile', (tester) async {
      final probe = await MockApp.pump(tester);
      final channel = _voiceChannel(probe);
      await probe.dispose(tester);
      final session = PopoutSession(
        request: PopoutRequest(
          server: _dev,
          channel: channel,
          userId: _tomas,
          name: 'Tomás Ruiz',
        ),
        opened: const PopoutOpened(2),
      );
      final app = await pumpWindow(tester, session);
      await app.read(voiceSessionProvider.notifier).join(_dev, channel);
      await _settle(tester);

      expect(_tile(_tomas), findsOneWidget);
      expect(find.text('Tomás Ruiz'), findsWidgets);
      await app.dispose(tester);
    });

    testWidgets('asks for its video at its own size', (tester) async {
      final probe = await MockApp.pump(tester);
      final channel = _voiceChannel(probe);
      await probe.dispose(tester);
      final session = PopoutSession(
        request: PopoutRequest(
          server: _dev,
          channel: channel,
          userId: _tomas,
          name: 'Tomás Ruiz',
        ),
        opened: const PopoutOpened(2),
      );
      final app = await pumpWindow(tester, session);
      await app.read(voiceSessionProvider.notifier).join(_dev, channel);
      await _settle(tester);
      app
          .read(videoFeedsProvider.notifier)
          .apply(
            VideoTrackAdded(
              _dev,
              channel,
              _tomas,
              const VideoFeed(
                trackId: 'camera-tomas',
                textureId: 11,
                width: 1280,
                height: 720,
              ),
            ),
          );
      await _settle(tester);

      final wants = app.read(videoWantsProvider);
      final want = wants.singleWhere((want) => want.trackId == 'camera-tomas');
      final tile = tester.getSize(_tile(_tomas));
      expect(want.width, tile.width.round());
      expect(want.height, tile.height.round());
      await app.dispose(tester);
    });
  });

  group("the window's own frame", () {
    // The chrome on its own, in the main view where a test can press it.
    Future<(FakePopoutWindow, PopoutSession)> chrome(
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(640, 400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final window = FakePopoutWindow();
      final session = PopoutSession(
        request: const PopoutRequest(
          server: _dev,
          channel: 1,
          userId: _tomas,
          name: 'Tomás Ruiz',
        ),
        opened: const PopoutOpened(2),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            popoutWindowServiceProvider.overrideWithValue(window),
            windowInfoProvider.overrideWithValue(
              const WindowInfo(
                buttonLayout: ButtonLayout(
                  left: [],
                  right: [
                    WindowButton.minimize,
                    WindowButton.maximize,
                    WindowButton.close,
                  ],
                ),
              ),
            ),
          ],
          child: MaterialApp(
            theme: buildTheme(
              OcColors.dark,
            ).copyWith(platform: TargetPlatform.linux),
            home: PopoutChrome(
              session: session,
              child: const SizedBox.expand(),
            ),
          ),
        ),
      );
      await tester.pump();
      return (window, session);
    }

    testWidgets('a title bar shows the title and the window buttons', (
      tester,
    ) async {
      await chrome(tester);

      expect(find.text('Tomás Ruiz'), findsOneWidget);
      expect(find.byTooltip('Minimize'), findsOneWidget);
      expect(find.byTooltip('Maximize'), findsOneWidget);
      expect(find.byTooltip('Close'), findsOneWidget);
    });

    testWidgets('the buttons act on their own window', (tester) async {
      final (window, session) = await chrome(tester);

      await tester.tap(find.byTooltip('Minimize'));
      await tester.tap(find.byTooltip('Maximize'));
      await tester.pump();

      expect(window.calls, [
        'minimize:${session.id}',
        'toggleMaximize:${session.id}',
      ]);
    });

    testWidgets('the empty bar drags the window', (tester) async {
      final (window, session) = await chrome(tester);

      final gesture = await tester.startGesture(const Offset(200, 20));
      await gesture.moveBy(const Offset(30, 0));
      await gesture.up();
      // The double-tap recogniser's wait ends.
      await tester.pump(const Duration(milliseconds: 500));

      expect(window.calls, contains('startDrag:${session.id}'));
    });

    testWidgets('a double click on the bar maximizes', (tester) async {
      final (window, session) = await chrome(tester);

      await tester.tapAt(const Offset(200, 20));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(200, 20));
      await tester.pump(const Duration(milliseconds: 500));

      expect(window.calls, contains('toggleMaximize:${session.id}'));
    });
  });
}
