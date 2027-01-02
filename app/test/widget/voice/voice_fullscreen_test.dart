import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/features/chat/chat_header.dart';
import 'package:opencord/features/shell/pane_button.dart';
import 'package:opencord/features/shell/shell_keys.dart';
import 'package:opencord/features/shell/side_slot.dart';
import 'package:opencord/features/voice/voice_fullscreen.dart';
import 'package:opencord/features/voice/voice_tile.dart';
import 'package:opencord/features/window/app_title_bar.dart';

import '../../support/app.dart';
import '../../support/floating_scenes.dart';

Future<void> _settle(WidgetTester tester) async {
  for (var waited = 0; waited < 700; waited += 50) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  // Road: the button → voiceFullscreenProvider → the shell keeps only the
  // voice view in sight (no title bar, rail, header) and it takes their room;
  // Escape or the same button brings them back.
  testWidgets('the fullscreen button gives the voice view the whole window', (
    tester,
  ) async {
    final app = await MockApp.pump(tester, size: const Size(1440, 900));
    await openVoicePage(SceneDriver(tester));
    await _settle(tester);
    expect(find.byType(AppTitleBar), findsOneWidget);
    expect(find.byKey(ShellKeys.rail), findsOneWidget);
    expect(find.byType(ChatHeader), findsOneWidget);
    expect(find.byType(PaneButton), findsOneWidget);
    final before = tester.getRect(find.byKey(ShellKeys.main));

    // Reaching the button brings the dock's controls back.
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: const Offset(700, 400));
    await mouse.moveTo(tester.getCenter(find.byType(VoiceFullscreenButton)));
    await _settle(tester);
    expect(find.byTooltip('Fullscreen'), findsOneWidget);
    await tester.tap(find.byTooltip('Fullscreen'));
    await _settle(tester);

    expect(app.read(voiceFullscreenProvider), isTrue);
    expect(find.byType(AppTitleBar), findsNothing);
    expect(find.byKey(ShellKeys.rail), findsNothing);
    expect(find.byType(ChatHeader), findsNothing);
    // No pane button, and no notch left in the page's corner for it.
    expect(find.byType(PaneButton), findsNothing);
    expect(
      ShellMetrics.maybeOf(
        tester.element(find.byKey(ShellKeys.main)),
      )!.notch.value,
      0,
    );
    expect(find.byType(VoiceTileView), findsWidgets);
    final during = tester.getRect(find.byKey(ShellKeys.main));
    expect(during.width, greaterThan(before.width));
    expect(during.height, greaterThan(before.height));
    expect(during.left, lessThan(before.left));
    expect(find.byTooltip('Exit fullscreen'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
    expect(app.read(voiceFullscreenProvider), isFalse);
    expect(find.byType(AppTitleBar), findsOneWidget);
    expect(find.byKey(ShellKeys.rail), findsOneWidget);
    expect(find.byType(ChatHeader), findsOneWidget);
    expect(tester.getRect(find.byKey(ShellKeys.main)), before);
    await app.dispose(tester);
  });

  // Road: fullscreen → VoiceDockActivityScope(edgeOnly) → the dock shows only
  // for the pointer on the window's bottom edge; the people fill the stage
  // down to the page's bottom, and a focused person's others come with it.
  testWidgets('fullscreen the people run under the controls, which come at '
      'the bottom edge', (tester) async {
    final app = await MockApp.pump(tester, size: const Size(1440, 900));
    await openVoicePage(SceneDriver(tester));
    await _settle(tester);
    final before = tester.getRect(find.byKey(ShellKeys.tiles));

    app.container.read(voiceFullscreenProvider.notifier).enter();
    await _settle(tester);
    final grid = tester.getRect(find.byKey(ShellKeys.tiles));
    // Bigger: the dock's strip is no longer kept free.
    expect(grid.height, greaterThan(before.height));

    bool dockIgnored() => tester
        .widget<IgnorePointer>(
          find
              .ancestor(
                of: find.byKey(ShellKeys.dock),
                matching: find.byType(IgnorePointer),
              )
              .first,
        )
        .ignoring;
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: grid.center);
    await mouse.moveTo(grid.center + const Offset(5, 5));
    await _settle(tester);
    expect(dockIgnored(), isTrue);
    // Where the hidden fullscreen button lies brings nothing back: the edge
    // is the one trigger.
    await mouse.moveTo(tester.getCenter(find.byType(VoiceFullscreenButton)));
    await _settle(tester);
    expect(dockIgnored(), isTrue);
    await mouse.moveTo(Offset(grid.center.dx, 900 - 3));
    await tester.pump(const Duration(milliseconds: 400));
    expect(dockIgnored(), isFalse);

    // A person large: the others are in the row that comes with the dock.
    await mouse.moveTo(grid.center);
    await _settle(tester);
    expect(dockIgnored(), isTrue);
    final person = find.byType(VoiceTileView).first;
    await tester.tapAt(tester.getRect(person).center);
    await _settle(tester);
    expect(find.byKey(const ValueKey('strip')), findsOneWidget);
    expect(find.byKey(const ValueKey('strip-toggle')), findsNothing);
    expect(dockIgnored(), isTrue);
    // Nor does the hidden people row.
    await mouse.moveTo(tester.getCenter(find.byKey(const ValueKey('strip'))));
    await _settle(tester);
    expect(dockIgnored(), isTrue);
    await mouse.moveTo(Offset(grid.center.dx, 900 - 3));
    await tester.pump(const Duration(milliseconds: 400));
    expect(dockIgnored(), isFalse);
    await app.dispose(tester);
  });
}
