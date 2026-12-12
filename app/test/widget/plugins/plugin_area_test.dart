import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/model/permissions.dart';
import 'package:opencord/core/model/server.dart';
import 'package:opencord/core/model/user.dart';
import 'package:opencord/core/model/web_apps.dart';
import 'package:opencord/core/providers/plugin_views.dart';
import 'package:opencord/core/repository/events.dart';
import 'package:opencord/features/plugins/plugin_area.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/ui/widgets/oc_button.dart';
import 'package:opencord/ui/widgets/oc_spinner.dart';
import 'package:opencord_web_area/opencord_web_area.dart';

import '../../support/app.dart';

const _serverKey = 'opencord.example:7710';

/// Frames without settling: a loading area's spinner never stops.
Future<void> _pumpFor(WidgetTester tester, [int ms = 600]) async {
  for (var waited = 0; waited < ms; waited += 50) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

int _channel(MockApp app, String name) => app.repository
    .mockServer(_serverKey)
    .channels
    .values
    .firstWhere((channel) => channel.name == name)
    .id;

/// Opens the tickets channel; returns its view's id and its page's area.
Future<({String viewId, int area})> _openTickets(
  WidgetTester tester,
  MockApp app,
) async {
  final tickets = _channel(app, 'tickets');
  app.read(navigationProvider.notifier).openChannel(_serverKey, tickets);
  await _pumpFor(tester);
  final viewId = app
      .read(pluginViewProvider(ChannelPlace(_serverKey, tickets)))
      .viewId!;
  final areas = app.webAreas.areas.keys;
  return (viewId: viewId, area: areas.isEmpty ? -1 : areas.last);
}

/// Makes the mock's own member a plain one: no owner, admin or Manage
/// Plugins.
Future<void> _plainMember(WidgetTester tester, MockApp app) async {
  final server = app.repository.mockServer(_serverKey);
  server.info = ServerInfo(
    serverIdHex: server.info.serverIdHex,
    name: server.info.name,
    ownerId: 999999,
    everyoneRoleId: server.info.everyoneRoleId,
  );
  server.roles[server.info.everyoneRoleId] = Role(
    id: server.info.everyoneRoleId,
    name: '@everyone',
    permissions: Permissions.viewChannel,
    position: 0,
  );
  server.members[server.selfId] = server.members[server.selfId]!.copyWith(
    roleIds: [],
  );
  app.repository.emit(Ready(_serverKey, server.snapshot()));
  await _pumpFor(tester);
}

const _hint =
    'Turning off "Draw plugin pages inside Opencord" in Settings may help.';

/// The tickets page of a plain member on [platform], drawn as [surface],
/// after [fails].
Future<MockApp> _failed(
  WidgetTester tester, {
  TargetPlatform platform = TargetPlatform.linux,
  WebAreaSurface surface = const WebAreaTexture(7),
  required void Function(FakeWebArea page) fails,
}) async {
  final app = await MockApp.pump(
    tester,
    size: const Size(1440, 1200),
    platform: platform,
  );
  await _plainMember(tester, app);
  app.webAreas.surface = surface;
  final opened = await _openTickets(tester, app);
  fails(app.webAreas.areas[opened.area]!);
  await _pumpFor(tester);
  expect(find.text('This plugin hit an error'), findsOneWidget);
  return app;
}

final _page = find.descendant(
  of: find.byType(PluginArea),
  matching: find.byType(WebArea),
);

void main() {
  // Fails if a channel's page isn't shown once it loads.
  testWidgets('opening_the_channel_shows_its_page', (tester) async {
    final app = await MockApp.pump(tester, size: const Size(1440, 1200));
    final opened = await _openTickets(tester, app);
    expect(find.byType(OcSpinner), findsOneWidget);
    // Placed so it loads at its size, but not shown until it has loaded.
    expect(app.webAreas.areas[opened.area]!.visible, isFalse);

    app.webAreas.load(opened.area);
    await _pumpFor(tester);
    expect(find.byType(OcSpinner), findsNothing);
    expect(_page, findsOneWidget);
    expect(app.webAreas.areas[opened.area]!.visible, isTrue);
    await app.dispose(tester);
  });

  // Fails if a state the server or the page puts the view in doesn't say so
  // in its own words.
  testWidgets('every_state_shows_its_words', (tester) async {
    for (final (reason, words) in [
      ('plugin_stopped', 'This plugin stopped'),
      ('lost_access', 'You can no longer see this channel'),
      ('channel_deleted', 'This channel was deleted'),
      ('unavailable', 'This channel is unavailable'),
      ('something_new', 'This plugin closed its view'),
    ]) {
      final app = await MockApp.pump(tester, size: const Size(1440, 1200));
      final opened = await _openTickets(tester, app);
      app.webAreas.load(opened.area);
      await _pumpFor(tester);
      app.repository.sendToView(
        opened.viewId,
        jsonEncode({'t': 'state', 'state': 'closed', 'reason': reason}),
      );
      await _pumpFor(tester);
      expect(find.text(words), findsOneWidget, reason: reason);
      expect(_page, findsNothing, reason: reason);
      await app.dispose(tester);
    }

    final tooOld = await MockApp.pump(tester, size: const Size(1440, 1200));
    tooOld.repository.openAs = (_, viewId) => ViewOpenTooOld(viewId);
    await _openTickets(tester, tooOld);
    expect(find.text('Update Opencord to open this'), findsOneWidget);
    await tooOld.dispose(tester);

    final failed = await MockApp.pump(tester, size: const Size(1440, 1200));
    final opened = await _openTickets(tester, failed);
    failed.webAreas.fail(opened.area, 'net::ERR_FAILED');
    await _pumpFor(tester);
    expect(find.text('This plugin hit an error'), findsOneWidget);
    expect(find.widgetWithText(OcButton, 'Reload'), findsOneWidget);
    await failed.dispose(tester);
  });

  // Fails if an error's details show to members who can't manage plugins,
  // or hide from those who can.
  testWidgets('details_show_only_when_allowed', (tester) async {
    const details = 'Stack trace: line 42 at /web/app.js';
    final app = await MockApp.pump(tester, size: const Size(1440, 1200));
    await _plainMember(tester, app);
    final opened = await _openTickets(tester, app);
    app.webAreas.fail(opened.area, details);
    await _pumpFor(tester);

    expect(find.text('This plugin hit an error'), findsOneWidget);
    expect(find.text(details), findsNothing);

    final server = app.repository.mockServer(_serverKey);
    server.roles[server.info.everyoneRoleId] = Role(
      id: server.info.everyoneRoleId,
      name: '@everyone',
      permissions: Permissions.viewChannel | Permissions.managePlugins,
      position: 0,
    );
    app.repository.emit(Ready(_serverKey, server.snapshot()));
    await _pumpFor(tester);
    expect(find.text(details), findsOneWidget);
    await app.dispose(tester);
  });

  // Fails if Reload doesn't close the view and open a new page.
  testWidgets('reload_reopens_the_view', (tester) async {
    final app = await MockApp.pump(tester, size: const Size(1440, 1200));
    final opened = await _openTickets(tester, app);
    app.webAreas.fail(opened.area, 'net::ERR_FAILED');
    await _pumpFor(tester);

    await tester.tap(find.widgetWithText(OcButton, 'Reload'));
    await _pumpFor(tester);

    expect(app.repository.closedViews, contains(opened.viewId));
    final area = app.webAreas.areas.keys.last;
    expect(area, isNot(opened.area));
    app.webAreas.load(area);
    await _pumpFor(tester);
    expect(find.text('This plugin hit an error'), findsNothing);
    expect(_page, findsOneWidget);
    await app.dispose(tester);
  });

  // Fails if leaving a plugin channel closes the view its tab keeps, or
  // leaves its page showing.
  testWidgets('leaving_the_channel_keeps_the_view_hidden', (tester) async {
    final app = await MockApp.pump(tester, size: const Size(1440, 1200));
    final opened = await _openTickets(tester, app);
    app.webAreas.load(opened.area);
    await _pumpFor(tester);

    app
        .read(navigationProvider.notifier)
        .openChannel(_serverKey, _channel(app, 'general'));
    await _pumpFor(tester);

    expect(find.byType(PluginArea), findsNothing);
    expect(app.repository.closedViews, isNot(contains(opened.viewId)));
    expect(app.webAreas.calls, isNot(contains('dispose:${opened.area}')));
    expect(app.webAreas.areas[opened.area]!.visible, isFalse);
    await app.dispose(tester);
  });

  // Fails if a page drawn inside Flutter that failed or stopped gives no way
  // out (`hint` not set on `WebAreaLoadFailed` or on `WebAreaGone`), or only
  // to those who see details (`body: canSeeDetails ? hint : null`).
  testWidgets(
    'a_failed_texture_page_on_linux_suggests_turning_the_switch_off',
    (tester) async {
      for (final (name, fails) in <(String, void Function(FakeWebArea))>[
        ('load failed', (page) => page.host.loadFailed('net::ERR_FAILED')),
        ('gone', (page) => page.host.processGone()),
      ]) {
        final app = await _failed(tester, fails: fails);
        expect(find.text(_hint), findsOneWidget, reason: name);
        await app.dispose(tester);
      }
    },
  );

  // Fails if a floating page gets the hint (the `WebAreaTexture` test
  // dropped).
  testWidgets('a_floating_pages_failure_has_no_hint', (tester) async {
    final app = await _failed(
      tester,
      surface: const WebAreaFloating(),
      fails: (page) => page.host.loadFailed('net::ERR_FAILED'),
    );
    expect(find.text(_hint), findsNothing);
    await app.dispose(tester);
  });

  // Fails if Windows' texture pages get it, where there's no such switch
  // (the `defaultTargetPlatform` test dropped).
  testWidgets('a_windows_texture_pages_failure_has_no_hint', (tester) async {
    final app = await _failed(
      tester,
      platform: TargetPlatform.windows,
      fails: (page) => page.host.loadFailed('net::ERR_FAILED'),
    );
    expect(find.text(_hint), findsNothing);
    await app.dispose(tester);
  });

  // Fails if the hint is decided by how the page began, not by its surface
  // when it failed (a page that came back floating keeps a texture's hint).
  testWidgets('a_page_back_floating_before_it_failed_has_no_hint', (
    tester,
  ) async {
    final app = await _failed(
      tester,
      fails: (page) => page.host
        ..surface(const WebAreaFloating())
        ..loadFailed('net::ERR_FAILED'),
    );
    expect(find.text(_hint), findsNothing);
    await app.dispose(tester);
  });

  // Fails if a sandbox that couldn't start gets it: with the switch off the
  // same fatal error inside the app would likely crash it
  // (`message != webAreaNoSandbox` dropped).
  testWidgets('a_sandbox_that_cant_start_has_no_hint', (tester) async {
    final app = await _failed(
      tester,
      fails: (page) => page.host.loadFailed(webAreaNoSandbox),
    );
    expect(find.text(_hint), findsNothing);
    await app.dispose(tester);
  });
}
