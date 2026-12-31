import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/rust/update_core.dart';
import 'package:opencord/features/desktop/installation.dart';
import 'package:opencord/features/settings/settings_dialog.dart';
import 'package:opencord/features/updates/launcher_process.dart';
import 'package:opencord/features/updates/update_service.dart';
import 'package:opencord/ui/widgets/oc_button.dart';
import 'package:opencord/ui/widgets/oc_icon_button.dart';

import '../../support/app.dart';
import '../../support/fake_updates.dart';

const _json = '/install/downloads/opencord-linux-x64.tar.gz.json';

Future<void> _pumpFor(WidgetTester tester, Duration total) async {
  const step = Duration(milliseconds: 50);
  for (var waited = Duration.zero; waited < total; waited += step) {
    await tester.pump(step);
  }
}

Finder _inPage(Finder finder) =>
    find.descendant(of: find.byType(SettingsDialog), matching: finder);

Future<void> _openGeneral(WidgetTester tester) async {
  await tester.tap(
    find.byWidgetPredicate(
      (widget) => widget is OcIconButton && widget.tooltip == 'User settings',
    ),
  );
  await _pumpFor(tester, const Duration(milliseconds: 200));
  await tester.tap(_inPage(find.text('General')));
  await _pumpFor(tester, const Duration(milliseconds: 200));
}

