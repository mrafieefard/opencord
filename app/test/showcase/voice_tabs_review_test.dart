// Voice tabs' review scenes, rendered from the app on the mock. Skipped
// unless OPENCORD_REVIEW names a folder:
//
//   flutter test --dart-define=OPENCORD_REVIEW=<folder> \
//     --dart-define=OPENCORD_REVIEW_SCENES=card-elsewhere,paused \
//     --dart-define=OPENCORD_REVIEW_WIDTHS=wide-1280,min-940 \
//     --dart-define=OPENCORD_REVIEW_CHROMES=windows,linux-right \
//     test/showcase/voice_tabs_review_test.dart
//
// Only OPENCORD_REVIEW is needed. Writes
// <scene>_<width>_<chrome>_<theme>.png.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/app.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/settings/app_settings.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/features/shell/shell_keys.dart';
import 'package:opencord/features/tabs/voice_tabs.dart';
import 'package:opencord/features/window/native_window.dart';
import 'package:opencord/features/window/window_mode.dart';

import '../support/app.dart';
import '../support/floating_scenes.dart';

const _out = String.fromEnvironment('OPENCORD_REVIEW');
const _dev = 'opencord.example:7710';

/// A window's title row as each platform draws it.
typedef _Chrome = ({String tag, TargetPlatform platform, WindowInfo info});

const _chromes = <_Chrome>[
  (
    tag: 'windows',
    platform: TargetPlatform.windows,
    info: WindowInfo(chrome: WindowChrome.custom),
  ),
  (
    tag: 'linux-right',
    platform: TargetPlatform.linux,
    info: WindowInfo(
      chrome: WindowChrome.custom,
      buttonLayout: ButtonLayout(
        left: [],
        right: [
          WindowButton.minimize,
          WindowButton.maximize,
          WindowButton.close,
        ],
      ),
    ),
  ),
  (
    tag: 'linux-left',
    platform: TargetPlatform.linux,
    info: WindowInfo(
      chrome: WindowChrome.custom,
      buttonLayout: ButtonLayout(
        left: [
          WindowButton.close,
          WindowButton.minimize,
          WindowButton.maximize,
        ],
        right: [],
      ),
    ),
  ),
  (
    tag: 'macos',
    platform: TargetPlatform.macOS,
    info: WindowInfo(chrome: WindowChrome.custom),
  ),
];

const _widths = [('wide-1280', Size(1280, 800)), ('min-940', Size(940, 640))];

ProviderContainer _container(SceneDriver scene) =>
    ProviderScope.containerOf(scene.tester.element(find.byType(OpencordApp)));

int _channel(ProviderContainer container, String server, String name) =>
    container
        .read(serverProvider(server))
        .data!
        .channels
        .values
        .firstWhere((c) => c.name == name)
        .id;

/// #general, in General's call from tab 1 (playText joins it on the way).
Future<ProviderContainer> _inGeneral(SceneDriver scene) async {
  await playText(scene);
  return _container(scene);
}

/// The voice card in a tab without a call: tab 2, on #general.
Future<void> playCardElsewhere(SceneDriver scene) async {
  final container = await _inGeneral(scene);
  container.read(voiceTabsProvider.notifier).add();
  await scene.settle(600);
}

/// Tomás's screen share paused, as others see it: General's voice view
/// and its row in the channel list.
Future<void> playPaused(SceneDriver scene) async {
  final container = await _inGeneral(scene);
  final general = _channel(container, _dev, 'General');
  final voice = container.read(voiceProvider(_dev));
  final people = voice[general]!;
  container
      .read(voiceProvider(_dev).notifier)
      .apply(
        VoiceChanged(_dev, general, [
          for (final p in people)
            p.screensharing
                ? p.copyWith(
                    screenPaused: true,
                    camera: true,
                    cameraPaused: true,
                  )
                : p,
        ]),
      );
  container.read(navigationProvider.notifier).openChannel(_dev, general);
  await scene.settle(800);
  await scene.revealInLeft('PAUSED');
  await scene.settle(200);
}

final _scenes = <(String, Future<void> Function(SceneDriver))>[
  ('card-elsewhere', playCardElsewhere),
  ('paused', playPaused),
];

/// Task 13's film check: the title row at [_filmMoments] after `+`, at the
/// prototype's own window (1040 wide, Windows).
const _filmMoments = [0, 50, 100, 150, 300];

void main() {
  final scenes = defineList(
    const String.fromEnvironment('OPENCORD_REVIEW_SCENES'),
  );
  final widths = defineList(
    const String.fromEnvironment('OPENCORD_REVIEW_WIDTHS'),
  );
  final chromes = defineList(
    const String.fromEnvironment('OPENCORD_REVIEW_CHROMES'),
  );

  setUpAll(() async {
    if (_out.isEmpty) return;
    Directory(_out).createSync(recursive: true);
    await loadEmojiFont(const String.fromEnvironment('OPENCORD_EMOJI'));
  });

  testWidgets(
    'film',
    skip: _out.isEmpty || (scenes != null && !scenes.contains('film')),
    (tester) => withRealShadows(() async {
      final app = await MockApp.pump(
        tester,
        size: const Size(1040, 620),
        platform: TargetPlatform.windows,
        windowInfo: _chromes.first.info,
        settings: (s) => s.copyWith(theme: ThemePreference.dark),
      );
      final driver = SceneDriver(tester);
      await driver.settle(600);
      await playText(driver);
      await driver.settle(600);
      await decodeImages(tester);
      await tester.tap(find.byKey(ShellKeys.newTab));
      var at = 0;
      for (final ms in _filmMoments) {
        await tester.pump(Duration(milliseconds: ms - at));
        at = ms;
        await writeShot(
          tester,
          '$_out/film_app_${ms}ms.png',
          clip: const Rect.fromLTWH(0, 0, 1040, 40),
        );
      }
      await app.dispose(tester);
    }),
  );

  for (final (name, play) in _scenes) {
    if (scenes != null && !scenes.contains(name)) continue;
    for (final (tag, size) in _widths) {
      if (widths != null && !widths.contains(tag)) continue;
      for (final chrome in _chromes) {
        if (chromes != null && !chromes.contains(chrome.tag)) continue;
        for (final theme in [ThemePreference.dark, ThemePreference.light]) {
          final shot = '${name}_${tag}_${chrome.tag}_${theme.name}';
          testWidgets(
            shot,
            skip: _out.isEmpty,
            (tester) => withRealShadows(() async {
              final app = await MockApp.pump(
                tester,
                size: size,
                platform: chrome.platform,
                windowInfo: chrome.info,
                settings: (s) => s.copyWith(theme: theme),
              );
              final driver = SceneDriver(tester);
              try {
                await driver.settle(600);
                await play(driver);
              } on SceneUnavailable catch (missing) {
                debugPrint('skipped $shot: $missing');
                await app.dispose(tester);
                return;
              }
              await driver.settle(600);
              await decodeImages(tester);
              await writeShot(tester, '$_out/$shot.png');
              await app.dispose(tester);
            }),
          );
        }
      }
    }
  }
}
