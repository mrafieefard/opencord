import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:opencord/core/model/channel.dart';
import 'package:opencord/core/model/voice.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/providers/voice_reconnect.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/rust/identity_store.dart';
import 'package:opencord/core/settings/local_prefs.dart';
import 'package:opencord/features/tabs/voice_tabs.dart';
import 'package:opencord/features/updates/restart_note.dart';
import 'package:opencord/features/updates/voice_rejoin.dart';
import 'package:opencord/src/rust/api/logs.dart';
import 'package:opencord/ui/widgets/oc_button.dart';

import 'support/e2e.dart';

// Voice tabs' live check (plan Task 18), run by app/tool/check_voice_tabs.sh:
// the real app on the Rust core in two calls, one on each of two servers,
// each a latency lab of voicebots with members near and far. The app's
// microphone is a null sink of its own playing a 1 kHz tone, and it plays
// into another, recorded here. The script lines up the times printed as
// `T18 EVENT` with the bots' reports, the session log's focus lines and
// the levels printed as `T18 LEVEL`. Nothing here touches this machine's
// devices, its keyring or the app's data. Without the script this test
// skips.
const _inviteA = String.fromEnvironment('OPENCORD_E2E_INVITE_A');
const _inviteB = String.fromEnvironment('OPENCORD_E2E_INVITE_B');
const _mic = String.fromEnvironment('OPENCORD_E2E_MIC');
const _out = String.fromEnvironment('OPENCORD_E2E_OUT');

/// A folder for the session log, and the script's requests (`cut`,
/// `restore`: B's link) and answers (`cut.done`, `restore.done`).
const _work = String.fromEnvironment('OPENCORD_E2E_WORK');
const _profile = 'e2e_voice_tabs';

const _rate = 48000;

/// 10 ms blocks: fine enough to see a 200 ms fade.
const _block = 480;

/// The near bots' tones on each server (latency-lab.sh: --tone-base).
const _toneA = 300.0, _toneB = 1300.0;

int _now() => DateTime.now().millisecondsSinceEpoch;

void _mark(String name, [String detail = '']) =>
    // ignore: avoid_print
    print('T18 EVENT ${_now()} $name $detail');

void _say(String line) =>
    // ignore: avoid_print
    print('T18 $line');

/// Pumps the app for [length] in real time.
Future<void> _hold(WidgetTester tester, Duration length) async {
  final end = DateTime.now().add(length);
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 50));
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

/// Records what the app plays while [during] runs.
Future<Float32List> _record(
  WidgetTester tester,
  Future<void> Function() during,
) async {
  final parec = await Process.start('parec', [
    '--device=$_out.monitor',
    '--raw',
    '--format=float32le',
    '--rate=$_rate',
    '--channels=1',
    '--latency-msec=10',
  ]);
  final bytes = BytesBuilder(copy: false);
  final done = parec.stdout.listen(bytes.add).asFuture<void>();
  await _hold(tester, const Duration(milliseconds: 300));
  await during();
  parec.kill();
  await done;
  final data = bytes.takeBytes();
  return data.buffer.asFloat32List(data.offsetInBytes, data.lengthInBytes ~/ 4);
}

/// Each 10 ms block's level of [hz], in dBFS.
List<double> _levels(Float32List samples, double hz) {
  final coefficient = 2 * math.cos(2 * math.pi * hz / _rate);
  return [
    for (var start = 0; start + _block <= samples.length; start += _block)
      () {
        var (s1, s2) = (0.0, 0.0);
        for (var n = start; n < start + _block; n++) {
          (s1, s2) = (samples[n] + coefficient * s1 - s2, s1);
        }
        final power = s1 * s1 + s2 * s2 - coefficient * s1 * s2;
        final amplitude = 2 * math.sqrt(math.max(power, 0)) / _block;
        return amplitude <= 0 ? -200.0 : 20 * math.log(amplitude) / math.ln10;
      }(),
  ];
}

double _median(Iterable<double> levels) {
  final sorted = [...levels]..sort();
  return sorted.isEmpty ? -200 : sorted[sorted.length ~/ 2];
}

/// The largest jump between two samples in [from]..[to] (sample indexes).
double _largestStep(Float32List samples, int from, int to) {
  var largest = 0.0;
  for (var n = math.max(from, 1); n < math.min(to, samples.length); n++) {
    largest = math.max(largest, (samples[n] - samples[n - 1]).abs());
  }
  return largest;
}

