import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/settings/app_settings.dart';
import 'package:opencord/features/settings/settings_dialog.dart';
import 'package:opencord/ui/widgets/oc_icon_button.dart';
import 'package:opencord/ui/widgets/settings.dart';
import 'package:opencord_web_area/opencord_web_area.dart';

import '../../support/app.dart';
import '../../support/save_bar.dart';

const _title = 'Draw plugin pages inside Opencord (experimental)';
const _usable =
    'Menus open over a live page. Wayland sessions only. Not yet: input '
    'methods (typing Chinese or Japanese, for example) and dropping files on '
    'a page. Pages may look soft at 125% and 150% display scale, and use '
    'more memory. Applies to plugins you open from now on.';

Future<void> _pumpFor(WidgetTester tester, [int ms = 300]) async {
  for (var waited = 0; waited < ms; waited += 50) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Finder _inDialog(Finder finder) =>
    find.descendant(of: find.byType(SettingsDialog), matching: finder);

/// Opens User settings on Windows & behavior.
Future<void> _openBehavior(WidgetTester tester) async {
  await tester.tap(
    find.byWidgetPredicate(
      (widget) => widget is OcIconButton && widget.tooltip == 'User settings',
    ),
  );
  await _pumpFor(tester);
  await tester.tap(_inDialog(find.text('Windows & behavior')));
  await _pumpFor(tester);
}

final _row = find.byWidgetPredicate(
  (widget) => widget is SettingsSwitchRow && widget.title == _title,
);

SettingsSwitchRow _switch(WidgetTester tester) =>
    tester.widget<SettingsSwitchRow>(_row);

Future<void> _press(WidgetTester tester) async {
  await tester.ensureVisible(_row);
  await _pumpFor(tester);
  await tester.tap(_row);
  await _pumpFor(tester);
}

void main() {
  // Fails if the section shows where there is nothing to draw inside
  // (`BehaviorPage`'s Linux check dropped), or not on Linux.
  testWidgets('the_section_shows_on_linux_only', (tester) async {
    for (final (platform, shown) in [
      (TargetPlatform.linux, true),
      (TargetPlatform.windows, false),
      (TargetPlatform.macOS, false),
    ]) {
      final app = await MockApp.pump(tester, platform: platform);
      await _openBehavior(tester);
      expect(
        _inDialog(
          find.byWidgetPredicate(
            (widget) =>
                widget is SettingsSection && widget.title == 'Plugin pages',
          ),
        ),
        shown ? findsOneWidget : findsNothing,
        reason: platform.name,
      );
      expect(_row, shown ? findsOneWidget : findsNothing);
      await app.dispose(tester);
    }
  });

  // Fails if a usable switch says something else, can't be pressed, or
  // applies before Save (`appSettingsProvider` written directly).
  testWidgets('a_usable_engine_is_turned_on_by_save', (tester) async {
    final app = await MockApp.pump(tester, platform: TargetPlatform.linux);
    app.webAreas.insideAnswer = const WebAreaInsideStatus(available: true);
    await _openBehavior(tester);

    expect(_switch(tester).subtitle, _usable);
    expect(_switch(tester).value, isFalse);
    await _press(tester);
    expect(_switch(tester).value, isTrue);
    expect(app.read(appSettingsProvider).pluginPagesInside, isFalse);

    await saveSettings(tester);
    expect(app.read(appSettingsProvider).pluginPagesInside, isTrue);
    expect(_switch(tester).value, isTrue);
    await app.dispose(tester);
  });

  // Fails if the switch can be pressed before the answer is in (its
  // `onChanged` not null while the status is null).
  testWidgets('the_switch_waits_while_the_status_is_asked', (tester) async {
    final app = await MockApp.pump(tester, platform: TargetPlatform.linux);
    final answer = Completer<void>();
    app.webAreas
      ..insideAnswer = const WebAreaInsideStatus(available: true)
      ..onInsideStatus = () => answer.future;
    await _openBehavior(tester);

    expect(_switch(tester).subtitle, 'Checking…');
    expect(_switch(tester).onChanged, isNull);

    answer.complete();
    await _pumpFor(tester);
    expect(_switch(tester).subtitle, _usable);
    expect(_switch(tester).onChanged, isNotNull);
    await app.dispose(tester);
  });

  // Fails if the reason isn't shown, or an unusable engine can be turned on
  // (`onChanged` given whatever the status says).
  testWidgets('an_unusable_engine_says_why_and_cant_be_turned_on', (
    tester,
  ) async {
    final app = await MockApp.pump(tester, platform: TargetPlatform.linux);
    app.webAreas.insideAnswer = const WebAreaInsideStatus(
      available: false,
      reason: "X11 sessions aren't supported yet.",
    );
    await _openBehavior(tester);

    expect(
      _switch(tester).subtitle,
      "Not available here: X11 sessions aren't supported yet.",
    );
    expect(_switch(tester).value, isFalse);
    expect(_switch(tester).onChanged, isNull);
    await _press(tester);
    expect(_switch(tester).value, isFalse);
    expect(saveBarButton('Save changes'), findsNothing);
    await app.dispose(tester);
  });

  // Fails if pages that float after their helper failed aren't mentioned (an
  // available status' reason ignored), if the row keeps saying it when it is
  // opened again and it no longer holds (the status not asked anew), if the
  // switch can't be pressed meanwhile, if it is still said once the switch is
  // saved off (the setting ignored), or if an unsaved press changes it (the
  // draft's value used).
  testWidgets('pages_that_float_for_now_say_why', (tester) async {
    final app = await MockApp.pump(
      tester,
      platform: TargetPlatform.linux,
      settings: (s) => s.copyWith(pluginPagesInside: true),
    );
    app.webAreas.insideAnswer = const WebAreaInsideStatus(available: true);
    await _openBehavior(tester);
    expect(_switch(tester).subtitle, _usable);

    Future<void> reopen() async {
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _pumpFor(tester);
      expect(find.byType(SettingsDialog), findsNothing);
      await _openBehavior(tester);
    }

    app.webAreas.insideAnswer = const WebAreaInsideStatus(
      available: true,
      reason: 'the page helper failed.',
    );
    await reopen();
    const floating =
        'Some plugin pages float for now: the page helper failed. '
        'Restart Opencord to try again.';
    expect(_switch(tester).subtitle, floating);
    expect(_switch(tester).value, isTrue);
    expect(_switch(tester).onChanged, isNotNull);

    // Off: every page floats by choice. Only a saved press counts.
    await _press(tester);
    expect(_switch(tester).value, isFalse);
    expect(_switch(tester).subtitle, floating);
    await saveSettings(tester);
    expect(_switch(tester).subtitle, _usable);
    await reopen();
    expect(_switch(tester).subtitle, _usable);
    await _press(tester);
    expect(_switch(tester).value, isTrue);
    expect(_switch(tester).subtitle, _usable);
    await saveSettings(tester);
    expect(_switch(tester).subtitle, floating);

    app.webAreas.insideAnswer = const WebAreaInsideStatus(available: true);
    await reopen();
    expect(_switch(tester).subtitle, _usable);
    await app.dispose(tester);
  });

  // Fails if an answer without a reason prints "null"
  // (`status.reason ?? …` dropped).
  testWidgets('an_answer_without_a_reason_still_says_why', (tester) async {
    final app = await MockApp.pump(tester, platform: TargetPlatform.linux);
    await _openBehavior(tester);

    expect(
      _switch(tester).subtitle,
      "Not available here: this build of Opencord doesn't include it.",
    );
    await app.dispose(tester);
  });

  // Fails if a saved switch is stuck on where the engine is unusable
  // (`onChanged` only while available), or if turning it off disables it
  // before Save (the saved value no longer counted).
  testWidgets('it_can_still_be_turned_off_when_unusable', (tester) async {
    final app = await MockApp.pump(
      tester,
      platform: TargetPlatform.linux,
      settings: (s) => s.copyWith(pluginPagesInside: true),
    );
    app.webAreas.insideAnswer = const WebAreaInsideStatus(
      available: false,
      reason: "WebKitGTK isn't installed.",
    );
    await _openBehavior(tester);
    expect(_switch(tester).value, isTrue);
    expect(
      _switch(tester).subtitle,
      "Not available here: WebKitGTK isn't installed.",
    );

    await _press(tester);
    expect(_switch(tester).value, isFalse);
    expect(_switch(tester).onChanged, isNotNull);

    await saveSettings(tester);
    expect(app.read(appSettingsProvider).pluginPagesInside, isFalse);
    expect(_row, findsOneWidget);
    expect(_switch(tester).onChanged, isNull);
    await app.dispose(tester);
  });
}
