import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/model/channel.dart';
import 'package:opencord/core/model/plugins.dart';
import 'package:opencord/core/model/web_apps.dart';
import 'package:opencord/core/providers/plugin_views.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/features/tabs/voice_tabs.dart';
import 'package:opencord_web_area/opencord_web_area.dart';

import '../../support/app.dart';
import '../../support/plugin_pages.dart';

Future<void> _open(WidgetTester tester, MockApp app, int channel) async {
  app.read(navigationProvider.notifier).openChannel(pluginServerKey, channel);
  await pumpFor(tester);
}

int _general(MockApp app) => app.repository
    .mockServer(pluginServerKey)
    .channels
    .values
    .firstWhere(
      (channel) =>
          channel.kind == ChannelKind.text && channel.name == 'general',
    )
    .id;

/// A second plugin channel of the tickets type.
Future<int> _second(WidgetTester tester, MockApp app) =>
    _another(tester, app, 'tickets-2');

/// Another plugin channel of the tickets type, named [name].
Future<int> _another(WidgetTester tester, MockApp app, String name) async {
  final channel = await app.repository.createPluginChannel(
    pluginServerKey,
    pluginId: 'support-tickets',
    typeKey: 'tickets',
    name: name,
  );
  await pumpFor(tester);
  return channel.id;
}

/// Opens [channel] in the front tab and loads its new page.
Future<void> _openLoaded(WidgetTester tester, MockApp app, int channel) async {
  await _open(tester, app, channel);
  app.webAreas.load(_newest(app).area);
  await pumpFor(tester);
}

/// The tickets plugin's storage in the mock, and a channel's note place.
const _storage = 'mock-support-tickets';
String _place(int channel) => 'channel:$channel';

String? _noteOf(MockApp app, int channel) =>
    app.repository.webNoteOf(_storage, _place(channel));

/// A note as the page's engine gives it, told apart by [mark].
WebAreaNote _noteFor(String mark) => WebAreaNote(
  url: 'opencord-plugin://mock-support-tickets/web/index.html#$mark',
  scrollY: 40,
  session: '[["k","$mark"]]',
);

/// The area made last.
FakeWebArea _newest(MockApp app) =>
    app.webAreas.areas[app.webAreas.areas.keys.reduce(max)]!;

List<FakeWebArea> _live(MockApp app) => [
  for (final area in app.webAreas.areas.values)
    if (!area.disposed) area,
];

PluginViewController _view(MockApp app, int channel) =>
    app.read(pluginViewProvider(ChannelPlace(pluginServerKey, channel)));

/// Joins the General call and starts the mock's `paint` activity there.
Future<ActivitySession> _startPaint(WidgetTester tester, MockApp app) async {
  final server = app.repository.mockServer(pluginServerKey);
  final generalVoice = server.channels.values.firstWhere(
    (channel) => channel.kind == ChannelKind.voice && channel.name == 'General',
  );
  final paint = server.pluginActivities.firstWhere(
    (activity) => activity.activityKey == 'paint',
  );
  await app.repository.joinVoice(pluginServerKey, generalVoice.id);
  final session = await app.repository.startActivity(
    pluginServerKey,
    generalVoice.id,
    paint.pluginId,
    paint.activityKey,
  );
  await tester.pump();
  return session;
}

Iterable<String> _calls(MockApp app, String kind) =>
    app.webAreas.calls.where((call) => call.startsWith('$kind:'));

FakeWebArea _page(OpenedPage opened) => opened.app.webAreas.areas[opened.area]!;

VoiceTabsNotifier _tabs(MockApp app) => app.read(voiceTabsProvider.notifier);