/// The voice channel called General on [server].
int _general(ProviderContainer container, String server) => container
    .read(serverProvider(server))
    .data!
    .channels
    .values
    .firstWhere((c) => c.kind == ChannelKind.voice && c.name == 'General')
    .id;

Future<void> _keys(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  bool shift = false,
}) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(key);
  if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pump();
}

/// Asks the script to change B's link and waits for it.
Future<void> _ask(WidgetTester tester, String request) async {
  File('$_work/$request').writeAsStringSync('');
  await waitUntil(
    tester,
    () => File('$_work/$request.done').existsSync(),
    reason: 'the script doing $request',
    timeout: const Duration(seconds: 20),
  );
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'two calls on two servers, live and background, with mixed latency',
    skip: _inviteA.isEmpty || _inviteB.isEmpty,
    (tester) async {
      await SecureIdentityStore(profile: _profile).clear();
      final container = await launch(tester, profile: _profile);
      // The core's lines (the focus among them) in a log of this run's own.
      Directory('$_work/log').createSync(recursive: true);
      sessionLogStart(dir: '$_work/log', facts: const []);
      ProviderContainer c() => container;
      VoiceCallsState calls() => c().read(voiceCallsProvider);
      VoiceTabsNotifier tabs() => c().read(voiceTabsProvider.notifier);
      final session = c().read(voiceSessionProvider.notifier);
      final repository = c().read(repositoryProvider);
      try {
        // This run's own devices before anything can play or listen.
        c()
            .read(audioSettingsProvider.notifier)
            .update(
              (audio) => audio
                  .withInput(AudioDevice(id: 'pipewire:$_mic', name: 'Tone'))
                  .withOutput(AudioDevice(id: 'pipewire:$_out', name: 'Ears'))
                  .copyWith(
                    echoCancellation: false,
                    noiseSuppression: NoiseSuppression.off,
                    automaticGain: false,
                    automaticSensitivity: false,
                    sensitivityDbfs: -60,
                  ),
            );
        await createIdentity(tester, 'Tabs');
        await startAddingServer(tester, _inviteA);
        await tester.tap(find.widgetWithText(OcButton, 'Join'));
        await waitFor(tester, inSidebar('General'));
        final a = c().read(serverListProvider).single.key;
        final added = await repository.addServer(_inviteB);
        expect(added, isA<ServerAdded>());
        final b = (added as ServerAdded).server.key;
        final servers = [a, b];
        for (final server in servers) {
          await waitUntil(
            tester,
            () => c().read(serverProvider(server)).data != null,
            reason: 'server $server ready',
          );
          _say(
            'SELF $server ${c().read(serverProvider(server)).data!.self.id}',
          );
        }
        final (generalA, generalB) = (_general(c(), a), _general(c(), b));
        // Each server's voice media, as the core last said.
        final phases = <String, VoiceConnectionPhase?>{};
        final media = repository.events.listen((event) {
          if (event is VoiceConnectionChanged) {
            phases[event.serverKey] = event.status.phase;
          }
        });
        addTearDown(media.cancel);
        bool connected(String server) =>
            calls().onServer(server) != null &&
            phases[server] == VoiceConnectionPhase.connected;

        // 1. A call in tab 1: live.
        _mark('join-a');
        await session.join(a, generalA);
        _mark('live', a);
        await waitUntil(tester, () => connected(a), reason: 'A connecting');
        await _hold(tester, const Duration(seconds: 5));

        // 2. A new tab (Ctrl+T), a call on B there: B is live, A heard
        // muted and deafened.
        await _keys(tester, LogicalKeyboardKey.keyT);
        expect(c().read(voiceTabsProvider).tabs, hasLength(2));
        _mark('join-b');
        await session.join(b, generalB);
        _mark('live', b);
        await waitUntil(tester, () => connected(b), reason: 'B connecting');
        await _hold(tester, const Duration(seconds: 5));

        // 3. Switches (Ctrl+1, Ctrl+2), the last one recorded: the
        // crossfade.
        for (final (key, live) in [
          (LogicalKeyboardKey.digit1, a),
          (LogicalKeyboardKey.digit2, b),
          (LogicalKeyboardKey.digit1, a),
        ]) {
          _mark('switch', live);
          await _keys(tester, key);
          expect(calls().live?.serverKey, live);
          await _hold(tester, const Duration(seconds: 4));
        }
        late int switchedAt;
        final recordFrom = _now();
        final fade = await _record(tester, () async {
          await _hold(tester, const Duration(milliseconds: 1500));
          switchedAt = _now();
          _mark('switch', b);
          await _keys(tester, LogicalKeyboardKey.digit2);
          await _hold(tester, const Duration(milliseconds: 1500));
        });
        // For the report: the samples, and about when the switch came in
        // them (parec starts a few ms after recordFrom).
        File('$_work/fade.f32').writeAsBytesSync(
          fade.buffer.asUint8List(fade.offsetInBytes, fade.lengthInBytes),
        );
        _say('FADE-AT ${switchedAt - recordFrom}');
        _reportFade(fade);
        await _hold(tester, const Duration(seconds: 2));

        // 4. Hear the background call (A) from B: both play; A's bots see
        // the user muted, not deafened.
        final tabA = calls().onServer(a)!.tabId;
        final hearing = await _record(tester, () async {
          _mark('hear-on', a);
          c().read(voiceCallsProvider.notifier).setHear(tabA, true);
          await _hold(tester, const Duration(seconds: 4));
        });
        _reportLevels('hear', hearing, from: 0.3);

        // 5. Deafen (the live call): both silent.
        final deaf = await _record(tester, () async {
          _mark('deafen');
          await session.toggleDeafen();
          await _hold(tester, const Duration(seconds: 4));
        });
        _reportLevels('deafened', deaf, from: 0.3);
        _mark('undeafen');
        await session.toggleDeafen();
        _mark('hear-off', a);
        c().read(voiceCallsProvider.notifier).setHear(tabA, false);
        await _hold(tester, const Duration(seconds: 2));

        // 6. Push to talk held across a switch: nothing reaches either
        // call until a fresh press.
        _mark('ptt-mode');
        c()
            .read(audioSettingsProvider.notifier)
            .update((audio) => audio.copyWith(inputMode: InputMode.pushToTalk));
        await _hold(tester, const Duration(seconds: 2));
        _mark('ptt-down', b);
        repository.setPushToTalk(true);
        await _hold(tester, const Duration(seconds: 3));
        _mark('switch-held', a);
        await _keys(tester, LogicalKeyboardKey.digit1);
        await _hold(tester, const Duration(seconds: 4));
        final notice = c().read(audioNoticeProvider)?.message;
        _say('NOTICE $notice');
        expect(notice, 'Let go and press again to talk in General.');
        _mark('ptt-up');
        repository.setPushToTalk(false);
        await _hold(tester, const Duration(seconds: 1));
        _mark('ptt-down', a);
        repository.setPushToTalk(true);
        await _hold(tester, const Duration(seconds: 3));
        _mark('ptt-up');
        repository.setPushToTalk(false);
        c()
            .read(audioSettingsProvider.notifier)
            .update(
              (audio) => audio.copyWith(inputMode: InputMode.voiceActivity),
            );
        _mark('voice-activity');
        await _hold(tester, const Duration(seconds: 2));

        // 7. Close the live tab (Ctrl+W): B goes live. Reopen it
        // (Ctrl+Shift+T): A comes back, live.
        _mark('close', a);
        await _keys(tester, LogicalKeyboardKey.keyW);
        expect(calls().onServer(a), isNull);
        expect(calls().live?.serverKey, b);
        _mark('live', b);
        await _hold(tester, const Duration(seconds: 5));
        _mark('reopen', a);
        phases.remove(a);
        await _keys(tester, LogicalKeyboardKey.keyT, shift: true);
        await waitUntil(
          tester,
          () => calls().live?.serverKey == a,
          reason: 'A live again',
        );
        _mark('live', a);
        await waitUntil(tester, () => connected(a), reason: 'A back');
        await _hold(tester, const Duration(seconds: 5));

        // 8. B's link cut while A is live: B reconnects quietly, A carries
        // on, the reconnect bar stays away.
        _mark('cut', b);
        await _ask(tester, 'cut');
        // B's own call drops; only its media phase and tab say so.
        var bar = false;
        var liveDropped = false;
        final cutEnd = DateTime.now().add(const Duration(seconds: 90));
        while (!(calls().onServer(b)?.reconnecting ?? false)) {
          if (DateTime.now().isAfter(cutEnd)) fail("B's call never noticed");
          bar |= c().read(voiceReconnectProvider) != null;
          liveDropped |= !connected(a);
          await _hold(tester, const Duration(milliseconds: 200));
        }
        _mark('b-reconnecting');
        await _hold(tester, const Duration(seconds: 5));
        bar |= c().read(voiceReconnectProvider) != null;
        _mark('restore', b);
        await _ask(tester, 'restore');
        final restoreEnd = DateTime.now().add(const Duration(seconds: 120));
        while (!connected(b)) {
          if (DateTime.now().isAfter(restoreEnd)) fail('B never came back');
          bar |= c().read(voiceReconnectProvider) != null;
          liveDropped |= !connected(a);
          await _hold(tester, const Duration(milliseconds: 200));
        }
        _mark('b-back');
        _say('CUT reconnect-bar $bar live-dropped $liveDropped');
        expect(bar, isFalse, reason: 'the reconnect bar is for the live call');
        expect(liveDropped, isFalse);
        await _hold(tester, const Duration(seconds: 5));

        // 9. An update restart with both calls: the handoff's leave, then
        // the next start's restore from the note it writes (the launcher's
        // own restart is not part of this).
        final note = tabNotesOf(c().read(voiceTabsProvider), calls());
        _say('NOTE front ${note.front} tabs ${note.tabs.length}');
        _mark('update-leave');
        await c().read(voiceCallsProvider.notifier).leaveAll();
        await _hold(tester, const Duration(seconds: 3));
        // A fresh start has one tab.
        while (c().read(voiceTabsProvider).tabs.length > 1) {
          final tabsNow = c().read(voiceTabsProvider);
          tabs().close(tabsNow.tabs.last.id);
          await tester.pump();
        }
        // The call live before is live again: the report expects A.
        _mark('update-restore', a);
        phases.clear();
        await c()
            .read(voiceRejoinProvider)
            .restoreTabs(note.tabs, front: note.front);
        await waitUntil(
          tester,
          () => connected(a) && connected(b),
          reason: 'both calls back',
        );
        final live = calls().live?.serverKey;
        _mark('live', live ?? '');
        expect(live, a, reason: 'the front tab before the update is live');
        await _hold(tester, const Duration(seconds: 6));

        _mark('leave-all');
        await c().read(voiceCallsProvider.notifier).leaveAll();
        await _hold(tester, const Duration(seconds: 2));
        _mark('done');
        _say('SWITCHED-AT $switchedAt');
      } finally {
        sessionLogEnd();
        await SecureIdentityStore(profile: _profile).clear();
      }
    },
    timeout: const Timeout(Duration(minutes: 12)),
  );
}

