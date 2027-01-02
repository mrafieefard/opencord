// The server's own settings on the server settings pages (server settings
// plan, Task 10): which rows a member sees, what waits for the save bar and
// what is sent.
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/mock/mock_repository.dart';
import 'package:opencord/core/model/channel.dart';
import 'package:opencord/core/model/permissions.dart';
import 'package:opencord/core/model/server.dart';
import 'package:opencord/core/model/user.dart';
import 'package:opencord/core/providers/hosting_state.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/features/settings/server/music/music_page.dart';
import 'package:opencord/features/settings/server/plugins/plugins_page.dart';
import 'package:opencord/features/settings/server/voice_page.dart';
import 'package:opencord/features/settings/server_settings.dart';
import 'package:opencord/features/settings/settings_dialog.dart';
import 'package:opencord/features/shell/desktop_shell.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_theme.dart';
import 'package:opencord/ui/widgets/oc_button.dart';
import 'package:opencord/ui/widgets/oc_switch.dart';
import 'package:opencord/ui/widgets/settings.dart';

import '../../support/app.dart';
import '../../support/save_bar.dart';

const _dev = 'opencord.example:7710';
const _berlin = 'rust-berlin.example:7710';
const _self = 1000;

final _repos = <MockRepository>[];

/// Like [testWidgets], and lets go of the page and of its mock server before
/// the test ends, so no timer outlives it.
void _test(String name, Future<void> Function(WidgetTester tester) body) {
  testWidgets(name, (tester) async {
    await body(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    for (final repo in _repos) {
      repo.dispose();
    }
    _repos.clear();
    await tester.pump(const Duration(seconds: 10));
  });
}

/// What the app asked the server to change, in order.
final _sent = <Map<String, String?>>[];

class _SpyHosting extends HostingNotifier {
  _SpyHosting(super.serverKey);

  @override
  Future<void> change(Map<String, String?> changes) {
    _sent.add(Map.of(changes));
    return super.change(changes);
  }
}

class _FakeServer extends ServerNotifier {
  _FakeServer(super.serverKey, this.data);

  final ServerData data;

  @override
  ServerState build() => ServerState(
    key: serverKey,
    connection: const ConnectionStatus.connected(),
    data: data,
  );
}

/// A server as a member sees it: who owns it, what they may do, whether
/// voice is on and whether the server has settings the app can change.
ServerData _data({
  bool owner = true,
  Permissions permissions = Permissions.manageServer,
  bool voice = true,
  bool hosting = true,
}) => ServerData(
  self: const User(id: _self, displayName: 'Alex'),
  info: ServerInfo(
    serverIdHex: '01',
    name: 'Test',
    everyoneRoleId: 1,
    ownerId: owner ? _self : 5,
  ),
  channels: const <int, Channel>{},
  roles: const {},
  members: const {},
  serverPermissions: permissions,
  channelPermissions: const {},
  voiceEnabled: voice,
  hostingSettings: hosting,
);

class _NoPlugins extends MockRepository {
  _NoPlugins() : super(random: Random(1), simulateLife: false);

  @override
  Future<List<Plugin>> fetchPlugins(String serverKey) async =>
      throw const RepoException(
        RepoErrorKind.invalidArgument,
        'The plugins are away',
      );
}

class _Scene {
  _Scene(this.repo, this.container, this.changes);

  final MockRepository repo;
  final ProviderContainer container;
  final SettingsChanges changes;
}

/// [page] as the settings dialog shows it, without the dialog: its changes
/// go to [_Scene.changes].
Future<_Scene> _pump(
  WidgetTester tester,
  Widget page, {
  String key = _dev,
  ServerData? data,
  MockRepository? repo,
}) async {
  _sent.clear();
  tester.view.physicalSize = const Size(1000, 3200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final repository =
      repo ?? MockRepository(random: Random(1), simulateLife: false);
  repository.start();
  _repos.add(repository);
  final changes = SettingsChanges();
  addTearDown(changes.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        repositoryProvider.overrideWithValue(repository),
        serverProvider(
          key,
        ).overrideWith(() => _FakeServer(key, data ?? _data())),
        hostingProvider.overrideWith2(_SpyHosting.new),
      ],
      child: MaterialApp(
        theme: buildTheme(OcColors.dark),
        home: SettingsScope(
          changes: changes,
          child: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: page,
            ),
          ),
        ),
      ),
    ),
  );
  await _settle(tester);
  return _Scene(
    repository,
    ProviderScope.containerOf(tester.element(find.byType(Scaffold))),
    changes,
  );
}

