import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/model/channel.dart';
import 'package:opencord/core/model/misc.dart';
import 'package:opencord/core/model/plugins.dart';
import 'package:opencord/core/providers/activity_sessions.dart';
import 'package:opencord/core/providers/plugin_views.dart';
import 'package:opencord/features/plugins/plugin_area.dart';
import 'package:opencord_web_area/opencord_web_area.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_theme.dart';

import '../../support/app.dart';

const _serverKey = 'opencord.example:7710';

/// Joins the mock server's General call and starts its registered `paint`
/// activity there, as the picker does: the session comes back from
/// `startActivity`, and the same session reaches [activitySessionsProvider]
/// through the started event.
Future<ActivitySession> _startPaint(WidgetTester tester, MockApp app) async {
  final server = app.repository.mockServer(_serverKey);
  final generalVoice = server.channels.values.firstWhere(
    (channel) => channel.kind == ChannelKind.voice && channel.name == 'General',
  );
  final paint = server.pluginActivities.firstWhere(
    (activity) => activity.activityKey == 'paint',
  );
  await app.repository.joinVoice(_serverKey, generalVoice.id);
  final session = await app.repository.startActivity(
    _serverKey,
    generalVoice.id,
    paint.pluginId,
    paint.activityKey,
  );
  await tester.pump();
  return session;
}

/// One [PluginArea] for [place] in the app's container, with [paused]
/// driven from outside, as the stage's tile will drive it.
Future<void> _pumpArea(
  WidgetTester tester,
  MockApp app,
  ViewPlaceRef place, {
  ValueNotifier<bool>? paused,
}) async {
  final pausedValue = paused ?? ValueNotifier(false);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: app.container,
      child: MaterialApp(
        theme: buildTheme(OcColors.dark),
        home: Scaffold(
          body: ValueListenableBuilder<bool>(
            valueListenable: pausedValue,
            builder: (context, isPaused, _) =>
                PluginArea(place: place, paused: isPaused),
          ),
        ),
      ),
    ),
  );
  await _pumpFor(tester);
}

