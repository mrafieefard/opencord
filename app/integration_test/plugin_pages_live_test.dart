import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:opencord/core/model/channel.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/rust/identity_store.dart';
import 'package:opencord/features/plugins/plugin_area.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/features/tabs/voice_tabs.dart';
import 'package:opencord/ui/widgets/oc_button.dart';
import 'package:opencord/ui/widgets/oc_dialog.dart';
import 'package:opencord_web_area/opencord_web_area.dart';

import 'support/e2e.dart';
import 'support/xvfb_only.dart';

// Plugin pages' live check (smooth plugin pages plan, Task 13 steps 1-3),
// run by app/tool/check_plugin_pages.sh: the real app on the Rust core, on
// Xvfb, against a latency lab's server with members near and far. Phase
// `first` sets up (owner claim, the page-counter and Zomboid Map plugins,
// a channel each) and drives the pages; phase `restart` is a new process
// on the same profile; phase `swap2x` is one more, at twice the scale
// (GDK_SCALE=2: a 1280x800 window is 2560x1600 pixels), for the swap's log
// only. Lines starting `PP ` are the script's record; screenshots go to the
// work folder. Without the script this test skips.
const _invite = String.fromEnvironment('OPENCORD_E2E_INVITE');
const _claim = String.fromEnvironment('OPENCORD_E2E_CLAIM');
const _phase = String.fromEnvironment('OPENCORD_E2E_PHASE');
const _work = String.fromEnvironment('OPENCORD_E2E_WORK');
const _counterZip = String.fromEnvironment('OPENCORD_E2E_COUNTER_ZIP');
const _mapZip = String.fromEnvironment('OPENCORD_E2E_MAP_ZIP');
const _profile = 'e2e_plugin_pages';

int _now() => DateTime.now().millisecondsSinceEpoch;

void _say(String line) =>
    // ignore: avoid_print
    print('PP ${_now()} $line');

