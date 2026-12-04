import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/features/shell/shell_keys.dart';
import 'package:opencord/features/tabs/voice_tabs.dart';
import 'package:opencord/features/window/native_window.dart';
import 'package:opencord/features/window/window_mode.dart';

import '../../support/app.dart';
import '../../support/fake_window.dart';
import '../../support/floating_scenes.dart';

const _custom = WindowInfo(chrome: WindowChrome.custom);

Future<MockApp> _app(
  WidgetTester tester, {
  TargetPlatform platform = TargetPlatform.linux,
  WindowInfo info = _custom,
  NativeWindow? window,
}) => MockApp.pump(
  tester,
  size: const Size(1280, 800),
  platform: platform,
  windowInfo: info,
  window: window,
);

List<int> _ids(MockApp app) =>
    app.read(voiceTabsProvider).tabs.map((t) => t.id).toList();

int _front(MockApp app) => app.read(voiceTabsProvider).front;

Future<void> _keys(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  bool shift = false,
}) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(key);
  if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pump(const Duration(milliseconds: 300));
}

/// The menus the app last gave the platform (as `mac_menu_bar_test`).
List<Map<Object?, Object?>> _menus = [];

void _captureMenus(WidgetTester tester) {
  _menus = [];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.menu,
    (call) async {
      if (call.method == 'Menu.setMenus') {
        final windows = call.arguments as Map<Object?, Object?>;
        _menus = [
          for (final menu in windows['0']! as List<Object?>)
            menu! as Map<Object?, Object?>,
        ];
      }
      return null;
    },
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.menu,
      null,
    ),
  );
}

Map<Object?, Object?> _windowItem(String label) {
  final window = _menus.firstWhere((m) => m['label'] == 'Window');
  for (final group in window['children']! as List<Object?>) {
    final map = group! as Map<Object?, Object?>;
    if (map['label'] == label) return map;
    for (final child in (map['children'] as List<Object?>? ?? const [])) {
      final item = child! as Map<Object?, Object?>;
      if (item['label'] == label) return item;
    }
  }
  throw StateError('no $label in $window');
}

