import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/features/desktop/installation.dart';
import 'package:opencord/features/shell/shell_keys.dart';
import 'package:opencord/features/updates/restart_handoff.dart';
import 'package:opencord/features/updates/update_service.dart';
import 'package:opencord/features/updates/update_square.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';

import '../../support/app.dart';
import '../../support/fake_updates.dart';

const _version = '0.0.2-beta.6';

/// The rail's height plus the room the square takes: the square's float
/// and the gap above it.
const _squareRoom = OcFloats.gap + OcFloats.rail;

void main() {
  late Directory root;
  late FakeUpdateInstallation installation;
  late FakeRestartHandoff handoff;

  setUp(() => root = Directory.systemTemp.createTempSync('updates'));
  tearDown(() => root.deleteSync(recursive: true));

  Future<MockApp> pump(WidgetTester tester) {
    installation = FakeUpdateInstallation(root: root, features: const {});
    handoff = FakeRestartHandoff();
    return MockApp.pump(
      tester,
      platform: TargetPlatform.linux,
      overrides: [
        installationProvider.overrideWithValue(installation),
        restartHandoffProvider.overrideWithValue(handoff),
      ],
    );
  }

  double railHeight(WidgetTester tester) =>
      tester.getSize(find.byKey(ShellKeys.rail)).height;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 90; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  testWidgets('no_square_without_a_waiting_update', (tester) async {
    // Fails if `UpdateSquare` keeps its room, or shows, with nothing
    // waiting.
    final app = await pump(tester);
    expect(find.byKey(UpdateSquare.floatKey), findsNothing);
    expect(
      tester.getSize(find.byType(UpdateSquare)).height,
      0,
      reason: 'it takes no room',
    );
    await app.dispose(tester);
  });

  testWidgets('the_square_arrives_when_ready', (tester) async {
    // Fails if the square doesn't watch `updateReadyProvider`, or if its
    // room follows the spring's bounce: the rail would shrink past its
    // final height and grow back.
    final app = await pump(tester);
    final full = railHeight(tester);

    app.read(updateReadyProvider.notifier).set(_version);
    final heights = <double>[];
    for (var i = 0; i < 90; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      heights.add(railHeight(tester));
    }
    final end = full - _squareRoom;
    expect(heights.last, end);
    expect(heights.reduce((a, b) => a < b ? a : b), end);
    // It moves on a spring, not in one jump.
    expect(heights.where((h) => h > end && h < full), isNotEmpty);

    final square = tester.getRect(find.byKey(UpdateSquare.floatKey));
    final rail = tester.getRect(find.byKey(ShellKeys.rail));
    expect(square.size, const Size(OcFloats.rail, OcFloats.rail));
    expect(square.top - rail.bottom, OcFloats.gap);
    expect(square.left, rail.left);

    // A track switch clears it: it folds and gives the room back.
    app.read(updateReadyProvider.notifier).set(null);
    await settle(tester);
    expect(find.byKey(UpdateSquare.floatKey), findsNothing);
    expect(railHeight(tester), full);
    await app.dispose(tester);
  });

  /// The arrow as drawn: its opacity (every `Opacity` above it in the
  /// square) and how far its centre sits below the tile's.
  (double, double) arrow(WidgetTester tester) {
    final icon = find.descendant(
      of: find.byKey(UpdateSquare.floatKey),
      matching: find.byType(Icon),
    );
    var opacity = 1.0;
    for (final element
        in find.ancestor(of: icon, matching: find.byType(Opacity)).evaluate()) {
      opacity *= (element.widget as Opacity).opacity;
    }
    final tile = find
        .descendant(
          of: find.byKey(UpdateSquare.floatKey),
          matching: find.byType(Container),
        )
        .first;
    final shift = tester.getCenter(icon).dy - tester.getCenter(tile).dy;
    return (opacity, shift);
  }

  /// The tile's own colour, under the wash.
  Color? tile(WidgetTester tester) {
    final box = tester.widget<Container>(
      find
          .descendant(
            of: find.byKey(UpdateSquare.floatKey),
            matching: find.byType(Container),
          )
          .first,
    );
    return (box.decoration! as BoxDecoration).color;
  }

  testWidgets('the arrow drops in once the square is in', (tester) async {
    // Fails if the arrow doesn't redraw as it drops (it stays hidden), or
    // drops at once with the square.
    final app = await pump(tester);
    app.read(updateReadyProvider.notifier).set(_version);
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 300));
    expect(arrow(tester).$1, 0, reason: 'hidden while the square rises');

    await settle(tester);
    expect(arrow(tester), (1.0, 0.0));
    await app.dispose(tester);
  });

  testWidgets('hover deepens the tile and drops the arrow 2 px', (
    tester,
  ) async {
    // Fails if the tile doesn't redraw on hover, or takes another colour
    // than the theme's `selected`.
    final app = await pump(tester);
    app.read(updateReadyProvider.notifier).set(_version);
    await settle(tester);
    expect(tile(tester), OcColors.light.hover);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.byKey(UpdateSquare.floatKey)));
    await settle(tester);
    expect(tile(tester), OcColors.light.selected);
    expect(arrow(tester).$2, closeTo(2, 1e-6));
    await app.dispose(tester);
  });

  testWidgets('hover_shows_the_popover_with_the_version', (tester) async {
    // Fails if hovering the square doesn't show `RailPopover(id: 'update')`
    // or its case has other words.
    final app = await pump(tester);
    app.read(updateReadyProvider.notifier).set(_version);
    await settle(tester);
    expect(find.text('Update ready'), findsNothing);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.byKey(UpdateSquare.floatKey)));
    await settle(tester);
    expect(find.text('Update ready'), findsOneWidget);
    expect(find.text('Click to restart on $_version'), findsOneWidget);
    final fade = tester.widget<FadeTransition>(
      find.byKey(UpdateSquare.popoverKey),
    );
    expect(
      fade.opacity.value,
      1,
      reason: 'the popover is seen, not just built',
    );

    await mouse.moveTo(const Offset(700, 400));
    await settle(tester);
    expect(find.text('Update ready'), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('enter_activates_it', (tester) async {
    // Fails if the square's shortcuts leave out Enter or Space, or handle
    // other keys too.
    final app = await pump(tester);
    app.read(updateReadyProvider.notifier).set(_version);
    await settle(tester);

    Future<bool> press(LogicalKeyboardKey key) async {
      handoff.restarts.clear();
      Focus.of(
        tester.element(find.byKey(UpdateSquare.floatKey)),
      ).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(key);
      await tester.pump();
      return handoff.restarts.isNotEmpty;
    }

    expect(await press(LogicalKeyboardKey.enter), isTrue);
    expect(await press(LogicalKeyboardKey.space), isTrue);
    expect(await press(LogicalKeyboardKey.keyA), isFalse);
    await app.dispose(tester);
  });

  testWidgets('a click activates it', (tester) async {
    // Fails if the square's tap does nothing.
    final app = await pump(tester);
    app.read(updateReadyProvider.notifier).set(_version);
    await settle(tester);
    await tester.tap(find.byKey(UpdateSquare.floatKey));
    await tester.pump();
    expect(handoff.restarts, [_version]);
    await app.dispose(tester);
  });

  testWidgets('reduced_motion_lands_it_in_one_frame', (tester) async {
    // Fails if `_onReady` doesn't pass `reduced:` to the arrival spring, or
    // leaves the arrow on its 380 ms timer, with reduce motion on.
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final app = await pump(tester);
    final full = railHeight(tester);

    app.read(updateReadyProvider.notifier).set(_version);
    await tester.pump();
    await tester.pump();
    expect(railHeight(tester), full - _squareRoom);
    final (opacity, _) = arrow(tester);
    expect(opacity, 1);

    app.read(updateReadyProvider.notifier).set(null);
    await tester.pump();
    await tester.pump();
    expect(find.byKey(UpdateSquare.floatKey), findsNothing);
    expect(railHeight(tester), full);
    await app.dispose(tester);
  });

  testWidgets('a_restart_that_fails_says_why', (tester) async {
    // Fails if the square's restart lets the launcher's
    // `ProcessException` through instead of saying it in a toast.
    final app = await pump(tester);
    handoff.error = const ProcessException(
      '/nowhere/opencord',
      [],
      'No such file or directory',
    );
    app.read(updateReadyProvider.notifier).set(_version);
    await settle(tester);
    await tester.tap(find.byKey(UpdateSquare.floatKey));
    await tester.pump();
    await tester.pump();
    expect(
      find.text("Couldn't restart: No such file or directory"),
      findsOneWidget,
    );
    await app.dispose(tester);
  });

  testWidgets('its_semantics_label', (tester) async {
    // Fails if the label differs from the design's words.
    final semantics = tester.ensureSemantics();
    final app = await pump(tester);
    app.read(updateReadyProvider.notifier).set(_version);
    await settle(tester);
    expect(
      find.bySemanticsLabel('Update ready. Restart to update to $_version.'),
      findsOneWidget,
    );
    await app.dispose(tester);
    semantics.dispose();
  });
}