/// What the page-counter page reports with each server tick.
typedef _Report = Map<String, Object?>;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('plugin pages, live: $_phase', skip: _invite.isEmpty, (
    tester,
  ) async {
    if (_phase == 'first') {
      await SecureIdentityStore(profile: _profile).clear();
    }
    final container = await launch(tester, profile: _profile);
    final logBefore = webAreaLogger;
    final logs = <String>[];
    webAreaLogger = (line) {
      logs.add(line);
      _say('LOG $line');
      logBefore(line);
    };
    addTearDown(() => webAreaLogger = logBefore);
    final repository = container.read(repositoryProvider);
    final state = File('$_work/state.json');

    late String server;
    late int counter, map, general;
    if (_phase == 'first') {
      await createIdentity(tester, 'Pages');
      final added = await repository.addServer(
        _claim.isEmpty
            ? _invite
            : '$_invite${_invite.contains('?') ? '&' : '?'}claim=$_claim',
      );
      server = (added as ServerAdded).server.key;
      await _ready(tester, container, server);
      for (final (zip, pluginId) in [
        (_counterZip, 'page-counter'),
        (_mapZip, 'zomboid-map'),
      ]) {
        final review = await repository.uploadPluginPackage(
          server,
          File(zip).readAsBytesSync(),
        );
        await repository.confirmPluginReview(
          server,
          review.reviewId,
          ['create_channel_types'],
          const [],
          true,
        );
        _say('INSTALLED $pluginId');
      }
      await waitUntil(
        tester,
        () => _types(container, server).length >= 2,
        reason: 'both channel types registered',
      );
      counter = (await repository.createPluginChannel(
        server,
        pluginId: 'page-counter',
        typeKey: 'counter',
        name: 'counter',
      )).id;
      map = (await repository.createPluginChannel(
        server,
        pluginId: 'zomboid-map',
        typeKey: 'pz_map',
        name: 'map',
      )).id;
      general = _general(container, server);
      state.writeAsStringSync(
        jsonEncode({
          'server': server,
          'counter': counter,
          'map': map,
          'general': general,
        }),
      );
    } else {
      final saved = jsonDecode(state.readAsStringSync()) as Map;
      server = saved['server'] as String;
      counter = saved['counter'] as int;
      map = saved['map'] as int;
      general = saved['general'] as int;
      await _ready(tester, container, server);
    }

    // Each map note's frame address, as the core keeps it (the site keeps
    // its spot in its address's hash).
    Future<String> noteOfMap(String when) async {
      var latest = '';
      var latestSaved = -1;
      // Read from disk: the core gives a note only to an open view.
      final notes = Directory(
        '${Platform.environment['XDG_DATA_HOME']}/dev.opencord.opencord/'
        'profiles/$_profile/plugins/notes',
      );
      for (final file in notes.listSync(recursive: true).whereType<File>()) {
        if (!file.path.contains('/zomboid-map--')) continue;
        final outer = jsonDecode(file.readAsStringSync()) as Map;
        final note = WebAreaNote.fromJson(
          jsonDecode(outer['note'] as String) as Map<String, Object?>,
        );
        final text = latin1.decode(
          note.engineState ?? const [],
          allowInvalid: true,
        );
        final at = RegExp(
          r'https://projectzomboidmap\.com/[#?][0-9x.]*',
        ).allMatches(text).map((m) => m[0]).join(' ');
        _say('MAPNOTE $when saved ${outer['saved_ms']} $at');
        final saved = outer['saved_ms'] as int? ?? 0;
        if (saved > latestSaved) (latestSaved, latest) = (saved, at);
      }
      return latest;
    }

    final navigation = container.read(navigationProvider.notifier);
    final reports = _Reports(container, ChannelPlace(server, counter));

    Future<void> open(int channel, String why) async {
      _say('OPEN $channel $why');
      navigation.openChannel(server, channel);
      await _pumpFor(tester, 300);
    }

    Future<PluginViewController> loaded(int channel) async {
      final controller = container.read(
        pluginViewProvider(ChannelPlace(server, channel)),
      );
      final end = _now() + 60000;
      while (controller.state is! PluginViewOpen) {
        if (_now() > end) {
          fail('page of $channel never loaded: ${controller.state}');
        }
        // The plugin's first page asks: Open, as a person would.
        final open = find.widgetWithText(OcButton, 'Open');
        if (open.evaluate().isNotEmpty) await tester.tap(open.first);
        await tester.pump(const Duration(milliseconds: 50));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      return controller;
    }

    // Step 1: the swap around a dialog, in order: the picture is on screen
    // before the view hides, and the view is back before the picture goes.
    // Fails if the swap's steps come in another order or one is missing.
    Future<void> swap(String size) async {
      final view = tester.view.physicalSize;
      _say(
        'SWAP $size (window ${view.width.round()}x${view.height.round()} px)',
      );
      final from = logs.length;
      final context = tester.element(find.byType(PluginArea).first);
      final shown = showOcDialog<void>(
        context: context,
        builder: (_) => const SizedBox(width: 300, height: 200),
      );
      await _pumpFor(tester, 1500);
      Navigator.of(context, rootNavigator: true).pop();
      await shown;
      await _pumpFor(tester, 1500);
      final steps = [
        for (final line in logs.skip(from))
          if (line.startsWith('swap ')) line.split(' ')[2],
      ];
      expect(steps, [
        'cover-asked',
        'picture-received',
        'picture-shown',
        'view-hidden',
        'uncover-asked',
        'view-shown',
        'picture-removed',
      ], reason: 'the swap at $size');
    }

    if (_phase == 'swap2x') {
      await open(counter, 'swap at twice the scale');
      await loaded(counter);
      await reports.waitFor(tester, reports.seen + 3, 'the counter counting');
      await _pumpFor(tester, 1500);
      expect(tester.view.physicalSize, const Size(2560, 1600));
      await swap('2560x1600');
      _say('SWAP2X DONE');
    } else if (_phase == 'first') {
      await open(counter, 'swap');
      await loaded(counter);
      await reports.waitFor(tester, 3, 'the counter counting');
      // 2560x1600 runs in phase swap2x: a window resized to it on Xvfb
      // crashed in Mesa llvmpipe (SIGSEGV, 2026-12-09), at twice the scale
      // the window opens at that size.
      await _resize(1280, 800);
      await _pumpFor(tester, 1500);
      await swap('1280x800');
      await _resize(1600, 1000);
      await _pumpFor(tester, 1000);

      // Step 2: counting in a back tab, and back after another plugin.
      final tabs = container.read(voiceTabsProvider.notifier);
      final front = container.read(voiceTabsProvider).front;
      tabs.add();
      await _pumpFor(tester, 500);
      _say('BACK TAB');
      final atBack = reports.seen;
      await reports.waitFor(tester, atBack + 5, 'counting in a back tab');
      final hidden = reports.hiddenSince(atBack);
      _say('HIDDEN REPORTS $hidden');
      // Fails if the page in the back tab stops, or isn't hidden there.
      expect(hidden, greaterThanOrEqualTo(3), reason: 'counting while hidden');
      tabs.activate(front);
      await _pumpFor(tester, 1500);

      // Step 3 starts here: the map, moved, in the same tab.
      final beforeMap = reports.seen;
      await open(map, 'another plugin in the tab');
      await loaded(map);
      await _pumpFor(tester, 10000);
      await _shot('map-loaded');
      await _dragMap(tester);
      await _pumpFor(tester, 3000);
      await _shot('map-moved');

      reports.restart();
      await open(counter, 'back after another plugin');
      await loaded(counter);
      final leftAt = await noteOfMap('after leaving it');
      final back = await reports.first(tester);
      final last = reports.lastBefore(beforeMap);
      _say('BACK REPORT $back (last before $last)');
      _expectCameBack(back, 'back after another plugin');
      // Fails if the count started over (sessionStorage not brought back).
      expect(back['seen']! as int, greaterThan(last?['seen'] as int? ?? 0));

      await open(map, 'map back after another plugin');
      await loaded(map);
      await _pumpFor(tester, 10000);
      await _shot('map-back');
      await noteOfMap('shown back (the note it came from)');

      // Both pages get notes on disk for the restart.
      await open(general, 'hide both for the restart');
      await _pumpFor(tester, 3000);
      // The note taken as the map hides again holds where the page that came
      // back was. Fails if the map came back somewhere else than it was left.
      final hiddenAt = await noteOfMap('hidden for the restart');
      expect(hiddenAt, leftAt, reason: 'the map back at the spot it was left');
      _say('FIRST DONE');
    } else {
      reports.restart();
      await open(counter, 'after a restart');
      await loaded(counter);
      final back = await reports.first(tester);
      _say('RESTART REPORT $back');
      _expectCameBack(back, 'after a restart');
      await open(map, 'map after a restart');
      await loaded(map);
      await noteOfMap('after a restart (the note it came from)');
      await _pumpFor(tester, 10000);
      await _shot('map-restart');
      _say('RESTART DONE');
    }
    reports.close();
  });
}