Future<void> _select(WidgetTester tester, String label) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    SystemChannels.menu.name,
    SystemChannels.menu.codec.encodeMethodCall(
      MethodCall('Menu.selectedCallback', _windowItem(label)['id']),
    ),
    (_) {},
  );
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  testWidgets('plus sits left of the Windows buttons with a divider', (
    tester,
  ) async {
    final app = await _app(tester, platform: TargetPlatform.windows);

    expect(
      tester.getTopLeft(find.byKey(ShellKeys.newTab)),
      const Offset(1280 - 138 - 8 - 8 - 28, 6),
    );
    expect(
      tester.getRect(find.byKey(ShellKeys.tabDivider)),
      const Rect.fromLTWH(1280 - 138 - 8, 12, 1, 16),
    );
    await app.dispose(tester);
  });

  testWidgets('plus sits at the right edge on macOS', (tester) async {
    final app = await _app(tester, platform: TargetPlatform.macOS);

    expect(
      tester.getTopLeft(find.byKey(ShellKeys.newTab)),
      const Offset(1280 - 8 - 28, 6),
    );
    expect(find.byKey(ShellKeys.tabDivider), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('plus sits left of Linux buttons on the right', (tester) async {
    final app = await _app(
      tester,
      info: const WindowInfo(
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
    );

    expect(
      tester.getTopLeft(find.byKey(ShellKeys.tabDivider)).dx,
      1280 - 5 - 90 - 7,
    );
    expect(
      tester.getTopLeft(find.byKey(ShellKeys.newTab)).dx,
      1280 - 5 - 90 - 7 - 8 - 28,
    );
    await app.dispose(tester);
  });

  testWidgets('pressing plus adds a tab; at six it is disabled', (
    tester,
  ) async {
    final app = await _app(tester);

    await tester.tap(find.byKey(ShellKeys.newTab));
    await tester.pump(const Duration(milliseconds: 300));
    final afterTap = _ids(app);
    for (var i = 0; i < 4; i++) {
      app.read(voiceTabsProvider.notifier).add();
    }
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(ShellKeys.newTab), warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 300));

    expect(afterTap, [1, 2]);
    expect(_ids(app), hasLength(maxTabs));
    expect(find.byTooltip('Six tabs is the most'), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('Ctrl+T adds a tab, Ctrl+W closes it, Ctrl+Shift+T reopens it', (
    tester,
  ) async {
    final app = await _app(tester);

    await _keys(tester, LogicalKeyboardKey.keyT);
    final added = _ids(app);
    await _keys(tester, LogicalKeyboardKey.keyW);
    final closed = _ids(app);
    await _keys(tester, LogicalKeyboardKey.keyT, shift: true);

    expect(added, [1, 2]);
    expect(closed, [1]);
    expect(_ids(app), [1, 2]);
    expect(_front(app), 2);
    await app.dispose(tester);
  });

  testWidgets('Ctrl+Tab and Ctrl+PageUp move between tabs, wrapping', (
    tester,
  ) async {
    final app = await _app(tester);
    app.read(voiceTabsProvider.notifier)
      ..add()
      ..add();
    await tester.pump();

    await _keys(tester, LogicalKeyboardKey.tab);
    final wrapped = _front(app);
    await _keys(tester, LogicalKeyboardKey.pageUp);
    final back = _front(app);
    await _keys(tester, LogicalKeyboardKey.pageDown);
    final forward = _front(app);
    await _keys(tester, LogicalKeyboardKey.tab, shift: true);

    expect((wrapped, back, forward), (1, 3, 1));
    expect(_front(app), 3);
    await app.dispose(tester);
  });

  testWidgets('Ctrl+9 goes to the last tab, Ctrl+5 with three tabs does '
      'nothing', (tester) async {
    final app = await _app(tester);
    app.read(voiceTabsProvider.notifier)
      ..add()
      ..add()
      ..activate(1);
    await tester.pump();

    await _keys(tester, LogicalKeyboardKey.digit9);
    final last = _front(app);
    await _keys(tester, LogicalKeyboardKey.digit1);
    final first = _front(app);
    await _keys(tester, LogicalKeyboardKey.digit5);

    expect((last, first), (3, 1));
    expect(_front(app), 1);
    await app.dispose(tester);
  });

  testWidgets('the tab keys work while the composer has focus', (tester) async {
    final app = await _app(tester);
    await playText(SceneDriver(tester));
    await tester.tap(find.byKey(ShellKeys.composer));
    await tester.pump();
    await tester.enterText(find.byType(EditableText).last, 'draft');

    await _keys(tester, LogicalKeyboardKey.keyT);

    expect(_ids(app), [1, 2]);
    await app.dispose(tester);
  });

  testWidgets('Ctrl+W with one tab does nothing', (tester) async {
    final window = FakeNativeWindow();
    final app = await _app(tester, window: window);

    await _keys(tester, LogicalKeyboardKey.keyW);

    expect(_ids(app), [1]);
    expect(window.calls, isNot(contains('close')));
    await app.dispose(tester);
  });

  testWidgets('the macOS Window menu closes the tab with two tabs and the '
      'window with one', (tester) async {
    _captureMenus(tester);
    final window = FakeNativeWindow();
    final app = await _app(
      tester,
      platform: TargetPlatform.macOS,
      window: window,
    );

    await _select(tester, 'New Tab');
    final opened = _ids(app);
    await _select(tester, 'Close Tab');
    final closed = _ids(app);
    final calls = List.of(window.calls);
    await _select(tester, 'Close Window');

    expect(opened, [1, 2]);
    expect(closed, [1]);
    expect(calls, isNot(contains('close')));
    expect(window.calls, contains('close'));
    await app.dispose(tester);
  });
}