void main() {
  // Fails if PluginPageKeeper doesn't keep the front tab's page: leaving for
  // a text channel would destroy it.
  testWidgets('a_tab_keeps_its_plugin_page_while_it_shows_a_text_channel', (
    tester,
  ) async {
    final opened = await openTickets(tester);
    final app = opened.app;
    await _open(tester, app, _general(app));
    expect(_calls(app, 'dispose'), isEmpty);
    expect(_page(opened).visible, isFalse);

    await _open(tester, app, opened.channel);
    expect(_calls(app, 'create'), ['create:${opened.area}']);
    expect(_page(opened).visible, isTrue);
    await app.dispose(tester);
  });

  // Fails if PluginArea attaches to a kept view that lost its page without
  // opening it again: the tab would be stuck on the error for good.
  testWidgets('coming_back_to_a_view_that_failed_opens_it_again', (
    tester,
  ) async {
    final opened = await openTickets(tester);
    final app = opened.app;
    app.webAreas.fail(opened.area, 'gone');
    await pumpFor(tester);
    expect(find.text('Reload'), findsOneWidget);
    // Staying on it tries nothing by itself.
    expect(_calls(app, 'create'), hasLength(1));

    await _open(tester, app, _general(app));
    await _open(tester, app, opened.channel);
    expect(_calls(app, 'create'), hasLength(2));
    expect(find.text('Reload'), findsNothing);
    await app.dispose(tester);
  });

  // Fails if the keeper reads only the front tab.
  testWidgets('a_page_in_a_back_tab_stays_alive', (tester) async {
    final opened = await openTickets(tester);
    final app = opened.app;
    await _open(tester, app, _general(app));
    await _open(tester, app, opened.channel);
    _tabs(app).add();
    await pumpFor(tester);
    expect(_calls(app, 'dispose'), isEmpty);
    expect(_page(opened).visible, isFalse);

    _tabs(app).activate(1);
    await pumpFor(tester);
    expect(_calls(app, 'create'), ['create:${opened.area}']);
    expect(_page(opened).visible, isTrue);
    await app.dispose(tester);
  });

  // Fails if _release doesn't close the subscription: the old page, and its
  // server view, would stay for good.
  testWidgets('opening_another_plugin_in_the_tab_releases_the_old_page', (
    tester,
  ) async {
    final opened = await openTickets(tester);
    final app = opened.app;
    final second = await _second(tester, app);
    await _open(tester, app, second);
    expect(_calls(app, 'dispose'), ['dispose:${opened.area}']);
    expect(app.repository.closedViews, contains(opened.viewId));
    await app.dispose(tester);
  });

  // Fails if the keeper only ever adds places, and never drops one whose
  // tab has gone.
  testWidgets('closing_a_tab_releases_its_page', (tester) async {
    final opened = await openTickets(tester);
    final app = opened.app;
    _tabs(app).add();
    await pumpFor(tester);
    expect(_calls(app, 'dispose'), isEmpty);

    _tabs(app).close(1);
    await pumpFor(tester);
    expect(_calls(app, 'dispose'), ['dispose:${opened.area}']);
    expect(app.repository.closedViews, contains(opened.viewId));
    await app.dispose(tester);
  });

  // Fails if the keeper releases by the tab that moved on rather than by
  // which places any tab still wants.
  testWidgets('a_page_another_tab_shows_is_not_released', (tester) async {
    final opened = await openTickets(tester);
    final app = opened.app;
    final second = await _second(tester, app);
    _tabs(app).add();
    await pumpFor(tester);
    // Tab 2 on the same channel, then on the other one.
    await _open(tester, app, opened.channel);
    expect(_calls(app, 'create'), hasLength(1));
    await _open(tester, app, second);
    expect(_calls(app, 'dispose'), isEmpty);

    _tabs(app).activate(1);
    await pumpFor(tester);
    expect(_page(opened).visible, isTrue);
    await app.dispose(tester);
  });

  // Fails if leaving a page for another plugin takes no note, or the next
  // open of its channel doesn't load from it: a `create` without `restore`,
  // or a start without the noted `sessionStorage`.
  testWidgets('a_page_left_for_another_plugin_comes_back_from_its_note', (
    tester,
  ) async {
    final opened = await openTickets(tester);
    final app = opened.app;
    app.webAreas.note = _noteFor('left');
    final second = await _second(tester, app);
    await _open(tester, app, second);
    expect(_calls(app, 'takeNote'), ['takeNote:${opened.area}']);
    expect(_calls(app, 'dispose'), contains('dispose:${opened.area}'));
    expect(_noteOf(app, opened.channel), contains('#left'));

    await _open(tester, app, opened.channel);
    final back = _newest(app);
    expect(back.area, isNot(opened.area));
    expect(back.config.restore?.url, _noteFor('left').url);
    expect(back.config.restore?.scrollY, 40);
    expect(back.config.initScript, contains(r'"session":"[[\"k\",\"left\"]]"'));
    await app.dispose(tester);
  });

  // Review Focus 1. Fails if coming back to a page while it's being
  // offloaded leaves two pages, none, or one loaded from the note taken
  // before: the page must load once, from the note this offload took.
  testWidgets('back_during_an_offload_loads_the_new_note', (tester) async {
    final opened = await openTickets(tester);
    final app = opened.app;
    // An older note, taken as the page went hidden before.
    app.webAreas.note = _noteFor('old');
    await _open(tester, app, _general(app));
    await _open(tester, app, opened.channel);
    expect(_noteOf(app, opened.channel), contains('#old'));
    final second = await _second(tester, app);

    app.webAreas
      ..note = _noteFor('new')
      ..noteDelay = const Duration(milliseconds: 150);
    final navigation = app.read(navigationProvider.notifier);
    navigation.openChannel(pluginServerKey, second);
    await tester.pump(const Duration(milliseconds: 50));
    navigation.openChannel(pluginServerKey, opened.channel);
    await pumpFor(tester, 1000);

    final view = _view(app, opened.channel);
    expect(_live(app).map((area) => area.area), [view.web?.area]);
    expect(_live(app).single.config.restore?.url, _noteFor('new').url);
    expect(_page(opened).disposed, isTrue);
    expect(_noteOf(app, opened.channel), contains('#new'));
    await app.dispose(tester);
  });

  // Fails if a kept page that goes hidden (its tab moves to a text
  // channel) gets no note while it stays alive.
  testWidgets('a_hidden_kept_page_gets_a_note', (tester) async {
    final opened = await openTickets(tester);
    final app = opened.app;
    app.webAreas.note = _noteFor('hidden');
    await _open(tester, app, _general(app));
    expect(_calls(app, 'takeNote'), ['takeNote:${opened.area}']);
    expect(_calls(app, 'dispose'), isEmpty);
    expect(_noteOf(app, opened.channel), contains('#hidden'));
    await app.dispose(tester);
  });

  // Fails if Reload keeps the page's note: the new page would load from
  // it instead of starting fresh.
  testWidgets('reload_starts_fresh', (tester) async {
    final opened = await openTickets(tester);
    final app = opened.app;
    app.webAreas.note = _noteFor('kept');
    await _open(tester, app, _general(app));
    await _open(tester, app, opened.channel);
    expect(_noteOf(app, opened.channel), contains('#kept'));

    app.webAreas.fail(opened.area, 'gone');
    await pumpFor(tester);
    await tester.tap(find.text('Reload'));
    await pumpFor(tester);
    final fresh = _newest(app);
    expect(fresh.area, isNot(opened.area));
    expect(fresh.config.restore, isNull);
    expect(_noteOf(app, opened.channel), isNull);
    await app.dispose(tester);
  });

  // Fails if a page that fails to load from its note keeps the note, never
  // starts fresh, or starts fresh again and again.
  testWidgets('a_failed_restore_starts_fresh_once', (tester) async {
    final opened = await openTickets(tester);
    final app = opened.app;
    app.webAreas.note = _noteFor('broken');
    final second = await _second(tester, app);
    await _open(tester, app, second);
    await _open(tester, app, opened.channel);
    final restored = _newest(app);
    expect(restored.config.restore?.url, _noteFor('broken').url);

    app.webAreas.fail(restored.area, 'a bad note');
    await pumpFor(tester);
    final fresh = _newest(app);
    expect(fresh.area, isNot(restored.area));
    expect(fresh.config.restore, isNull);
    expect(_noteOf(app, opened.channel), isNull);
    final creates = _calls(app, 'create').length;

    app.webAreas.fail(fresh.area, 'still broken');
    await pumpFor(tester);
    expect(_calls(app, 'create'), hasLength(creates));
    expect(find.text('Reload'), findsOneWidget);
    await app.dispose(tester);
  });

  // Fails if a page loading from its note that never loads waits on its
  // error instead of starting fresh, or keeps the note.
  testWidgets('a_restore_that_never_loads_starts_fresh', (tester) async {
    final opened = await openTickets(tester);
    final app = opened.app;
    app.webAreas.note = _noteFor('stuck');
    final second = await _second(tester, app);
    await _open(tester, app, second);
    await _open(tester, app, opened.channel);
    final restored = _newest(app);
    expect(restored.config.restore, isNotNull);

    await pumpFor(tester, pluginLoadWait.inMilliseconds + 500);
    expect(_newest(app).area, isNot(restored.area));
    expect(_newest(app).config.restore, isNull);
    expect(_noteOf(app, opened.channel), isNull);
    await app.dispose(tester);
  });

  // Fails if a note whose session the core refuses leaves the page closed:
  // the note must go, and the page start fresh, at once and only once.
  testWidgets('a_note_whose_session_is_refused_starts_fresh', (tester) async {
    final opened = await openTickets(tester);
    final app = opened.app;
    // Half an emoji, as JSON.stringify writes a cut-off sessionStorage text.
    app.webAreas.note = WebAreaNote(
      url: _noteFor('cut').url,
      scrollY: 40,
      session: r'[["k","\ud83d"]]',
    );
    final second = await _second(tester, app);
    await _open(tester, app, second);
    expect(_noteOf(app, opened.channel), contains('#cut'));
    final creates = _calls(app, 'create').length;

    await _open(tester, app, opened.channel);
    final view = _view(app, opened.channel);
    expect(view.state, isA<PluginViewLoading>());
    expect(_calls(app, 'create'), hasLength(creates + 1));
    final fresh = _newest(app);
    expect(fresh.config.restore, isNull);
    expect(fresh.config.initScript, isNot(contains('session')));
    expect(_noteOf(app, opened.channel), isNull);
    app.webAreas.load(fresh.area);
    await pumpFor(tester);
    expect(view.state, isA<PluginViewOpen>());
    await app.dispose(tester);
  });

  // Fails if the server's limit offloads any page but the hidden kept one
  // shown longest ago: the first opened, the newest, or none.
  testWidgets('the_limit_offloads_the_page_shown_longest_ago', (tester) async {
    final opened = await openTickets(tester);
    final app = opened.app;
    app.webAreas.note = _noteFor('room');
    final b = await _another(tester, app, 'tickets-b');
    final c = await _another(tester, app, 'tickets-c');
    final d = await _another(tester, app, 'tickets-d');
    final e = await _another(tester, app, 'tickets-e');
    final tabs = _tabs(app);
    tabs.add();
    await _openLoaded(tester, app, b);
    tabs.add();
    await _openLoaded(tester, app, c);
    tabs.add();
    await _openLoaded(tester, app, d);
    // A is shown again, so B is the page shown longest ago.
    tabs.activate(1);
    await pumpFor(tester);
    tabs.add();
    await _openLoaded(tester, app, e);

    expect(_view(app, b).viewId, isNull);
    expect(_view(app, b).state, isA<PluginViewLoading>());
    for (final channel in [opened.channel, c, d, e]) {
      expect(_view(app, channel).viewId, isNotNull, reason: '$channel');
    }
    expect(_noteOf(app, b), contains('#room'));
    await app.dispose(tester);
  });

  // Fails if the limit counts a page that is already being offloaded: a tab
  // that moves to another plugin at the limit frees its own page, so no back
  // tab's page may go for room too.
  testWidgets('a_tab_switching_plugins_at_the_limit_offloads_only_its_page', (
    tester,
  ) async {
    final opened = await openTickets(tester);
    final app = opened.app;
    final b = await _another(tester, app, 'tickets-b');
    final c = await _another(tester, app, 'tickets-c');
    final d = await _another(tester, app, 'tickets-d');
    final e = await _another(tester, app, 'tickets-e');
    final tabs = _tabs(app);
    tabs.add();
    await _openLoaded(tester, app, c);
    tabs.add();
    await _openLoaded(tester, app, d);
    tabs.add();
    await _openLoaded(tester, app, e);
    tabs.activate(1);
    await pumpFor(tester);
    final pages = {
      for (final channel in [c, d, e]) channel: _view(app, channel).web!.area,
    };
    final disposed = _calls(app, 'dispose').length;

    app.webAreas
      ..note = _noteFor('switch')
      ..noteDelay = const Duration(milliseconds: 200);
    final a = _view(app, opened.channel);
    app.read(navigationProvider.notifier).openChannel(pluginServerKey, b);
    await tester.pump(const Duration(milliseconds: 50));
    // A's offload is under way while B's open counts the views.
    expect(_calls(app, 'takeNote'), contains('takeNote:${opened.area}'));
    expect(_page(opened).disposed, isFalse);
    expect(a.viewId, isNotNull);
    await pumpFor(tester, 1000);

    expect(_calls(app, 'dispose').skip(disposed), ['dispose:${opened.area}']);
    for (final MapEntry(key: channel, value: area) in pages.entries) {
      expect(_view(app, channel).viewId, isNotNull, reason: '$channel');
      expect(app.webAreas.areas[area]!.disposed, isFalse, reason: '$channel');
    }
    expect(_view(app, b).viewId, isNotNull);
    await app.dispose(tester);
  });

  // Fails if the limit waits only for the offloads running when it starts:
  // one that starts during the wait (a tab closed meanwhile) would be counted
  // as an open view, and with an activity opened meanwhile another back
  // tab's page would go for room it doesn't need.
  testWidgets('the_limit_waits_for_offloads_started_while_it_waits', (
    tester,
  ) async {
    final opened = await openTickets(tester);
    final app = opened.app;
    final b = await _another(tester, app, 'tickets-b');
    final c = await _another(tester, app, 'tickets-c');
    final d = await _another(tester, app, 'tickets-d');
    final e = await _another(tester, app, 'tickets-e');
    final tabs = _tabs(app);
    tabs.add();
    await _openLoaded(tester, app, c);
    tabs.add();
    await _openLoaded(tester, app, d);
    tabs.add();
    await _openLoaded(tester, app, e);
    await _open(tester, app, _general(app));
    final session = await _startPaint(tester, app);

    app.webAreas
      ..note = _noteFor('wait')
      ..noteDelay = const Duration(milliseconds: 200);
    final registry = app.read(pluginViewRegistryProvider);
    unawaited(_view(app, opened.channel).offload());
    var roomMade = false;
    unawaited(
      registry
          .makeRoom(pluginServerKey, _view(app, b))
          .then((_) => roomMade = true),
    );
    await tester.pump(const Duration(milliseconds: 50));
    // Meanwhile C's page starts going, and an activity opens.
    unawaited(_view(app, c).offload());
    final activity = app.container.listen(
      pluginViewProvider(ActivityPlace(pluginServerKey, session)),
      (_, _) {},
    );
    activity.read().setTheme(const {});
    await pumpFor(tester, 1000);

    expect(roomMade, isTrue);
    expect(activity.read().viewId, isNotNull);
    expect(_view(app, c).viewId, isNull);
    expect(_view(app, d).viewId, isNotNull);
    expect(_view(app, e).viewId, isNotNull);
    activity.close();
    await app.dispose(tester);
  });

  // Fails if a second caller of offload() goes on before the offload that
  // runs is done: the keeper would let the controller go mid-note.
  testWidgets('a_second_offload_waits_for_the_first', (tester) async {
    final opened = await openTickets(tester);
    final app = opened.app;
    await _open(tester, app, _general(app));
    app.webAreas
      ..note = _noteFor('twice')
      ..noteDelay = const Duration(milliseconds: 200);
    final view = _view(app, opened.channel);
    var firstDone = false;
    var secondDone = false;
    unawaited(view.offload().then((_) => firstDone = true));
    unawaited(view.offload().then((_) => secondDone = true));
    await tester.pump(const Duration(milliseconds: 50));
    expect(secondDone, isFalse);

    await pumpFor(tester, 1000);
    expect(firstDone, isTrue);
    expect(secondDone, isTrue);
    expect(_page(opened).disposed, isTrue);
    expect(_calls(app, 'takeNote'), hasLength(2));
    await app.dispose(tester);
  });

  // Fails if an error the note step doesn't expect skips the close: the page
  // and its server view would stay, and the error would reach the open that
  // asked for room.
  testWidgets('an_offload_whose_note_fails_still_closes_the_page', (
    tester,
  ) async {
    final opened = await openTickets(tester);
    final app = opened.app;
    app.webAreas.note = _noteFor('fails');
    await _open(tester, app, _general(app));
    app.repository.onSaveNote = (_) => throw StateError('the disk went');
    final view = _view(app, opened.channel);
    Object? failed;
    unawaited(view.offload().catchError((Object error) => failed = error));
    await pumpFor(tester);

    expect(failed, isNull);
    expect(_page(opened).disposed, isTrue);
    expect(app.repository.closedViews, contains(opened.viewId));
    expect(view.viewId, isNull);
    expect(view.state, isA<PluginViewLoading>());
    await app.dispose(tester);
  });

  // Fails if a page offloaded for room stays empty when its tab comes back
  // to the front: no new `create`, or one not from its note.
  testWidgets('a_page_offloaded_for_room_comes_back_when_its_tab_does', (
    tester,
  ) async {
    final opened = await openTickets(tester);
    final app = opened.app;
    app.webAreas.note = _noteFor('back');
    final b = await _another(tester, app, 'tickets-b');
    final c = await _another(tester, app, 'tickets-c');
    final d = await _another(tester, app, 'tickets-d');
    final e = await _another(tester, app, 'tickets-e');
    final tabs = _tabs(app);
    tabs.add();
    await _openLoaded(tester, app, b);
    tabs.add();
    await _openLoaded(tester, app, c);
    tabs.add();
    await _openLoaded(tester, app, d);
    tabs.add();
    await _openLoaded(tester, app, e);
    // A, shown longest ago, made the room.
    expect(_view(app, opened.channel).viewId, isNull);
    final creates = _calls(app, 'create').length;

    tabs.activate(1);
    await pumpFor(tester);
    expect(_calls(app, 'create'), hasLength(creates + 1));
    expect(_newest(app).config.restore?.url, _noteFor('back').url);
    expect(_view(app, opened.channel).viewId, isNotNull);
    await app.dispose(tester);
  });

  // Fails if a page offloaded for room that its tab shows again while its
  // note is still being taken stays empty: the open it asked for came while
  // the offload ran, and must happen once the offload is done.
  testWidgets('a_page_shown_during_its_offload_opens_after_it', (tester) async {
    final opened = await openTickets(tester);
    final app = opened.app;
    final b = await _another(tester, app, 'tickets-b');
    final c = await _another(tester, app, 'tickets-c');
    final d = await _another(tester, app, 'tickets-d');
    final e = await _another(tester, app, 'tickets-e');
    final tabs = _tabs(app);
    tabs.add();
    await _openLoaded(tester, app, b);
    tabs.add();
    await _openLoaded(tester, app, c);
    tabs.add();
    await _openLoaded(tester, app, d);
    tabs.add();
    await pumpFor(tester);

    app.webAreas
      ..note = _noteFor('during')
      ..noteDelay = const Duration(milliseconds: 200);
    // E's open offloads A, shown longest ago; A's tab comes back meanwhile.
    app.read(navigationProvider.notifier).openChannel(pluginServerKey, e);
    await tester.pump(const Duration(milliseconds: 50));
    expect(_calls(app, 'takeNote').last, 'takeNote:${opened.area}');
    tabs.activate(1);
    await pumpFor(tester, 1000);

    final a = _view(app, opened.channel);
    expect(a.viewId, isNotNull);
    expect(a.web?.area, isNot(opened.area));
    expect(
      app.webAreas.areas[a.web!.area]!.config.restore?.url,
      _noteFor('during').url,
    );
    await app.dispose(tester);
  });

  // Fails if the server's limit offloads an activity's view: it isn't
  // kept by a tab, and has no note to come back from.
  testWidgets('activities_are_never_offloaded', (tester) async {
    final opened = await openTickets(tester);
    final app = opened.app;
    app.webAreas.note = _noteFor('activity');
    final session = await _startPaint(tester, app);
    final held = app.container.listen(
      pluginViewProvider(ActivityPlace(pluginServerKey, session)),
      (_, _) {},
    );
    held.read().setTheme(const {});
    await pumpFor(tester);
    expect(held.read().viewId, isNotNull);

    final b = await _another(tester, app, 'tickets-b');
    final c = await _another(tester, app, 'tickets-c');
    final d = await _another(tester, app, 'tickets-d');
    final tabs = _tabs(app);
    tabs.add();
    await _openLoaded(tester, app, b);
    tabs.add();
    await _openLoaded(tester, app, c);
    tabs.add();
    await _openLoaded(tester, app, d);

    expect(held.read().viewId, isNotNull);
    expect(_view(app, opened.channel).viewId, isNull);
    held.close();
    await app.dispose(tester);
  });

  // Review Focus 3. Fails if clearing a plugin's storage, uninstalling it
  // or leaving its server leaves a kept hidden page open, or its note on
  // disk: the tab must later open the channel fresh.
  testWidgets('clear_closes_kept_pages_and_drops_their_notes', (tester) async {
    final opened = await openTickets(tester);
    final app = opened.app;
    const storage = WebStorage(
      storageId: _storage,
      server: pluginServerKey,
      serverName: 'Example',
      pluginId: 'support-tickets',
      pluginName: 'Support Tickets',
    );
    final data = app.read(pluginWebDataProvider);
    final ways = <String, Future<void> Function()>{
      'clear': () => data.clear(storage),
      'uninstall': () => data.clearPlugin(pluginServerKey, 'support-tickets'),
      'leave': () => data.clearServer(pluginServerKey),
    };
    for (final MapEntry(key: way, value: clear) in ways.entries) {
      app.repository.storedWebApps
        ..clear()
        ..add(storage);
      app.webAreas.note = _noteFor(way);
      final page = _view(app, opened.channel).web!.area;
      await _open(tester, app, _general(app));
      expect(_noteOf(app, opened.channel), contains('#$way'), reason: way);

      unawaited(clear());
      await pumpFor(tester);
      expect(app.webAreas.areas[page]!.disposed, isTrue, reason: way);
      expect(_noteOf(app, opened.channel), isNull, reason: way);

      await _open(tester, app, opened.channel);
      final fresh = _newest(app);
      expect(fresh.area, isNot(page), reason: way);
      expect(fresh.config.restore, isNull, reason: way);
      app.webAreas.load(fresh.area);
      await pumpFor(tester);
      expect(_live(app).map((area) => area.area), [fresh.area], reason: way);
    }
    await app.dispose(tester);
  });

  // Fails if a page loading from its note shows only the spinner: the
  // picture taken with the note shows under it until the page loads.
  testWidgets('a_restored_page_shows_its_picture_while_loading', (
    tester,
  ) async {
    final opened = await openTickets(tester);
    final app = opened.app;
    app.webAreas
      ..note = _noteFor('picture')
      ..pixels = WebAreaPixels(
        bytes: Uint8List(4),
        width: 1,
        height: 1,
        stride: 4,
        format: WebAreaPixelFormat.bgra,
      );
    final second = await _second(tester, app);
    await _open(tester, app, second);
    await _open(tester, app, opened.channel);
    final picture = find.byKey(const ValueKey('plugin-restore-picture'));
    expect(picture, findsOneWidget);

    app.webAreas.load(_newest(app).area);
    await pumpFor(tester);
    expect(picture, findsNothing);
    await app.dispose(tester);
  });

  // Fails if Clear (and so uninstall and leaving the server) drops a page's
  // note but keeps the picture taken with it in memory, also once its view's
  // controller has gone.
  testWidgets('clear_drops_the_page_picture', (tester) async {
    final opened = await openTickets(tester);
    final app = opened.app;
    final place = ChannelPlace(pluginServerKey, opened.channel);
    final registry = app.read(pluginViewRegistryProvider);
    app.webAreas
      ..note = _noteFor('picture')
      ..pixels = WebAreaPixels(
        bytes: Uint8List(4),
        width: 1,
        height: 1,
        stride: 4,
        format: WebAreaPixelFormat.bgra,
      );
    app.repository.storedWebApps.add(
      const WebStorage(
        storageId: _storage,
        server: pluginServerKey,
        serverName: 'Example',
        pluginId: 'support-tickets',
        pluginName: 'Support Tickets',
      ),
    );
    // Released for another plugin: its controller goes, its picture stays.
    final second = await _second(tester, app);
    await _open(tester, app, second);
    expect(registry.pictureOf(place), isNotNull);
    expect(
      registry.of(pluginServerKey, 'support-tickets').map((c) => c.place),
      isNot(contains(place)),
    );

    unawaited(
      app
          .read(pluginWebDataProvider)
          .clearPlugin(pluginServerKey, 'support-tickets'),
    );
    await pumpFor(tester);
    expect(_noteOf(app, opened.channel), isNull);
    expect(registry.pictureOf(place), isNull);
    await app.dispose(tester);
  });

  // Fails if a page that is still loading has no frame: its native view
  // would load with no size, and a page that lays itself out from its
  // address (a map in a frame) would come back at the wrong spot. It is
  // placed at the area's size, hidden, until it has loaded.
  testWidgets('a_loading_page_is_placed_hidden_at_its_size', (tester) async {
    final opened = await openTickets(tester, load: false);
    final app = opened.app;
    final page = _page(opened);
    expect(page.frame, isNotNull);
    expect(page.frame!.width, greaterThan(100));
    expect(page.frame!.height, greaterThan(100));
    expect(page.visible, isFalse);

    app.webAreas.load(opened.area);
    await pumpFor(tester);
    expect(page.visible, isTrue);
    await app.dispose(tester);
  });

  // Fails if a note the core couldn't keep for any reason but its size drops
  // the older note: here the view went while the note was on its way, and
  // the page must still come back from the note before.
  testWidgets('a_note_kept_too_late_leaves_the_older_one', (tester) async {
    final opened = await openTickets(tester);
    final app = opened.app;
    app.webAreas.note = _noteFor('older');
    await _open(tester, app, _general(app));
    await _open(tester, app, opened.channel);
    expect(_noteOf(app, opened.channel), contains('#older'));

    app.webAreas.note = _noteFor('late');
    app.repository.onSaveNote = (viewId) =>
        unawaited(app.repository.closeView(viewId));
    await _open(tester, app, _general(app));
    expect(_calls(app, 'takeNote'), hasLength(2));
    expect(_noteOf(app, opened.channel), contains('#older'));
    app.repository.onSaveNote = null;

    // Left for another plugin, it comes back from that note.
    final second = await _second(tester, app);
    await _open(tester, app, second);
    await _open(tester, app, opened.channel);
    expect(_newest(app).config.restore?.url, _noteFor('older').url);
    await app.dispose(tester);
  });

  // Fails if a note the core refuses (over 3 MiB) leaves the older note in
  // place: the page would come back as it was long before.
  testWidgets('a_note_too_big_to_keep_drops_the_old_one', (tester) async {
    final opened = await openTickets(tester);
    final app = opened.app;
    app.webAreas.note = _noteFor('small');
    await _open(tester, app, _general(app));
    await _open(tester, app, opened.channel);
    expect(_noteOf(app, opened.channel), contains('#small'));

    app.webAreas.note = WebAreaNote(
      url: _noteFor('big').url,
      engineState: Uint8List(3 * 1024 * 1024),
    );
    await _open(tester, app, _general(app));
    expect(_calls(app, 'takeNote'), hasLength(2));
    expect(_noteOf(app, opened.channel), isNull);

    // A note kept after that is the one the page comes back from.
    app.webAreas.note = _noteFor('later');
    await _open(tester, app, opened.channel);
    await _open(tester, app, _general(app));
    final second = await _second(tester, app);
    await _open(tester, app, second);
    await _open(tester, app, opened.channel);
    expect(_newest(app).config.restore?.url, _noteFor('later').url);
    await app.dispose(tester);
  });
}
