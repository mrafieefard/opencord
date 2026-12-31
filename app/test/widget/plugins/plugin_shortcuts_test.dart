import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/features/switcher/quick_switcher.dart';
import 'package:opencord_web_area/opencord_web_area.dart';

import '../../support/activities.dart';
import '../../support/app.dart';

Future<void> _pumpFor(WidgetTester tester, [int ms = 600]) async {
  for (var waited = 0; waited < ms; waited += 50) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// The tickets page open and loaded, on [platform].
Future<({MockApp app, FakeWebArea page})> _open(
  WidgetTester tester,
  TargetPlatform platform,
) async {
  final app = await MockApp.pump(
    tester,
    size: const Size(1440, 900),
    platform: platform,
  );
  final tickets = app.repository
      .mockServer(activityServer)
      .channels
      .values
      .firstWhere((channel) => channel.name == 'tickets')
      .id;
  app.read(navigationProvider.notifier).openChannel(activityServer, tickets);
  await _pumpFor(tester);
  loadPages(app);
  await _pumpFor(tester);
  return (app: app, page: app.webAreas.areas.values.single);
}

int _indexOf(
  FakeWebArea page,
  LogicalKeyboardKey key, {
  bool control = false,
  bool meta = false,
}) => page.shortcuts.indexWhere(
  (shortcut) =>
      shortcut.trigger == key &&
      shortcut.control == control &&
      shortcut.meta == meta &&
      !shortcut.alt &&
      !shortcut.shift,
);

void main() {
  // Fails if the app's shortcuts aren't handed to the native view: it has
  // the keyboard, so Flutter never hears them.
  testWidgets('shortcuts_are_sent_to_the_native_view', (tester) async {
    final (:app, :page) = await _open(tester, TargetPlatform.linux);

    expect(page.shortcuts, isNotEmpty);
    expect(_indexOf(page, LogicalKeyboardKey.keyK, control: true), isNot(-1));
    expect(
      page.shortcuts.any(
        (shortcut) =>
            shortcut.trigger == LogicalKeyboardKey.arrowDown &&
            shortcut.alt &&
            !shortcut.control,
      ),
      isTrue,
    );
    await app.dispose(tester);

    // ⌘ for the same on macOS.
    final mac = await _open(tester, TargetPlatform.macOS);
    expect(_indexOf(mac.page, LogicalKeyboardKey.keyK, meta: true), isNot(-1));
    expect(_indexOf(mac.page, LogicalKeyboardKey.keyK, control: true), -1);
    await mac.app.dispose(tester);
  });

  // Fails if a shortcut the native view reports doesn't run the intent the
  // app binds to it.
  testWidgets('a_pressed_shortcut_runs_its_intent', (tester) async {
    final (:app, :page) = await _open(tester, TargetPlatform.linux);
    expect(find.byType(QuickSwitcher), findsNothing);

    app.webAreas.pressShortcut(
      page.area,
      _indexOf(page, LogicalKeyboardKey.keyK, control: true),
    );
    await _pumpFor(tester);
    expect(find.byType(QuickSwitcher), findsOneWidget);
    await app.dispose(tester);
  });

  // Fails if a text-editing key is taken from the page (copy, paste and
  // the rest must reach its inputs), or a bare key is (a page needs
  // Escape for its own modals).
  testWidgets('editing_keys_are_not_sent', (tester) async {
    for (final platform in [TargetPlatform.linux, TargetPlatform.macOS]) {
      final (:app, :page) = await _open(tester, platform);
      for (final key in [
        LogicalKeyboardKey.keyC,
        LogicalKeyboardKey.keyV,
        LogicalKeyboardKey.keyX,
        LogicalKeyboardKey.keyA,
        LogicalKeyboardKey.keyZ,
        LogicalKeyboardKey.keyY,
      ]) {
        expect(
          page.shortcuts.where(
            (shortcut) =>
                shortcut.trigger == key &&
                (shortcut.control || shortcut.meta) &&
                !shortcut.alt,
          ),
          isEmpty,
          reason: '$key on $platform',
        );
      }
      expect(
        page.shortcuts.where(
          (shortcut) =>
              !shortcut.control &&
              !shortcut.meta &&
              !shortcut.alt &&
              !shortcut.shift,
        ),
        isEmpty,
        reason: 'bare keys on $platform',
      );
      await app.dispose(tester);
    }
  });
}