/// The crossfade on the switch recorded in [samples] (1.5 s before it,
/// 1.5 s after): how long each call's tone takes to go and come, and the
/// largest step in the samples around it against the steady part before.
void _reportFade(Float32List samples) {
  final a = _levels(samples, _toneA);
  final b = _levels(samples, _toneB);
  for (var i = 0; i < a.length; i++) {
    _say(
      'FADE ${i * 10} ${a[i].toStringAsFixed(1)} ${b[i].toStringAsFixed(1)}',
    );
  }
  // 300 ms of lead-in, then 1.5 s steady before the switch.
  final steady = _largestStep(samples, _rate ~/ 2, _rate * 3 ~/ 2);
  final around = _largestStep(samples, _rate * 3 ~/ 2, _rate * 5 ~/ 2);
  _say(
    'STEP steady ${steady.toStringAsFixed(4)} '
    'around-switch ${around.toStringAsFixed(4)}',
  );
}

/// The median levels of both calls' near tones in [samples], from [from]
/// seconds on.
void _reportLevels(String what, Float32List samples, {double from = 0}) {
  final skip = (from * 100).round();
  final a = _median(_levels(samples, _toneA).skip(skip));
  final b = _median(_levels(samples, _toneB).skip(skip));
  _say(
    'LEVEL $what A ${a.toStringAsFixed(1)} dBFS, '
    'B ${b.toStringAsFixed(1)} dBFS',
  );
}
