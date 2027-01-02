import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/model/stream.dart';
import 'package:opencord/core/model/voice.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/features/tabs/voice_tabs.dart';
import 'package:opencord/features/voice/voice_tile.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/widgets/avatar.dart';
import 'package:opencord/ui/widgets/badges.dart';

import '../../support/app.dart';
import '../../support/floating_scenes.dart';
import '../../support/pump.dart';

const _dev = 'opencord.example:7710';
const _home = 'homelab.local:7710';

int _channel(MockApp app, String server, String name) => app
    .read(serverProvider(server))
    .data!
    .channels
    .values
    .firstWhere((c) => c.name == name)
    .id;

Future<void> _tile(WidgetTester tester, VoiceTileView tile) => pumpThemed(
  tester,
  surface: const Size(400, 300),
  Center(child: SizedBox(width: 320, height: 200, child: tile)),
);

/// In General on Opencord Dev with the camera on and the screen shared,
/// from tab 1; then tab 2 joins the homelab's Garage, so General's call
/// pauses both. Tab 2 shows General's voice view.
Future<(MockApp, SceneDriver)> _pausedInGeneral(WidgetTester tester) async {
  final app = await MockApp.pump(tester, size: const Size(1280, 800));
  final scene = SceneDriver(tester);
  await playText(scene);
  final general = _channel(app, _dev, 'General');
  await app.read(voiceSessionProvider.notifier).join(_dev, general);
  await tester.pump();
  await app.read(voiceSessionProvider.notifier).toggleCamera();
  await app.repository.startScreenShare(
    const ScreenShareQuality(ScreenShareResolution.p720, 30),
  );
  await scene.settle(200);
  app.read(voiceTabsProvider.notifier).add();
  await tester.pump();
  await app
      .read(voiceSessionProvider.notifier)
      .join(_home, _channel(app, _home, 'Garage'));
  await tester.pump();
  app.read(navigationProvider.notifier).openChannel(_dev, general);
  await scene.settle(800);
  return (app, scene);
}

Finder _livePill(String text) =>
    find.descendant(of: find.byType(LivePill), matching: find.text(text));

Future<double> _avatarIn(WidgetTester tester, Size tile) async {
  await pumpThemed(
    tester,
    surface: const Size(1000, 800),
    Center(
      child: SizedBox(
        width: tile.width,
        height: tile.height,
        child: const VoiceTileView(userId: 1, name: 'Mira'),
      ),
    ),
  );
  return tester.getSize(find.byType(OcAvatar)).width;
}

void main() {
  // Fails if people in a big tile stay as small as in the smallest.
  testWidgets("a tile's picture grows with a tall tile, up to a limit", (
    tester,
  ) async {
    expect(await _avatarIn(tester, const Size(192, 120)), closeTo(72, 0.5));
    expect(await _avatarIn(tester, const Size(320, 200)), closeTo(75.24, 0.1));
    expect(await _avatarIn(tester, const Size(480, 300)), closeTo(113.24, 0.1));
    expect(await _avatarIn(tester, const Size(960, 600)), 176);
  });

  testWidgets('a paused camera tile shows Camera paused over a dimmed frame', (
    tester,
  ) async {
    await _tile(
      tester,
      const VoiceTileView(userId: 1, name: 'Mira', camera: true, paused: true),
    );

    expect(find.text('Camera paused'), findsOneWidget);
    final dim = tester.widget<ColoredBox>(
      find.descendant(
        of: find.byType(PausedVideoOverlay),
        matching: find.byType(ColoredBox),
      ),
    );
    expect(dim.color, OcColors.dark.scrim.withValues(alpha: 0.6));
  });

  testWidgets('a paused stream tile shows Screen share paused', (tester) async {
    await _tile(
      tester,
      const VoiceTileView(userId: 1, name: 'Mira', screen: true, paused: true),
    );

    expect(find.text('Screen share paused'), findsOneWidget);
    expect(find.text('PAUSED'), findsOneWidget);
    expect(find.text('LIVE'), findsNothing);
  });

  testWidgets('a paused stream not watched yet keeps its Watch prompt', (
    tester,
  ) async {
    await _tile(
      tester,
      VoiceTileView(
        userId: 1,
        name: 'Mira',
        screen: true,
        // Someone with the camera on too, as the voice view passes it.
        camera: true,
        paused: true,
        onWatch: () {},
      ),
    );

    expect(find.text('Screen share paused'), findsNothing);
    expect(find.text('Watch'), findsOneWidget);
    expect(find.text('PAUSED'), findsOneWidget);
  });

  testWidgets("a paused stream's badge reads PAUSED in the tile and the list", (
    tester,
  ) async {
    final (app, scene) = await _pausedInGeneral(tester);
    await scene.revealInLeft('PAUSED');
    await tester.pump();

    expect(find.text('Camera paused'), findsOneWidget);
    expect(find.text('Screen share paused'), findsOneWidget);
    // The channel list's badge, and the tile's.
    expect(_livePill('PAUSED'), findsOneWidget);
    expect(find.text('PAUSED'), findsNWidgets(2));
    await app.dispose(tester);
  });

  testWidgets('resuming removes the overlay', (tester) async {
    final (app, scene) = await _pausedInGeneral(tester);

    app.read(voiceTabsProvider.notifier).activate(1);
    app
        .read(navigationProvider.notifier)
        .openChannel(_dev, _channel(app, _dev, 'General'));
    await scene.settle(800);
    await scene.revealInLeft('LIVE');
    await tester.pump();

    expect(find.text('Camera paused'), findsNothing);
    expect(find.text('Screen share paused'), findsNothing);
    expect(find.text('PAUSED'), findsNothing);
    expect(_livePill('LIVE'), findsWidgets);
    await app.dispose(tester);
  });
}
