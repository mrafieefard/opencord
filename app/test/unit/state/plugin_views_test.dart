import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/model/channel.dart';
import 'package:opencord/core/mock/mock_repository.dart';
import 'package:opencord/core/providers/plugin_views.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/rust/core_mapping.dart';
import 'package:opencord/core/rust/identity_store.dart';
import 'package:opencord/core/rust/rust_repository.dart';
import 'package:opencord/core/settings/key_value_store.dart';
import 'package:opencord/src/rust/api/types.dart' as core;
import 'package:opencord_web_area/opencord_web_area.dart';

import '../../support/fake_core.dart';

void main() {
  // Fails if the pictures kept with notes pile up past their count or
  // their bytes in all, or if the cap drops any but the oldest.
  test('note_pictures_are_capped_by_count_and_bytes', () {
    final registry = PluginViewRegistry();
    WebAreaPixels pixels(int bytes) => WebAreaPixels(
      bytes: Uint8List(bytes),
      width: 1,
      height: 1,
      stride: 4,
      format: WebAreaPixelFormat.bgra,
    );
    ChannelPlace at(int channel) => ChannelPlace('s', channel);
    for (var channel = 0; channel < 8; channel++) {
      registry.keepPicture(at(channel), pixels(4));
    }
    expect(registry.pictureOf(at(0)), isNull);
    expect(registry.pictureOf(at(1)), isNull);
    expect(registry.pictureOf(at(2)), isNotNull);
    expect(registry.pictureOf(at(7)), isNotNull);

    final half = pluginNotePicturesMaxBytes ~/ 2 + 1;
    registry
      ..keepPicture(at(10), pixels(half))
      ..keepPicture(at(11), pixels(half));
    // Oldest first, small or not, until the newest fits.
    expect(registry.pictureOf(at(7)), isNull);
    expect(registry.pictureOf(at(10)), isNull);
    expect(registry.pictureOf(at(11)), isNotNull);
  });

  // Fails if the app's views per session drift from the server's
  // VIEWS_PER_SESSION: the room would be made too late or too soon.
  test('the_views_limit_matches_the_server', () {
    final limits = File(
      '../crates/opencord-plugins/src/limits.rs',
    ).readAsStringSync();
    final found = RegExp(
      r'pub const VIEWS_PER_SESSION: usize = (\d+);',
    ).firstMatch(limits);
    expect(found, isNotNull);
    expect(int.parse(found!.group(1)!), pluginViewsPerSession);
  });

  // Fails if the app's note limit and the core's differ: a note the core
  // refuses would read as a closed view, or one it keeps would be dropped.
  test('the_note_limit_matches_the_core', () {
    final notes = File(
      '../crates/opencord-core/src/views/web/notes.rs',
    ).readAsStringSync();
    final found = RegExp(
      r'pub\(crate\) const NOTE_MAX_BYTES: usize = ([\d_ *]+);',
    ).firstMatch(notes);
    expect(found, isNotNull);
    final bytes = found!
        .group(1)!
        .split('*')
        .map((factor) => int.parse(factor.trim().replaceAll('_', '')))
        .reduce((a, b) => a * b);
    expect(bytes, pluginNoteMaxBytes);
  });

  // Fails if the app's copy of the sandbox message and the native one
  // differ: that failure would then offer to turn the switch off.
  test('the_sandbox_message_matches_the_native_one', () {
    final native = File(
      'packages/opencord_web_area/linux/plugin_inside.cc',
    ).readAsStringSync();
    final found = RegExp(
      r'constexpr const char\* kNoSandbox =((?:\s*"[^"]*")+);',
    ).firstMatch(native);
    expect(found, isNotNull);
    final message = RegExp(
      r'"([^"]*)"',
    ).allMatches(found!.group(1)!).map((literal) => literal.group(1)!).join();
    expect(webAreaNoSandbox, message);
  });

  TestWidgetsFlutterBinding.ensureInitialized();

  // Fails if core plugin channel or state cannot be mapped to model, or Ready ignores pluginChannelTypes.
  test('channel_kind_and_state_map_from_the_core', () {
    const coreChannel = core.Channel(
      icon: '',
      id: 42,
      kind: core.ChannelKind.plugin,
      name: 'tickets',
      topic: 'Get help here',
      parentId: 10,
      position: 3,
      overwrites: [],
      bitrate: 64000,
      userLimit: 0,
      textInVoice: true,
      pluginId: 'support-desk',
      typeKey: 'tickets',
      pluginState: core.PluginChannelState.available,
    );

    final channel = channelFrom(coreChannel);
    expect(channel.kind, ChannelKind.plugin);
    expect(channel.pluginId, 'support-desk');
    expect(channel.typeKey, 'tickets');
    expect(channel.pluginState, PluginChannelState.available);
    expect(channel.isAvailablePlugin, isTrue);
    expect(channel.isPlugin, isTrue);

    const stoppedCore = core.Channel(
      icon: '',
      id: 43,
      kind: core.ChannelKind.plugin,
      name: 'archive',
      parentId: null,
      position: 4,
      overwrites: [],
      bitrate: 64000,
      userLimit: 0,
      textInVoice: true,
      pluginId: 'support-desk',
      typeKey: 'tickets',
      pluginState: core.PluginChannelState.pluginStopped,
    );
    final stopped = channelFrom(stoppedCore);
    expect(stopped.kind, ChannelKind.plugin);
    expect(stopped.pluginState, PluginChannelState.pluginStopped);
    expect(stopped.isAvailablePlugin, isFalse);
    expect(stopped.isPlugin, isTrue);

    // Ready snapshot keeps plugin channels and pluginChannelTypes
    final ready = snapshotFrom(
      core.ReadySnapshot(
        selfUser: const core.User(
          id: 1,
          publicKeyHex: 'aa',
          fingerprint: 'fp',
          displayName: 'Alex',
          avatarHash: null,
        ),
        server: const core.ServerInfo(
          serverIdHex: '01',
          name: 'Opencord',
          description: '',
          ownerId: 1,
          everyoneRoleId: 1,
          openJoin: false,
        ),
        channels: const [coreChannel],
        roles: const [],
        members: const [],
        presences: const [],
        serverPermissions: 0,
        channelPermissions: const [],
        voiceStates: const [],
        streams: const [],
        voiceEnabled: false,
        voiceSettings: coreVoiceSettings,
        soundboardSounds: const [],
        addresses: const core.ServerAddresses(domains: []),
        commands: const core.CommandList(commands: [], resultsPublic: true),
        uploadSettings: coreUploadSettings,
        privateMessages: false,
        privateSettings: const core.PrivateSettings(
          enabled: false,
          friendsOnly: false,
          allowedByConfig: false,
        ),
        pluginUsers: const [],
        pluginChannelTypes: const [
          core.PluginChannelType(
            pluginId: 'support-desk',
            typeKey: 'tickets',
            name: 'Tickets',
            description: 'Support desk tickets',
            icon: 'assets/icon.png',
            pluginName: 'Support Desk',
          ),
        ],
        pluginActivities: const [],
        activitySessions: const [],
        hostingSettings: false,
      ),
    );

    expect(ready.channels, hasLength(1));
    expect(ready.channels.first.kind, ChannelKind.plugin);
    expect(ready.pluginChannelTypes, hasLength(1));
    expect(ready.pluginChannelTypes.first.pluginId, 'support-desk');
    expect(ready.pluginChannelTypes.first.typeKey, 'tickets');
    expect(ready.pluginChannelTypes.first.name, 'Tickets');
  });

  // Fails if output for one viewId is routed to another view's page.
  test(
    'a_view_output_reaches_only_its_controller (two views open: repository stream -> provider -> controller -> page)',
    () async {
      final repository = _ViewRepository(
        (channelId) => channelId == 10 ? 'view_1' : 'view_2',
      );
      final web = FakeWebAreaPlatform();
      final container = _container(repository, web);
      addTearDown(container.dispose);

      final sub1 = container.listen(
        pluginViewProvider(ChannelPlace('srv1', 10)),
        (_, _) {},
      );
      final sub2 = container.listen(
        pluginViewProvider(ChannelPlace('srv1', 20)),
        (_, _) {},
      );
      sub1.read().setTheme(_theme);
      await pumpEventQueue();
      final area1 = _areaOf(web, sub1.read());
      sub2.read().setTheme(_theme);
      await pumpEventQueue();
      final area2 = _areaOf(web, sub2.read());
      expect(area2, isNot(area1));
      web
        ..load(area1)
        ..load(area2);
      await pumpEventQueue();

      repository.outputs
        ..add(ViewOutput(viewId: 'view_1', json: _event('one')))
        ..add(ViewOutput(viewId: 'view_2', json: _event('two')));
      await pumpEventQueue();

      expect(_events(web, area1), ['one']);
      expect(_events(web, area2), ['two']);
    },
  );

  // Fails if disposing the provider subscription does not close the view in
  // the repository, or leaves its page.
  test('closing_the_provider_closes_the_view', () async {
    final repository = _ViewRepository((_) => 'view_99');
    final web = FakeWebAreaPlatform();
    final container = _container(repository, web);

    final sub = container.listen(
      pluginViewProvider(ChannelPlace('srv1', 10)),
      (_, _) {},
    );
    sub.read().setTheme(_theme);
    await pumpEventQueue();
    final area = _areaOf(web, sub.read());

    expect(repository.closed, isEmpty);

    // Closing the subscription disposes the autoDispose provider
    sub.close();
    await pumpEventQueue();

    expect(repository.closed, contains('view_99'));
    expect(web.calls, contains('dispose:$area'));
    container.dispose();
  });

  // Fails if the view opens before an area gives it its theme, or opens
  // twice when the theme changes.
  test('the_view_opens_with_the_first_theme', () async {
    final repository = _ViewRepository((_) => 'view_ctx_1');
    final container = _container(repository, FakeWebAreaPlatform());
    addTearDown(container.dispose);

    final sub = container.listen(
      pluginViewProvider(ChannelPlace('srv1', 10)),
      (_, _) {},
    );
    await pumpEventQueue();
    expect(repository.opens, 0);

    sub.read().setTheme(_theme);
    await pumpEventQueue();
    expect(repository.opens, 1);

    sub.read().setTheme({..._theme, 'mode': 'light'});
    await pumpEventQueue();
    expect(repository.opens, 1);
  });

  // Fails if repository openView error is swallowed instead of setting
  // the error state.
  test('open_failure_sets_controller_error', () async {
    final fakeCore = FakeCoreApi()
      ..viewOpenError = const core.CoreError.invalidInput(
        message: 'no such channel',
      );
    final repository = await RustRepository.open(
      core: fakeCore,
      identities: MemoryIdentityStore(),
      store: MemoryKeyValueStore(),
    );
    repository.start();
    addTearDown(repository.dispose);

    final container = _container(repository, FakeWebAreaPlatform());
    addTearDown(container.dispose);

    final sub = container.listen(
      pluginViewProvider(ChannelPlace('srv1', 10)),
      (_, _) {},
    );
    final controller = sub.read()..setTheme(_theme);
    await pumpEventQueue();

    expect(
      controller.state,
      isA<PluginViewError>().having(
        (state) => state.details,
        'details',
        contains('no such channel'),
      ),
    );
  });

  // Fails if outputs emitted before openView returns are lost, or reach the
  // page before it loaded.
  test('outputs_emitted_before_view_open_returns_are_delivered', () async {
    late final _ViewRepository repository;
    repository = _ViewRepository(
      (_) => 'early_view',
      beforeOpen: (viewId) => repository.outputs.add(
        ViewOutput(viewId: viewId, json: _event('early')),
      ),
    );
    final web = FakeWebAreaPlatform();
    final container = _container(repository, web);
    addTearDown(container.dispose);

    final sub = container.listen(
      pluginViewProvider(ChannelPlace('srv1', 10)),
      (_, _) {},
    );
    sub.read().setTheme(_theme);
    await pumpEventQueue();
    final area = _areaOf(web, sub.read());
    expect(_events(web, area), isEmpty);

    web.load(area);
    await pumpEventQueue();
    expect(_events(web, area), ['early']);
  });

  // Fails if a failed open leaves the provider listening to every view's
  // output: with no view id to match, it would hold each one for good.
  test('a_failed_open_stops_listening_to_view_outputs', () async {
    final repository = _FailingOpenRepository();
    final container = _container(repository, FakeWebAreaPlatform());
    addTearDown(container.dispose);

    final sub = container.listen(
      pluginViewProvider(ChannelPlace('srv1', 10)),
      (_, _) {},
    );
    final controller = sub.read()..setTheme(_theme);
    await pumpEventQueue();

    expect(repository.opens, 1);
    expect(
      controller.state,
      isA<PluginViewError>().having(
        (state) => state.details,
        'details',
        'channel not found',
      ),
    );
    // The page still shows the error, so the provider is alive.
    expect(repository.outputs.hasListener, isFalse);
  });

  // Fails if the mock gives back a note made before its plugin's web files
  // changed, older than 30 days, after its storage was forgotten or the
  // note dropped; keeps one over 3 MB, for another place, or for a view
  // that isn't open.
  test('the_mock_drops_a_note_after_an_update', () async {
    var now = DateTime.utc(2026, 12, 9);
    final repository = MockRepository(simulateLife: false, clock: () => now);
    addTearDown(repository.dispose);
    final server = repository.world.servers.first;
    final channel = server.channels.values.firstWhere(
      (channel) => channel.isAvailablePlugin,
    );
    final pluginId = channel.pluginId!;
    final place = 'channel:${channel.id}';
    await repository.agreeToWebsites(server.key, pluginId);
    Future<ViewOpenWeb> open() async =>
        await repository.openView(server.key, channel.id) as ViewOpenWeb;
    final refused = throwsA(
      isA<RepoException>().having(
        (error) => error.kind,
        'kind',
        RepoErrorKind.invalidArgument,
      ),
    );

    final first = await open();
    await repository.saveWebNote(first.viewId, place, 'note');
    await repository.closeView(first.viewId);
    await expectLater(repository.loadWebNote(first.viewId, place), refused);
    final second = await open();
    expect(await repository.loadWebNote(second.viewId, place), 'note');
    await expectLater(
      repository.saveWebNote(second.viewId, 'channel:${channel.id + 1}', 'n'),
      refused,
    );
    await expectLater(
      repository.saveWebNote(second.viewId, place, 'x' * (3 * 1024 * 1024 + 1)),
      refused,
    );
    expect(await repository.loadWebNote(second.viewId, place), 'note');

    repository.mockWebFilesVersion[pluginId] = 2;
    expect(await repository.loadWebNote(second.viewId, place), isNull);
    repository.mockWebFilesVersion[pluginId] = 1;
    expect(await repository.loadWebNote(second.viewId, place), isNull);

    await repository.saveWebNote(second.viewId, place, 'note');
    now = now.add(const Duration(days: 29));
    expect(await repository.loadWebNote(second.viewId, place), 'note');
    now = now.add(const Duration(days: 2));
    expect(await repository.loadWebNote(second.viewId, place), isNull);

    await repository.saveWebNote(second.viewId, place, 'note');
    await repository.forgetWebStorage(second.storageId);
    expect(await repository.loadWebNote(second.viewId, place), isNull);

    await repository.saveWebNote(second.viewId, place, 'note');
    await repository.dropWebNote(second.storageId, place);
    expect(await repository.loadWebNote(second.viewId, place), isNull);
  });
}