Future<void> _settle(WidgetTester tester, [int ms = 600]) async {
  for (var waited = 0; waited < ms; waited += 50) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// Presses Save the way the bar does, letting the mock server answer.
Future<void> _save(WidgetTester tester, _Scene scene) async {
  final saving = scene.changes.save();
  await _settle(tester, 600);
  await saving;
}

Finder _row(String title) => find
    .ancestor(of: find.text(title), matching: find.byType(SettingsRow))
    .first;

Finder _fieldOn(String title) =>
    find.descendant(of: _row(title), matching: find.byType(EditableText));

OcSwitch _switchOn(WidgetTester tester, String title) =>
    tester.widget<OcSwitch>(
      find.descendant(of: _row(title), matching: find.byType(OcSwitch)),
    );

Future<void> _tapSwitch(WidgetTester tester, String title) async {
  await tester.tap(
    find.descendant(of: _row(title), matching: find.byType(OcSwitch)),
  );
  await _settle(tester, 200);
}

const _noNode =
    'No voice node is online. Nobody can join a call until one connects.';
const _people = 'People per voice channel';
const _local = 'Local voice server';
const _port = 'Voice port (UDP)';
const _address = 'Voice address';

void main() {
  _test('an older server shows no hosting sections', (tester) async {
    final scene = await _pump(
      tester,
      const ServerVoicePage(serverKey: _dev),
      data: _data(hosting: false),
    );

    expect(find.text('SCREEN SHARE'), findsOneWidget);
    expect(find.text('VOICE ON THIS SERVER'), findsNothing);
    expect(find.text(_local), findsNothing);
    expect(scene.container.exists(hostingProvider(_dev)), isFalse);
  });

  _test('the voice page can turn voice back on when it is off', (tester) async {
    final off = _data(voice: false);
    expect(
      serverSettingsPages(off, _dev).map((page) => page.id),
      contains('voice'),
    );
    expect(
      serverSettingsPages(
        _data(voice: false, hosting: false),
        _dev,
      ).map((page) => page.id),
      isNot(contains('voice')),
    );

    final repo = MockRepository(random: Random(1), simulateLife: false);
    repo.hostingOf(_dev).update({'voice.enabled': 'false'});
    final scene = await _pump(
      tester,
      const ServerVoicePage(serverKey: _dev),
      data: off,
      repo: repo,
    );

    // Only the first section: the rest needs voice.
    expect(find.text('VOICE ON THIS SERVER'), findsOneWidget);
    expect(find.text('SCREEN SHARE'), findsNothing);
    expect(_switchOn(tester, 'Voice and video').value, isFalse);

    await _tapSwitch(tester, 'Voice and video');
    expect(scene.changes.dirty, isTrue);
    await _save(tester, scene);
    // True is the default, so turning it back on is a reset.
    expect(_sent, [
      {'voice.enabled': null},
    ]);
    expect(repo.hostingOf(_dev).read()['voice.enabled']!.value, 'true');
  });

  _test('a member with Manage server sees no owner settings', (tester) async {
    await _pump(
      tester,
      const ServerVoicePage(serverKey: _berlin),
      key: _berlin,
      data: _data(owner: false),
    );

    expect(find.text('VOICE ON THIS SERVER'), findsOneWidget);
    expect(find.text(_people), findsOneWidget);
    expect(find.text('Voice and video'), findsOneWidget);
    for (final owners in [_local, _port, _address]) {
      expect(find.text(owners), findsNothing, reason: owners);
    }
  });

  _test('a member with only Manage music or Manage plugins sees no '
      'error and nothing is fetched', (tester) async {
    final music = await _pump(
      tester,
      const ServerMusicPage(serverKey: _dev),
      data: _data(owner: false, permissions: Permissions.musicManage),
    );
    expect(music.container.exists(hostingProvider(_dev)), isFalse);
    expect(find.text('Music port (UDP)'), findsNothing);
    expect(find.text('Try again'), findsNothing);

    final plugins = await _pump(
      tester,
      const ServerPluginsPage(serverKey: _dev),
      data: _data(owner: false, permissions: Permissions.managePlugins),
    );
    expect(plugins.container.exists(hostingProvider(_dev)), isFalse);
    expect(find.text('LIMITS FOR PLUGINS'), findsNothing);
    expect(find.text('Try again'), findsNothing);
  });

  _test("plugins can be turned back on when their list doesn't load", (
    tester,
  ) async {
    await _pump(
      tester,
      const ServerPluginsPage(serverKey: _dev),
      repo: _NoPlugins(),
    );

    expect(find.text('Retry'), findsOneWidget);
    expect(find.text('LIMITS FOR PLUGINS'), findsOneWidget);
    expect(_switchOn(tester, 'Run plugins').onChanged, isNotNull);
    expect(find.text('Most plugins'), findsOneWidget);
  });

  _test('the voice page says when no voice node is online', (tester) async {
    final repo = MockRepository(random: Random(1), simulateLife: false);
    repo.hostingOf(_dev).update({'voice.local': 'false'});
    await _pump(tester, const ServerVoicePage(serverKey: _dev), repo: repo);
    expect(find.text(_noNode), findsOneWidget);

    // Another node is online: the line goes, on the next read.
    repo.hostingOf(_dev).otherNodesOnline = 1;
    await _settle(tester, 6000);
    expect(find.text(_noNode), findsNothing);

    // Local voice runs again: no line either.
    repo.hostingOf(_dev)
      ..otherNodesOnline = 0
      ..update({'voice.local': 'true'});
    await _settle(tester, 6000);
    expect(find.text(_noNode), findsNothing);
  });

  _test('a held setting is locked and names its variable', (tester) async {
    final repo = MockRepository(random: Random(1), simulateLife: false);
    repo.hostingOf(_dev).held
      ..['voice.local'] = 'OPENCORD_VOICE_LOCAL'
      ..['voice.udp_port'] = 'OPENCORD_VOICE_UDP_PORT';
    await _pump(tester, const ServerVoicePage(serverKey: _dev), repo: repo);

    expect(
      find.text("Set by the server's environment (OPENCORD_VOICE_LOCAL)."),
      findsOneWidget,
    );
    expect(
      find.text("Set by the server's environment (OPENCORD_VOICE_UDP_PORT)."),
      findsOneWidget,
    );
    expect(_switchOn(tester, _local).onChanged, isNull);
    expect(
      tester.widget<EditableText>(_fieldOn(_port)).readOnly,
      isTrue,
      reason: 'the port field is disabled',
    );
    // A free setting beside them still works.
    expect(_switchOn(tester, 'Voice and video').onChanged, isNotNull);
  });

  _test('only changed settings are sent', (tester) async {
    final scene = await _pump(tester, const ServerVoicePage(serverKey: _dev));

    await tester.enterText(_fieldOn(_people), '50');
    await _settle(tester, 100);
    expect(scene.changes.dirty, isTrue);
    await _save(tester, scene);

    expect(_sent, [
      {'voice.max_participants_per_channel': '50'},
    ]);
    expect(find.text('Reset'), findsOneWidget);

    // Reset goes back to the default, and only that is sent.
    await tester.tap(find.widgetWithText(OcButton, 'Reset'));
    await _settle(tester, 100);
    await _save(tester, scene);
    expect(_sent.last, {'voice.max_participants_per_channel': null});
    expect(find.text('Reset'), findsNothing);
  });

  _test('typing the default back resets the setting', (tester) async {
    final scene = await _pump(tester, const ServerVoicePage(serverKey: _dev));
    final hosting = scene.repo.hostingOf(_dev);
    final def = hosting
        .read()
        .settings
        .firstWhere((s) => s.key == 'voice.max_participants_per_channel')
        .defaultValue;

    await tester.enterText(_fieldOn(_people), '50');
    await _settle(tester, 100);
    await _save(tester, scene);
    expect(_sent.last, {'voice.max_participants_per_channel': '50'});

    await tester.enterText(_fieldOn(_people), def);
    await _settle(tester, 100);
    await _save(tester, scene);

    // A reset, not the default as a typed value: the server keeps no
    // override, and the row's Reset button is gone because it is the default.
    expect(_sent.last, {'voice.max_participants_per_channel': null});
    expect(find.text('Reset'), findsNothing);
  });

  _test('turning local voice off alone asks first, and with a node '
      'online it does not', (tester) async {
    final repo = MockRepository(random: Random(1), simulateLife: false);
    final scene = await _pump(
      tester,
      const ServerVoicePage(serverKey: _dev),
      repo: repo,
    );
    expect(_switchOn(tester, _local).value, isTrue);

    await _tapSwitch(tester, _local);
    expect(find.text('Turn off local voice?'), findsOneWidget);
    expect(
      find.text('Nobody can join a call until another voice node connects.'),
      findsOneWidget,
    );
    await tester.tap(find.widgetWithText(OcButton, 'Cancel'));
    await _settle(tester, 300);
    expect(_switchOn(tester, _local).value, isTrue);
    expect(scene.changes.dirty, isFalse);

    await _tapSwitch(tester, _local);
    await tester.tap(find.widgetWithText(OcButton, 'Turn off'));
    await _settle(tester, 300);
    expect(_switchOn(tester, _local).value, isFalse);
    expect(scene.changes.dirty, isTrue);

    // Turning it back on asks nothing.
    await _tapSwitch(tester, _local);
    expect(find.text('Turn off local voice?'), findsNothing);
    expect(_switchOn(tester, _local).value, isTrue);

    // With another node online it is not the last one: no question.
    repo.hostingOf(_dev).otherNodesOnline = 1;
    await _settle(tester, 6000);
    await _tapSwitch(tester, _local);
    expect(find.text('Turn off local voice?'), findsNothing);
    expect(_switchOn(tester, _local).value, isFalse);
  });

  _test('a voice problem can be tried again', (tester) async {
    final repo = MockRepository(random: Random(1), simulateLife: false);
    repo.hostingOf(_dev)
      ..voiceProblem = 'The voice port is taken by another program.'
      ..musicProblem = 'The music port is taken by another program.';
    await _pump(tester, const ServerVoicePage(serverKey: _dev), repo: repo);

    expect(
      find.text('The voice port is taken by another program.'),
      findsOneWidget,
    );
    expect(
      find.text('The music port is taken by another program.'),
      findsOneWidget,
    );
    expect(find.text('Try again'), findsOneWidget);

    await tester.tap(find.widgetWithText(OcButton, 'Try again'));
    await _settle(tester, 300);
    expect(_sent, [
      {'voice.local': 'true'},
    ]);
  });

  _test('typing keeps the cursor in place while the 5-second read '
      'arrives', (tester) async {
    final repo = MockRepository(random: Random(1), simulateLife: false);
    await _pump(tester, const ServerVoicePage(serverKey: _dev), repo: repo);

    await tester.tap(_fieldOn(_people));
    await tester.pump();
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '1234',
        selection: TextSelection.collapsed(offset: 2),
      ),
    );
    await _settle(tester, 100);

    repo.hostingOf(_dev).voiceProblem = 'Voice stopped by itself.';
    await _settle(tester, 6000);

    expect(
      find.text('Voice stopped by itself.'),
      findsOneWidget,
      reason: 'read',
    );
    final controller = tester
        .widget<EditableText>(_fieldOn(_people))
        .controller;
    expect(controller.text, '1234');
    expect(controller.selection, const TextSelection.collapsed(offset: 2));
  });

  testWidgets('a refused number shows the server\'s reason in the bar', (
    tester,
  ) async {
    final app = await MockApp.pump(tester);
    await tester.tap(
      find.descendant(
        of: find.byKey(DesktopShell.sidebarKey),
        matching: find.text('Opencord Dev'),
      ),
    );
    await _settle(tester, 200);
    await tester.tap(find.text('Server settings'));
    await _settle(tester, 300);
    await tester.tap(
      find
          .descendant(
            of: find.byType(SettingsDialog),
            matching: find.text('Voice & Video'),
          )
          .first,
    );
    await _settle(tester, 400);

    await tester.enterText(_fieldOn(_people), '9000');
    await saveSettings(tester);

    expect(
      find.text('The voice channel size must be between 1 and 500'),
      findsOneWidget,
    );
    expect(
      app.repository
          .hostingOf(_dev)
          .read()['voice.max_participants_per_channel']!
          .value,
      '99',
    );
    // The bar stays: the number is still there to fix.
    expect(saveBarButton('Save changes'), findsOneWidget);
    await app.dispose(tester);
  });
}
