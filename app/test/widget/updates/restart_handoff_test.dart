import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/features/desktop/installation.dart';
import 'package:opencord/features/updates/restart_handoff.dart';
import 'package:opencord/features/updates/restart_note.dart';
import 'package:opencord/features/updates/update_cover.dart';
import 'package:opencord/features/updates/update_service.dart';
import 'package:opencord/features/updates/update_button.dart';
import 'package:opencord/features/window/native_window.dart';
import 'package:opencord/ui/theme/oc_icons.dart';

import '../../support/app.dart';
import '../../support/fake_updates.dart';
import '../../support/fake_window.dart';

const _to = '0.0.2-beta.6';
const _dev = 'opencord.example:7710';

/// A 2×1 covered frame, as the capture would give it.
final _picture = CoverPicture(
  width: 2,
  height: 1,
  stride: 8,
  rows: Uint8List.fromList([77, 85, 214, 255, 255, 255, 255, 255]),
);

const _bounds = WindowBounds(x: 120, y: 80, width: 1280, height: 800);

/// The launcher, started: what it was started with, and which hand-off
/// files were there by then.
class _Launcher {
  final runs = <List<String>>[];
  final filesThen = <Set<String>>[];
  ProcessException? error;

  Future<void> call(Installation installation, List<String> args) async {
    runs.add(args);
    filesThen.add({
      for (final name in [
        'restart.json',
        'cover.rgba',
        'cover.shown',
        'cover.taken',
      ])
        if (File('${installation.root.path}/$name').existsSync()) name,
    });
    if (error case final error?) throw error;
  }
}