/// The counter page came back as it was: from its note (its count kept),
/// at its spot, with its typed text, and not because it set them again.
/// Fails if the page fell back to its entry page.
void _expectCameBack(_Report report, String when) {
  expect(report['restored'], true, reason: '$when: sessionStorage');
  expect(report['setSpot'], false, reason: '$when: spot from the note');
  expect(report['hash'], '#spot', reason: when);
  expect(report['y'], 600, reason: '$when: scroll');
  expect(report['typed'], 'typed', reason: '$when: typed text');
}

Future<void> _ready(
  WidgetTester tester,
  ProviderContainer container,
  String server,
) => waitUntil(
  tester,
  () => container.read(serverProvider(server)).data != null,
  reason: 'server $server ready',
);

List<PluginChannelType> _types(ProviderContainer container, String server) =>
    container.read(serverProvider(server)).data?.pluginChannelTypes ?? const [];

int _general(ProviderContainer container, String server) => container
    .read(serverProvider(server))
    .data!
    .channels
    .values
    .firstWhere(
      (channel) =>
          channel.kind == ChannelKind.text && channel.name == 'general',
    )
    .id;

Future<void> _pumpFor(WidgetTester tester, int ms) async {
  final end = _now() + ms;
  while (_now() < end) {
    await tester.pump(const Duration(milliseconds: 50));
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

/// This app's window, on Xvfb (no window manager), resized.
Future<void> _resize(int width, int height) async {
  final found = await runInsideXvfb('xdotool', ['search', '--pid', '$pid']);
  for (final window in '${found.stdout}'.trim().split('\n')) {
    if (window.isEmpty) continue;
    await runInsideXvfb('xdotool', ['windowsize', window, '$width', '$height']);
  }
}

Future<void> _shot(String name) async {
  final result = await runInsideXvfb('import', [
    '-window',
    'root',
    '$_work/$name.png',
  ]);
  _say('SHOT $name ${result.exitCode}');
}

/// Drags the map up and left, and zooms in, inside Xvfb only.
Future<void> _dragMap(WidgetTester tester) async {
  final area = tester.getRect(find.byType(PluginArea).first);
  final ratio = tester.view.devicePixelRatio;
  final x = (area.center.dx * ratio).round(),
      y = (area.center.dy * ratio).round();
  Future<void> run(List<String> args) => runInsideXvfb('xdotool', args);
  await run(['mousemove', '$x', '$y']);
  for (var i = 0; i < 3; i++) {
    await run(['click', '4']);
    await Future<void>.delayed(const Duration(milliseconds: 300));
  }
  await run(['mousedown', '1']);
  for (var step = 1; step <= 10; step++) {
    await run(['mousemove', '${x - step * 30}', '${y - step * 20}']);
    await Future<void>.delayed(const Duration(milliseconds: 40));
  }
  await run(['mouseup', '1']);
  _say('MAP MOVED at $x,$y');
}

/// The counter page's reports, across the pages its controller has.
class _Reports {
  _Reports(this._container, this._place);

  final ProviderContainer _container;
  final ChannelPlace _place;
  final all = <_Report>[];
  WebAreaController? _web;
  var _since = 0;

  int get seen => all.isEmpty ? 0 : all.last['seen']! as int;

  /// Follows the controller's current page.
  void _follow() {
    final web = _container.read(pluginViewProvider(_place)).web;
    if (identical(web, _web) || web == null) return;
    _web = web;
    web.messages.listen((json) {
      final message = jsonDecode(json) as Map<String, Object?>;
      if (message['name'] != 'report') return;
      final report = (message['data']! as Map).cast<String, Object?>();
      all.add(report);
      _say('REPORT ${jsonEncode(report)}');
    });
  }

  Future<void> waitFor(WidgetTester tester, int seen, String why) => waitUntil(
    tester,
    () {
      _follow();
      return this.seen >= seen;
    },
    reason: why,
    timeout: const Duration(seconds: 60),
  );

  /// The next report from now on.
  void restart() => _since = all.length;

  Future<_Report> first(WidgetTester tester) async {
    await waitUntil(
      tester,
      () {
        _follow();
        return all.length > _since;
      },
      reason: 'a report after coming back',
      timeout: const Duration(seconds: 60),
    );
    return all[_since];
  }

  int hiddenSince(int seen) => all
      .where((r) => (r['seen']! as int) > seen && r['hidden'] == true)
      .length;

  _Report? lastBefore(int seen) =>
      all.lastWhere((r) => (r['seen']! as int) <= seen, orElse: () => {});

  void close() {}
}
