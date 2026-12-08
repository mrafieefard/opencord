import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/model/plugins.dart';
import 'package:opencord/core/model/web_apps.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/events.dart';
import 'package:opencord/features/plugins/website_agreement.dart';
import 'package:opencord/features/servers/server_rail.dart';
import 'package:opencord/features/settings/settings_dialog.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/features/shell/shell_keys.dart';
import 'package:opencord/ui/widgets/oc_button.dart';
import 'package:opencord/ui/widgets/oc_icon_button.dart';
import 'package:opencord/ui/widgets/oc_switch.dart';
import 'package:opencord/ui/widgets/settings.dart';
import 'package:opencord_web_area/opencord_web_area.dart';

import '../../support/app.dart';
import '../../support/floating_scenes.dart';

const _serverKey = 'opencord.example:7710';
const _plugin = 'support-tickets';
const _domains = ['api.example.com', '*.cdn.example.com'];
const _title = 'Support Tickets connects to other websites';
const _storage = 'mock-support-tickets';

/// Frames without settling: a loading area's spinner never stops.
Future<void> _pumpFor(WidgetTester tester, [int ms = 600]) async {
  for (var waited = 0; waited < ms; waited += 50) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// Installs the tickets plugin on the mock server with [domains] approved
/// by its admin, as the core's `GetPluginWebApp` would report them.
void _withWebsites(
  MockApp app, {
  String pluginId = _plugin,
  String name = 'Support Tickets',
  List<String> domains = _domains,
}) {
  final server = app.repository.mockServer(_serverKey);
  server.plugins[pluginId] = Plugin(
    id: pluginId,
    name: name,
    version: '1.0.0',
    author: 'Opencord Labs',
    description: '',
    signature: PluginSignature.signed,
    githubCheck: GithubCheck.verified,
    webDomains: [
      for (final domain in domains)
        WebDomainGrant(domain: domain, granted: true),
    ],
    userId: 9800,
    roleId: 98,
    installedAt: DateTime(2026, 12),
    updatedAt: DateTime(2026, 12),
  );
}

int _tickets(MockApp app) => app.repository
    .mockServer(_serverKey)
    .channels
    .values
    .firstWhere((channel) => channel.name == 'tickets')
    .id;

Future<void> _openTickets(WidgetTester tester, MockApp app) async {
  app.read(navigationProvider.notifier).openChannel(_serverKey, _tickets(app));
  await _pumpFor(tester);
}

/// The tickets page, opened and loaded, when its websites are agreed to.
Future<({int area, String viewId})> _openAgreed(
  WidgetTester tester,
  MockApp app,
) async {
  app.repository.agreedWebsites[(_serverKey, _plugin)] = _domains;
  await _openTickets(tester, app);
  final area = app.webAreas.areas.keys.last;
  app.webAreas.load(area);
  await _pumpFor(tester);
  final viewId = app
      .read(pluginViewProvider(ChannelPlace(_serverKey, _tickets(app))))
      .viewId!;
  return (area: area, viewId: viewId);
}

Finder _popup() => find.byType(WebsiteAgreementDialog);

Finder _inPopup(Finder finder) =>
    find.descendant(of: _popup(), matching: finder);

Finder _inSettings(Finder finder) =>
    find.descendant(of: find.byType(SettingsDialog), matching: finder);

Future<void> _openSettings(WidgetTester tester, String page) async {
  await tester.tap(
    find.byWidgetPredicate(
      (widget) => widget is OcIconButton && widget.tooltip == 'User settings',
    ),
  );
  await _pumpFor(tester, 300);
  await tester.tap(_inSettings(find.text(page)));
  await _pumpFor(tester, 300);
}

WebStorage _ticketsStorage() => const WebStorage(
  storageId: _storage,
  server: _serverKey,
  serverName: 'Opencord Dev',
  pluginId: _plugin,
  pluginName: 'Support Tickets',
);

/// Where in the fake's calls [call] first is; -1 when it isn't.
int _callAt(MockApp app, String call) => app.webAreas.calls.indexOf(call);

void main() {
  // Fails if the popup leaves out who the plugin is or what reaching other
  // websites means for the person.
  testWidgets('the_popup_shows_the_websites_and_the_ip_text', (tester) async {
    final app = await MockApp.pump(tester, size: const Size(1440, 1000));
    _withWebsites(app);
    await _openTickets(tester, app);

    expect(_popup(), findsOneWidget);
    expect(_inPopup(find.text(_title)), findsOneWidget);
    expect(_inPopup(find.text('Support Tickets')), findsOneWidget);
    expect(_inPopup(find.text('Opencord Labs')), findsOneWidget);
    expect(_inPopup(find.text('Verified')), findsOneWidget);
    expect(
      _inPopup(
        find.text(
          "While it's open, Support Tickets talks to websites outside "
          "Opencord Dev. They'll see your IP address and whatever the "
          'plugin sends them.',
        ),
      ),
      findsOneWidget,
    );
    expect(_inPopup(find.text('Show the websites (2)')), findsOneWidget);
    expect(_inPopup(find.text('api.example.com')), findsNothing);
    // Nothing is framed, so nothing is said about frames.
    expect(_inPopup(find.textContaining('inside its screen')), findsNothing);
    expect(_inPopup(find.widgetWithText(OcButton, 'Cancel')), findsOneWidget);
    expect(_inPopup(find.widgetWithText(OcButton, 'Open')), findsOneWidget);
    // Nothing loads behind it.
    expect(app.webAreas.areas, isEmpty);
    await app.dispose(tester);
  });

  // Fails if the popup doesn't warn that a framed website runs its own
  // code, or shows the entry as it is kept (`frame:`).
  testWidgets('a_framed_website_is_named_and_warned_about', (tester) async {
    final app = await MockApp.pump(tester, size: const Size(1440, 1000));
    _withWebsites(
      app,
      domains: const ['api.example.com', 'frame:www.google.com'],
    );
    await _openTickets(tester, app);

    expect(
      _inPopup(
        find.text(
          'It also shows www.google.com inside its screen. That website '
          'runs its own code there and can load other websites.',
        ),
      ),
      findsOneWidget,
    );
    await tester.tap(_inPopup(find.text('Show the websites (2)')));
    await _pumpFor(tester, 300);
    expect(_inPopup(find.text('www.google.com')), findsOneWidget);
    expect(
      _inPopup(find.text('Shown inside the screen, running its own code')),
      findsOneWidget,
    );
    expect(_inPopup(find.textContaining('frame:')), findsNothing);
    await app.dispose(tester);
  });

  // Fails if the expander hides a website, rewrites a wildcard, or doesn't
  // say what a wildcard reaches.
  testWidgets('the_expander_lists_domains_with_wildcards', (tester) async {
    final app = await MockApp.pump(tester, size: const Size(1440, 1000));
    _withWebsites(app);
    await _openTickets(tester, app);

    await tester.tap(_inPopup(find.text('Show the websites (2)')));
    await _pumpFor(tester, 300);

    expect(_inPopup(find.text('api.example.com')), findsOneWidget);
    expect(_inPopup(find.text('*.cdn.example.com')), findsOneWidget);
    expect(
      _inPopup(find.text('Any address ending in .cdn.example.com')),
      findsOneWidget,
    );
    expect(_inPopup(find.text('Hide the websites')), findsOneWidget);

    await tester.tap(_inPopup(find.text('Hide the websites')));
    await _pumpFor(tester, 300);
    expect(_inPopup(find.text('api.example.com')), findsNothing);
    await app.dispose(tester);
  });

  // Fails if a list that changed since the person agreed asks with the
  // first-time title.
  testWidgets('a_changed_list_shows_the_changed_title', (tester) async {
    final app = await MockApp.pump(tester, size: const Size(1440, 1000));
    _withWebsites(app);
    app.repository.agreedWebsites[(_serverKey, _plugin)] = ['old.example.com'];
    await _openTickets(tester, app);

    expect(
      _inPopup(find.text("Support Tickets's websites have changed")),
      findsOneWidget,
    );
    expect(_inPopup(find.text(_title)), findsNothing);
    await app.dispose(tester);
  });

  // Fails if Cancel opens the view, makes a page or fetches a file of it.
  testWidgets('declining_loads_nothing', (tester) async {
    final app = await MockApp.pump(tester, size: const Size(1440, 1000));
    _withWebsites(app);
    await _openTickets(tester, app);
    final opens = app.repository.viewOpens;

    await tester.tap(_inPopup(find.widgetWithText(OcButton, 'Cancel')));
    await _pumpFor(tester);

    expect(_popup(), findsNothing);
    expect(
      find.text('Support Tickets needs to connect to other websites'),
      findsOneWidget,
    );
    expect(find.widgetWithText(OcButton, 'Review'), findsOneWidget);
    expect(app.repository.viewOpens, opens);
    expect(app.webAreas.areas, isEmpty);
    expect(app.repository.viewFetches, isEmpty);
    expect(app.repository.agreedWebsites, isEmpty);

    // Review asks again.
    await tester.tap(find.widgetWithText(OcButton, 'Review'));
    await _pumpFor(tester);
    expect(_inPopup(find.text(_title)), findsOneWidget);
    await app.dispose(tester);
  });

  // Fails if Open doesn't agree to exactly the listed websites, or doesn't
  // open the page after.
  testWidgets('agreeing_reopens_the_view', (tester) async {
    final app = await MockApp.pump(tester, size: const Size(1440, 1000));
    _withWebsites(app);
    await _openTickets(tester, app);

    await tester.tap(_inPopup(find.widgetWithText(OcButton, 'Open')));
    await _pumpFor(tester);

    expect(app.repository.agreedWebsites[(_serverKey, _plugin)], _domains);
    expect(_popup(), findsNothing);
    final area = app.webAreas.areas.keys.single;
    app.webAreas.load(area);
    await _pumpFor(tester);
    expect(find.byType(WebArea), findsOneWidget);
    await app.dispose(tester);
  });

  // Fails if an activity starts before the person agreed, or Cancel
  // starts it anyway.
  testWidgets('starting_an_activity_asks_first', (tester) async {
    final app = await MockApp.pump(tester, size: const Size(1280, 800));
    _withWebsites(app, pluginId: 'paint', name: 'Paint');
    await openVoicePage(SceneDriver(tester));
    final voice = app.read(voiceSessionProvider);
    Future<void> pick() async {
      await tester.tap(
        find.descendant(
          of: find.byKey(ShellKeys.dock),
          matching: find.bySemanticsLabel('Activities'),
        ),
      );
      await _pumpFor(tester, 400);
      await tester.tap(find.text('Paint together').last);
      await _pumpFor(tester, 400);
    }

    await pick();
    expect(
      _inPopup(find.text('Paint connects to other websites')),
      findsOneWidget,
    );
    await tester.tap(_inPopup(find.widgetWithText(OcButton, 'Cancel')));
    await _pumpFor(tester);
    expect(app.read(activitySessionsProvider(voice.serverKey!)), isEmpty);
    expect(app.repository.agreedWebsites, isEmpty);

    await pick();
    await tester.tap(_inPopup(find.widgetWithText(OcButton, 'Open')));
    await _pumpFor(tester);
    expect(app.repository.agreedWebsites[(_serverKey, 'paint')], _domains);
    final sessions = app.read(activitySessionsProvider(voice.serverKey!));
    expect(sessions.values.single.pluginId, 'paint');
    await app.dispose(tester);
  });

  // Fails if Privacy doesn't list this device's plugin settings, or Remove
  // and Allow dialogs don't reach the core.
  testWidgets('the_privacy_page_lists_removes_and_switches_dialogs', (
    tester,
  ) async {
    final empty = await MockApp.pump(tester, size: const Size(1440, 1000));
    await _openSettings(tester, 'Privacy');
    expect(_inSettings(find.text('PLUGINS')), findsOneWidget);
    expect(_inSettings(find.text('No plugin settings yet.')), findsOneWidget);
    await empty.dispose(tester);

    final app = await MockApp.pump(tester, size: const Size(1440, 1000));
    _withWebsites(app);
    app.repository.agreedWebsites[(_serverKey, _plugin)] = _domains;
    app.repository.dialogsOff.add((_serverKey, _plugin));
    await _openSettings(tester, 'Privacy');

    expect(
      _inSettings(find.text('Support Tickets on Opencord Dev')),
      findsOneWidget,
    );
    expect(_inSettings(find.text('Agreed to its websites')), findsOneWidget);
    final dialogs = _inSettings(
      find.ancestor(
        of: find.text('Allow dialogs'),
        matching: find.byType(SettingsSwitchRow),
      ),
    );
    final toggle = find.descendant(
      of: dialogs,
      matching: find.byType(OcSwitch),
    );
    expect(tester.widget<OcSwitch>(toggle).value, isFalse);

    await tester.tap(toggle);
    await _pumpFor(tester, 300);
    expect(app.repository.dialogsOff, isEmpty);
    expect(tester.widget<OcSwitch>(toggle).value, isTrue);

    await tester.tap(_inSettings(find.widgetWithText(OcButton, 'Remove')));
    await _pumpFor(tester, 300);
    expect(app.repository.agreedWebsites, isEmpty);
    expect(_inSettings(find.text('Agreed to its websites')), findsNothing);
    await app.dispose(tester);
  });

  // Fails if Remove leaves the plugin's open page running on the websites
  // the person just withdrew.
  testWidgets('remove_closes_the_open_view', (tester) async {
    final app = await MockApp.pump(tester, size: const Size(1440, 1000));
    _withWebsites(app);
    final opened = await _openAgreed(tester, app);
    await _openSettings(tester, 'Privacy');

    await tester.tap(_inSettings(find.widgetWithText(OcButton, 'Remove')));
    await _pumpFor(tester);

    expect(app.repository.closedViews, contains(opened.viewId));
    expect(app.webAreas.areas[opened.area]!.disposed, isTrue);
    // Nothing reopened behind the settings: no new page.
    expect(app.webAreas.areas.keys, [opened.area]);
    expect(_popup(), findsNothing);
    await app.dispose(tester);
  });

  // Fails if the storage section misses a plugin's data or its size, or
  // Clear doesn't empty it and forget it.
  testWidgets('the_storage_section_lists_sizes_and_clears', (tester) async {
    final empty = await MockApp.pump(
      tester,
      size: const Size(1440, 1000),
      platform: TargetPlatform.linux,
    );
    await _openSettings(tester, 'Windows & behavior');
    expect(_inSettings(find.text('PLUGIN STORAGE')), findsOneWidget);
    expect(
      _inSettings(find.text('No plugin has stored anything.')),
      findsOneWidget,
    );
    await empty.dispose(tester);

    final app = await MockApp.pump(
      tester,
      size: const Size(1440, 1000),
      platform: TargetPlatform.linux,
    );
    app.repository.storedWebApps.addAll([
      _ticketsStorage(),
      const WebStorage(
        storageId: 'mock-paint',
        server: _serverKey,
        serverName: 'Opencord Dev',
        pluginId: 'paint',
        pluginName: 'Paint',
      ),
    ]);
    app.webAreas.storageSizes[_storage] = 2048;
    await _openSettings(tester, 'Windows & behavior');

    expect(
      _inSettings(find.text('Support Tickets on Opencord Dev')),
      findsOneWidget,
    );
    expect(_inSettings(find.text('2.0 KB')), findsOneWidget);
    expect(_inSettings(find.text('Paint on Opencord Dev')), findsOneWidget);
    expect(_inSettings(find.text('—')), findsOneWidget);

    final clear = find.descendant(
      of: _inSettings(
        find.ancestor(
          of: find.text('Support Tickets on Opencord Dev'),
          matching: find.byType(SettingsRow),
        ),
      ),
      matching: find.widgetWithText(OcButton, 'Clear'),
    );
    await tester.tap(clear);
    await _pumpFor(tester);

    expect(app.webAreas.calls, contains('clearStorage:$_storage'));
    expect(app.repository.storedWebApps.map((s) => s.storageId), [
      'mock-paint',
    ]);
    expect(find.text("Support Tickets's storage cleared"), findsOneWidget);
    expect(
      _inSettings(find.text('Support Tickets on Opencord Dev')),
      findsNothing,
    );
    await app.dispose(tester);
  });

  // Fails if storage is cleared while the plugin's page still uses it.
  testWidgets('clearing_closes_the_open_views_first', (tester) async {
    final app = await MockApp.pump(
      tester,
      size: const Size(1440, 1000),
      platform: TargetPlatform.linux,
    );
    _withWebsites(app);
    app.repository.storedWebApps.add(_ticketsStorage());
    final opened = await _openAgreed(tester, app);
    await _openSettings(tester, 'Windows & behavior');

    await tester.tap(_inSettings(find.widgetWithText(OcButton, 'Clear')).last);
    await _pumpFor(tester);

    final disposed = _callAt(app, 'dispose:${opened.area}');
    final cleared = _callAt(app, 'clearStorage:$_storage');
    expect(disposed, isNot(-1));
    expect(cleared, greaterThan(disposed));
    expect(app.repository.closedViews, contains(opened.viewId));
    // No page came back on the storage while it was cleared.
    expect(app.webAreas.areas.keys, [opened.area]);
    await app.dispose(tester);
  });

  // Fails if leaving a server leaves its plugins' data on this device.
  testWidgets('leaving_a_server_clears_its_web_storage', (tester) async {
    final app = await MockApp.pump(tester, size: const Size(1440, 1000));
    _withWebsites(app);
    app.repository.storedWebApps.add(_ticketsStorage());
    final opened = await _openAgreed(tester, app);

    await tester.tap(
      find.byWidgetPredicate(
        (widget) => widget is RailItemView && widget.name == 'Opencord Dev',
      ),
      buttons: kSecondaryButton,
    );
    await _pumpFor(tester, 300);
    await tester.tap(find.text('Leave server'));
    await _pumpFor(tester, 300);
    await tester.tap(find.widgetWithText(OcButton, 'Leave server'));
    await _pumpFor(tester);

    final disposed = _callAt(app, 'dispose:${opened.area}');
    final cleared = _callAt(app, 'clearStorage:$_storage');
    expect(cleared, greaterThan(disposed));
    expect(disposed, isNot(-1));
    expect(app.repository.storedWebApps, isEmpty);
    await app.dispose(tester);
  });

  // Fails if uninstalling a plugin leaves its data on this device, or a
  // Ready with the plugin still installed clears anything.
  testWidgets('an_uninstall_clears_its_web_storage', (tester) async {
    final app = await MockApp.pump(tester, size: const Size(1440, 1000));
    app.repository.storedWebApps.add(_ticketsStorage());
    const user = PluginUser(
      userId: 9800,
      pluginId: _plugin,
      name: 'Support Tickets',
    );
    final server = app.repository.mockServer(_serverKey);
    server.pluginUsers[user.userId] = user;
    app.repository.emit(Ready(_serverKey, server.snapshot()));
    await _pumpFor(tester);
    expect(app.webAreas.calls, isNot(contains('clearStorage:$_storage')));

    app.repository.emit(
      PluginUsersUpdated(_serverKey, const [
        PluginUser(
          userId: 9800,
          pluginId: _plugin,
          name: 'Support Tickets',
          installed: false,
        ),
      ]),
    );
    await _pumpFor(tester);

    expect(app.webAreas.calls, contains('clearStorage:$_storage'));
    expect(app.repository.storedWebApps, isEmpty);
    await app.dispose(tester);
  });
  // Fails if turning dialogs back on in Privacy leaves a page that's
  // already open answering its dialogs at once.
  testWidgets('allowing_dialogs_reaches_open_pages', (tester) async {
    final app = await MockApp.pump(tester, size: const Size(1440, 1000));
    _withWebsites(app);
    app.repository.dialogsOff.add((_serverKey, _plugin));
    final opened = await _openAgreed(tester, app);
    await _openSettings(tester, 'Privacy');

    await tester.tap(
      _inSettings(
        find.descendant(
          of: find.ancestor(
            of: find.text('Allow dialogs'),
            matching: find.byType(SettingsSwitchRow),
          ),
          matching: find.byType(OcSwitch),
        ),
      ),
    );
    await _pumpFor(tester, 300);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _pumpFor(tester, 400);
    expect(find.byType(SettingsDialog), findsNothing);

    final answer = app.webAreas.askDialog(opened.area, 'alert', 'Ticket saved');
    await _pumpFor(tester);
    expect(find.text('Ticket saved'), findsOneWidget);
    await tester.tap(find.widgetWithText(OcButton, 'OK'));
    await _pumpFor(tester);
    expect(await answer, (ok: true, text: null));
    await app.dispose(tester);
  });

  // Fails if a view opens on a plugin's storage while it is being cleared.
  testWidgets('nothing_opens_while_storage_clears', (tester) async {
    final app = await MockApp.pump(tester, size: const Size(1440, 1000));
    _withWebsites(app);
    final opened = await _openAgreed(tester, app);
    final gate = Completer<void>();
    app.webAreas.onClear = (_) => gate.future;

    final clearing = app.read(pluginWebDataProvider).clear(_ticketsStorage());
    await _pumpFor(tester);
    expect(find.text("Support Tickets's storage was cleared"), findsOneWidget);
    final opens = app.repository.viewOpens;

    await tester.tap(find.widgetWithText(OcButton, 'Reload'));
    await _pumpFor(tester);
    expect(app.repository.viewOpens, opens);
    expect(app.webAreas.areas.keys, [opened.area]);

    gate.complete();
    await clearing;
    await _pumpFor(tester);
    expect(app.repository.viewOpens, opens + 1);
    expect(app.webAreas.areas, hasLength(2));
    await app.dispose(tester);
  });
}
