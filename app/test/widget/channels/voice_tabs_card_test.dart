import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/model/voice.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/features/tabs/voice_tabs.dart';

import '../../support/app.dart';
import '../../support/floating_scenes.dart';

const _dev = 'opencord.example:7710';

int _channel(MockApp app, String name) => app
    .read(serverProvider(_dev))
    .data!
    .channels
    .values
    .firstWhere((c) => c.name == name)
    .id;

/// The app on Opencord Dev's text channel, in General's call from tab 1,
/// with a second tab in front.
Future<(MockApp, SceneDriver)> _twoTabs(WidgetTester tester) async {
  final app = await MockApp.pump(tester, size: const Size(1280, 800));
  final scene = SceneDriver(tester);
  await playText(scene);
  await app
      .read(voiceSessionProvider.notifier)
      .join(_dev, _channel(app, 'General'));
  await tester.pump();
  app.read(voiceTabsProvider.notifier).add();
  await scene.settle(400);
  return (app, scene);
}

void main() {
  testWidgets('tapping a call held by another tab switches to that tab', (
    tester,
  ) async {
    final (app, scene) = await _twoTabs(tester);
    final joins = app.repository.cuesPlayed.length;

    await scene.pickInLeft('General');
    await scene.settle(400);

    expect(app.read(voiceTabsProvider).front, 1);
    expect(app.read(voiceCallsProvider).frontTab, 1);
    expect(app.read(voiceCallsProvider).byTab.keys, [1]);
    expect(
      app.repository.cuesPlayed.skip(joins),
      isNot(contains(VoiceCue.join)),
    );
    await app.dispose(tester);
  });

  testWidgets('the card says In another tab when the live call is elsewhere', (
    tester,
  ) async {
    final (app, scene) = await _twoTabs(tester);
    final elsewhere = find.text('In another tab').evaluate().length;

    app.read(voiceTabsProvider.notifier).activate(1);
    await scene.settle(400);

    expect(elsewhere, 1);
    expect(find.text('In another tab'), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('moving a call shows the move toast', (tester) async {
    final (app, scene) = await _twoTabs(tester);

    await scene.pickInLeft('Pairing');
    await scene.settle(400);

    expect(
      find.text(
        'Your Opencord Dev call moved to this tab. '
        'A server holds one call per person.',
      ),
      findsOneWidget,
    );
    expect(app.read(voiceCallsProvider).byTab.keys, [2]);
    await app.dispose(tester);
  });

  testWidgets('TalkKeyNeedsRelease shows the release toast', (tester) async {
    final (app, scene) = await _twoTabs(tester);

    app.repository.debugTalkKeyNeedsRelease();
    await scene.settle(400);

    expect(
      find.text('Let go and press again to talk in General.'),
      findsOneWidget,
    );
    await app.dispose(tester);
  });
}