void main() {
  late Directory root;
  late HandoffFiles files;
  late FakeNativeWindow window;
  late _Launcher launcher;
  late int exits;

  setUp(() {
    root = Directory.systemTemp.createTempSync('handoff');
    files = HandoffFiles(root);
    window = FakeNativeWindow()..bounds = _bounds;
    launcher = _Launcher();
    exits = 0;
  });

  tearDown(() => root.deleteSync(recursive: true));

  Future<MockApp> pump(WidgetTester tester) async {
    final app = await MockApp.pump(
      tester,
      platform: TargetPlatform.linux,
      window: window,
      overrides: [
        installationProvider.overrideWithValue(
          FakeUpdateInstallation(root: root, features: const {}),
        ),
        coverCaptureProvider.overrideWithValue(() async => _picture),
        launcherStarterProvider.overrideWithValue(launcher.call),
        appExitProvider.overrideWithValue(() => exits++),
      ],
    );
    app.read(updateReadyProvider.notifier).set(_to);
    await _frames(tester, 90);
    return app;
  }

  /// Clicks the square, then lets the cover play until the launcher is
  /// started.
  Future<void> click(WidgetTester tester) async {
    final before = launcher.runs.length;
    await tester.tap(find.byKey(UpdateButton.key_));
    for (var i = 0; i < 300 && launcher.runs.length == before; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(
      launcher.runs,
      hasLength(before + 1),
      reason: 'the launcher started',
    );
  }

  testWidgets(
    'the_handoff_writes_its_files_in_order_and_waits_for_cover_shown',
    (tester) async {
      // Fails if `RestartHandoff.restart` starts the launcher before
      // `cover.rgba` and `restart.json` are written, leaves out `--cover`,
      // or exits before `cover.shown` (the launcher's window isn't up yet).
      final app = await pump(tester);
      await click(tester);

      expect(launcher.runs.single, ['--after-pid', '$pid', '--cover']);
      expect(launcher.filesThen.single, {'restart.json', 'cover.rgba'});
      expect(files.coverImage.readAsBytesSync(), encodeCover(_picture));
      final note = jsonDecode(files.restart.readAsStringSync()) as Map;
      expect(note['from'], '0.0.2-beta.5');
      expect(note['to'], _to);
      expect(note['cover'], isTrue);
      expect(note['window'], {'x': 120, 'y': 80, 'width': 1280, 'height': 800});
      expect(
        DateTime.now().millisecondsSinceEpoch - (note['at'] as int),
        lessThan(60000),
      );

      await tester.pump(const Duration(seconds: 1));
      expect(exits, 0, reason: 'it waits for cover.shown');
      files.writeWhole(files.coverShown, const []);
      await tester.pump(const Duration(milliseconds: 100));
      expect(exits, 1);
      await app.dispose(tester);
    },
  );

  testWidgets('it_exits_after_3_s_without_cover_shown', (tester) async {
    // Fails if `_waitForShown` waits longer than `coverShownWait`, or
    // forever.
    final app = await pump(tester);
    await click(tester);
    await tester.pump(const Duration(milliseconds: 2900));
    expect(exits, 0);
    await tester.pump(const Duration(milliseconds: 200));
    expect(exits, 1);
    await app.dispose(tester);
  });

  testWidgets('wayland_skips_the_cover', (tester) async {
    // Fails if the hand-off asks for `--cover` or writes `cover.rgba`
    // without the window's place (Wayland's runner gives none), or waits
    // for a `cover.shown` that can't come.
    window.bounds = null;
    final app = await pump(tester);
    await click(tester);
    expect(launcher.runs.single, ['--after-pid', '$pid']);
    expect(files.coverImage.existsSync(), isFalse);
    final note = jsonDecode(files.restart.readAsStringSync()) as Map;
    expect(note['cover'], isFalse);
    expect(note['window'], isNull);
    await tester.pump(const Duration(milliseconds: 100));
    expect(exits, 1);
    await app.dispose(tester);
  });

  testWidgets('the_call_is_noted_and_left', (tester) async {
    // Fails if the hand-off doesn't record the voice channel in the note
    // (the next start rejoins it), loses the mute, or stays in the call.
    final app = await pump(tester);
    final channel = app
        .read(serverProvider(_dev))
        .data!
        .channels
        .values
        .firstWhere((channel) => channel.name == 'General')
        .id;
    final voice = app.read(voiceSessionProvider.notifier);
    await voice.join(_dev, channel);
    await tester.pump(const Duration(milliseconds: 300));
    await voice.toggleMute();
    await tester.pump(const Duration(milliseconds: 100));
    await click(tester);
    expect(app.read(voiceSessionProvider).connected, isFalse);
    final note = jsonDecode(files.restart.readAsStringSync()) as Map;
    expect(note['voice'], {
      'server_key': _dev,
      'channel_id': channel,
      'muted': true,
      'deafened': false,
    });
    await tester.pump(const Duration(seconds: 4));
    await app.dispose(tester);
  });

  testWidgets('a_deafened_call_keeps_the_mute_from_before_the_deafen', (
    tester,
  ) async {
    // Fails if the hand-off records the deafen's mute instead of the
    // user's own (undeafening after the restart would leave them muted
    // when they weren't), or drops the deafen.
    final app = await pump(tester);
    final channel = app
        .read(serverProvider(_dev))
        .data!
        .channels
        .values
        .firstWhere((channel) => channel.name == 'General')
        .id;
    final voice = app.read(voiceSessionProvider.notifier);
    await voice.join(_dev, channel);
    await tester.pump(const Duration(milliseconds: 300));
    await voice.toggleDeafen();
    await tester.pump(const Duration(milliseconds: 100));
    expect(app.read(voiceSessionProvider).muted, isTrue);
    await click(tester);
    final note = jsonDecode(files.restart.readAsStringSync()) as Map;
    expect((note['voice'] as Map)['muted'], isFalse);
    expect((note['voice'] as Map)['deafened'], isTrue);
    await tester.pump(const Duration(seconds: 4));
    await app.dispose(tester);
  });

  testWidgets('a_launcher_that_wont_start_gives_the_square_back', (
    tester,
  ) async {
    // Fails if a launcher that won't start leaves the cover over the app,
    // the square held, or the hand-off's files behind.
    launcher.error = const ProcessException(
      '/nowhere/opencord',
      [],
      'No such file or directory',
    );
    final app = await pump(tester);
    await click(tester);
    // The cover plays back before the toast.
    for (var i = 0; i < 300; i++) {
      if (find
          .text("Couldn't restart: No such file or directory")
          .evaluate()
          .isNotEmpty) {
        break;
      }
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(
      find.text("Couldn't restart: No such file or directory"),
      findsOneWidget,
    );
    expect(exits, 0);
    expect(files.restart.existsSync(), isFalse);
    expect(files.coverImage.existsSync(), isFalse);
    expect(app.read(updateCoverControllerProvider).showing, isFalse);
    expect(app.read(updateSquareHeldProvider), isFalse);

    // The square takes a click again.
    launcher.error = null;
    await tester.pump(const Duration(seconds: 3));
    await click(tester);
    await tester.pump(const Duration(seconds: 4));
    await app.dispose(tester);
  });

  testWidgets('the_cover_opens_from_the_title_button', (tester) async {
    // Fails if the hand-off doesn't hold the title row's button (two
    // buttons show as the cover plays) or draws the cover's own elsewhere.
    final app = await pump(tester);
    final rail = tester.getRect(find.byKey(UpdateButton.key_));
    await tester.tap(find.byKey(UpdateButton.key_));
    await tester.pump();
    expect(app.read(updateSquareHeldProvider), isTrue);
    final cover = tester.getCenter(
      find.descendant(
        of: find.byType(UpdateCover),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Icon &&
              widget.icon == OcIcons.download &&
              widget.size == 16,
        ),
      ),
    );
    expect((cover - rail.center).distance, lessThan(6));
    final opacity = tester
        .widgetList<AnimatedOpacity>(
          find.ancestor(
            of: find.byKey(UpdateButton.key_),
            matching: find.byType(AnimatedOpacity),
          ),
        )
        .first;
    expect(opacity.opacity, 0);
    await _frames(tester, 300);
    await tester.pump(const Duration(seconds: 4));
    await app.dispose(tester);
  });
}

Future<void> _frames(WidgetTester tester, int count) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}
