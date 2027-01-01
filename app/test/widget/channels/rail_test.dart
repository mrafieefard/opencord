import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/features/members/member_avatar.dart';
import 'package:opencord/features/servers/rail_popover.dart';
import 'package:opencord/features/servers/server_rail.dart';
import 'package:opencord/features/shell/shell_keys.dart';
import 'package:opencord/ui/motion/oc_spring.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_theme.dart';
import 'package:opencord/core/providers/voice_calls.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/widgets/badges.dart';
import 'package:opencord/ui/widgets/hoverable.dart';

import '../../support/app.dart';

Finder railItem(String name) => find.byWidgetPredicate(
  (widget) => widget is RailItemView && widget.name == name,
);

void main() {
  group('Server rail and popover (§5.2, Task 11)', () {
    testWidgets('rail_has_no_names', (tester) async {
      final app = await MockApp.pump(tester);

      final railItems = tester.widgetList<RailItemView>(
        find.byType(RailItemView),
      );
      expect(railItems, isNotEmpty);

      // No server names and no "Private" text under the icons.
      for (final item in railItems) {
        expect(
          find.descendant(
            of: find.byWidget(item),
            matching: find.text(item.name),
          ),
          findsNothing,
          reason: '${item.name} text must not be drawn under the icon',
        );
      }

      // Every rail item is exactly 52 px tall.
      for (final item in railItems) {
        final size = tester.getSize(find.byWidget(item));
        expect(size.height, 52.0);
      }

      // Inside its own float: the 1 px border, then 4.
      final railBox = tester.getRect(find.byType(ServerRail));
      final privateBox = tester.getRect(railItem('Private'));
      expect(privateBox.top - railBox.top, 5.0);

      // Items in the servers list are 6 px apart.
      final devBox = tester.getRect(railItem('Opencord Dev'));
      final berlinBox = tester.getRect(railItem('Rust Berlin'));
      expect(berlinBox.top - devBox.bottom, 6.0);

      await app.dispose(tester);
    });

    testWidgets('popover_shows_on_hover_and_focus', (tester) async {
      final app = await MockApp.pump(tester);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      final devCenter = tester.getCenter(railItem('Opencord Dev'));
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(devCenter);
      await tester.pumpAndSettle();

      final popFinder = find.byKey(ShellKeys.railPop);
      expect(popFinder, findsOneWidget);

      final popRect = tester.getRect(popFinder);
      // 78 from the left.
      expect(popRect.left, 78.0);
      // Centred vertically on the item.
      expect(popRect.center.dy, closeTo(devCenter.dy, 1.0));

      // Name and status.
      expect(
        find.descendant(of: popFinder, matching: find.text('Opencord Dev')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: popFinder, matching: find.textContaining('online')),
        findsOneWidget,
      );

      // Surface numbers: min width 168, max width 280, radius 12.
      expect(popRect.width, greaterThanOrEqualTo(168.0));
      expect(popRect.width, lessThanOrEqualTo(280.0));
      final container = tester.widget<Container>(popFinder);
      final decoration = container.decoration as BoxDecoration;
      expect(decoration.borderRadius, BorderRadius.circular(12));

      // The arrow pointing to the rail item.
      final arrowFinder = find.byKey(const Key('rail-popover-arrow'));
      expect(arrowFinder, findsOneWidget);
      final arrowCenter = tester.getCenter(arrowFinder);
      expect(arrowCenter.dy, closeTo(popRect.center.dy, 1.0));

      await mouse.removePointer();
      await app.dispose(tester);
    });

    testWidgets('no_popover_under_a_context_menu', (tester) async {
      final app = await MockApp.pump(tester);
      final dev = tester.getCenter(railItem('Opencord Dev'));
      await tester.tapAt(dev, buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      expect(find.text('Copy address'), findsOneWidget);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(find.byKey(ServerRail.privateKey)));
      await tester.pumpAndSettle();

      expect(find.byType(RailPopover), findsNothing);
      await app.dispose(tester);
    });

    testWidgets('popover_never_takes_the_pointer', (tester) async {
      var tapped = false;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: ThemeData(extensions: const [OcColors.dark]),
            home: Scaffold(
              body: Stack(
                children: [
                  Positioned.fill(
                    child: GestureDetector(
                      onTap: () => tapped = true,
                      child: const ColoredBox(color: Colors.blue),
                    ),
                  ),
                  const Positioned(
                    left: 78,
                    top: 100,
                    child: RailPopover(id: 'add'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      final popFinder = find.byKey(ShellKeys.railPop);
      expect(popFinder, findsOneWidget);

      // Tapping at the center of the popover passes straight through.
      await tester.tapAt(tester.getCenter(popFinder));
      await tester.pumpAndSettle();
      expect(tapped, isTrue);
    });

    testWidgets('four_faces_then_a_count', (tester) async {
      // 10 people: 4 avatars, +6, 10 in voice.
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: ThemeData(extensions: const [OcColors.dark]),
            home: Scaffold(
              body: VoiceFaces(
                serverKey: 'test-server',
                userIds: List.generate(10, (i) => i + 1),
                names: {for (var i = 1; i <= 10; i++) i: 'User $i'},
              ),
            ),
          ),
        ),
      );

      expect(find.byType(MemberAvatar), findsNWidgets(4));
      expect(find.text('+6'), findsOneWidget);
      expect(find.text('10 in voice'), findsOneWidget);

      // 4 people: 4 avatars and no +.
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: ThemeData(extensions: const [OcColors.dark]),
            home: Scaffold(
              body: VoiceFaces(
                serverKey: 'test-server',
                userIds: const [1, 2, 3, 4],
                names: {for (var i = 1; i <= 4; i++) i: 'User $i'},
              ),
            ),
          ),
        ),
      );

      expect(find.byType(MemberAvatar), findsNWidgets(4));
      expect(find.text('+0'), findsNothing);
      expect(find.textContaining('+'), findsNothing);
      expect(find.text('4 in voice'), findsOneWidget);

      // None: no voice row.
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: ThemeData(extensions: const [OcColors.dark]),
            home: const Scaffold(
              body: VoiceFaces(
                serverKey: 'test-server',
                userIds: [],
                names: {},
              ),
            ),
          ),
        ),
      );

      expect(find.byType(MemberAvatar), findsNothing);
      expect(find.textContaining('in voice'), findsNothing);

      // Real provider with Mock's General (Opencord Dev has 4 in voice).
      final app = await MockApp.pump(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(railItem('Opencord Dev')));
      await tester.pumpAndSettle();

      final popFinder = find.byKey(ShellKeys.railPop);
      expect(
        find.descendant(of: popFinder, matching: find.byType(MemberAvatar)),
        findsNWidgets(4),
      );
      expect(
        find.descendant(of: popFinder, matching: find.text('4 in voice')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: popFinder, matching: find.textContaining('+')),
        findsNothing,
      );

      await mouse.removePointer();
      await app.dispose(tester);
    });

    testWidgets('each_server_shows_its_own_voice', (tester) async {
      final app = await MockApp.pump(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);

      // Hover Opencord Dev: 4 in voice.
      await mouse.moveTo(tester.getCenter(railItem('Opencord Dev')));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(ShellKeys.railPop),
          matching: find.text('4 in voice'),
        ),
        findsOneWidget,
      );

      // Hover Rust Berlin: 2 in voice.
      await mouse.moveTo(tester.getCenter(railItem('Rust Berlin')));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(ShellKeys.railPop),
          matching: find.text('2 in voice'),
        ),
        findsOneWidget,
      );

      // Hover Homelab: no voice participants.
      await mouse.moveTo(tester.getCenter(railItem('Homelab')));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(ShellKeys.railPop),
          matching: find.textContaining('in voice'),
        ),
        findsNothing,
      );

      await mouse.removePointer();
      await app.dispose(tester);
    });

    testWidgets('popover_appears_on_the_curve', (tester) async {
      final app = await MockApp.pump(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);

      await mouse.moveTo(tester.getCenter(railItem('Opencord Dev')));
      // Initial pump triggers show.
      await tester.pump();

      // At 40 ms.
      await tester.pump(const Duration(milliseconds: 40));
      final scale40 = tester
          .widget<ScaleTransition>(find.byKey(const Key('rail-popover-scale')))
          .scale
          .value;
      final expected40 =
          0.96 +
          (1.0 - 0.96) * OcSpring.pop.valueAt(const Duration(milliseconds: 40));
      expect(scale40, closeTo(expected40, 0.005));

      // At 120 ms (another 80 ms).
      await tester.pump(const Duration(milliseconds: 80));
      final scale120 = tester
          .widget<ScaleTransition>(find.byKey(const Key('rail-popover-scale')))
          .scale
          .value;
      final expected120 =
          0.96 +
          (1.0 - 0.96) *
              OcSpring.pop.valueAt(const Duration(milliseconds: 120));
      expect(scale120, closeTo(expected120, 0.005));

      await mouse.removePointer();
      await app.dispose(tester);
    });

    testWidgets('moving_between_icons_slides_without_reappearing', (
      tester,
    ) async {
      final app = await MockApp.pump(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);

      final devCenter = tester.getCenter(railItem('Opencord Dev'));
      final berlinCenter = tester.getCenter(railItem('Rust Berlin'));

      await mouse.moveTo(devCenter);
      await tester.pumpAndSettle();

      final y1 = tester.getCenter(find.byKey(ShellKeys.railPop)).dy;
      expect(y1, closeTo(devCenter.dy, 1.0));

      // Move away briefly (within 90 ms).
      await mouse.moveTo(const Offset(0, 0));
      await tester.pump(const Duration(milliseconds: 40));

      // Hover Rust Berlin.
      await mouse.moveTo(berlinCenter);
      await tester.pump();

      // Scale stays 1.0!
      final scale = tester
          .widget<ScaleTransition>(find.byKey(const Key('rail-popover-scale')))
          .scale
          .value;
      expect(scale, closeTo(1.0, 0.001));

      // Pump 40 ms into slide: y on paneOut.
      await tester.pump(const Duration(milliseconds: 40));
      final ySlide40 = tester.getCenter(find.byKey(ShellKeys.railPop)).dy;
      final progress40 = OcSpring.paneOut.valueAt(
        const Duration(milliseconds: 40),
      );
      final expectedSlide40 = y1 + (berlinCenter.dy - y1) * progress40;
      expect(ySlide40, closeTo(expectedSlide40, 2.0));

      await mouse.removePointer();
      await app.dispose(tester);
    });

    // Flutter 3.44's OverlayPortal puts its child under a semantics node it
    // grafts the popover onto. With the three floats under it, hovering the
    // rail left their semantics nodes orphaned in the real app
    // ('!child.attached'), so the portal sits beside them.
    testWidgets('the_floats_are_not_inside_the_popover_portal', (tester) async {
      final app = await MockApp.pump(tester);

      for (final key in [
        ServerRail.privateKey,
        ServerRail.serversKey,
        ServerRail.addKey,
      ]) {
        expect(
          find.descendant(
            of: find.byType(OverlayPortal),
            matching: find.byKey(key),
          ),
          findsNothing,
          reason: '$key',
        );
      }
      await app.dispose(tester);
    });

    testWidgets('the_popover_shows_with_the_semantics_tree_on', (tester) async {
      final semantics = tester.ensureSemantics();
      final app = await MockApp.pump(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(700, 400));

      await mouse.moveTo(tester.getCenter(railItem('Opencord Dev')));
      await tester.pumpAndSettle();
      final shown = find.byKey(ShellKeys.railPop).evaluate().length;
      final popover = tester.getRect(find.byKey(ShellKeys.railPop));
      final item = tester.getRect(railItem('Opencord Dev'));
      await mouse.moveTo(tester.getCenter(find.byKey(ServerRail.privateKey)));
      await tester.pumpAndSettle();
      await mouse.moveTo(const Offset(700, 400));
      await tester.pumpAndSettle();

      expect(shown, 1);
      expect(popover.center.dy, moreOrLessEquals(item.center.dy, epsilon: 1));
      expect(popover.left, greaterThan(item.right));
      expect(find.byKey(ShellKeys.railPop), findsNothing);
      expect(find.bySemanticsLabel('Private messages'), findsOneWidget);
      await mouse.removePointer();
      await app.dispose(tester);
      semantics.dispose();
    });

    testWidgets('leaving_hides_after_90_ms', (tester) async {
      final app = await MockApp.pump(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);

      await mouse.moveTo(tester.getCenter(railItem('Opencord Dev')));
      await tester.pumpAndSettle();
      expect(find.byKey(ShellKeys.railPop), findsOneWidget);

      // Move mouse away.
      await mouse.moveTo(const Offset(0, 0));
      await tester.pump();

      // At 80 ms: still visible (timer hasn't expired).
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.byKey(ShellKeys.railPop), findsOneWidget);
      final op80 = tester
          .widget<FadeTransition>(find.byKey(const Key('rail-popover-fade')))
          .opacity
          .value;
      expect(op80, 1.0);

      // Past 90 ms: timer fires, and ticker begins exit animation.
      await tester.pump(const Duration(milliseconds: 20));
      await tester.pump(const Duration(milliseconds: 20));
      expect(find.byKey(ShellKeys.railPop), findsOneWidget);
      final op120 = tester
          .widget<FadeTransition>(find.byKey(const Key('rail-popover-fade')))
          .opacity
          .value;
      expect(op120, lessThan(1.0));

      // At 180 ms: fully hidden.
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(find.byKey(ShellKeys.railPop), findsNothing);

      await mouse.removePointer();
      await app.dispose(tester);
    });

    testWidgets('dragging_hides_it', (tester) async {
      final app = await MockApp.pump(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);

      await mouse.moveTo(tester.getCenter(railItem('Opencord Dev')));
      await tester.pumpAndSettle();
      expect(find.byKey(ShellKeys.railPop), findsOneWidget);

      // Start drag on Homelab.
      final from = tester.getCenter(railItem('Homelab'));
      final to = tester.getCenter(railItem('Opencord Dev'));
      final dragGesture = await tester.startGesture(
        from,
        kind: PointerDeviceKind.mouse,
      );
      await dragGesture.moveBy(const Offset(0, 20));
      await tester.pump(const Duration(milliseconds: 50));

      // Popover is dismissed immediately when reorder starts.
      expect(find.byKey(ShellKeys.railPop), findsNothing);

      await dragGesture.moveTo(to);
      await tester.pump(const Duration(milliseconds: 50));
      await dragGesture.up();
      await tester.pumpAndSettle();

      await mouse.removePointer();
      await app.dispose(tester);
    });

    testWidgets('removing_the_server_removes_it', (tester) async {
      final app = await MockApp.pump(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);

      await mouse.moveTo(tester.getCenter(railItem('Homelab')));
      await tester.pumpAndSettle();
      expect(find.byKey(ShellKeys.railPop), findsOneWidget);

      // Remove the hovered server.
      await app.read(repositoryProvider).removeServer('homelab.local:7710');
      await tester.pumpAndSettle();

      expect(find.byKey(ShellKeys.railPop), findsNothing);

      await mouse.removePointer();
      await app.dispose(tester);
    });

    testWidgets('labels_stay_for_screen_readers', (tester) async {
      final app = await MockApp.pump(tester);

      final devSemantics = tester.getSemantics(railItem('Opencord Dev'));
      expect(devSemantics.label, contains('Opencord Dev'));
      expect(devSemantics.label, contains('Connected'));

      final privateSemantics = tester.getSemantics(railItem('Private'));
      expect(privateSemantics.label, 'Private messages');

      final addFinder = find.byWidgetPredicate(
        (w) => w is Hoverable && w.semanticLabel == 'Add a server',
      );
      expect(addFinder, findsOneWidget);

      await app.dispose(tester);
    });

    testWidgets('private_servers_and_add_each_float_on_their_own', (
      tester,
    ) async {
      // Fails if the three parts share one float again, if the gaps between
      // them aren't the shell's, or if the two ends stop being squares.
      final app = await MockApp.pump(tester);
      final rail = tester.getRect(find.byType(ServerRail));
      final private = tester.getRect(find.byKey(ServerRail.privateKey));
      final servers = tester.getRect(find.byKey(ServerRail.serversKey));
      final add = tester.getRect(find.byKey(ServerRail.addKey));

      expect(private.size, const Size(OcFloats.rail, OcFloats.rail));
      expect(add.size, const Size(OcFloats.rail, OcFloats.rail));
      expect(private.top, rail.top);
      expect(servers.top - private.bottom, OcFloats.gap);
      expect(add.top - servers.bottom, OcFloats.gap);
      expect(add.bottom, rail.bottom);

      // Each icon 8 from its float's edges, border included.
      final privateIcon = tester.getRect(
        find
            .descendant(
              of: railItem('Private'),
              matching: find.byType(TweenAnimationBuilder<double>),
            )
            .first,
      );
      expect(privateIcon.top - private.top, 8.0);
      expect(private.bottom - privateIcon.bottom, 8.0);
      final devIcon = tester.getRect(
        find
            .descendant(
              of: railItem('Opencord Dev'),
              matching: find.byType(TweenAnimationBuilder<double>),
            )
            .first,
      );
      expect(devIcon.top - servers.top, 8.0);

      // No rule any more: the gap divides them.
      final border = tester.element(find.byType(ServerRail)).oc.border;
      expect(
        find.descendant(
          of: find.byType(ServerRail),
          matching: find.byWidgetPredicate(
            (w) => w is ColoredBox && w.color == border,
          ),
        ),
        findsNothing,
      );

      await app.dispose(tester);
    });

    testWidgets('icons_badges_and_chips_sit_where_the_spec_has_them', (
      tester,
    ) async {
      final app = await MockApp.pump(tester);
      // Badges that arrive with the data pop in: measure them settled.
      await tester.pumpAndSettle();
      final railFloat = tester.getRect(find.byKey(ShellKeys.rail));
      Rect icon(String name) => tester.getRect(
        find
            .descendant(
              of: railItem(name),
              matching: find.byType(TweenAnimationBuilder<double>),
            )
            .first,
      );

      // Centred in the float, border included.
      expect(icon('Opencord Dev').left - railFloat.left, 8.0);
      expect(icon('Opencord Dev').width, 46.0);

      final dev = icon('Opencord Dev');
      final badge = tester.getRect(
        find.descendant(
          of: railItem('Opencord Dev'),
          matching: find.byType(UnreadBadge),
        ),
      );
      // New messages at the bottom right.
      expect(badge.bottom, dev.bottom + 4);
      expect(badge.right, dev.right + 4);

      final homelab = icon('Homelab');
      final chip = tester.getCenter(
        find.descendant(
          of: railItem('Homelab'),
          matching: find.byIcon(OcIcons.sync),
        ),
      );
      // Top right, where the speaker would be: 18 across, 4 out.
      expect(chip, homelab.topRight + const Offset(4 - 9, -4 + 9));

      await app.dispose(tester);
    });

    testWidgets('private_and_add_popovers_sit_on_their_own_items', (
      tester,
    ) async {
      final app = await MockApp.pump(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);

      final private = tester.getCenter(railItem('Private'));
      await mouse.moveTo(private);
      await tester.pumpAndSettle();
      expect(tester.getCenter(find.byKey(ShellKeys.railPop)).dy, private.dy);
      // The popover replaces the tooltip.
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('Private messages'), findsOneWidget);

      final add = find.byWidgetPredicate(
        (w) => w is Hoverable && w.semanticLabel == 'Add a server',
      );
      await mouse.moveTo(tester.getCenter(add));
      await tester.pumpAndSettle();
      expect(
        tester.getCenter(find.byKey(ShellKeys.railPop)).dy,
        tester.getCenter(add).dy,
      );

      await mouse.removePointer();
      await app.dispose(tester);
    });

    testWidgets('the_pill_grows_from_its_centre', (tester) async {
      final app = await MockApp.pump(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      final item = railItem('Homelab');
      final pill = find
          .descendant(of: item, matching: find.byType(AnimatedContainer))
          .first;

      await mouse.moveTo(tester.getCenter(item));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));

      final rect = tester.getRect(pill);
      expect(rect.height, greaterThan(0));
      expect(rect.height, lessThan(18));
      expect(rect.center.dy, closeTo(tester.getCenter(item).dy, 0.01));

      await mouse.removePointer();
      await app.dispose(tester);
    });

    testWidgets('private_has_no_pill_only_a_fill', (tester) async {
      // Fails if the private button grows the left pill when open or
      // hovered, or stops filling with the accent when open.
      final app = await MockApp.pump(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      final item = railItem('Private');
      final pill = find
          .descendant(of: item, matching: find.byType(AnimatedContainer))
          .first;

      app.read(navigationProvider.notifier).openHome();
      await mouse.moveTo(tester.getCenter(item));
      await tester.pumpAndSettle();

      expect(tester.getSize(pill).height, 0.0);
      expect(tester.widget<RailItemView>(item).selected, isTrue);
      final colors = tester.element(item).oc;
      final fill = tester.widget<AnimatedContainer>(
        find
            .descendant(of: item, matching: find.byType(AnimatedContainer))
            .at(1),
      );
      expect((fill.decoration! as BoxDecoration).color, colors.accent);

      await mouse.removePointer();
      await app.dispose(tester);
    });

    testWidgets('private_keeps_the_hovered_shape_at_rest', (tester) async {
      // Fails if the private button rounds off when nothing hovers it, while
      // a server icon still does.
      final app = await MockApp.pump(tester);
      double radius(String name) {
        final fill = tester.widget<AnimatedContainer>(
          find
              .descendant(
                of: railItem(name),
                matching: find.byType(AnimatedContainer),
              )
              .at(1),
        );
        final r = (fill.decoration! as BoxDecoration).borderRadius!;
        return (r as BorderRadius).topLeft.x;
      }

      expect(tester.widget<RailItemView>(railItem('Private')).selected, false);
      expect(radius('Private'), OcRadius.serverIconActive);
      expect(radius('Homelab'), OcRadius.serverIcon);

      await app.dispose(tester);
    });

    testWidgets('a_call_puts_a_speaker_top_right_green_only_in_front', (
      tester,
    ) async {
      // Fails if the speaker isn't at the top right, its badge isn't green
      // for the front tab's call, or stays green for a call in a tab behind.
      Future<Color?> speaker(RailVoice voice) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(OcColors.dark),
            home: Center(
              child: RailItemView(id: 'x', name: 'Opencord Dev', voice: voice),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final chip = find.byKey(const Key('rail-voice'));
        if (chip.evaluate().isEmpty) return null;
        final fill = find.descendant(
          of: chip,
          matching: find.byType(AnimatedContainer),
        );
        final ringed = tester.getRect(chip);
        final icon = tester.getRect(fill);
        final square = tester.getRect(
          find.byType(TweenAnimationBuilder<double>).first,
        );
        // The new messages badge's size and ring, as far out.
        expect(icon.size, const Size(18, 18));
        expect(icon.top, square.top - 4);
        expect(icon.right, square.right + 4);
        expect(ringed, icon.inflate(railBadgeRing));
        expect(
          (tester
                      .widget<Container>(
                        find
                            .descendant(
                              of: chip,
                              matching: find.byType(Container),
                            )
                            .first,
                      )
                      .decoration!
                  as BoxDecoration)
              .color,
          OcColors.dark.sidebar,
        );
        // One colour for the speaker either way.
        expect(
          tester
              .widget<Icon>(
                find.descendant(of: chip, matching: find.byType(Icon)),
              )
              .color,
          OcColors.dark.text,
        );
        final box =
            tester.widget<AnimatedContainer>(fill).decoration! as BoxDecoration;
        return box.color;
      }

      final colors = OcColors.dark;
      expect(await speaker(RailVoice.none), isNull);
      expect(await speaker(RailVoice.front), colors.live);
      expect(await speaker(RailVoice.background), colors.sidebar);
    });

    testWidgets('reconnecting_takes_the_speakers_place', (tester) async {
      // Fails if a disconnected server in a call shows the speaker, or both.
      Future<void> pump(RailConnection connection) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(OcColors.dark),
            home: Center(
              child: RailItemView(
                id: 'x',
                name: 'Opencord Dev',
                voice: RailVoice.front,
                connection: connection,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await pump(RailConnection.connecting);
      expect(find.byKey(const Key('rail-voice')), findsNothing);
      expect(find.byIcon(OcIcons.sync), findsOneWidget);
      final square = tester.getRect(
        find.byType(TweenAnimationBuilder<double>).first,
      );
      final chip = tester.getRect(find.byKey(const Key('rail-connection')));
      // 18 px inside a ring of the rail's colour.
      expect(chip.size, const Size.square(18 + 2 * railBadgeRing));
      expect(
        chip.topRight,
        square.topRight + const Offset(4 + railBadgeRing, -4 - railBadgeRing),
      );

      await pump(RailConnection.failed);
      expect(find.byIcon(OcIcons.error), findsOneWidget);
      expect(find.byKey(const Key('rail-voice')), findsNothing);

      await pump(RailConnection.connected);
      expect(find.byKey(const Key('rail-connection')), findsNothing);
      expect(find.byKey(const Key('rail-voice')), findsOneWidget);
    });

    testWidgets('badges_pop_in_and_shrink_away', (tester) async {
      // Fails if a badge appears or goes in one jump, or still animates under
      // reduced motion.
      Future<void> pump(int mentions, {bool reduced = false}) =>
          tester.pumpWidget(
            MediaQuery(
              data: MediaQueryData(disableAnimations: reduced),
              child: MaterialApp(
                theme: buildTheme(OcColors.dark),
                home: Center(
                  child: RailItemView(
                    id: 'x',
                    name: 'Opencord Dev',
                    mentions: mentions,
                  ),
                ),
              ),
            ),
          );
      final badge = find.byType(UnreadBadge);
      double scale() => tester
          .widget<ScaleTransition>(
            find.ancestor(of: badge, matching: find.byType(ScaleTransition)),
          )
          .scale
          .value;

      await pump(0);
      await pump(3);
      await tester.pump(const Duration(milliseconds: 16));
      expect(scale(), inExclusiveRange(0.5, 1.0));
      await tester.pumpAndSettle();
      expect(scale(), 1.0);

      await pump(0);
      await tester.pump(const Duration(milliseconds: 40));
      expect(badge, findsOneWidget, reason: 'it shrinks away first');
      expect(scale(), lessThan(1.0));
      await tester.pumpAndSettle();
      expect(badge, findsNothing);

      await pump(0, reduced: true);
      await pump(3, reduced: true);
      await tester.pump();
      expect(scale(), 1.0);
    });

    test('only_the_front_tabs_server_is_live', () {
      // Fails if a call in a tab behind counts as the front one, or a server
      // with no call gets a speaker.
      const calls = VoiceCallsState(
        frontTab: 2,
        byTab: {
          1: OwnCall(tabId: 1, serverKey: 'a', channelId: 1),
          2: OwnCall(tabId: 2, serverKey: 'b', channelId: 1),
        },
      );
      expect(railVoiceOf(calls, 'a'), RailVoice.background);
      expect(railVoiceOf(calls, 'b'), RailVoice.front);
      expect(railVoiceOf(calls, 'c'), RailVoice.none);
      // The front tab has no call: none is live.
      const behind = VoiceCallsState(
        frontTab: 3,
        byTab: {1: OwnCall(tabId: 1, serverKey: 'a', channelId: 1)},
      );
      expect(railVoiceOf(behind, 'a'), RailVoice.background);
    });

    testWidgets('coming_back_while_it_fades_brings_it_back', (tester) async {
      final app = await MockApp.pump(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      double opacity() => tester
          .widget<FadeTransition>(find.byKey(const Key('rail-popover-fade')))
          .opacity
          .value;

      for (final back in ['Opencord Dev', 'Rust Berlin']) {
        await mouse.moveTo(tester.getCenter(railItem('Opencord Dev')));
        await tester.pumpAndSettle();
        await mouse.moveTo(Offset.zero);
        await tester.pump();
        // Past the 90 ms wait, and part way through the 80 ms fade.
        await tester.pump(const Duration(milliseconds: 91));
        await tester.pump(const Duration(milliseconds: 30));
        expect(opacity(), lessThan(1.0));

        await mouse.moveTo(tester.getCenter(railItem(back)));
        await tester.pumpAndSettle();
        expect(find.byKey(ShellKeys.railPop), findsOneWidget, reason: back);
        expect(opacity(), 1.0, reason: back);
        expect(
          tester.getCenter(find.byKey(ShellKeys.railPop)).dy,
          tester.getCenter(railItem(back)).dy,
          reason: back,
        );
        await mouse.moveTo(Offset.zero);
        await tester.pumpAndSettle();
        expect(find.byKey(ShellKeys.railPop), findsNothing, reason: back);
      }

      await mouse.removePointer();
      await app.dispose(tester);
    });

    testWidgets('it_stays_hidden_all_through_a_drag', (tester) async {
      final app = await MockApp.pump(tester);
      final drag = await tester.startGesture(
        tester.getCenter(railItem('Homelab')),
        kind: PointerDeviceKind.mouse,
      );
      await drag.moveBy(const Offset(0, -30));
      await tester.pump(const Duration(milliseconds: 50));
      for (final over in ['Rust Berlin', 'Opencord Dev', 'Private']) {
        await drag.moveTo(tester.getCenter(railItem(over).first));
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byKey(ShellKeys.railPop), findsNothing, reason: over);
      }
      await drag.up();
      await tester.pumpAndSettle();

      await app.dispose(tester);
    });

    testWidgets('reduced_motion_takes_the_rail_to_zero', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      final app = await MockApp.pump(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);

      await mouse.moveTo(tester.getCenter(railItem('Opencord Dev')));
      await tester.pump();
      await tester.pump();
      expect(
        tester
            .widget<FadeTransition>(find.byKey(const Key('rail-popover-fade')))
            .opacity
            .value,
        1.0,
      );
      expect(
        tester
            .widget<ScaleTransition>(
              find.byKey(const Key('rail-popover-scale')),
            )
            .scale
            .value,
        1.0,
      );

      // No slide: it's on the next item at once.
      final rust = tester.getCenter(railItem('Rust Berlin'));
      await mouse.moveTo(rust);
      await tester.pump();
      await tester.pump();
      expect(tester.getCenter(find.byKey(ShellKeys.railPop)).dy, rust.dy);

      // The hover pill takes no time either.
      final pill = find
          .descendant(
            of: railItem('Rust Berlin'),
            matching: find.byType(AnimatedContainer),
          )
          .first;
      expect(tester.getSize(pill).height, 18.0);

      // The wait for the pointer stays; the fade doesn't.
      await mouse.moveTo(Offset.zero);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 91));
      await tester.pump();
      expect(find.byKey(ShellKeys.railPop), findsNothing);

      await mouse.removePointer();
      await app.dispose(tester);
    });

    testWidgets('private_and_add_have_their_lines', (tester) async {
      final app = await MockApp.pump(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);

      // Private popover.
      await mouse.moveTo(tester.getCenter(railItem('Private')));
      await tester.pumpAndSettle();

      final popFinder = find.byKey(ShellKeys.railPop);
      expect(popFinder, findsOneWidget);
      expect(
        find.descendant(of: popFinder, matching: find.text('Private messages')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: popFinder,
          matching: find.textContaining('friend request'),
        ),
        findsOneWidget,
      );

      // Add server popover.
      final addFinder = find.byWidgetPredicate(
        (w) => w is Hoverable && w.semanticLabel == 'Add a server',
      );
      await mouse.moveTo(tester.getCenter(addFinder));
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byKey(ShellKeys.railPop),
          matching: find.text('Add a server'),
        ),
        findsOneWidget,
      );

      await mouse.removePointer();
      await app.dispose(tester);
    });
  });
}
