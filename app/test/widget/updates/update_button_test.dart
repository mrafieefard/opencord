import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/features/desktop/installation.dart';
import 'package:opencord/features/updates/restart_handoff.dart';
import 'package:opencord/features/updates/update_button.dart';
import 'package:opencord/features/updates/update_service.dart';

import '../../support/app.dart';
import '../../support/fake_updates.dart';

const _version = '0.0.2-beta.6';

void main() {
  late Directory root;
  late FakeUpdateInstallation installation;
  late FakeRestartHandoff handoff;

  setUp(() => root = Directory.systemTemp.createTempSync('updates'));
  tearDown(() => root.deleteSync(recursive: true));

  Future<MockApp> pump(WidgetTester tester) {
    installation = FakeUpdateInstallation(root: root, features: const {});
    handoff = FakeRestartHandoff();
    return MockApp.pump(
      tester,
      platform: TargetPlatform.linux,
      overrides: [
        installationProvider.overrideWithValue(installation),
        restartHandoffProvider.overrideWithValue(handoff),
      ],
    );
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  Future<MockApp> pumpReady(WidgetTester tester) async {
    final app = await pump(tester);
    app.read(updateReadyProvider.notifier).set(_version);
    await settle(tester);
    return app;
  }

  double opacityOf(WidgetTester tester) {
    var opacity = 1.0;
    final button = find.byKey(UpdateButton.key_);
    for (final element
        in find
            .ancestor(of: button, matching: find.byType(AnimatedOpacity))
            .evaluate()) {
      opacity *= (element.widget as AnimatedOpacity).opacity;
    }
    return opacity;
  }

  testWidgets('no_button_without_a_waiting_update', (tester) async {
    // Fails if `UpdateButton` keeps its place in the title row with
    // nothing waiting.
    final app = await pump(tester);
    expect(find.byKey(UpdateButton.key_), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('the_button_arrives_when_ready_and_leaves_with_it', (
    tester,
  ) async {
    // Fails if the button doesn't watch `updateReadyProvider`.
    final app = await pumpReady(tester);
    expect(find.byKey(UpdateButton.key_), findsOneWidget);
    expect(opacityOf(tester), 1);

    // A track switch clears it: it goes from the title row.
    app.read(updateReadyProvider.notifier).set(null);
    await settle(tester);
    expect(find.byKey(UpdateButton.key_), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('a click activates it', (tester) async {
    // Fails if the button's tap does nothing.
    final app = await pumpReady(tester);
    await tester.tap(find.byKey(UpdateButton.key_));
    await tester.pump();
    expect(handoff.restarts, [_version]);
    await app.dispose(tester);
  });

  testWidgets('enter_activates_it', (tester) async {
    // Fails if the button's shortcuts leave out Enter or Space, or handle
    // other keys too.
    final app = await pumpReady(tester);

    // Tab walks the focus to the button.
    var focused = false;
    for (var i = 0; i < 80 && !focused; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final context = FocusManager.instance.primaryFocus?.context;
      focused =
          context != null &&
          find
              .ancestor(
                of: find.byElementPredicate((element) => element == context),
                matching: find.byKey(UpdateButton.key_),
              )
              .evaluate()
              .isNotEmpty;
    }
    expect(focused, isTrue, reason: 'Tab reaches the button');

    Future<bool> press(LogicalKeyboardKey key) async {
      handoff.restarts.clear();
      await tester.sendKeyEvent(key);
      await tester.pump();
      return handoff.restarts.isNotEmpty;
    }

    expect(await press(LogicalKeyboardKey.enter), isTrue);
    expect(await press(LogicalKeyboardKey.space), isTrue);
    expect(await press(LogicalKeyboardKey.keyA), isFalse);
    await app.dispose(tester);
  });

  testWidgets('a_restart_that_fails_says_why', (tester) async {
    // Fails if the restart lets the launcher's `ProcessException` through
    // instead of saying it in a toast.
    final app = await pump(tester);
    handoff.error = const ProcessException(
      '/nowhere/opencord',
      [],
      'No such file or directory',
    );
    app.read(updateReadyProvider.notifier).set(_version);
    await settle(tester);
    await tester.tap(find.byKey(UpdateButton.key_));
    await tester.pump();
    await tester.pump();
    expect(
      find.text("Couldn't restart: No such file or directory"),
      findsOneWidget,
    );
    await app.dispose(tester);
  });

  testWidgets('its_semantics_label', (tester) async {
    // Fails if the label differs from the design's words.
    final semantics = tester.ensureSemantics();
    final app = await pumpReady(tester);
    expect(
      find.bySemanticsLabel('Update ready. Restart to update to $_version.'),
      findsOneWidget,
    );
    await app.dispose(tester);
    semantics.dispose();
  });
}