void main() {
  late Directory root;
  late FakeUpdateCore core;
  late FakeLauncher launcher;
  late FakeUpdateInstallation installation;

  setUp(() {
    root = Directory.systemTemp.createTempSync('updates');
    core = FakeUpdateCore();
    launcher = FakeLauncher();
  });

  tearDown(() => root.deleteSync(recursive: true));

  Future<MockApp> pump(
    WidgetTester tester, {
    Set<String> features = const {'prepare'},
  }) async {
    installation = FakeUpdateInstallation(root: root, features: features);
    final app = await MockApp.pump(
      tester,
      platform: TargetPlatform.linux,
      throughStartup: true,
      overrides: [
        installationProvider.overrideWithValue(installation),
        updateCoreProvider.overrideWithValue(core),
        launcherRunnerProvider.overrideWithValue(launcher.call),
      ],
    );
    app.read(releaseTrackProvider);
    await tester.pump();
    await _openGeneral(tester);
    return app;
  }

  Finder button(String label) => _inPage(find.widgetWithText(OcButton, label));

  testWidgets('settings_shows_the_new_description', (tester) async {
    // Fails if `UpdatesSection` keeps the old footer with a launcher that
    // can prepare.
    final app = await pump(tester);
    expect(
      _inPage(
        find.text(
          'Opencord downloads updates in the background and offers them '
          'under the server list. Switching tracks restarts it on that '
          "track's newest build.",
        ),
      ),
      findsOneWidget,
    );
    await app.dispose(tester);
  });

  testWidgets('an old launcher keeps the restart row and the old words', (
    tester,
  ) async {
    // Fails if `UpdatesSection` shows the background row without the
    // `prepare` feature: the core never started checking.
    final app = await pump(tester, features: const {});
    expect(_inPage(find.text('Check for updates now')), findsOneWidget);
    expect(_inPage(find.text('Restarts Opencord')), findsOneWidget);
    expect(
      _inPage(find.textContaining('checks for updates each time it starts')),
      findsOneWidget,
    );
    expect(button('Check'), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('the_settings_row_checks_then_says_up_to_date', (tester) async {
    // Fails if `_check` doesn't call `checkNow`, never shows "Checking…",
    // or says up to date while an update waits.
    final app = await pump(tester);
    expect(_inPage(find.text('Check for updates')), findsOneWidget);
    expect(_inPage(find.text('Looks for a newer build now')), findsOneWidget);

    core.checkGate = Completer();
    await tester.ensureVisible(button('Check'));
    await tester.tap(button('Check'));
    await tester.pump();
    expect(core.calls.last, 'checkNow');
    expect(_inPage(find.text('Checking…')), findsOneWidget);

    core.checkGate!.complete();
    await tester.pump();
    expect(_inPage(find.text('Opencord is up to date')), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('and_offers_restart_when_one_waits', (tester) async {
    // Fails if the row doesn't watch `updateReadyProvider`, says up to
    // date while the prepare of what the check found runs, or Restart
    // doesn't restart.
    final app = await pump(tester);
    core.onCheck = const [
      UpdateDownloaded(version: '0.0.2-beta.6', downloadJson: _json),
    ];
    await tester.ensureVisible(button('Check'));
    await tester.tap(button('Check'));
    await tester.pump();
    await tester.pump();
    expect(launcher.running, isTrue);
    expect(_inPage(find.text('Checking…')), findsOneWidget);

    launcher.finish(0);
    await tester.pump();
    await tester.pump();
    expect(_inPage(find.text('Update ready')), findsOneWidget);
    expect(_inPage(find.text('Restart to update to 0.0.2-beta.6')), findsOne);
    expect(_inPage(find.text('Opencord is up to date')), findsNothing);

    await tester.tap(button('Restart'));
    await tester.pump();
    expect(installation.restarted, isTrue);
    await app.dispose(tester);
  });

  testWidgets('a_settings_restart_that_fails_says_why', (tester) async {
    // Fails if the Update ready row's Restart calls `installation.restart`
    // without `restartForUpdate`: the launcher's `ProcessException` would
    // go unhandled.
    final app = await pump(tester);
    installation.restartError = const ProcessException(
      '/nowhere/opencord',
      [],
      'No such file or directory',
    );
    app.read(updateReadyProvider.notifier).set('0.0.2-beta.6');
    await tester.pump();
    await tester.ensureVisible(button('Restart'));
    await tester.tap(button('Restart'));
    await tester.pump();
    await tester.pump();
    expect(
      find.text("Couldn't restart: No such file or directory"),
      findsOneWidget,
    );
    expect(installation.restarted, isFalse);
    await app.dispose(tester);
  });

  testWidgets("a check whose prepare fails doesn't say up to date", (
    tester,
  ) async {
    // Fails if `_check` says up to date whenever nothing waits afterwards:
    // the check found a newer build, the launcher just couldn't prepare it.
    final app = await pump(tester);
    core.onCheck = const [
      UpdateDownloaded(version: '0.0.2-beta.6', downloadJson: _json),
    ];
    await tester.ensureVisible(button('Check'));
    await tester.tap(button('Check'));
    await tester.pump();
    await tester.pump();
    launcher.finish(1);
    // The failed prepare reads its `.error` file from disk, outside the
    // test's clock: wait for the row to leave "Checking…", for up to 5 s.
    for (var i = 0; i < 250; i++) {
      if (_inPage(find.text('Checking…')).evaluate().isEmpty) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(launcher.running, isFalse);
    expect(_inPage(find.text('Checking…')), findsNothing);
    expect(_inPage(find.text('Opencord is up to date')), findsNothing);
    expect(_inPage(find.text('Looks for a newer build now')), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('a check that fails says why', (tester) async {
    // Fails if `_check` swallows the core's error or says up to date.
    final app = await pump(tester);
    core.checkError = const RepoException(
      RepoErrorKind.other,
      'the track has no release',
    );
    await tester.ensureVisible(button('Check'));
    await tester.tap(button('Check'));
    await tester.pump();
    await tester.pump();
    expect(
      find.text("Couldn't check for updates: the track has no release"),
      findsOneWidget,
    );
    expect(_inPage(find.text('Opencord is up to date')), findsNothing);
    expect(_inPage(find.text('Looks for a newer build now')), findsOneWidget);
    await _pumpFor(tester, const Duration(seconds: 5));
    await app.dispose(tester);
  });
}