/// Frames without settling: a loading area's spinner never stops.
Future<void> _pumpFor(WidgetTester tester, [int ms = 600]) async {
  for (var waited = 0; waited < ms; waited += 50) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// Loads the newest page and lets the area show it.
Future<int> _load(WidgetTester tester, MockApp app) async {
  final area = app.webAreas.areas.keys.last;
  app.webAreas.load(area);
  await _pumpFor(tester);
  return area;
}

final _page = find.descendant(
  of: find.byType(PluginArea),
  matching: find.byType(WebArea),
);

void main() {
  // Road: mock repository (openActivityView) → pluginViewProvider
  // (ActivityPlace) → PluginArea. Fails if an activity place opens a
  // channel's view, or opens nothing.
  testWidgets('an activity place opens its session\'s view', (tester) async {
    final app = await MockApp.pump(tester, size: const Size(1440, 900));
    final session = await _startPaint(tester, app);

    await _pumpArea(tester, app, ActivityPlace(_serverKey, session));
    await _load(tester, app);

    expect(_page, findsOneWidget);
    expect(
      app.read(pluginViewProvider(ActivityPlace(_serverKey, session))).viewId,
      isNotNull,
    );
    // Opened as the session's view: the mock added us to its viewers.
    final self = app.repository.mockServer(_serverKey).selfId;
    expect(
      app.read(activitySessionsProvider(_serverKey))[session.id]?.viewerIds,
      [self],
    );

    await app.dispose(tester);
  });

  // Road: mock repository's ActivitySessionChanged (our own open adds us to
  // viewerIds) → activitySessionsProvider → a new ActivityPlace for the
  // changed session → pluginViewProvider. Fails if the place compares by
  // the whole session: the view would close and open again.
  testWidgets('a session whose viewers changed keeps its view', (tester) async {
    final app = await MockApp.pump(tester, size: const Size(1440, 900));
    final session = await _startPaint(tester, app);
    expect(session.viewerIds, isEmpty);

    await _pumpArea(tester, app, ActivityPlace(_serverKey, session));
    final area = await _load(tester, app);
    final first = app.read(
      pluginViewProvider(ActivityPlace(_serverKey, session)),
    );
    final viewId = first.viewId;
    expect(viewId, isNotNull);

    final changed = app.read(activitySessionsProvider(_serverKey))[session.id]!;
    expect(changed.viewerIds, isNotEmpty);
    expect(changed, isNot(session));

    await _pumpArea(tester, app, ActivityPlace(_serverKey, changed));

    final again = app.read(
      pluginViewProvider(ActivityPlace(_serverKey, changed)),
    );
    expect(again, same(first));
    expect(again.viewId, viewId);
    expect(app.repository.closedViews, isEmpty);
    expect(app.webAreas.areas.keys, [area]);
    expect(_page, findsOneWidget);

    await app.dispose(tester);
  });

  // Road: endActivity → the mock's `closed` state with `activity_ended`, as
  // the core sends it → the controller's state → PluginArea's message.
  // Leaving the call sends `left_call`, which shows nothing: the tile is
  // going.
  testWidgets('an ended activity shows its message', (tester) async {
    final app = await MockApp.pump(tester, size: const Size(1440, 900));
    final session = await _startPaint(tester, app);
    await _pumpArea(tester, app, ActivityPlace(_serverKey, session));
    await _load(tester, app);
    expect(_page, findsOneWidget);

    await app.repository.endActivity(_serverKey, session.id);
    await _pumpFor(tester);

    expect(find.text('This activity ended'), findsOneWidget);
    expect(_page, findsNothing);

    await app.dispose(tester);
  });

  testWidgets('leaving the call shows nothing', (tester) async {
    final app = await MockApp.pump(tester, size: const Size(1440, 900));
    // A second member stays in the call, so leaving it doesn't end the
    // session: the view closes with `left_call`, not `activity_ended`.
    final server = app.repository.mockServer(_serverKey);
    final session = await _startPaint(tester, app);
    final inCall = server.voice[session.channelId]!;
    if (!inCall.any((participant) => participant.userId != server.selfId)) {
      final other = server.members.keys.firstWhere((id) => id != server.selfId);
      inCall.add(VoiceParticipant(userId: other));
    }
    await _pumpArea(tester, app, ActivityPlace(_serverKey, session));
    await _load(tester, app);
    expect(_page, findsOneWidget);

    await app.repository.leaveVoice();
    await _pumpFor(tester);

    expect(
      app.read(pluginViewProvider(ActivityPlace(_serverKey, session))).state,
      isA<PluginViewClosed>().having((s) => s.reason, 'reason', 'left_call'),
    );
    expect(_page, findsNothing);
    expect(find.text('This activity ended'), findsNothing);
    expect(find.text('This channel is unavailable'), findsNothing);

    await app.dispose(tester);
  });

  // Paused (in focus mode's strip), the page isn't drawn, but the view and
  // its page stay: showing it again shows the same page. Fails if pausing
  // closes the view or makes a new page.
  testWidgets('paused hides the page and keeps it', (tester) async {
    final app = await MockApp.pump(tester, size: const Size(1440, 900));
    final session = await _startPaint(tester, app);
    final paused = ValueNotifier(false);
    final place = ActivityPlace(_serverKey, session);
    await _pumpArea(tester, app, place, paused: paused);
    final area = await _load(tester, app);
    expect(_page, findsOneWidget);

    paused.value = true;
    await _pumpFor(tester);
    expect(_page, findsNothing);
    expect(app.webAreas.areas[area]!.disposed, isFalse);
    expect(app.repository.closedViews, isEmpty);

    paused.value = false;
    await _pumpFor(tester);
    expect(_page, findsOneWidget);
    expect(app.webAreas.areas.keys, [area]);

    await app.dispose(tester);
  });
}
