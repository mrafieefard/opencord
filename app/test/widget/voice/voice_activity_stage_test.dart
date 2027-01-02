import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/model/plugins.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/settings/voice_view_prefs.dart';
import 'package:opencord/features/plugins/activity_tile.dart';
import 'package:opencord/features/plugins/plugin_area.dart';
import 'package:opencord/features/shell/shell_keys.dart';
import 'package:opencord/features/voice/strip_toggle.dart';
import 'package:opencord/features/voice/voice_dock.dart';
import 'package:opencord/features/voice/voice_fullscreen.dart';
import 'package:opencord/features/voice/voice_focus.dart';
import 'package:opencord/features/voice/voice_tile.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/widgets/oc_menu.dart';
import 'package:opencord_web_area/opencord_web_area.dart';

import '../../support/activities.dart';
import '../../support/app.dart';
import '../../support/floating_scenes.dart';

Finder _activity(int session) => find.byWidgetPredicate(
  (widget) => widget is ActivityTile && widget.session.id == session,
);

Finder _inActivity(int session, Finder finder) =>
    find.descendant(of: _activity(session), matching: finder);

Future<void> _settle(WidgetTester tester) async {
  for (var waited = 0; waited < 700; waited += 50) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// On the voice page in General, joined.
Future<MockApp> _onStage(WidgetTester tester) async {
  final app = await MockApp.pump(tester, size: const Size(1440, 900));
  await openVoicePage(SceneDriver(tester));
  return app;
}

/// Presses the tile's Open, then loads its page: the road is ActivityTile →
/// openActivitiesProvider → pluginViewProvider(ActivityPlace) →
/// MockRepository.openActivityView → the page. Returns the page's area.
Future<int> _open(
  WidgetTester tester,
  MockApp app,
  ActivitySession session,
) async {
  await tester.tap(_inActivity(session.id, find.text('Open')));
  await _settle(tester);
  final area = app.webAreas.areas.keys.last;
  app.webAreas.load(area);
  await _settle(tester);
  return area;
}

/// The channel header's Back to grid, there while an activity is large.
Future<void> _backToGrid(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Back to grid'));
  await _settle(tester);
}

/// The activity's page, drawn in its tile.
Finder _page(int session) => _inActivity(session, find.byType(WebArea));

String _viewIdOf(MockApp app, ActivitySession session) => app
    .read(pluginViewProvider(ActivityPlace(activityServer, session)))
    .viewId!;

void main() {
  // Road: MockRepository.startActivity → ActivitySessionStarted →
  // activitySessionsProvider → voiceTiles → the stage. Fails if the tile
  // goes before the people or doesn't come.
  testWidgets('a session adds a tile after the people', (tester) async {
    final app = await _onStage(tester);
    final people = find.byType(VoiceTileView).evaluate().length;
    expect(people, greaterThan(1));

    final session = await startPaint(tester, app);
    await _settle(tester);

    expect(_activity(session.id), findsOneWidget);
    expect(find.byType(VoiceTileView), findsNWidgets(people));
    // Last in reading order: below, or right of, every person and screen.
    final activity = tester.getRect(_activity(session.id));
    for (final element in find.byType(VoiceTileView).evaluate()) {
      final tile = tester.getRect(find.byWidget(element.widget));
      expect(
        tile.top < activity.top - 1 ||
            ((tile.top - activity.top).abs() < 1 && tile.left < activity.left),
        isTrue,
        reason: '$tile comes before $activity',
      );
    }
    await app.dispose(tester);
  });

  // Road: ActivityTile's Open → openActivitiesProvider and
  // voiceFocusProvider → PluginArea in the large tile → the mock's view →
  // its page, drawn once it loads and taking its own presses.
  testWidgets('Open shows the plugin\'s screen large', (tester) async {
    final app = await _onStage(tester);
    final session = await startPaint(tester, app);
    await _settle(tester);
    expect(_inActivity(session.id, find.byType(PluginArea)), findsNothing);

    final area = await _open(tester, app, session);

    expect(app.read(openActivitiesProvider), {session.id});
    expect(_page(session.id), findsOneWidget);
    expect(tester.widget<ActivityTile>(_activity(session.id)).focused, isTrue);
    // "Full by 9": a screen's height, and the whole width, not its shape.
    final size = tester.getSize(_activity(session.id));
    final focusArea = tester.getSize(find.byKey(ShellKeys.tiles).first);
    expect(size.width, closeTo(focusArea.width, 1));
    expect(size.height, greaterThan(400));
    expect(size.height, lessThanOrEqualTo(size.width * 9 / 16 + 0.5));
    for (final element in find.byType(VoiceTileView).evaluate()) {
      expect((element.widget as VoiceTileView).small, isTrue);
    }
    expect(app.webAreas.areas[area]!.interactive, isTrue);
    expect(app.webAreas.areas[area]!.bottomRadius, OcRadius.tile - 1);
    expect(app.webAreas.areas[area]!.topRadius, OcRadius.tile - 1);
    // No title bar: the page is the tile, inside its border.
    expect(
      tester.getRect(_page(session.id)),
      tester.getRect(_activity(session.id)).deflate(1),
    );
    expect(_inActivity(session.id, find.text('Back to grid')), findsNothing);
    // What the bar did is in the channel's header.
    expect(find.byTooltip('Back to grid'), findsOneWidget);
    expect(find.byTooltip('Close activity'), findsOneWidget);
    await app.dispose(tester);
  });

  // Road: the header's Back to grid → the stage's grid layout, the opened
  // tile one of the tiles → PluginArea with `large` off →
  // setFrame(interactive: false); a press on it → voiceFocusProvider.
  testWidgets(
    'in the grid it is a tile like the others, a press makes it large',
    (tester) async {
      final app = await _onStage(tester);
      final session = await startPaint(tester, app);
      await _settle(tester);
      final area = await _open(tester, app, session);
      final call = callOf(app);
      final focus = voiceFocusProvider((
        server: call.server,
        channel: call.channel,
      ));

      await _backToGrid(tester);

      expect(app.read(focus), isNull);
      // A person's 16:10 tile, not a row across the stage.
      final tile = tester.getSize(_activity(session.id));
      expect(tile.width / tile.height, closeTo(16 / 10, 0.02));
      expect(tile, tester.getSize(find.byType(VoiceTileView).first));
      // The native view would hide the call's controls: it ends above them.
      expect(
        tester.getRect(_activity(session.id)).bottom,
        lessThanOrEqualTo(tester.getRect(find.byKey(ShellKeys.dock)).top),
      );
      // No button to make it large: the whole tile does it.
      expect(_inActivity(session.id, find.text('Make large')), findsNothing);
      expect(
        _inActivity(session.id, find.byTooltip('Make large')),
        findsNothing,
      );
      expect(_inActivity(session.id, find.text('Close')), findsNothing);
      expect(find.byTooltip('Back to grid'), findsNothing);
      expect(find.byTooltip('Close activity'), findsNothing);
      expect(
        tester.getRect(_page(session.id)),
        tester.getRect(_activity(session.id)).deflate(1),
      );
      // The page runs and shows, and takes no press.
      expect(app.webAreas.areas[area]!.visible, isTrue);
      expect(app.webAreas.areas[area]!.interactive, isFalse);

      await tester.tapAt(
        tester.getRect(_page(session.id)).topCenter + const Offset(0, 20),
      );
      await _settle(tester);

      expect(app.read(focus), (userId: 0, screen: false, session: session.id));
      expect(app.webAreas.areas[area]!.interactive, isTrue);
      expect(app.webAreas.areas.keys, [area]);
      expect(app.repository.closedViews, isEmpty);
      await app.dispose(tester);
    },
  );

  // Road: the pointer enters the opened activity → DockQuietZone →
  // VoiceDockActivityNotifier.setPointerInQuietZone → the dock hides, and
  // the pointer's moves over the activity no longer show it; anywhere else,
  // the strip under the activity included, they do.
  testWidgets('the controls stay away while the pointer is on the activity', (
    tester,
  ) async {
    final app = await _onStage(tester);
    final session = await startPaint(tester, app);
    await _settle(tester);
    await _open(tester, app, session);
    double dockOpacity() => tester
        .widget<Opacity>(
          find
              .ancestor(
                of: find.byKey(ShellKeys.dock),
                matching: find.byType(Opacity),
              )
              .first,
        )
        .opacity;
    final activity = tester.getRect(_activity(session.id));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);

    // Somewhere else, the dock shows.
    await mouse.addPointer(location: const Offset(700, 10));
    await mouse.moveTo(const Offset(705, 12));
    await _settle(tester);
    expect(dockOpacity(), 1.0);

    // On the activity it goes at once, and moving there keeps it away.
    await mouse.moveTo(activity.center);
    await _settle(tester);
    expect(dockOpacity(), 0.0);
    await mouse.moveTo(activity.center + const Offset(20, 10));
    await _settle(tester);
    expect(dockOpacity(), 0.0);

    // Under the activity it comes back.
    await mouse.moveTo(Offset(activity.center.dx, activity.bottom + 6));
    await _settle(tester);
    expect(dockOpacity(), 1.0);
    await app.dispose(tester);
  });

  // Road: a stage wider than 16:9 → the large activity keeps the height a
  // 16:9 window would have there and takes the whole width.
  testWidgets('on a wide stage the activity is taller than wide by less', (
    tester,
  ) async {
    final app = await MockApp.pump(tester, size: const Size(1800, 760));
    await openVoicePage(SceneDriver(tester));
    final session = await startPaint(tester, app);
    await _settle(tester);
    await _open(tester, app, session);

    final size = tester.getSize(_activity(session.id));
    expect(size.width / size.height, greaterThan(16 / 9 + 0.3));
    expect(
      size.width,
      closeTo(tester.getSize(find.byKey(ShellKeys.tiles).first).width, 1),
    );
    await app.dispose(tester);
  });

  // Fails if the members button keeps a band of its own between the activity
  // and the others, or is drawn over the activity's page, or a black shade lies
  // behind it with the others hidden.
  testWidgets('the members button is in the middle of the others, no shade', (
    tester,
  ) async {
    final app = await _onStage(tester);
    final session = await startPaint(tester, app);
    await _settle(tester);
    await _open(tester, app, session);

    // Shown, the button lies at the top middle of the others' row: nothing is
    // kept for it.
    final row = tester.getRect(find.byKey(const ValueKey('strip')));
    final inRow = tester.getRect(find.byTooltip('Hide members'));
    expect(inRow.center.dx, moreOrLessEquals(row.center.dx, epsilon: 1));
    expect(inRow.top, moreOrLessEquals(row.top + 8, epsilon: 1));

    for (final tooltip in ['Hide members', 'Show members']) {
      final activity = tester.getRect(_activity(session.id));
      final button = tester.getRect(find.byTooltip(tooltip));
      expect(
        button.top,
        greaterThanOrEqualTo(activity.bottom),
        reason: tooltip,
      );
      final shade = tester.widget<AnimatedOpacity>(
        find.descendant(
          of: find.byType(DockShade),
          matching: find.byType(AnimatedOpacity),
        ),
      );
      expect(shade.opacity, 0.0, reason: tooltip);
      await tester.tap(find.byTooltip(tooltip));
      await _settle(tester);
    }
    await app.dispose(tester);
  });

  // Fails if the members button moves with the activity's edge: it stays
  // where a camera's or a screen's is.
  testWidgets('with the members hidden the button is where media has it', (
    tester,
  ) async {
    final app = await _onStage(tester);
    final session = await startPaint(tester, app);
    await _settle(tester);

    // A person large, the others hidden.
    final person = find.byType(VoiceTileView).first;
    await tester.tapAt(tester.getRect(person).topCenter + const Offset(0, 3));
    await _settle(tester);
    await tester.tap(find.byTooltip('Hide members'));
    await _settle(tester);
    final mediaButton = tester.getRect(find.byTooltip('Show members'));
    await tester.tap(find.byTooltip('Show members'));
    await _settle(tester);
    // Pressing the large person again goes back to the grid.
    await tester.tapAt(tester.getRect(person).center);
    await _settle(tester);

    await _open(tester, app, session);
    await tester.tap(find.byTooltip('Hide members'));
    await _settle(tester);

    final button = tester.getRect(find.byTooltip('Show members'));
    final page = tester.getRect(_activity(session.id));
    expect(button.top, moreOrLessEquals(mediaButton.top, epsilon: 1));
    expect(page.bottom, lessThanOrEqualTo(button.top));
    await app.dispose(tester);
  });

  // Road: fullscreen → an opened activity's stage runs down to the window's
  // bottom, under the dock and the others → the pointer on it keeps them
  // away → at its bottom they come back over it.
  testWidgets('fullscreen an activity runs under the controls, which come at '
      'the window\'s bottom edge', (tester) async {
    final app = await _onStage(tester);
    final session = await startPaint(tester, app);
    await _settle(tester);
    await _open(tester, app, session);
    final normal = tester.getRect(_activity(session.id));

    app.container.read(voiceFullscreenProvider.notifier).enter();
    await _settle(tester);
    final full = tester.getRect(_activity(session.id));
    final main = tester.getRect(find.byKey(ShellKeys.main));
    // Down to the page's bottom, where the dock and the others are.
    expect(full.bottom, greaterThan(normal.bottom + 60));
    expect(full.bottom, greaterThan(main.bottom - 16));
    expect(full.width, greaterThan(normal.width));

    bool dockIgnored() => tester
        .widget<IgnorePointer>(
          find
              .ancestor(
                of: find.byKey(ShellKeys.dock),
                matching: find.byType(IgnorePointer),
              )
              .first,
        )
        .ignoring;
    double othersOpacity() => tester
        .widget<AnimatedOpacity>(
          find
              .descendant(
                of: find.byType(DockOverlay),
                matching: find.byType(AnimatedOpacity),
              )
              .first,
        )
        .opacity;

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: full.center);
    // Over the page, even at its bottom, the controls stay away.
    await mouse.moveTo(full.center + const Offset(4, 4));
    await _settle(tester);
    expect(dockIgnored(), isTrue);
    expect(othersOpacity(), 0.0);
    await mouse.moveTo(Offset(full.center.dx, full.bottom - 6));
    await _settle(tester);
    expect(dockIgnored(), isTrue);

    // On the window's bottom edge, in the frame outside the page, they come.
    final edge = Offset(full.center.dx, 900 - 3);
    await mouse.moveTo(edge);
    await tester.pump(const Duration(milliseconds: 400));
    expect(dockIgnored(), isFalse);
    expect(othersOpacity(), 1.0);

    // Off the edge but still in reach of the controls, they wait for the
    // pointer to get to them...
    final inReach = Offset(full.left + 20, 900 - 50);
    await mouse.moveTo(inReach);
    await tester.pump(const Duration(milliseconds: 1500));
    expect(dockIgnored(), isFalse);
    // ...and go when it doesn't.
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump(const Duration(milliseconds: 300));
    expect(dockIgnored(), isTrue);

    // Up on the dock they stay (it is held); back on the page, far from them,
    // they go at once.
    await mouse.moveTo(edge);
    await tester.pump(const Duration(milliseconds: 400));
    await mouse.moveTo(tester.getCenter(find.byKey(ShellKeys.dock)));
    await tester.pump(const Duration(milliseconds: 2500));
    expect(dockIgnored(), isFalse);
    await mouse.moveTo(full.center);
    await tester.pump(const Duration(milliseconds: 50));
    expect(dockIgnored(), isTrue);
    await app.dispose(tester);
  });

  // Road: the pointer on the opened activity hides the dock and the strip's
  // toggle → the toggle's own hit area, above the activity, takes the pointer
  // off it → the dock and the toggle come back under it → a press hides the
  // others.
  testWidgets('the members toggle can be reached from the activity', (
    tester,
  ) async {
    final app = await _onStage(tester);
    final session = await startPaint(tester, app);
    await _settle(tester);
    await _open(tester, app, session);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    final activity = tester.getRect(_activity(session.id));
    await mouse.addPointer(location: activity.center);
    await mouse.moveTo(activity.center + const Offset(5, 5));
    await _settle(tester);
    final toggle = find.byKey(const ValueKey('strip-toggle'));
    double toggleOpacity() => tester
        .widget<AnimatedOpacity>(
          find.descendant(of: toggle, matching: find.byType(AnimatedOpacity)),
        )
        .opacity;
    expect(toggleOpacity(), 0.0);

    // Under the activity: it is there to press.
    final button = tester.getCenter(find.byTooltip('Hide members'));
    await mouse.moveTo(button);
    await _settle(tester);
    expect(toggleOpacity(), 1.0);

    await tester.tapAt(button);
    await _settle(tester);
    expect(find.byTooltip('Show members'), findsOneWidget);
    await app.dispose(tester);
  });

  // The two buttons are in the channel's header: among the call's controls
  // they pushed Disconnect off the narrowest window, and those controls hide
  // by themselves.
  testWidgets('large in the narrowest window, nothing is pushed off', (
    tester,
  ) async {
    final app = await MockApp.pump(tester, size: const Size(940, 560));
    await openVoicePage(SceneDriver(tester));
    final session = await startPaint(tester, app);
    await _settle(tester);

    await _open(tester, app, session);

    expect(tester.takeException(), isNull);
    final dock = find.byKey(ShellKeys.dock);
    expect(
      tester
          .getRect(
            find.descendant(
              of: find.byKey(ShellKeys.dock),
              matching: find.bySemanticsLabel('Disconnect'),
            ),
          )
          .right,
      lessThanOrEqualTo(tester.getRect(dock).right),
    );
    for (final name in ['Back to grid', 'Close activity']) {
      final button = find.byTooltip(name);
      expect(find.descendant(of: dock, matching: button), findsNothing);
      expect(button.hitTestable(), findsOneWidget);
      expect(
        tester.getRect(button).bottom,
        lessThanOrEqualTo(tester.getRect(_activity(session.id)).top),
      );
    }
    await app.dispose(tester);
  });

  // With only video shown there's nobody in the strip, so the large view
  // would reach the controls.
  testWidgets('alone on the stage it still leaves the controls clear', (
    tester,
  ) async {
    final app = await MockApp.pump(tester, size: const Size(1440, 900));
    // Nobody else in the call, and I send no video.
    app.repository
        .mockServer(activityServer)
        .voice
        .values
        .forEach((participants) => participants.clear());
    await openVoicePage(SceneDriver(tester));
    app.read(voiceViewPrefsProvider.notifier).toggleHideNonVideo();
    final session = await startPaint(tester, app);
    await _settle(tester);

    await _open(tester, app, session);

    expect(find.byType(VoiceTileView), findsNothing);
    expect(
      tester.getRect(_activity(session.id)).bottom,
      lessThanOrEqualTo(tester.getRect(find.byKey(ShellKeys.dock)).top),
    );
    await app.dispose(tester);
  });

  // Road: a right press on the small tile → showOcMenu → Close →
  // openActivitiesProvider without the id.
  testWidgets('a right press on the small one closes it', (tester) async {
    final app = await _onStage(tester);
    final session = await startPaint(tester, app);
    await _settle(tester);
    await _open(tester, app, session);
    final viewId = _viewIdOf(app, session);
    await _backToGrid(tester);
    final call = callOf(app);

    await tester.tapAt(
      tester.getRect(_page(session.id)).topCenter + const Offset(0, 20),
      buttons: kSecondaryButton,
    );
    await _settle(tester);
    // The menu, not the large view.
    expect(
      app.read(
        voiceFocusProvider((server: call.server, channel: call.channel)),
      ),
      isNull,
    );
    await tester.tap(
      find.descendant(
        of: find.byType(OcMenuPanel),
        matching: find.text('Close'),
      ),
    );
    await _settle(tester);

    expect(app.repository.closedViews, [viewId]);
    expect(app.read(openActivitiesProvider), isEmpty);
    expect(_inActivity(session.id, find.text('Open')), findsOneWidget);
    await app.dispose(tester);
  });

  // Road: a person's tile focused → the activity's tile goes to the strip
  // with `small`, a 16:9 screen → its page is drawn there, live but taking no
  // press; a press focuses it and the same page takes the input.
  testWidgets('in the strip an opened activity shows its page', (tester) async {
    final app = await _onStage(tester);
    final session = await startPaint(tester, app);
    await _settle(tester);
    final area = await _open(tester, app, session);
    final viewId = _viewIdOf(app, session);

    final person = find.byType(VoiceTileView).first;
    await tester.tapAt(tester.getRect(person).topCenter + const Offset(0, 3));
    await _settle(tester);

    final tile = tester.widget<ActivityTile>(_activity(session.id));
    expect(tile.small, isTrue);
    // The shape of a screen, and the same page as before.
    final preview = tester.getSize(_activity(session.id));
    expect(preview.width / preview.height, closeTo(16 / 9, 0.02));
    expect(_inActivity(session.id, find.byType(PluginArea)), findsOneWidget);
    expect(app.webAreas.areas.keys, [area]);
    expect(_inActivity(session.id, find.text('Open')), findsNothing);
    expect(_inActivity(session.id, find.text('Close')), findsNothing);
    // Someone else is large: the header has nothing of the activity's.
    expect(find.byTooltip('Back to grid'), findsNothing);
    expect(find.byTooltip('Close activity'), findsNothing);
    expect(app.webAreas.areas[area]!.disposed, isFalse);

    // Pressing it in the strip focuses it, and it takes the input. Near
    // its top: the control bar lies over the bottom of the stage.
    // The row scrolls when the others don't all fit.
    await tester.ensureVisible(_activity(session.id));
    await _settle(tester);
    // Not at the middle, where the members button lies.
    await tester.tapAt(
      tester.getRect(_activity(session.id)).topLeft + const Offset(12, 40),
    );
    await _settle(tester);
    expect(tester.widget<ActivityTile>(_activity(session.id)).focused, isTrue);
    expect(_page(session.id), findsOneWidget);
    expect(app.webAreas.areas.keys, [area]);
    expect(_viewIdOf(app, session), viewId);
    expect(app.repository.closedViews, isEmpty);
    await app.dispose(tester);
  });

  // Road: the header's Close activity → openActivitiesProvider without the id →
  // pluginViewProvider disposed → MockRepository.closeView. The session
  // stays in activitySessionsProvider, and its tile in the grid offers Open.
  testWidgets('Close closes my view and leaves the tile', (tester) async {
    final app = await _onStage(tester);
    final session = await startPaint(tester, app);
    await _settle(tester);
    final area = await _open(tester, app, session);
    final viewId = _viewIdOf(app, session);

    await tester.tap(find.byTooltip('Close activity'));
    await _settle(tester);

    expect(app.repository.closedViews, [viewId]);
    expect(app.webAreas.areas[area]!.disposed, isTrue);
    expect(tester.widget<ActivityTile>(_activity(session.id)).focused, isFalse);
    expect(find.byTooltip('Close activity'), findsNothing);
    expect(app.read(openActivitiesProvider), isEmpty);
    expect(
      app.read(activitySessionsProvider(activityServer)),
      contains(session.id),
    );
    expect(_inActivity(session.id, find.text('Open')), findsOneWidget);
    expect(_inActivity(session.id, find.byType(PluginArea)), findsNothing);
    await app.dispose(tester);
  });

  // Review focus 5. Road: openActivitiesProvider keeps the view and its
  // page while the app shows #general (no PluginArea anywhere); the voice
  // page draws the same page again, never a reloaded one.
  testWidgets('an open activity survives leaving the voice page', (
    tester,
  ) async {
    final app = await _onStage(tester);
    final scene = SceneDriver(tester);
    final session = await startPaint(tester, app);
    await _settle(tester);
    final area = await _open(tester, app, session);
    final viewId = _viewIdOf(app, session);

    await scene.pickInLeft('general');
    await _settle(tester);
    expect(find.byType(PluginArea), findsNothing);
    expect(app.webAreas.areas[area]!.disposed, isFalse);

    await scene.pickInLeft('General');
    await _settle(tester);

    expect(_viewIdOf(app, session), viewId);
    expect(_page(session.id), findsOneWidget);
    expect(app.webAreas.areas.keys, [area]);
    expect(app.webAreas.calls.where((c) => c == 'reload:$area'), isEmpty);
    expect(app.repository.closedViews, isEmpty);
    await app.dispose(tester);
  });

  // Road: VoiceSessionNotifier.leave → openActivitiesProvider emptied →
  // pluginViewProvider disposed → MockRepository.closeView.
  testWidgets('leaving the call closes the opened activities', (tester) async {
    final app = await _onStage(tester);
    final session = await startPaint(tester, app);
    await _settle(tester);
    await _open(tester, app, session);
    final viewId = _viewIdOf(app, session);

    await app.read(voiceSessionProvider.notifier).leave();
    await _settle(tester);

    expect(app.read(openActivitiesProvider), isEmpty);
    expect(app.repository.closedViews, contains(viewId));
    await app.dispose(tester);
  });

  // Road: MockRepository.endActivity → ActivitySessionEnded →
  // activitySessionsProvider → the stage drops the tile and its focus;
  // openActivitiesProvider prunes the id.
  testWidgets('an ended activity\'s tile goes, and focus with it', (
    tester,
  ) async {
    final app = await _onStage(tester);
    final session = await startPaint(tester, app);
    await _settle(tester);
    await _open(tester, app, session);
    expect(tester.widget<ActivityTile>(_activity(session.id)).focused, isTrue);

    await app.repository.endActivity(activityServer, session.id);
    await _settle(tester);

    expect(_activity(session.id), findsNothing);
    expect(app.read(openActivitiesProvider), isEmpty);
    for (final element in find.byType(VoiceTileView).evaluate()) {
      final tile = element.widget as VoiceTileView;
      expect(tile.small || tile.focused, isFalse);
    }
    await app.dispose(tester);
  });
}
