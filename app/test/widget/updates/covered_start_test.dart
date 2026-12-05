import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/logs/app_log.dart';
import 'package:opencord/core/mock/mock_world.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/rust/update_core.dart';
import 'package:opencord/features/desktop/installation.dart';
import 'package:opencord/features/tabs/voice_tabs.dart';
import 'package:opencord/features/updates/launcher_process.dart';
import 'package:opencord/features/updates/restart_handoff.dart';
import 'package:opencord/features/updates/restart_note.dart';
import 'package:opencord/features/updates/update_cover.dart';
import 'package:opencord/features/updates/update_service.dart';
import 'package:opencord/features/updates/update_square.dart';

import '../../support/app.dart';
import '../../support/fake_updates.dart';

/// The fake install's version (`FakeUpdateInstallation`).
const _installed = '0.0.2-beta.5';

/// The mock's server that is always there.
const _dev = 'opencord.example:7710';

void main() {
  late Directory root;
  late HandoffFiles files;
  late FakeUpdateCore core;
  late List<String> logs;

  setUp(() {
    root = Directory.systemTemp.createTempSync('covered');
    files = HandoffFiles(root);
    core = FakeUpdateCore();
    logs = [];
    appLogSink = (level, area, message) => logs.add(message);
  });

  tearDown(() {
    appLogSink = null;
    root.deleteSync(recursive: true);
  });

  /// Leaves the note a restart onto [to] would, [age] ago, with the cover
  /// files the launcher and the old app leave.
  void restartedOnto(
    String to, {
    Duration age = Duration.zero,
    VoiceNote? voice,
    bool cover = true,
    List<TabNote> tabs = const [],
    int front = 0,
  }) {
    files.writeNote(
      RestartNote(
        from: '0.0.2-beta.4',
        to: to,
        at: DateTime.now().subtract(age).millisecondsSinceEpoch,
        voice: voice,
        tabs: tabs,
        front: front,
        window: cover
            ? const WindowNote(x: 0, y: 0, width: 1280, height: 800)
            : null,
        cover: cover,
      ),
    );
    if (!cover) return;
    files.writeWhole(files.coverImage, const [1, 2, 3]);
    files.writeWhole(files.coverShown, const []);
  }

  /// The mock dev server's voice channel the restart left.
  VoiceNote general({bool muted = false}) => VoiceNote(
    serverKey: _dev,
    channelId: buildMockWorld(DateTime.now()).servers
        .firstWhere((s) => s.key == _dev)
        .channels
        .values
        .firstWhere((c) => c.name == 'General')
        .id,
    muted: muted,
  );

  /// The app's first frame on the screen: the test binding never reports
  /// it, so the tests say when it comes. Unless a test holds it, at once.
  late Completer<void> firstFrame;

  Future<MockApp> start(
    WidgetTester tester, {
    bool withIdentity = true,
    bool holdFirstFrame = false,
  }) {
    firstFrame = Completer<void>();
    if (!holdFirstFrame) firstFrame.complete();
    return MockApp.pump(
      tester,
      platform: TargetPlatform.linux,
      throughStartup: true,
      withIdentity: withIdentity,
      overrides: [
        installationProvider.overrideWithValue(
          FakeUpdateInstallation(root: root),
        ),
        updateCoreProvider.overrideWithValue(core),
        launcherRunnerProvider.overrideWithValue(FakeLauncher().call),
        firstFrameProvider.overrideWithValue(firstFrame.future),
      ],
    );
  }

  String? caption(WidgetTester tester) {
    final texts = find.descendant(
      of: find.byKey(UpdateCover.captionKey),
      matching: find.byType(Text),
    );
    return texts.evaluate().isEmpty
        ? null
        : tester.widget<Text>(texts.first).data;
  }

  /// Pumps until the cover has gone and the hand-off's files with it, for
  /// up to 15 s, noting each caption on the way.
  Future<Set<String?>> untilUncovered(WidgetTester tester, MockApp app) async {
    final seen = <String?>{};
    for (var i = 0; i < 900; i++) {
      seen.add(caption(tester));
      if (!app.read(updateCoverControllerProvider).showing &&
          !files.restart.existsSync()) {
        break;
      }
      await tester.pump(const Duration(milliseconds: 16));
    }
    return seen;
  }

  Finder absorbing() => find.descendant(
    of: find.byType(UpdateCover),
    matching: find.byType(AbsorbPointer),
  );

  testWidgets('a_fresh_note_opens_covered_and_writes_cover_taken', (
    tester,
  ) async {
    // Fails if the start doesn't read `restart.json` (no cover), doesn't
    // write `cover.taken` for the launcher, doesn't play "Updated to", or
    // leaves the cover or its files behind.
    restartedOnto(_installed);
    final app = await start(tester, holdFirstFrame: true);
    expect(app.read(updateCoverControllerProvider).showing, isTrue);
    expect(caption(tester), 'Updating Opencord');
    expect(absorbing(), findsOneWidget);

    firstFrame.complete();
    final seen = await untilUncovered(tester, app);
    expect(seen, contains('Updated to $_installed'));
    expect(logs.join('\n'), contains('cover taken'));
    expect(app.read(updateCoverControllerProvider).showing, isFalse);
    expect(app.read(updateSquareHeldProvider), isFalse);
    expect(absorbing(), findsNothing, reason: 'taps reach the app');
    for (final file in [
      files.restart,
      files.coverImage,
      files.coverShown,
      files.coverTaken,
    ]) {
      expect(file.existsSync(), isFalse, reason: file.path);
    }
    // Nothing waits: the rail gives the square's room back.
    await tester.pump(const Duration(seconds: 1));
    expect(find.byKey(UpdateSquare.floatKey), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('cover_taken_is_written_once_the_first_frame_is_up', (
    tester,
  ) async {
    // Fails if `finishCovered` writes `cover.taken` before the app's first
    // frame is on the screen: the launcher would close its window over a
    // window not yet drawn.
    restartedOnto(_installed);
    final app = await start(tester, holdFirstFrame: true);
    await tester.pump(const Duration(seconds: 2));
    expect(files.coverTaken.existsSync(), isFalse);

    firstFrame.complete();
    await tester.pump();
    await tester.pump();
    expect(files.coverTaken.existsSync(), isTrue);
    expect(app.read(updateCoverControllerProvider).showing, isTrue);
    expect(caption(tester), 'Updating Opencord');
    expect(logs.join('\n'), contains('cover taken after the first frame'));
    await untilUncovered(tester, app);
    await app.dispose(tester);
  });

  testWidgets('without_a_first_frame_it_takes_the_cover_after_5_s', (
    tester,
  ) async {
    // Fails if `finishCovered` waits for the first frame forever (frames
    // can stop while the window is hidden): the launcher would hold its
    // window over the app for 30 s.
    restartedOnto(_installed);
    // `MockApp.pump` has already pumped about a second.
    final app = await start(tester, holdFirstFrame: true);
    await tester.pump(const Duration(milliseconds: 3500));
    expect(files.coverTaken.existsSync(), isFalse);
    await tester.pump(const Duration(milliseconds: 1000));
    expect(files.coverTaken.existsSync(), isTrue);
    expect(logs.join('\n'), contains('without a first frame'));
    await untilUncovered(tester, app);
    await app.dispose(tester);
  });

  testWidgets('a_note_for_another_version_takes_the_failed_path', (
    tester,
  ) async {
    // Fails if `finishCovered` compares the wrong versions (it would say
    // "Updated to"), or doesn't bring the rail's square back for the
    // update that still waits.
    core.waiting = '0.0.2-beta.6';
    restartedOnto('0.0.2-beta.6');
    final app = await start(tester);
    final seen = await untilUncovered(tester, app);
    expect(
      seen.whereType<String>().where((c) => c.startsWith('Updated')),
      isEmpty,
    );
    expect(logs.join('\n'), contains("didn't happen"));
    expect(app.read(updateReadyProvider), '0.0.2-beta.6');
    expect(app.read(updateCoverControllerProvider).showing, isFalse);
    expect(absorbing(), findsNothing, reason: 'taps reach the app');
    expect(find.byKey(UpdateSquare.floatKey), findsOneWidget);
    expect(files.restart.existsSync(), isFalse);
    await app.dispose(tester);
  });

  testWidgets('an_old_note_is_ignored_and_removed', (tester) async {
    // Fails if `takeRestartNote` takes a note older than 2 minutes (the
    // app would open covered after an ordinary start), or leaves it.
    restartedOnto(_installed, age: const Duration(minutes: 3));
    final app = await start(tester);
    expect(app.read(updateCoverControllerProvider).showing, isFalse);
    expect(caption(tester), isNull);
    expect(files.restart.existsSync(), isFalse);
    expect(files.coverImage.existsSync(), isFalse);
    await tester.pump(const Duration(seconds: 6));
    expect(files.coverTaken.existsSync(), isFalse);
    await app.dispose(tester);
  });

  testWidgets('without_a_rail_the_cover_fades', (tester) async {
    // Fails if `uncover` glides the square to a home that isn't on screen
    // (onboarding has no rail), or `finishCovered` leaves the cover up
    // there.
    restartedOnto(_installed);
    final app = await start(tester, withIdentity: false);
    expect(app.read(updateCoverControllerProvider).showing, isTrue);
    final middle = tester.getCenter(find.byKey(UpdateCover.squareKey));
    var furthest = 0.0;
    final seen = <String?>{};
    for (var i = 0; i < 900; i++) {
      seen.add(caption(tester));
      final square = find.byKey(UpdateCover.squareKey);
      if (square.evaluate().isNotEmpty) {
        final moved = (tester.getCenter(square) - middle).distance;
        if (moved > furthest) furthest = moved;
      }
      if (!app.read(updateCoverControllerProvider).showing &&
          !files.restart.existsSync()) {
        break;
      }
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(seen, contains('Updated to $_installed'));
    expect(furthest, lessThan(1), reason: 'it stays in the middle');
    expect(app.read(updateCoverControllerProvider).showing, isFalse);
    expect(absorbing(), findsNothing);
    expect(files.restart.existsSync(), isFalse);
    await app.dispose(tester);
  });

  testWidgets('a_covered_start_rejoins_the_call_muted_as_it_was', (
    tester,
  ) async {
    // Fails if `finishCovered` doesn't rejoin the call in the note, or
    // rejoins it unmuted.
    final voice = general(muted: true);
    restartedOnto(_installed, voice: voice);
    final app = await start(tester);
    await untilUncovered(tester, app);
    final session = app.read(voiceSessionProvider);
    expect((session.serverKey, session.channelId), (_dev, voice.channelId));
    expect(session.muted, isTrue);
    expect(logs.join('\n'), contains('rejoined voice'));
    await app.read(voiceSessionProvider.notifier).leave();
    await app.dispose(tester);
  });

  testWidgets('a covered start brings back every tab and its call', (
    tester,
  ) async {
    // Fails if the restore changes providers while the start is still
    // building (it begins in a widget's initState): adding the second tab
    // then throws, and neither call comes back.
    final garage = VoiceNote(
      serverKey: 'homelab.local:7710',
      channelId: buildMockWorld(DateTime.now()).servers
          .firstWhere((s) => s.key == 'homelab.local:7710')
          .channels
          .values
          .firstWhere((c) => c.name == 'Garage')
          .id,
    );
    restartedOnto(
      _installed,
      tabs: [
        TabNote(call: general(), live: true),
        TabNote(call: garage),
      ],
    );
    final app = await start(tester);
    await untilUncovered(tester, app);
    for (
      var i = 0;
      i < 200 && app.read(voiceCallsProvider).byTab.length < 2;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    final calls = app.read(voiceCallsProvider);
    expect(app.read(voiceTabsProvider).tabs, hasLength(2));
    expect(
      {for (final call in calls.byTab.values) call.serverKey},
      {_dev, 'homelab.local:7710'},
    );
    expect(calls.live?.serverKey, _dev);
    await app.read(voiceCallsProvider.notifier).leaveAll();
    await app.dispose(tester);
  });

  testWidgets('an_uncovered_restart_rejoins_too', (tester) async {
    // Fails if only the covered path rejoins: on Wayland the launcher
    // gets no `--cover`, and the note says `cover: false`.
    final voice = general();
    restartedOnto(_installed, voice: voice, cover: false);
    final app = await start(tester);
    await untilUncovered(tester, app);
    final session = app.read(voiceSessionProvider);
    expect((session.serverKey, session.channelId), (_dev, voice.channelId));
    expect(session.muted, isFalse);
    await app.read(voiceSessionProvider.notifier).leave();
    await app.dispose(tester);
  });

  testWidgets('an_ordinary_start_never_rejoins', (tester) async {
    // Fails if a start rejoins from a note older than 2 minutes: an
    // ordinary start would put the user in a call they left long ago.
    restartedOnto(
      _installed,
      age: const Duration(minutes: 3),
      voice: general(),
    );
    final app = await start(tester);
    await tester.pump(const Duration(seconds: 6));
    expect(app.read(voiceSessionProvider).connected, isFalse);
    expect(logs.join('\n'), isNot(contains('rejoin')));
    await app.dispose(tester);
  });

  test('the note the old app writes is the one the start reads', () {
    // Fails if `RestartNote.toJson` and `fromJson` disagree on a field.
    final note = RestartNote(
      from: '0.0.2-beta.4',
      to: _installed,
      at: 1700000000000,
      voice: const VoiceNote(
        serverKey: 'opencord.example:7710',
        channelId: 3,
        muted: true,
        deafened: true,
      ),
      window: const WindowNote(x: -20, y: 40, width: 1280, height: 800),
      cover: true,
    );
    final back = RestartNote.fromJson(jsonDecode(jsonEncode(note.toJson())));
    expect(back?.toJson(), note.toJson());
  });
}
