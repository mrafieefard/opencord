import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/model/plugins.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/ui/web_area_cover.dart';
import 'package:opencord/ui/widgets/oc_dialog.dart';
import 'package:opencord/ui/widgets/oc_icon_button.dart';
import 'package:opencord/ui/widgets/toast.dart';
import 'package:opencord_web_area/opencord_web_area.dart';

import '../../support/activities.dart';
import '../../support/app.dart';
import '../../support/floating_scenes.dart';

const _poker = PluginActivity(
  pluginId: 'cards',
  activityKey: 'poker',
  name: 'Poker night',
  description: '',
  pluginName: 'Cards',
);

Future<void> _pumpFor(WidgetTester tester, [int ms = 600]) async {
  for (var waited = 0; waited < ms; waited += 50) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// A call with two activities open in the grid, their pages loaded.
Future<MockApp> _twoPages(WidgetTester tester) async {
  final app = await MockApp.pump(tester, size: const Size(1440, 900));
  app.repository.mockServer(activityServer).pluginActivities.add(_poker);
  await openVoicePage(SceneDriver(tester));
  final call = callOf(app);
  final open = app.read(openActivitiesProvider.notifier);
  for (final (plugin, key) in [('paint', 'paint'), ('cards', 'poker')]) {
    final session = await app.repository.startActivity(
      call.server,
      call.channel,
      plugin,
      key,
    );
    await _pumpFor(tester, 300);
    open.open(session.id);
  }
  await _pumpFor(tester);
  loadPages(app);
  await _pumpFor(tester);
  expect(_pages(app), hasLength(2));
  expect(_pages(app).every((page) => page.visible), isTrue);
  return app;
}

/// The pages alive now, in the order they were made.
List<FakeWebArea> _pages(MockApp app) => [
  for (final page in app.webAreas.areas.values)
    if (!page.disposed) page,
];

BuildContext _context(WidgetTester tester) =>
    tester.element(find.byType(WebArea).first);

/// The toast's pill showing [text].
Finder _toast(String text) =>
    find.ancestor(of: find.text(text), matching: find.byType(Container)).first;

/// The mock's tickets channel open, its page loaded.
Future<MockApp> _ticketsPage(
  WidgetTester tester, [
  Size size = const Size(1440, 900),
]) async {
  final app = await MockApp.pump(tester, size: size);
  final tickets = app.repository
      .mockServer(activityServer)
      .channels
      .values
      .firstWhere((channel) => channel.name == 'tickets')
      .id;
  app.read(navigationProvider.notifier).openChannel(activityServer, tickets);
  await _pumpFor(tester);
  loadPages(app);
  await _pumpFor(tester);
  expect(_pages(app).single.visible, isTrue);
  return app;
}

void main() {
  // Fails if a dialog leaves any page showing (the native view would draw
  // over the dialog), or a page stays hidden after the dialog goes,
  // however it goes.
  testWidgets('a_popup_route_covers_every_web_area', (tester) async {
    final app = await _twoPages(tester);

    final closed = showOcDialog<void>(
      context: _context(tester),
      builder: (context) =>
          const OcDialog(title: 'Over the pages', child: Text('Over')),
    );
    await _pumpFor(tester);
    expect(_pages(app).map((page) => page.visible), [false, false]);

    Navigator.of(_context(tester), rootNavigator: true).pop();
    await closed;
    await _pumpFor(tester);
    expect(_pages(app).map((page) => page.visible), [true, true]);

    // Taken away without a pop.
    showOcDialog<void>(
      context: _context(tester),
      builder: (context) =>
          const OcDialog(title: 'Removed', child: Text('Gone')),
    );
    await _pumpFor(tester);
    expect(_pages(app).map((page) => page.visible), [false, false]);
    final navigator = Navigator.of(_context(tester), rootNavigator: true);
    final route = ModalRoute.of(tester.element(find.text('Removed')))!;
    navigator.removeRoute(route);
    await _pumpFor(tester);
    expect(_pages(app).map((page) => page.visible), [true, true]);
    await app.dispose(tester);
  });

  // Fails if a toast hides pages it isn't over, or shows over a page that
  // still draws on top of it.
  testWidgets('a_toast_covers_only_the_areas_under_it', (tester) async {
    // In a call the toast is above the tiles: both pages keep showing.
    final call = await _twoPages(tester);
    showOcToast(_context(tester), 'Saved');
    await _pumpFor(tester, 300);
    final toast = tester.getRect(_toast('Saved'));
    for (final element in find.byType(WebArea).evaluate()) {
      expect(
        tester.getRect(find.byWidget(element.widget)).overlaps(toast),
        isFalse,
      );
    }
    expect(_pages(call).map((page) => page.visible), [true, true]);
    await call.dispose(tester);

    // Over a plugin channel's page: it hides until the toast goes.
    final app = await _ticketsPage(tester);
    showOcToast(_context(tester), 'Saved');
    await _pumpFor(tester, 300);
    expect(
      tester
          .getRect(find.byType(WebArea))
          .overlaps(tester.getRect(_toast('Saved'))),
      isTrue,
    );
    expect(_pages(app).single.visible, isFalse);

    await _pumpFor(tester, toastDuration.inMilliseconds + 600);
    expect(find.text('Saved'), findsNothing);
    expect(_pages(app).single.visible, isTrue);
    await app.dispose(tester);
  });

  // Fails if a cover anywhere hides every page: only one over a page does.
  testWidgets('a_menu_far_away_does_not_cover', (tester) async {
    final app = await _twoPages(tester);
    final covers = app.read(webAreaCoversProvider);
    final pages = find.byType(WebArea);
    final first = tester.getRect(pages.first);

    covers.setCover(#far, const Rect.fromLTWH(0, 860, 40, 40));
    await _pumpFor(tester, 200);
    expect(_pages(app).map((page) => page.visible), [true, true]);

    covers.setCover(#near, first.deflate(first.shortestSide / 4));
    await _pumpFor(tester, 200);
    final visible = [
      for (final element in pages.evaluate())
        !tester.getRect(find.byWidget(element.widget)).overlaps(first),
    ];
    expect(_pages(app).map((page) => page.visible), visible);
    expect(visible, contains(false));

    covers
      ..setCover(#far, null)
      ..setCover(#near, null);
    await _pumpFor(tester, 200);
    await tester.pump(webAreaUncoverHold);
    expect(_pages(app).map((page) => page.visible), [true, true]);
    await app.dispose(tester);
  });

  // Fails if the page that had the keyboard before a dialog doesn't get it
  // back after (its native view lost it when it hid).
  testWidgets('the_page_keeps_focus_after_a_cover', (tester) async {
    // A channel's page: one in the call's grid takes no keyboard at all.
    final app = await _ticketsPage(tester);
    final page = _pages(app).single;
    page.host.focus(true);

    final closed = showOcDialog<void>(
      context: _context(tester),
      builder: (context) =>
          const OcDialog(title: 'Over the pages', child: Text('Over')),
    );
    await _pumpFor(tester);
    page.host.focus(false);
    app.webAreas.calls.clear();

    Navigator.of(_context(tester), rootNavigator: true).pop();
    await closed;
    await _pumpFor(tester);
    expect(app.webAreas.calls, contains('focus:${page.area}'));
    expect(app.webAreas.calls.where((call) => call.startsWith('focus:')), [
      'focus:${page.area}',
    ]);
    await app.dispose(tester);
  });

  // Fails if CoverableWebArea drops its placeholder, or the plugin area
  // passes none: a page with no picture would leave a hole.
  testWidgets('a_covered_page_with_no_picture_shows_the_placeholder', (
    tester,
  ) async {
    final app = await _ticketsPage(tester);
    const placeholder = ValueKey('web-area-placeholder');
    expect(find.byKey(placeholder), findsNothing);

    app
        .read(webAreaCoversProvider)
        .setCover(#over, Offset.zero & const Size(1440, 900));
    await _pumpFor(tester);
    expect(find.byKey(placeholder), findsOneWidget);
    expect(_pages(app).single.visible, isFalse);

    app.read(webAreaCoversProvider).setCover(#over, null);
    await _pumpFor(tester);
    expect(find.byKey(placeholder), findsNothing);
    expect(_pages(app).single.visible, isTrue);
    await app.dispose(tester);
  });

  // Fails if the narrow window's channel drawer, which floats over the
  // plugin's page, leaves the page drawing over it.
  testWidgets('the_drawer_covers_the_page', (tester) async {
    final app = await _ticketsPage(tester, const Size(600, 800));
    await tester.tap(
      find.byWidgetPredicate(
        (widget) => widget is OcIconButton && widget.tooltip == 'Channels',
      ),
    );
    await _pumpFor(tester);
    expect(_pages(app).single.visible, isFalse);
    await app.dispose(tester);
  });
}