const Map<String, Object?> _theme = {
  'mode': 'dark',
  'vars': {'--opencord-bg': '#000000'},
};

ProviderContainer _container(
  OpencordRepository repository,
  FakeWebAreaPlatform web,
) => ProviderContainer(
  overrides: [
    repositoryProvider.overrideWithValue(repository),
    webAppsEnvironmentProvider.overrideWithValue(
      WebAppsEnvironment(
        platform: web,
        uploadsDir: Directory.systemTemp.path,
        pickFiles: ({required multiple, required accept}) async => const [],
      ),
    ),
  ],
);

/// The fake's area for [controller]'s page: the newest one.
int _areaOf(FakeWebAreaPlatform web, PluginViewController controller) {
  expect(controller.web, isNotNull, reason: 'no page was made');
  return web.areas.keys.last;
}

String _event(String name) =>
    jsonEncode({'t': 'event', 'name': name, 'data': null});

/// The names of the events posted to [area]'s page.
List<String> _events(FakeWebAreaPlatform web, int area) => [
  for (final json in web.areas[area]!.posted)
    if (jsonDecode(json) case {'t': 'event', 'name': final String name}) name,
];

/// Refuses every open, and lets the test see who listens to view outputs.
class _FailingOpenRepository extends MockRepository {
  final outputs = StreamController<ViewOutput>.broadcast();
  var opens = 0;

