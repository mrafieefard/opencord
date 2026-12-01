import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/rust/update_core.dart';
import 'package:opencord/features/desktop/installation.dart';
import 'package:opencord/features/updates/launcher_process.dart';
import 'package:opencord/features/window/native_window.dart';

import '../../support/app.dart';
import '../../support/fake_updates.dart';

void main() {
  late Directory root;
  late FakeUpdateCore core;
  late FakeLauncher launcher;

  setUp(() {
    root = Directory.systemTemp.createTempSync('updates');
    core = FakeUpdateCore();
    launcher = FakeLauncher();
  });

  tearDown(() => root.deleteSync(recursive: true));

  Future<MockApp> pump(
    WidgetTester tester, {
    Set<String> features = const {'prepare'},
    bool withIdentity = true,
    WindowInfo windowInfo = WindowInfo.none,
  }) => MockApp.pump(
    tester,
    platform: TargetPlatform.linux,
    throughStartup: true,
    withIdentity: withIdentity,
    windowInfo: windowInfo,
    overrides: [
      installationProvider.overrideWithValue(
        FakeUpdateInstallation(root: root, features: features),
      ),
      updateCoreProvider.overrideWithValue(core),
      launcherRunnerProvider.overrideWithValue(launcher.call),
    ],
  );

  testWidgets('started_is_written_when_hidden_in_the_tray', (tester) async {
    // Fails if the start is marked only once the window is focused or
    // shown: a start minimized to the tray is neither.
    final app = await pump(
      tester,
      windowInfo: const WindowInfo(status: WindowStatus(focused: false)),
    );
    expect(core.calls, [
      'markStarted 0.0.2-beta.5',
      'startUpdates beta 0.0.2-beta.5',
    ]);
    await app.dispose(tester);
  });

  testWidgets('and_on_onboarding', (tester) async {
    // Fails if the start is marked from the desktop shell, which a user
    // still on onboarding never reaches.
    final app = await pump(tester, withIdentity: false);
    expect(find.text('Create a new identity'), findsOneWidget);
    expect(core.calls, [
      'markStarted 0.0.2-beta.5',
      'startUpdates beta 0.0.2-beta.5',
    ]);
    await app.dispose(tester);
  });

  testWidgets('without_the_prepare_feature_nothing_checks', (tester) async {
    // Fails if `updateServiceProvider` ignores the launcher's features: an
    // old launcher would start a second Opencord on `--prepare`.
    final app = await pump(tester, features: const {});
    expect(core.calls, isEmpty);
    await app.dispose(tester);
  });
}
