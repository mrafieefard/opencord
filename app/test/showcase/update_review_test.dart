// The background updates' screens rendered from the app, for review.
// Skipped unless OPENCORD_UPDATE_REVIEW names a folder:
//
//   flutter test --dart-define=OPENCORD_UPDATE_REVIEW=<folder> \
//     test/showcase/update_review_test.dart
//
// Writes <scene>_<width>_<theme>.png, each the whole window at 2×.
import 'dart:async';
import 'dart:io';
import 'dart:ui' show ImageByteFormat;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/rust/update_core.dart';
import 'package:opencord/core/settings/app_settings.dart';
import 'package:opencord/features/desktop/installation.dart';
import 'package:opencord/features/settings/settings_dialog.dart';
import 'package:opencord/features/updates/launcher_process.dart';
import 'package:opencord/features/updates/update_cover.dart';
import 'package:opencord/features/updates/update_service.dart';
import 'package:opencord/features/updates/update_square.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/widgets/oc_button.dart';
import 'package:opencord/ui/widgets/oc_icon_button.dart';

import '../support/app.dart';
import '../support/fake_updates.dart';
import '../support/floating_scenes.dart';
import '../support/pump.dart';

const _out = String.fromEnvironment('OPENCORD_UPDATE_REVIEW');

const _widths = {'wide': Size(1440, 900), 'narrowest': OcSize.minWindow};

Finder _inPage(Finder finder) =>
    find.descendant(of: find.byType(SettingsDialog), matching: finder);

/// One state of the app to render, reached from a started app.
typedef _Scene =
    Future<void> Function(
      WidgetTester tester,
      MockApp app,
      FakeUpdateCore core,
      FakeLauncher launcher,
    );

Future<void> _openAbout(WidgetTester tester) async {
  await tester.tap(
    find.byWidgetPredicate(
      (widget) => widget is OcIconButton && widget.tooltip == 'User settings',
    ),
  );
  await tester.pump(const Duration(milliseconds: 300));
  // The page list scrolls in a short window.
  await tester.scrollUntilVisible(
    _inPage(find.text('About')),
    80,
    scrollable: _inPage(find.byType(Scrollable)).first,
  );
  await tester.pump(const Duration(milliseconds: 300));
  await tester.tap(_inPage(find.text('About')));
  await tester.pump(const Duration(milliseconds: 300));
  await tester.ensureVisible(
    _inPage(find.textContaining('downloads updates in the background')),
  );
  await tester.pump(const Duration(milliseconds: 300));
}

/// Frames, as the screen draws them: a spring counts from its first frame,
/// so one long pump leaves it at its start.
Future<void> _frames(WidgetTester tester, int count) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

Future<void> _tapCheck(WidgetTester tester) async {
  await tester.tap(_inPage(find.widgetWithText(OcButton, 'Check')));
  await tester.pump();
  await tester.pump();
}

final _scenes = <String, _Scene>{
  'settings-check': (tester, app, core, launcher) => _openAbout(tester),
  'settings-checking': (tester, app, core, launcher) async {
    await _openAbout(tester);
    core.checkGate = Completer();
    await _tapCheck(tester);
  },
  'settings-up-to-date': (tester, app, core, launcher) async {
    await _openAbout(tester);
    await _tapCheck(tester);
  },
  'square': (tester, app, core, launcher) async {
    app.read(updateReadyProvider.notifier).set('0.0.2-beta.6');
    await _frames(tester, 70);
  },
  'square-hover': (tester, app, core, launcher) async {
    app.read(updateReadyProvider.notifier).set('0.0.2-beta.6');
    await _frames(tester, 70);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.byKey(UpdateSquare.floatKey)));
    await _frames(tester, 40);
  },
  'settings-ready': (tester, app, core, launcher) async {
    app.read(updateReadyProvider.notifier).set('0.0.2-beta.6');
    await tester.pump();
    await _openAbout(tester);
  },
};

/// The cover alone, at the animation mockup's window size (909 × 568) at
/// 2×, covered and then with "Updated to …", for comparing with it.
void _coverScenes() {
  const window = Size(909, 568);
  for (final updated in [false, true]) {
    final shot = updated ? 'cover-updated' : 'cover-covered';
    testWidgets(shot, skip: _out.isEmpty, (tester) async {
      tester.view.physicalSize = window * 2;
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final controller = UpdateCoverController();
      addTearDown(controller.dispose);
      final boundary = GlobalKey();
      await pumpThemed(
        tester,
        RepaintBoundary(
          key: boundary,
          child: UpdateCover(controller: controller),
        ),
      );
      controller.showCovered();
      await tester.pump();
      if (updated) {
        unawaited(
          controller.uncover(
            squareHome: const Rect.fromLTWH(8, 498, 62, 62),
            updated: true,
            version: '0.0.2-beta.6',
          ),
        );
        await _frames(tester, 40);
      }
      final image = (await tester.runAsync(
        () =>
            (boundary.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary)
                .toImage(pixelRatio: 2),
      ))!;
      final png = (await tester.runAsync(
        () => image.toByteData(format: ImageByteFormat.png),
      ))!;
      File('$_out/$shot.png').writeAsBytesSync(png.buffer.asUint8List());
      image.dispose();
      await tester.pumpWidget(const SizedBox());
    });
  }
}

void main() {
  _coverScenes();
  setUpAll(() {
    if (_out.isNotEmpty) Directory(_out).createSync(recursive: true);
  });

  for (final MapEntry(key: scene, value: play) in _scenes.entries) {
    for (final MapEntry(key: tag, value: size) in _widths.entries) {
      for (final theme in [ThemePreference.dark, ThemePreference.light]) {
        final shot = '${scene}_${tag}_${theme.name}';
        testWidgets(shot, skip: _out.isEmpty, (tester) async {
          final root = Directory.systemTemp.createTempSync('updates');
          addTearDown(() => root.deleteSync(recursive: true));
          final core = FakeUpdateCore();
          final launcher = FakeLauncher();
          await withRealShadows(() async {
            final app = await MockApp.pump(
              tester,
              size: size,
              platform: TargetPlatform.linux,
              throughStartup: true,
              settings: (s) => s.copyWith(theme: theme),
              overrides: [
                installationProvider.overrideWithValue(
                  FakeUpdateInstallation(root: root),
                ),
                updateCoreProvider.overrideWithValue(core),
                launcherRunnerProvider.overrideWithValue(launcher.call),
              ],
            );
            app.read(releaseTrackProvider);
            await tester.pump(const Duration(milliseconds: 300));
            await play(tester, app, core, launcher);
            await tester.pump(const Duration(milliseconds: 600));
            await decodeImages(tester);
            await writeShot(tester, '$_out/$shot.png');
            core.checkGate?.complete();
            await tester.pump();
            await app.dispose(tester);
          });
        });
      }
    }
  }
}
