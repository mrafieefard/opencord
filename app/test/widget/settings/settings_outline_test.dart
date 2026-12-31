// The headings of a settings page, listed under it in the navigation: a tap
// scrolls to one, and the one at the top of the page is marked.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/features/settings/settings_dialog.dart';
import 'package:opencord/ui/widgets/hoverable.dart';
import 'package:opencord/ui/widgets/oc_icon_button.dart';

import '../../support/app.dart';

Future<void> _pumpFor(WidgetTester tester, Duration total) async {
  const step = Duration(milliseconds: 50);
  for (var waited = Duration.zero; waited < total; waited += step) {
    await tester.pump(step);
  }
}

Future<void> _openSettings(WidgetTester tester, String page) async {
  await tester.tap(
    find.byWidgetPredicate(
      (widget) => widget is OcIconButton && widget.tooltip == 'User settings',
    ),
  );
  await _pumpFor(tester, const Duration(milliseconds: 200));
  await _goTo(tester, page);
}

Future<void> _goTo(WidgetTester tester, String page) async {
  await tester.tap(
    find.descendant(of: find.byType(SettingsDialog), matching: find.text(page)),
  );
  await _pumpFor(tester, const Duration(milliseconds: 400));
}

Finder _heading(String title) => find.byKey(ValueKey('outline-$title'));

bool _active(WidgetTester tester, String title) => tester
    .widget<Hoverable>(
      find.descendant(of: _heading(title), matching: find.byType(Hoverable)),
    )
    .selected!;

ScrollPosition _page(WidgetTester tester) => tester
    .state<ScrollableState>(
      find.descendant(
        of: find.byType(SingleChildScrollView),
        matching: find.byType(Scrollable),
      ),
    )
    .position;

void main() {
  testWidgets('a page lists its headings under it, in the order they stand', (
    tester,
  ) async {
    final app = await MockApp.pump(
      tester,
      size: const Size(1280, 800),
      platform: TargetPlatform.linux,
    );
    await _openSettings(tester, 'Voice & Video');

    final titles = ['Microphone', 'Speakers', 'Camera', 'Sounds'];
    for (final title in titles) {
      expect(_heading(title), findsOneWidget, reason: title);
    }
    final tops = [for (final t in titles) tester.getTopLeft(_heading(t)).dy];
    expect(tops, [...tops]..sort());
    // The first is the one being read at the top.
    expect(_active(tester, 'Microphone'), isTrue);
    expect(_active(tester, 'Sounds'), isFalse);

    // Another page lists its own, and the first page's go.
    await _goTo(tester, 'My profile');
    expect(_heading('Microphone'), findsNothing);
    expect(_heading('Profile'), findsOneWidget);
    expect(_heading('Presence'), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('a page with one heading lists nothing', (tester) async {
    final app = await MockApp.pump(
      tester,
      size: const Size(1280, 800),
      platform: TargetPlatform.linux,
    );
    await _openSettings(tester, 'Notifications');

    expect(find.byKey(const ValueKey('outline-Notifications')), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('a tap on a heading scrolls the page to it', (tester) async {
    final app = await MockApp.pump(
      tester,
      size: const Size(1280, 800),
      platform: TargetPlatform.linux,
    );
    await _openSettings(tester, 'Voice & Video');
    expect(_page(tester).pixels, 0);

    await tester.tap(_heading('Camera'));
    await _pumpFor(tester, const Duration(milliseconds: 600));

    expect(_page(tester).pixels, greaterThan(0));
    expect(_active(tester, 'Camera'), isTrue);
    expect(_active(tester, 'Microphone'), isFalse);

    await tester.tap(_heading('Microphone'));
    await _pumpFor(tester, const Duration(milliseconds: 600));
    expect(_page(tester).pixels, 0);
    expect(_active(tester, 'Microphone'), isTrue);
    await app.dispose(tester);
  });

  testWidgets('scrolling the page moves the mark', (tester) async {
    final app = await MockApp.pump(
      tester,
      size: const Size(1280, 800),
      platform: TargetPlatform.linux,
    );
    await _openSettings(tester, 'Voice & Video');

    _page(tester).jumpTo(_page(tester).maxScrollExtent);
    await _pumpFor(tester, const Duration(milliseconds: 100));
    // The last is marked at the end, though it can't reach the top.
    expect(_active(tester, 'Sounds'), isTrue);

    _page(tester).jumpTo(0);
    await _pumpFor(tester, const Duration(milliseconds: 100));
    expect(_active(tester, 'Microphone'), isTrue);
    expect(_active(tester, 'Sounds'), isFalse);
    await app.dispose(tester);
  });
}