  @override
  Stream<ViewOutput> get viewOutputs => outputs.stream;

  @override
  Future<ViewOpen> openView(String serverKey, int channelId) async {
    opens++;
    throw const RepoException(RepoErrorKind.notFound, 'channel not found');
  }
}

/// Opens every view as a web app with the id [viewIdFor] gives, and lets the
/// test send outputs and see inputs and closes.
class _ViewRepository extends MockRepository {
  _ViewRepository(this.viewIdFor, {this.beforeOpen});

  final String Function(int channelId) viewIdFor;

  /// Runs inside the open, before it answers.
  final void Function(String viewId)? beforeOpen;

  final outputs = StreamController<ViewOutput>.broadcast();
  final inputs = <(String, String)>[];
  final closed = <String>[];
  var opens = 0;

  @override
  Stream<ViewOutput> get viewOutputs => outputs.stream;

  @override
  Future<ViewOpen> openView(String serverKey, int channelId) async {
    opens++;
    final viewId = viewIdFor(channelId);
    beforeOpen?.call(viewId);
    return ViewOpenWeb(
      viewId: viewId,
      storageId: 's',
      origin: 'opencord-plugin://s',
      entryUrl: 'opencord-plugin://s/web/index.html',
    );
  }

  @override
  void viewInput(String viewId, String json) => inputs.add((viewId, json));

  @override
  Future<void> closeView(String viewId) async => closed.add(viewId);
}
