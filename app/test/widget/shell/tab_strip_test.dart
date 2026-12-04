import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/features/shell/shell_keys.dart';
import 'package:opencord/features/tabs/tab_badge.dart';
import 'package:opencord/features/tabs/tab_layout.dart';
import 'package:opencord/features/tabs/voice_tabs.dart';
import 'package:opencord/features/window/window_mode.dart';
import 'package:opencord/features/window/native_window.dart';
import 'package:opencord/ui/motion/oc_spring.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';

import '../../support/app.dart';
import '../../support/fake_window.dart';
import '../../support/floating_scenes.dart';

const _dev = 'opencord.example:7710';
const _home = 'homelab.local:7710';

/// Linux with its buttons on the right, at 1280: the strip runs from 74 to
/// 1280 − 5 − 90 − 7 − 8 − 28 − 8.
const _linux = WindowInfo(
  chrome: WindowChrome.custom,
  buttonLayout: ButtonLayout(
    left: [],
    right: [WindowButton.minimize, WindowButton.maximize, WindowButton.close],
  ),
);
final _bounds = stripBounds(width: 1280, arrowsLeft: 8, dividerX: 1280 - 102);

Finder _tab(int id) => find.byKey(ValueKey('tab-$id'));

Rect _rect(WidgetTester tester, int id) => tester.getRect(_tab(id));

int _channel(MockApp app, String server, String name) => app
    .read(serverProvider(server))
    .data!
    .channels
    .values
    .firstWhere((c) => c.name == name)
    .id;

Future<MockApp> _app(WidgetTester tester, {NativeWindow? window}) async {
  final app = await MockApp.pump(
    tester,
    size: const Size(1280, 800),
    platform: TargetPlatform.linux,
    windowInfo: _linux,
    window: window,
  );
  await playText(SceneDriver(tester));
  await tester.pumpAndSettle();
  return app;
}

