import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/widgets/oc_button.dart';
import 'package:opencord/ui/widgets/oc_dialog.dart';
import 'package:opencord/ui/widgets/oc_menu.dart';
import 'package:opencord/ui/widgets/popover.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_theme.dart';
import 'package:opencord/ui/widgets/toast.dart';

import '../../support/pump.dart';

/// A button that runs [action] with a context below the app's navigator.
Widget launcher(void Function(BuildContext context) action) => Center(
  child: Builder(
    builder: (context) =>
        OcButton(label: 'Open', onPressed: () => action(context)),
  ),
);

/// Lets a toast rise into place. Not pumpAndSettle: the close button's
/// ring keeps the toast animating until it goes.
Future<void> riseIn(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
}

/// The pill: the decorated box around a toast's text.
BoxDecoration pillOf(WidgetTester tester, String text) =>
    tester
            .widget<AnimatedContainer>(find.byKey(const Key('toast-pill')))
            .decoration!
        as BoxDecoration;

void main() {
  group('dialogs', () {
    testWidgets('show a title and actions, and return the chosen value', (
      tester,
    ) async {
      Future<String?>? result;
      await pumpThemed(
        tester,
        launcher((context) {
          result = showOcDialog<String>(
            context: context,
            builder: (context) => OcDialog(
              title: 'Delete channel',
              actions: [
                OcButton(
                  label: 'Cancel',
                  onPressed: () => Navigator.pop(context),
                ),
                OcButton.primary(
                  label: 'Delete channel',
                  onPressed: () => Navigator.pop(context, 'deleted'),
                ),
              ],
              child: const Text('This cannot be undone.'),
            ),
          );
        }),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('This cannot be undone.'), findsOneWidget);
      await tester.tap(find.widgetWithText(OcButton, 'Delete channel'));
      await tester.pumpAndSettle();

      expect(await result, 'deleted');
      expect(find.text('This cannot be undone.'), findsNothing);
    });

    testWidgets('close on Escape and on a click outside', (tester) async {
      await pumpThemed(
        tester,
        launcher(
          (context) => showOcDialog<void>(
            context: context,
            builder: (context) =>
                const OcDialog(title: 'Invite people', child: Text('Link')),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      final closedByEscape = find.text('Invite people').evaluate().isEmpty;
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();

      expect(closedByEscape, isTrue);
      expect(find.text('Invite people'), findsNothing);
    });
  });

  group('menus', () {
    late List<String> chosen;

    List<OcMenuEntry> entries() => [
      OcMenuItem(
        label: 'Reply',
        icon: OcIcons.reply,
        onSelected: () => chosen.add('reply'),
      ),
      OcMenuItem(
        label: 'Copy text',
        icon: OcIcons.contentCopy,
        shortcut: const SingleActivator(LogicalKeyboardKey.keyC, control: true),
        onSelected: () => chosen.add('copy'),
      ),
      const OcMenuItem(label: 'Pin', icon: OcIcons.pushPin),
      OcMenuItem(
        label: 'Roles',
        submenu: [
          OcMenuItem(
            label: 'Moderator',
            checked: true,
            onSelected: () => chosen.add('moderator'),
          ),
        ],
      ),
      const OcMenuDivider(),
      OcMenuItem(label: 'Delete', onSelected: () => chosen.add('delete')),
    ];

    Future<void> openMenu(WidgetTester tester) async {
      chosen = [];
      await pumpThemed(
        tester,
        launcher(
          (context) => showOcMenu(
            context: context,
            position: const Offset(200, 150),
            entries: entries(),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
    }

    testWidgets('open at the given position with shortcut hints', (
      tester,
    ) async {
      await openMenu(tester);

      expect(
        tester.getTopLeft(find.byType(OcMenuPanel)),
        const Offset(200, 150),
      );
      expect(find.text('Ctrl+C'), findsOneWidget);
    });

    testWidgets('choosing an item closes the menu and runs it', (tester) async {
      await openMenu(tester);

      await tester.tap(find.text('Reply'));
      await tester.pumpAndSettle();

      expect(chosen, ['reply']);
      expect(find.byType(OcMenuPanel), findsNothing);
    });

    testWidgets('disabled items do nothing', (tester) async {
      await openMenu(tester);

      await tester.tap(find.text('Pin'));
      await tester.pumpAndSettle();

      expect(chosen, isEmpty);
      expect(find.byType(OcMenuPanel), findsOneWidget);
    });

    testWidgets('work from the keyboard', (tester) async {
      await openMenu(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(chosen, ['copy']);
    });

    testWidgets('Escape closes without choosing', (tester) async {
      await openMenu(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      expect(chosen, isEmpty);
      expect(find.byType(OcMenuPanel), findsNothing);
    });

    testWidgets('submenus open beside their item', (tester) async {
      await openMenu(tester);

      await tester.tap(find.text('Roles'));
      await tester.pumpAndSettle();
      final parent = tester.getRect(find.byType(OcMenuPanel).first);
      final child = tester.getRect(find.byType(OcMenuPanel).last);
      await tester.tap(find.text('Moderator'));
      await tester.pumpAndSettle();

      expect(child.left, greaterThanOrEqualTo(parent.right - 1));
      expect(chosen, ['moderator']);
      expect(find.byType(OcMenuPanel), findsNothing);
    });

    testWidgets('stay on screen near the edges', (tester) async {
      chosen = [];
      await pumpThemed(
        tester,
        launcher(
          (context) => showOcMenu(
            context: context,
            position: const Offset(790, 590),
            entries: entries(),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      final rect = tester.getRect(find.byType(OcMenuPanel));
      expect(rect.right, lessThanOrEqualTo(800));
      expect(rect.bottom, lessThanOrEqualTo(600));
    });
  });

  group('popovers', () {
    testWidgets('open below their anchor and close on Escape', (tester) async {
      await pumpThemed(
        tester,
        Center(
          child: Builder(
            builder: (context) => OcButton(
              label: 'Anchor',
              onPressed: () => showPopover<void>(
                context: context,
                anchor: globalRectOf(context),
                builder: (context) => const Text('Popover body'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Anchor'));
      await tester.pumpAndSettle();
      final anchor = tester.getRect(find.byType(OcButton));
      final body = tester.getRect(find.byType(PopoverPanel));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      expect(body.top, greaterThan(anchor.bottom));
      expect(find.text('Popover body'), findsNothing);
    });
  });

  group('toasts', () {
    testWidgets('show one at a time and fade after 1.8 s', (tester) async {
      await pumpThemed(
        tester,
        launcher((context) {
          showOcToast(context, 'Copied');
          showOcToast(context, 'Invite link copied');
        }),
      );

      await tester.tap(find.text('Open'));
      await tester.pump(const Duration(milliseconds: 200));
      final visibleAtFirst =
          find.text('Copied').evaluate().isEmpty &&
          find.text('Invite link copied').evaluate().isNotEmpty;
      await tester.pump(const Duration(milliseconds: 1800));
      await tester.pumpAndSettle();

      expect(visibleAtFirst, isTrue);
      expect(find.text('Invite link copied'), findsNothing);
    });

    testWidgets('can offer an undo', (tester) async {
      var undone = false;
      await pumpThemed(
        tester,
        launcher(
          (context) => showOcToast(
            context,
            'Reaction removed',
            actions: [
              ToastAction(
                icon: OcIcons.undo,
                label: 'Undo',
                onPressed: () => undone = true,
              ),
            ],
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      // A frame to start the rise, then most of it.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byKey(toastActionKey('Undo')));
      await tester.pumpAndSettle();

      expect(undone, isTrue);
      expect(find.text('Reaction removed'), findsNothing);
    });

    testWidgets('a_toast_is_dark_in_dark_and_light_in_light', (tester) async {
      for (final (_, colors) in themes) {
        await pumpThemed(
          tester,
          launcher((context) => showOcToast(context, 'Copied')),
          colors: colors,
        );
        await tester.tap(find.text('Open'));
        await riseIn(tester);

        final pill = pillOf(tester, 'Copied');
        expect(pill.color, colors.elevated);
        expect(
          pill.borderRadius,
          const BorderRadius.horizontal(
            left: Radius.circular(toastInnerRadius),
            right: Radius.circular(toastHeight / 2),
          ),
        );
        final text = tester.widget<Text>(find.text('Copied'));
        expect(text.style!.color, colors.text);
        await tester.pumpAndSettle(const Duration(seconds: 3));
      }
    });

    testWidgets('without_the_shell_a_toast_keeps_its_height_from_the_bottom', (
      tester,
    ) async {
      await pumpThemed(
        tester,
        launcher((context) => showOcToast(context, 'Copied')),
        surface: const Size(800, 600),
      );
      await tester.tap(find.text('Open'));
      await riseIn(tester);

      final pill = tester.getRect(
        find
            .ancestor(of: find.text('Copied'), matching: find.byType(Semantics))
            .first,
      );
      expect(pill.bottom, 600 - OcFloats.gap - toastLift);
      final close = tester.getRect(find.byKey(const Key('toast-close')));
      expect((close.left + pill.right) / 2, 400);
      await tester.pumpAndSettle(const Duration(seconds: 3));
    });

    testWidgets('a_toast_sits_at_the_main_columns_bottom', (tester) async {
      await pumpThemed(
        tester,
        Padding(
          padding: const EdgeInsets.only(left: 200, bottom: 20),
          child: ToastAnchor(
            child: SizedBox(
              key: const Key('main'),
              child: launcher((context) => showOcToast(context, 'Copied')),
            ),
          ),
        ),
        surface: const Size(800, 600),
      );
      await tester.tap(find.text('Open'));
      await riseIn(tester);

      final main = tester.getRect(find.byKey(const Key('main')));
      final pill = tester.getRect(
        find
            .ancestor(of: find.text('Copied'), matching: find.byType(Semantics))
            .first,
      );
      expect(pill.bottom, main.bottom - toastLift);
      final close = tester.getRect(find.byKey(const Key('toast-close')));
      expect((close.left + pill.right) / 2, main.center.dx);
      await tester.pumpAndSettle(const Duration(seconds: 3));
    });

    testWidgets('a_toast_rises_from_below_and_drops_away', (tester) async {
      await pumpThemed(
        tester,
        launcher((context) => showOcToast(context, 'Copied')),
        surface: const Size(800, 600),
      );
      Rect pill() => tester.getRect(
        find
            .ancestor(of: find.text('Copied'), matching: find.byType(Semantics))
            .first,
      );
      double opacity() => tester
          .widget<Opacity>(
            find
                .ancestor(
                  of: find.text('Copied'),
                  matching: find.byType(Opacity),
                )
                .first,
          )
          .opacity;

      await tester.tap(find.text('Open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      final early = pill().bottom;
      final earlyOpacity = opacity();
      await riseIn(tester);
      final rest = pill().bottom;

      expect(early, greaterThan(rest));
      expect(earlyOpacity, lessThan(1));
      expect(rest, 600 - OcFloats.gap - toastLift);

      await tester.pump(toastDuration);
      await tester.pump(const Duration(milliseconds: 60));
      expect(pill().bottom, greaterThan(rest));
      await tester.pumpAndSettle();
      expect(find.text('Copied'), findsNothing);
    });
  });

  group('toast buttons', () {
    Future<void> openWithUndo(WidgetTester tester, VoidCallback onUndo) async {
      await pumpThemed(
        tester,
        launcher(
          (context) => showOcToast(
            context,
            'Reaction removed',
            actions: [
              ToastAction(icon: OcIcons.undo, label: 'Undo', onPressed: onUndo),
            ],
          ),
        ),
        surface: const Size(800, 600),
      );
      await tester.tap(find.text('Open'));
      await riseIn(tester);
    }

    testWidgets('close_left_and_actions_right_are_round_and_apart', (
      tester,
    ) async {
      await openWithUndo(tester, () {});

      final pill = tester.getRect(find.byKey(const Key('toast-pill')));
      final close = tester.getRect(find.byKey(const Key('toast-close')));
      final undo = tester.getRect(find.byKey(toastActionKey('Undo')));
      expect(close.size, const Size.square(toastHeight));
      // The toast takes no more room, or taps, than it draws.
      expect(
        tester.getSize(find.byKey(const Key('toast'))).height,
        toastHeight,
      );
      expect(undo.size, const Size.square(toastHeight));
      expect(close.right + toastButtonGap, pill.left);
      expect(pill.right + toastButtonGap, undo.left);
      expect(close.center.dy, pill.center.dy);
      expect(undo.center.dy, pill.center.dy);
      // Sides that face each other are less round; the ends stay round.
      BorderRadius cornersOf(Finder part) =>
          (tester
                          .widget<AnimatedContainer>(
                            find.descendant(
                              of: part,
                              matching: find.byType(AnimatedContainer),
                            ),
                          )
                          .decoration!
                      as BoxDecoration)
                  .borderRadius!
              as BorderRadius;
      const round = Radius.circular(toastHeight / 2);
      const inner = Radius.circular(toastInnerRadius);
      expect(
        cornersOf(find.byKey(const Key('toast-close'))),
        const BorderRadius.horizontal(left: round, right: inner),
      );
      expect(
        cornersOf(find.byKey(toastActionKey('Undo'))),
        const BorderRadius.horizontal(left: inner, right: round),
      );
      expect(
        pillOf(tester, 'Reaction removed').borderRadius,
        const BorderRadius.horizontal(left: inner, right: inner),
      );
      // Icons only: the words are tooltips, not text on the toast.
      expect(find.text('Undo'), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(toastActionKey('Undo')),
          matching: find.byIcon(OcIcons.undo),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('toast-close')),
          matching: find.byIcon(OcIcons.close),
        ),
        findsOneWidget,
      );
      await tester.pumpAndSettle(const Duration(seconds: 6));
    });

    testWidgets('taps_beside_the_toast_reach_what_is_under_it', (tester) async {
      var tapped = 0;
      await pumpThemed(
        tester,
        Stack(
          children: [
            launcher((context) => showOcToast(context, 'Copied')),
            Positioned(
              left: 8,
              bottom: 8,
              child: OcButton(label: 'Beside', onPressed: () => tapped++),
            ),
          ],
        ),
        surface: const Size(800, 600),
      );
      await tester.tap(find.text('Open'));
      await riseIn(tester);

      final close = tester.getRect(find.byKey(const Key('toast-close')));
      final pill = tester.getRect(find.byKey(const Key('toast-pill')));
      expect(pill.width, lessThan(200));
      expect(close.left, greaterThan(200));
      await tester.tap(find.text('Beside'));
      expect(tapped, 1);
      await tester.pumpAndSettle(const Duration(seconds: 3));
    });

    testWidgets('the_close_button_hides_the_toast_at_once', (tester) async {
      var undone = false;
      await openWithUndo(tester, () => undone = true);

      await tester.tap(find.byKey(const Key('toast-close')));
      await tester.pumpAndSettle();

      expect(find.text('Reaction removed'), findsNothing);
      expect(undone, isFalse);
    });

    testWidgets('the_close_ring_runs_down_with_the_toast', (tester) async {
      await openWithUndo(tester, () {});
      final ring = find.byKey(const Key('toast-time'));
      double left() {
        final painter = tester.widget<CustomPaint>(ring).painter!;
        // ignore: avoid_dynamic_calls
        return 1 - ((painter as dynamic).life as Animation<double>).value;
      }

      final early = left();
      await tester.pump(const Duration(milliseconds: 2500));
      final halfway = left();

      expect(early, greaterThan(0.85));
      // 0.6 s rising plus 2.5 s of the 5 s gone.
      expect(halfway, closeTo(1 - 3.1 / 5, 0.02));
      await tester.pumpAndSettle(const Duration(seconds: 6));
      expect(find.text('Reaction removed'), findsNothing);
    });
  });

  group('toast hover and changes', () {
    double timeLeft(WidgetTester tester) {
      final painter = tester
          .widget<CustomPaint>(find.byKey(const Key('toast-time')))
          .painter!;
      // ignore: avoid_dynamic_calls
      return 1 - ((painter as dynamic).life as Animation<double>).value;
    }

    double lineOpacity(WidgetTester tester) => tester
        .widget<AnimatedOpacity>(
          find.ancestor(
            of: find.byKey(const Key('toast-time')),
            matching: find.byType(AnimatedOpacity),
          ),
        )
        .opacity;

    testWidgets('hovering_stops_the_time_and_hides_its_line', (tester) async {
      await pumpThemed(
        tester,
        launcher((context) => showOcToast(context, 'Copied')),
        surface: const Size(800, 600),
      );
      await tester.tap(find.text('Open'));
      await riseIn(tester);
      await tester.pump(const Duration(milliseconds: 500));

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(find.byKey(const Key('toast-pill'))));
      await tester.pump();
      final atHover = timeLeft(tester);
      await tester.pump(const Duration(seconds: 10));

      expect(find.text('Copied'), findsOneWidget);
      expect(timeLeft(tester), atHover);
      expect(lineOpacity(tester), 0);

      await mouse.moveTo(Offset.zero);
      await tester.pump();
      expect(timeLeft(tester), 1);
      expect(lineOpacity(tester), 1);
      await tester.pump(const Duration(milliseconds: 1000));
      expect(find.text('Copied'), findsOneWidget);
      await tester.pumpAndSettle(const Duration(seconds: 2));
      expect(find.text('Copied'), findsNothing);
    });

    testWidgets('a_new_toast_changes_the_one_showing', (tester) async {
      late OcToaster toast;
      await pumpThemed(
        tester,
        launcher((context) => (toast = ocToaster(context))('Copied')),
        surface: const Size(800, 600),
      );
      await tester.tap(find.text('Open'));
      await riseIn(tester);
      await tester.pump(const Duration(milliseconds: 900));
      final pillElement = tester.element(find.byKey(const Key('toast-pill')));
      final before = tester.getSize(find.byKey(const Key('toast-pill'))).width;

      toast(
        'Reaction removed',
        actions: [
          ToastAction(icon: OcIcons.undo, label: 'Undo', onPressed: () {}),
        ],
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));

      // The same toast, not a new one rising: it grows to the new message
      // and the button grows in.
      expect(
        tester.element(find.byKey(const Key('toast-pill'))),
        same(pillElement),
      );
      final midway = tester.getSize(find.byKey(const Key('toast-pill'))).width;
      final undoMidway = tester
          .getSize(
            find.ancestor(
              of: find.byKey(toastActionKey('Undo')),
              matching: find.byType(SizeTransition),
            ),
          )
          .width;
      expect(timeLeft(tester), greaterThan(0.95));

      await tester.pump(const Duration(milliseconds: 600));
      final after = tester.getSize(find.byKey(const Key('toast-pill'))).width;
      final undoAfter = tester
          .getSize(
            find.ancestor(
              of: find.byKey(toastActionKey('Undo')),
              matching: find.byType(SizeTransition),
            ),
          )
          .width;

      expect(midway, greaterThan(before));
      expect(midway, lessThan(after));
      expect(undoMidway, lessThan(undoAfter));
      expect(undoAfter, toastButtonGap + toastHeight);
      expect(find.text('Reaction removed'), findsOneWidget);
      expect(find.text('Copied'), findsNothing);

      // And back: the button shrinks away and the pill to the shorter text.
      toast('Copied');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.byType(SizeTransition), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(SizeTransition), findsNothing);
      expect(
        tester.getSize(find.byKey(const Key('toast-pill'))).width,
        closeTo(before, 0.5),
      );
      await tester.pumpAndSettle(const Duration(seconds: 3));
      expect(find.text('Copied'), findsNothing);
    });
  });

  testWidgets('a_toaster_outlives_the_context_it_came_from', (tester) async {
    late OcToaster toast;
    var shown = true;
    late StateSetter update;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(OcColors.dark),
        home: StatefulBuilder(
          builder: (context, setState) {
            update = setState;
            return shown
                ? Builder(
                    builder: (inner) {
                      toast = ocToaster(inner);
                      return const SizedBox();
                    },
                  )
                : const SizedBox();
          },
        ),
      ),
    );
    update(() => shown = false);
    await tester.pump();

    toast('Still here');
    await tester.pump();

    expect(find.text('Still here'), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 6));
  });
}
