import 'dart:io';
import 'dart:math';
import 'dart:ui' show FlutterView;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/app.dart';
import 'package:opencord/app_start.dart';
import 'package:opencord/core/mock/mock_repository.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/settings/app_settings.dart';
import 'package:opencord/core/settings/key_value_store.dart';
import 'package:opencord/core/settings/local_prefs.dart';
import 'package:opencord/features/window/native_window.dart';
import 'package:opencord/features/window/window_providers.dart';
import 'package:opencord/features/links/app_links.dart';
import 'package:opencord/features/desktop/cisco_openh264.dart';
import 'package:opencord/features/desktop/hotkey_binding.dart';
import 'package:opencord/features/desktop/tray_binding.dart';
import 'package:opencord/features/desktop/notification_binding.dart';
import 'package:opencord/features/desktop/login_item.dart';
import 'package:opencord_web_area/opencord_web_area.dart';

/// The whole app on the mock repository, in a widget test.
class MockApp {
  MockApp._(
    this.container,
    this.repository,
    this.store,
    this.webAreas,
    this.uploadsDir,
  );

  final ProviderContainer container;
  final MockRepository repository;
  final KeyValueStore store;

  /// The plugin pages' web views, played by a fake.
  final FakeWebAreaPlatform webAreas;

  /// Where plugin page uploads wait: a temporary folder per test.
  final Directory uploadsDir;

  /// Wraps the whole app, for pixel checks.
  static final boundaryKey = GlobalKey();

  static Future<MockApp> pump(
    WidgetTester tester, {
    Size size = const Size(1440, 900),
    double textScale = 1,
    KeyValueStore? store,
    AppSettings Function(AppSettings settings)? settings,
    NativeWindow? window,
    WindowInfo windowInfo = WindowInfo.none,
    TargetPlatform? platform,
    Set<String> mutedServers = const {},
    List<Override> overrides = const [],
    // What the app's file picker gives plugin pages; nothing by default.
    Future<List<String>> Function({
      required bool multiple,
      required List<String> accept,
    })?
    pickFiles,
    List<String> links = const [],
    bool withIdentity = true,
    RepoCapabilities capabilities = RepoCapabilities.everything,
    RepoException? identityUnavailable,
    // Why the camera's background can't be set, from the start.
    RepoException? cameraBackgroundError,
    // Another window of the app's, as the media viewer's, beside its main
    // one.
    (FlutterView, Widget)? otherView,
    // Built by `startupWidget`, as `main` builds it, so what happens once
    // the app has started (the update service) runs too.
    bool throughStartup = false,
  }) async {
    debugDefaultTargetPlatformOverride = platform;
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final repository = MockRepository(
      random: Random(1),
      simulateLife: false,
      withIdentity: withIdentity,
      capabilities: capabilities,
      identityUnavailable: identityUnavailable,
    )..cameraBackgroundError = cameraBackgroundError;
    final keyValues = store ?? MemoryKeyValueStore();
    final webAreas = FakeWebAreaPlatform();
    final uploadsDir = Directory.systemTemp.createTempSync('plugin-uploads-');
    addTearDown(() => uploadsDir.deleteSync(recursive: true));
    final container = ProviderContainer(
      overrides: [
        webAppsEnvironmentProvider.overrideWithValue(
          WebAppsEnvironment(
            platform: webAreas,
            uploadsDir: uploadsDir.path,
            pickFiles:
                pickFiles ??
                ({required multiple, required accept}) async => const [],
          ),
        ),
        keyValueStoreProvider.overrideWithValue(keyValues),
        repositoryProvider.overrideWithValue(repository),
        nativeWindowProvider.overrideWithValue(
          window ?? const NullNativeWindow(),
        ),
        windowInfoProvider.overrideWithValue(windowInfo),
        defaultMutedServersProvider.overrideWithValue(mutedServers),
        ...overrides,
      ],
    );
    if (settings != null) {
      container.read(appSettingsProvider.notifier).update(settings);
    }
    container.read(eventPumpProvider);
    // Listened, not read: a provider nobody listens to is paused, and the
    // tray would stop following the app.
    container.listen(trayBindingProvider, (_, _) {});
    container.read(hotkeyBindingProvider);
    container.read(notificationBindingProvider);
    container.read(loginItemBindingProvider);
    container.read(ciscoOpenH264BindingProvider);
    for (final link in links) {
      container.read(appLinkInboxProvider.notifier).add(link);
    }
    repository.start();
    repository.updatePresence(container.read(selfPresenceProvider));
    final app = RepaintBoundary(
      key: boundaryKey,
      child: throughStartup
          ? await startupWidget(
              () async => container,
              window: () => window ?? const NullNativeWindow(),
            )
          : UncontrolledProviderScope(
              container: container,
              child: const OpencordApp(),
            ),
    );
    if (otherView case (final view, final child)?) {
      await tester.pumpWidget(
        wrapWithView: false,
        ViewCollection(
          views: [
            View(view: tester.view, child: app),
            View(
              view: view,
              child: UncontrolledProviderScope(
                container: container,
                child: child,
              ),
            ),
          ],
        ),
      );
    } else {
      await tester.pumpWidget(app);
    }
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    return MockApp._(container, repository, keyValues, webAreas, uploadsDir);
  }

  T read<T>(ProviderListenable<T> provider) => container.read(provider);

  /// Unmounts the app and stops the mock, so no timers are left behind.
  Future<void> dispose(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    repository.dispose();
    container.dispose();
    debugDefaultTargetPlatformOverride = null;
  }
}