void main() {
  testWidgets('one tab draws the crumb at the centre', (tester) async {
    final app = await _app(tester);

    final crumb = tester.getRect(find.byKey(ShellKeys.crumb));
    expect(crumb.center.dx, moreOrLessEquals(640, epsilon: 1));
    expect(
      find.descendant(of: _tab(1), matching: find.text('Opencord Dev')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: _tab(1), matching: find.text('general')),
      findsOneWidget,
    );
    await app.dispose(tester);
  });

  testWidgets('pressing plus makes two tabs at their slots, the new one in '
      'front', (tester) async {
    final app = await _app(tester);

    await tester.tap(find.byKey(ShellKeys.newTab));
    // Nothing on the way overshoots its slot: layout never bounces. Both
    // tabs move left, so the lowest x each reaches is checked.
    var lowest1 = double.infinity, lowest2 = double.infinity;
    for (var i = 0; i < 80; i++) {
      await tester.pump(const Duration(milliseconds: 8));
      lowest1 = math.min(lowest1, _rect(tester, 1).left);
      if (_tab(2).evaluate().isNotEmpty) {
        lowest2 = math.min(lowest2, _rect(tester, 2).left);
      }
    }
    await tester.pumpAndSettle();
    final first = _rect(tester, 1), second = _rect(tester, 2);

    expect(app.read(voiceTabsProvider).front, 2);
    expect(first.left, moreOrLessEquals(_bounds.start, epsilon: .5));
    expect(second.left, moreOrLessEquals(first.right + tabGap, epsilon: .5));
    expect(lowest1, greaterThanOrEqualTo(first.left - .05));
    expect(lowest2, greaterThanOrEqualTo(second.left - .05));
    expect(find.byKey(ShellKeys.crumb), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('a new tab slides to its slot on the move spring', (
    tester,
  ) async {
    final app = await _app(tester);

    await tester.tap(find.byKey(ShellKeys.newTab));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    final at150 = _rect(tester, 2).left;
    await tester.pumpAndSettle();
    final slot = _rect(tester, 2);
    final born = _bounds.plusX + plusWidth / 2 - slot.width / 2;
    final expected =
        born +
        (slot.left - born) *
            OcSpring.move.valueAt(const Duration(milliseconds: 150));

    expect(at150, moreOrLessEquals(expected, epsilon: 4));
    await app.dispose(tester);
  });

  testWidgets('halfway through the morph the server name is faded and text '
      'keeps its width', (tester) async {
    final app = await _app(tester);
    // Tab 1 holds General's call (playText joins it): the crumb's
    // #general cross-fades into the call's face.
    Finder name() =>
        find.descendant(of: _tab(1), matching: find.text('General')).first;
    double mid() => tester
        .widget<Opacity>(
          find
              .ancestor(
                of: find.descendant(
                  of: _tab(1),
                  matching: find.text('Opencord Dev'),
                ),
                matching: find.byType(Opacity),
              )
              .first,
        )
        .opacity;

    await tester.tap(find.byKey(ShellKeys.newTab));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    final early = tester.getSize(name()).width;
    await tester.pump(const Duration(milliseconds: 134));
    final halfway = (mid(), tester.getSize(name()).width);
    await tester.pumpAndSettle();

    expect(halfway.$1, lessThan(.5));
    expect(halfway.$2, early);
    expect(tester.getSize(name()).width, early);
    await app.dispose(tester);
  });

  testWidgets('closing back to one tab returns the crumb', (tester) async {
    final app = await _app(tester);
    app.read(voiceTabsProvider.notifier).add();
    await tester.pumpAndSettle();

    app.read(voiceTabsProvider.notifier).close(2);
    await tester.pumpAndSettle();

    expect(_tab(2), findsNothing);
    expect(
      tester.getRect(find.byKey(ShellKeys.crumb)).center.dx,
      moreOrLessEquals(640, epsilon: 1),
    );
    await app.dispose(tester);
  });

  testWidgets('badges follow the call state', (tester) async {
    const colors = OcColors.dark;
    const live = OwnCall(tabId: 1, serverKey: 'a', channelId: 1);
    const other = OwnCall(tabId: 2, serverKey: 'b', channelId: 2);
    VoiceCallsState state(OwnCall one, OwnCall two) =>
        VoiceCallsState(byTab: {1: one, 2: two}, liveOrder: const [1]);
    (IconData, Color, String) badge(
      VoiceCallsState s,
      OwnCall call, {
      bool ptt = false,
      bool talking = false,
    }) => tabBadgeOf(
      s,
      call,
      colors: colors,
      pushToTalk: ptt,
      talking: talking,
      talkKey: 'V',
    );

    final rows = [
      (
        badge(state(live, other), live),
        OcIcons.graphicEq,
        colors.voice,
        'Live: others hear you',
      ),
      (
        badge(state(live, other), live, ptt: true),
        OcIcons.mic,
        colors.textSecondary,
        'Hold V to talk in this call',
      ),
      (
        badge(state(live, other), live, ptt: true, talking: true),
        OcIcons.graphicEq,
        colors.voice,
        'Talking: only this call hears you',
      ),
      (
        badge(
          state(live.copyWith(muted: true), other),
          live.copyWith(muted: true),
        ),
        OcIcons.micOff,
        colors.recording,
        'You muted this call',
      ),
      (
        badge(
          state(live.copyWith(muted: true, deafened: true), other),
          live.copyWith(muted: true, deafened: true),
        ),
        OcIcons.headsetOff,
        colors.recording,
        'You deafened this call',
      ),
      (
        badge(
          state(live, other.copyWith(hear: true)),
          other.copyWith(hear: true),
        ),
        OcIcons.headphones,
        colors.voice,
        'You hear this call. Your mic stays with the front tab, so it sees you muted',
      ),
      (
        badge(
          state(live.copyWith(deafened: true), other.copyWith(hear: true)),
          other.copyWith(hear: true),
        ),
        OcIcons.headsetOff,
        colors.textMuted,
        'Set to Hear, but you are deafened',
      ),
      (
        badge(state(live, other), other),
        OcIcons.headsetOff,
        colors.textMuted,
        'Deafened while another tab is in front. Right-click to hear it',
      ),
      (
        badge(
          state(live, other.copyWith(reconnecting: true)),
          other.copyWith(reconnecting: true),
        ),
        OcIcons.sync,
        colors.textMuted,
        'Reconnecting',
      ),
    ];
    for (final (got, icon, color, line) in rows) {
      expect(got, (icon, color, line));
    }

    // In the strip: the live call's tab shows graphic_eq, the other
    // headset_off.
    final app = await _app(tester);
    await app
        .read(voiceSessionProvider.notifier)
        .join(_dev, _channel(app, _dev, 'General'));
    app.read(voiceTabsProvider.notifier).add();
    await tester.pump();
    await app
        .read(voiceSessionProvider.notifier)
        .join(_home, _channel(app, _home, 'Garage'));
    await tester.pumpAndSettle();

    expect(
      find.descendant(of: _tab(2), matching: find.byIcon(OcIcons.graphicEq)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: _tab(1), matching: find.byIcon(OcIcons.headsetOff)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: _tab(1), matching: find.byIcon(OcIcons.volumeUp)),
      findsOneWidget,
    );
    await app.dispose(tester);
  });

  testWidgets("a paused call's tooltip has the pause line", (tester) async {
    final app = await _app(tester);
    await app
        .read(voiceSessionProvider.notifier)
        .join(_dev, _channel(app, _dev, 'General'));
    await tester.pump();
    await app.read(voiceSessionProvider.notifier).toggleCamera();
    app.read(voiceTabsProvider.notifier).add();
    await tester.pump();
    await app
        .read(voiceSessionProvider.notifier)
        .join(_home, _channel(app, _home, 'Garage'));
    await tester.pumpAndSettle();

    final tooltip = tester.widget<Tooltip>(
      find.descendant(of: _tab(1), matching: find.byType(Tooltip)).first,
    );
    expect(
      tooltip.message,
      'General · Opencord Dev\n'
      'Deafened while another tab is in front. Right-click to hear it\n'
      'Camera paused',
    );
    await app.dispose(tester);
  });

  testWidgets('the crumb ignores the pointer and the row still drags', (
    tester,
  ) async {
    final window = FakeNativeWindow();
    final app = await _app(tester, window: window);
    final crumb = tester.getCenter(find.byKey(ShellKeys.crumb));

    await tester.dragFrom(crumb, const Offset(40, 20));
    await tester.pumpAndSettle();

    expect(window.calls, contains('startDrag'));
    await app.dispose(tester);
  });
}
