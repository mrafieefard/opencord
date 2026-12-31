import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/features/tabs/voice_tabs.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/widgets/oc_menu.dart';
import 'package:opencord_blocks/opencord_blocks.dart';

import '../../support/app.dart';
import '../../support/floating_scenes.dart';

Finder _tab(int id) => find.byKey(ValueKey('tab-$id'));

/// Two tabs: tab 1 in General's call (playText joins it), tab 2 in front
/// without one.
Future<MockApp> _twoTabs(WidgetTester tester) async {
  final app = await MockApp.pump(tester, size: const Size(1280, 800));
  await playText(SceneDriver(tester));
  app.read(voiceTabsProvider.notifier).add();
  await tester.pumpAndSettle();
  return app;
}

Future<void> _rightClick(WidgetTester tester, int tab) async {
  await tester.tap(_tab(tab), buttons: kSecondaryButton);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('right-click on a call tab shows Hear and Close', (tester) async {
    final app = await _twoTabs(tester);

    await _rightClick(tester, 1);

    expect(find.text('Hear in background'), findsOneWidget);
    expect(find.text('Close tab'), findsOneWidget);
    expect(find.byIcon(OcIcons.headphones), findsWidgets);
    await app.dispose(tester);
  });

  testWidgets('a tab without a call shows only Close', (tester) async {
    final app = await _twoTabs(tester);

    await _rightClick(tester, 2);

    expect(find.text('Hear in background'), findsNothing);
    expect(find.text('Close tab'), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('Hear flips in place and keeps the menu open', (tester) async {
    final app = await _twoTabs(tester);
    await _rightClick(tester, 1);

    await tester.tap(find.text('Hear in background'));
    await tester.pumpAndSettle();

    expect(app.read(voiceCallsProvider).byTab[1]?.hear, isTrue);
    expect(find.byType(OcMenuPanel), findsOneWidget);
    final box = find.descendant(
      of: find.byType(OcMenuToggle),
      matching: find.byType(TickBox),
    );
    expect(tester.widget<TickBox>(box).value, isTrue);
    await app.dispose(tester);
  });

  testWidgets('Close tab closes it', (tester) async {
    final app = await _twoTabs(tester);
    await _rightClick(tester, 1);

    await tester.tap(find.text('Close tab'));
    await tester.pumpAndSettle();

    expect(app.read(voiceTabsProvider).tabs.map((t) => t.id), [2]);
    expect(app.read(voiceCallsProvider).byTab, isEmpty);
    await app.dispose(tester);
  });

  testWidgets('Shift+F10 opens the menu under the focused tab', (tester) async {
    final app = await _twoTabs(tester);
    final tab = tester.getRect(_tab(1));
    Focus.of(
      tester.element(
        find.descendant(of: _tab(1), matching: find.byType(MouseRegion)).first,
      ),
    ).requestFocus();
    await tester.pump();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.f10);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();

    final menu = tester.getRect(find.byType(OcMenuPanel));
    expect(find.text('Hear in background'), findsOneWidget);
    expect(menu.top, greaterThanOrEqualTo(tab.bottom));
    expect(menu.left, moreOrLessEquals(tab.left, epsilon: 12));
    await app.dispose(tester);
  });
}
