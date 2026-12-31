import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/model/plugins.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/ui/web_area_cover.dart';
import 'package:opencord/ui/widgets/oc_dialog.dart';
import 'package:opencord/ui/widgets/oc_icon_button.dart';
import 'package:opencord/ui/widgets/oc_menu.dart';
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
  WebAreaSurface? surface,
]) async {
  // Only Linux's pages drawn by Flutter follow its focus.
  final app = await MockApp.pump(
    tester,
    size: size,
    platform: surface == null ? null : TargetPlatform.linux,
  );
  if (surface != null) app.webAreas.surface = surface;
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

/// The two pages' areas on screen, top one first, each with its fake view.
List<(Rect, FakeWebArea)> _stacked(WidgetTester tester, MockApp app) {
  final pages = [
    for (final element in find.byType(WebArea).evaluate())
      (
        tester.getRect(find.byWidget(element.widget)),
        app.webAreas.areas[(element.widget as WebArea).controller.area]!,
      ),
  ]..sort((a, b) => a.$1.top.compareTo(b.$1.top));
  expect(pages[0].$1.overlaps(pages[1].$1), isFalse);
  return pages;
}

/// A menu of one item opened at [at], as a right click opens one. Closed
/// with [_closeMenu].
Future<void> _openMenu(WidgetTester tester, Offset at) async {
  unawaited(
    showOcMenu(
      context: _context(tester),
      position: at,
      width: 200,
      entries: [OcMenuItem(label: 'Over the page', onSelected: () {})],
    ),
  );
  await _pumpFor(tester, 400);
  await tester.pump(webAreaUncoverHold);
}

Future<void> _closeMenu(WidgetTester tester) async {
  Navigator.of(_context(tester), rootNavigator: true).pop();
  await _pumpFor(tester, 400);
  await tester.pump(webAreaUncoverHold);
}

void main() {
  // Fails if WebAreaCovers.drawsOver still counts an OcPopupRoute: every
  // page would hide for a menu anywhere.
  testWidgets('a_menu_covers_only_the_page_under_it', (tester) async {
    final app = await _twoPages(tester);
    final [(top, topPage), (_, bottomPage)] = _stacked(tester, app);

    // One item at the top page's corner: it ends well above the other page.
    await _openMenu(tester, top.topLeft + const Offset(4, 4));
    expect(find.text('Over the page'), findsOneWidget);
    expect(topPage.visible, isFalse);
    expect(bottomPage.visible, isTrue);

    await _closeMenu(tester);
    expect(topPage.visible, isTrue);
    await app.dispose(tester);
  });

  // Fails if WebAreaCover reports the popup's box without inflating it by
  // popupMargin: the popup's shadow would fall behind the page.
  testWidgets('a_menu_beside_a_page_by_less_than_its_shadow_covers_it', (
    tester,
  ) async {
    final app = await _twoPages(tester);
    final [_, (page, view)] = _stacked(tester, app);

    // 200 wide, ending 4 left of the page: only its shadow reaches it.
    await _openMenu(
      tester,
      Offset(page.left - 200 - 4, page.top + page.height / 2),
    );
    expect(view.visible, isFalse);
    await _closeMenu(tester);
    expect(view.visible, isTrue);
    await app.dispose(tester);
  });

  // Fails if CoverableWebArea ignores popupOpen: a click on the page beside
  // a menu would go to the page and leave the menu open.
  testWidgets('a_page_beside_a_menu_takes_no_presses', (tester) async {
    final app = await _ticketsPage(tester);
    final page = _pages(app).single;
    expect(page.interactive, isTrue);

    await _openMenu(tester, const Offset(80, 120));
    expect(page.visible, isTrue);
    expect(page.interactive, isFalse);

    await _closeMenu(tester);
    expect(page.interactive, isTrue);
    await app.dispose(tester);
  });

  // Fails if the page that had the keyboard before a menu beside it doesn't
  // get it back: turned passive, its native view gave the keyboard up.
  testWidgets('a_page_beside_a_menu_gets_its_keyboard_back', (tester) async {
    final app = await _ticketsPage(tester);
    final page = _pages(app).single;
    page.host.focus(true);

    await _openMenu(tester, const Offset(80, 120));
    page.host.focus(false);
    app.webAreas.calls.clear();
    await _closeMenu(tester);
    expect(app.webAreas.calls, contains('focus:${page.area}'));
    // After the view takes presses again, or it couldn't take the keyboard.
    expect(
      app.webAreas.calls.indexWhere((call) => call.startsWith('setFrame:')),
      lessThan(app.webAreas.calls.indexOf('focus:${page.area}')),
    );

    // Not focused when the menu opened: nothing is focused after.
    await _openMenu(tester, const Offset(80, 120));
    app.webAreas.calls.clear();
    await _closeMenu(tester);
    expect(app.webAreas.calls, isNot(contains('focus:${page.area}')));
    await app.dispose(tester);
  });

  // Fails if a dialog opened as the menu closes forgets that the page had
  // the keyboard.
  testWidgets('a_dialog_after_a_menu_still_gives_the_keyboard_back', (
    tester,
  ) async {
    final app = await _ticketsPage(tester);
    final page = _pages(app).single;
    page.host.focus(true);

    await _openMenu(tester, const Offset(80, 120));
    page.host.focus(false);
    Navigator.of(_context(tester), rootNavigator: true).pop();
    final closed = showOcDialog<void>(
      context: _context(tester),
      builder: (context) =>
          const OcDialog(title: 'Next', child: Text('From the menu')),
    );
    await _pumpFor(tester);
    expect(page.visible, isFalse);
    app.webAreas.calls.clear();

    Navigator.of(_context(tester), rootNavigator: true).pop();
    await closed;
    await _pumpFor(tester);
    expect(app.webAreas.calls, contains('focus:${page.area}'));
    await app.dispose(tester);
  });

  // Fails if dialogs were excluded from drawsOver along with popups.
  testWidgets('a_dialog_still_covers_every_page', (tester) async {
    final app = await _twoPages(tester);
    unawaited(
      showOcDialog<void>(
        context: _context(tester),
        builder: (context) =>
            const OcDialog(title: 'Small', child: Text('Small')),
      ),
    );
    await _pumpFor(tester);
    expect(_pages(app).map((page) => page.visible), [false, false]);
    await app.dispose(tester);
  });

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

  // Fails if a toast over a page Flutter draws makes it give the keyboard
  // up: what is typed while the toast shows would be lost.
  testWidgets('a_toast_leaves_an_inside_page_its_keyboard', (tester) async {
    final app = await _ticketsPage(
      tester,
      const Size(1440, 900),
      const WebAreaTexture(7),
    );
    final page = _pages(app).single;
    final node = tester
        .widget<WebArea>(find.byType(WebArea))
        .controller
        .focusNode;
    await tester.tapAt(tester.getCenter(find.byType(WebArea)));
    await _pumpFor(tester, 200);
    expect(node.hasPrimaryFocus, isTrue);
    app.webAreas.calls.clear();

    showOcToast(_context(tester), 'Saved');
    await _pumpFor(tester, 300);
    expect(
      tester
          .getRect(find.byType(WebArea))
          .overlaps(tester.getRect(_toast('Saved'))),
      isTrue,
    );
    expect(node.hasPrimaryFocus, isTrue);
    expect(page.interactive, isTrue);

    await _pumpFor(tester, toastDuration.inMilliseconds + 600);
    expect(find.text('Saved'), findsNothing);
    expect(node.hasPrimaryFocus, isTrue);
    expect(
      app.webAreas.calls.where(
        (call) => call.startsWith('blur:') || call.startsWith('focus:'),
      ),
      isEmpty,
    );
    await app.dispose(tester);
  });

  // Fails if every cover is let through to a page Flutter draws: keys
  // pressed in the drawer or a dialog would go to the page.
  testWidgets('a_drawer_or_dialog_still_takes_an_inside_pages_keyboard', (
    tester,
  ) async {
    final app = await _ticketsPage(
      tester,
      const Size(600, 800),
      const WebAreaTexture(7),
    );
    final page = _pages(app).single;
    expect(page.interactive, isTrue);

    final closed = showOcDialog<void>(
      context: _context(tester),
      builder: (context) =>
          const OcDialog(title: 'Over the pages', child: Text('Over')),
    );
    await _pumpFor(tester);
    expect(page.interactive, isFalse);
    Navigator.of(_context(tester), rootNavigator: true).pop();
    await closed;
    await _pumpFor(tester);
    expect(page.interactive, isTrue);

    await tester.tap(
      find.byWidgetPredicate(
        (widget) => widget is OcIconButton && widget.tooltip == 'Channels',
      ),
    );
    await _pumpFor(tester);
    expect(page.interactive, isFalse);
    await app.dispose(tester);
  });
}
