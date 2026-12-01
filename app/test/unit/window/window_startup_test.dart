import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/settings/app_settings.dart';
import 'package:opencord/core/settings/key_value_store.dart';
import 'package:opencord/features/window/native_window.dart';
import 'package:opencord/features/window/window_startup.dart';
import 'package:opencord/ui/theme/oc_update_colors.dart';

import '../../support/fake_window.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<FakeNativeWindow> start({
    bool hidden = false,
    bool covered = false,
  }) async {
    final window = FakeNativeWindow();
    await startWindow(
      window: window,
      store: MemoryKeyValueStore(),
      settings: AppSettings.defaults(TargetPlatform.linux),
      hidden: hidden,
      covered: covered,
    );
    return window;
  }

  test('a_covered_start_shows_on_its_first_frame_on_the_fill', () async {
    // Fails if `startWindow` doesn't pass `showOnFirstFrame` when covered,
    // or keeps the theme's background instead of the cover's fill.
    final window = await start(covered: true);
    expect(window.calls, ['configure:showOnFirstFrame']);
    expect(
      window.configuredBackground,
      UpdateColors.windowBackground.toARGB32(),
    );
    expect(window.configuredBackground, 0xFF4D55D6);
  });

  test('a_covered_start_is_never_hidden_in_the_tray', () async {
    // Fails if `startWindow` passes `hidden` through on a covered start:
    // the launcher's cover would close over no window.
    final window = await start(hidden: true, covered: true);
    expect(window.calls, ['configure:showOnFirstFrame']);
  });

  test('an_ordinary_start_is_as_before', () async {
    // Fails if `showOnFirstFrame` or the fill leak into ordinary starts.
    final window = await start(hidden: true);
    expect(window.calls, ['configure:hidden']);
    expect(
      window.configuredBackground,
      isNot(UpdateColors.windowBackground.toARGB32()),
    );
  });

  test('bounds_from_the_runner', () {
    // Fails if `WindowBounds.fromMap` accepts a map without a position (a
    // runner that can't know it) or an empty size.
    expect(
      WindowBounds.fromMap({
        'x': -1920,
        'y': 40,
        'width': 2560,
        'height': 1440,
      }),
      const WindowBounds(x: -1920, y: 40, width: 2560, height: 1440),
    );
    expect(WindowBounds.fromMap({'width': 2560, 'height': 1440}), isNull);
    expect(
      WindowBounds.fromMap({'x': 0, 'y': 0, 'width': 0, 'height': 1440}),
      isNull,
    );
    expect(WindowBounds.fromMap(null), isNull);
  });
}
