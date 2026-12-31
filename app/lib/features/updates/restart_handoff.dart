import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/logs/app_log.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/rust/update_core.dart';
import 'package:opencord/features/desktop/installation.dart';
import 'package:opencord/features/tabs/voice_tabs.dart';
import 'package:opencord/features/updates/restart_note.dart';
import 'package:opencord/features/updates/update_cover.dart';
import 'package:opencord/features/updates/update_service.dart';
import 'package:opencord/features/updates/voice_rejoin.dart';
import 'package:opencord/features/window/window_providers.dart';
import 'package:opencord/src/rust/api/logs.dart' show LogLevel;

/// How long the old app waits for the launcher's `cover.shown` before it
/// exits anyway (design: "The launcher holds the cover", step 3).
const coverShownWait = Duration(seconds: 3);

/// How long the new app waits for its first frame before it tells the
/// launcher it has taken the cover anyway.
const firstFrameWait = Duration(seconds: 5);

/// How long the new app lets the launcher see `cover.taken` (it looks
/// every 50 ms) and close its window before the cover moves.
const _launcherSteps = Duration(milliseconds: 300);

/// `cover.taken` stays at least this long, so the launcher never misses it
/// and holds its window over the app for 30 s.
const _takenFor = Duration(seconds: 1);

/// The longest the new app's cover may take to go; past this it is taken
/// away whatever it was doing, so it never stays over the app.
const _uncoverWatchdog = Duration(seconds: 10);

const _poll = Duration(milliseconds: 50);

/// The cover over the whole app (design: "The restart animation").
final updateCoverControllerProvider = Provider<UpdateCoverController>((ref) {
  final controller = UpdateCoverController(
    covered: ref.read(restartNoteProvider) != null,
  );
  ref.onDispose(controller.dispose);
  return controller;
});

/// Whether the cover has the rail's update square: it keeps its room and
/// doesn't draw, as the cover's own square lifts out of it, and comes
/// home to it.
final updateSquareHeldProvider = NotifierProvider<UpdateSquareHeld, bool>(
  UpdateSquareHeld.new,
);

class UpdateSquareHeld extends Notifier<bool> {
  @override
  bool build() => ref.read(restartNoteProvider) != null;

  void set(bool held) => state = held;
}

/// The key on the rail's update square, where the cover's square leaves
/// from and comes home to.
final updateSquareHomeKeyProvider = Provider<GlobalKey>(
  (ref) => GlobalKey(debugLabel: 'update square'),
);

/// Around the app inside the window frame: the cover over it, and the
/// boundary the covered frame is captured from. Its size is the window's
/// visible part, as `NativeWindow.physicalBounds` measures it.
class UpdateCoverLayer extends ConsumerWidget {
  const UpdateCoverLayer({super.key, required this.child});

  final Widget child;

  /// The boundary captured for `cover.rgba`.
  static final captureKey = GlobalKey(debugLabel: 'update cover capture');

  @override
  Widget build(BuildContext context, WidgetRef ref) => RepaintBoundary(
    key: captureKey,
    child: Stack(
      children: [
        Positioned.fill(child: child),
        Positioned.fill(
          child: UpdateCover(
            controller: ref.watch(updateCoverControllerProvider),
          ),
        ),
      ],
    ),
  );
}

typedef CoverCapture = Future<CoverPicture?> Function();

/// Captures the covered window at its physical size.
final coverCaptureProvider = Provider<CoverCapture>((ref) => _capture);

Future<CoverPicture?> _capture() async {
  final context = UpdateCoverLayer.captureKey.currentContext;
  final boundary = context?.findRenderObject();
  if (context == null || boundary is! RenderRepaintBoundary) return null;
  final image = await boundary.toImage(
    pixelRatio: View.of(context).devicePixelRatio,
  );
  try {
    final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (bytes == null) return null;
    return CoverPicture(
      width: image.width,
      height: image.height,
      stride: image.width * 4,
      rows: bytes.buffer.asUint8List(),
    );
  } finally {
    image.dispose();
  }
}

typedef LauncherStarter =
    Future<void> Function(Installation installation, List<String> args);

/// Starts the launcher without waiting for it.
final launcherStarterProvider = Provider<LauncherStarter>(
  (ref) =>
      (installation, args) => installation.startLauncher(args),
);

/// Quits for good: never hides to the tray.
final appExitProvider = Provider<void Function()>(
  (ref) => () {
    endSessionLog?.call();
    exit(0);
  },
);

/// Completes once the app's first frame is on the screen.
final firstFrameProvider = Provider<Future<void>>(
  (ref) => WidgetsBinding.instance.waitUntilFirstFrameRasterized,
);

/// The update restart and the start after it.
final restartHandoffProvider = Provider<RestartHandoff>(RestartHandoff.new);

class RestartHandoff {
  RestartHandoff(this._ref);

  final Ref _ref;
  var _running = false;

  Rect? _home() {
    final box =
        _ref
                .read(updateSquareHomeKeyProvider)
                .currentContext
                ?.findRenderObject()
            as RenderBox?;
    if (box == null || !box.attached || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  /// The square was clicked (design: "The launcher holds the cover", steps
  /// 1–3): leaves voice, covers the window, hands the cover to the
  /// launcher, and exits once it shows. Throws [ProcessException] when the
  /// launcher won't start; the cover is taken away and the square is back
  /// by then.
  Future<void> restart({required String to}) async {
    final installation = _ref.read(installationProvider);
    if (_running) return;
    if (installation == null) {
      // No launcher to hand over to: in a debug build the cover plays out
      // and the square comes home, to work on them.
      if (kDebugMode) await _rehearse();
      return;
    }
    _running = true;
    final files = HandoffFiles(installation.root);
    final cover = _ref.read(updateCoverControllerProvider);
    final held = _ref.read(updateSquareHeldProvider.notifier);
    final squareRect = _home();
    held.set(true);
    try {
      final voice = _voice();
      final (:tabs, :front) = tabNotesOf(
        _ref.read(voiceTabsProvider),
        _ref.read(voiceCallsProvider),
      );
      final leaving = tabs.any((tab) => tab.call != null)
          ? _leaveVoice()
          : Future<void>.value();
      await cover.cover(squareRect: squareRect ?? Rect.zero);
      await leaving;
      // A prepare that ends after the note would leave the launcher a
      // newer build than its `to`.
      await _ref.read(updateServiceProvider)?.preparesDone();

      final bounds = await _ref.read(nativeWindowProvider).physicalBounds();
      final holds = bounds != null && await _writeCover(files);
      files.writeNote(
        RestartNote(
          from: installation.version,
          to: to,
          at: DateTime.now().millisecondsSinceEpoch,
          voice: voice,
          tabs: tabs.length > 1 || tabs.any((tab) => tab.call != null)
              ? tabs
              : const [],
          front: front,
          window: bounds == null
              ? null
              : WindowNote(
                  x: bounds.x,
                  y: bounds.y,
                  width: bounds.width,
                  height: bounds.height,
                ),
          cover: holds,
        ),
      );
      _remove(files.coverShown);
      appLog(
        'restarting onto $to, ${holds ? 'the launcher holds the cover' : 'no cover to hand over'}',
        name: 'updates',
      );
      try {
        await _ref.read(launcherStarterProvider)(installation, [
          '--after-pid',
          '$pid',
          if (holds) '--cover',
        ]);
      } on ProcessException {
        files.removeAll();
        await cover.uncover(squareHome: squareRect, updated: false);
        rethrow;
      }
      if (holds) await _waitForShown(files);
      _ref.read(appExitProvider)();
    } on ProcessException {
      cover.dismiss();
      held.set(false);
      _running = false;
      rethrow;
    }
  }

  /// The restart's cover and the square's way home, without a restart.
  Future<void> _rehearse() async {
    _running = true;
    final ready = _ref.read(updateReadyProvider.notifier);
    final version = _ref.read(updateReadyProvider) ?? '';
    final cover = _ref.read(updateCoverControllerProvider);
    final held = _ref.read(updateSquareHeldProvider.notifier);
    final squareRect = _home();
    held.set(true);
    try {
      await cover.cover(squareRect: squareRect ?? Rect.zero);
      await Future<void>.delayed(const Duration(seconds: 2));
      await cover.uncover(
        squareHome: squareRect,
        updated: true,
        version: version,
        onFold: () => ready.set(null),
      );
      // Then it is back, to play again.
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      ready.set(version);
    } finally {
      cover.dismiss();
      held.set(false);
      _running = false;
    }
  }

  VoiceNote? _voice() {
    final session = _ref.read(voiceSessionProvider);
    final (serverKey, channelId) = (session.serverKey, session.channelId);
    if (serverKey == null || channelId == null) return null;
    return VoiceNote(
      serverKey: serverKey,
      channelId: channelId,
      // Under a deafen the mic is muted by it: keep the user's own mute.
      muted: session.deafened ? session.mutedBeforeDeafen : session.muted,
      deafened: session.deafened,
    );
  }

  Future<void> _leaveVoice() async {
    try {
      // Every call, not only the live one.
      await _ref.read(voiceCallsProvider.notifier).leaveAll();
    } on RepoException catch (error) {
      appLog(
        "couldn't leave voice for the update: ${error.message}",
        name: 'updates',
        level: LogLevel.warn,
      );
    }
  }

  /// Writes `cover.rgba`; false when there's no picture to write.
  Future<bool> _writeCover(HandoffFiles files) async {
    final picture = await _ref.read(coverCaptureProvider)();
    if (picture == null) {
      appLog('no covered frame to hand over', name: 'updates');
      return false;
    }
    try {
      files.writeWhole(files.coverImage, encodeCover(picture));
      return true;
    } on FileSystemException catch (error) {
      appLog(
        "can't write cover.rgba: ${error.message}",
        name: 'updates',
        level: LogLevel.warn,
      );
      return false;
    }
  }

  /// Waits for `cover.shown`, for up to [coverShownWait]: counted in looks,
  /// which run on the app's clock.
  Future<void> _waitForShown(HandoffFiles files) async {
    final looks = coverShownWait.inMilliseconds ~/ _poll.inMilliseconds;
    for (var look = 0; look < looks; look++) {
      if (files.coverShown.existsSync()) return;
      await Future<void>.delayed(_poll);
    }
    if (files.coverShown.existsSync()) return;
    appLog(
      "cover.shown didn't come in ${coverShownWait.inSeconds} s: exiting",
      name: 'updates',
    );
  }

  /// The start after an update restart (design: "The launcher holds the
  /// cover", steps 5–7, and "A failed update"): the app opened covered.
  /// Takes the cover from the launcher, plays it back, rejoins the call
  /// the restart left (Task 16), and removes the hand-off's files. Whatever happens, the cover goes and the square is
  /// let go.
  Future<void> finishCovered(RestartNote note) async {
    final installation = _ref.read(installationProvider);
    if (installation == null) return;
    final files = HandoffFiles(installation.root);
    final cover = _ref.read(updateCoverControllerProvider);
    final updated = installation.version == note.to;
    // Alongside the cover: it waits for the calls' servers, not for them.
    if (note.allTabs case final tabs when tabs.isNotEmpty) {
      unawaited(
        _ref.read(voiceRejoinProvider).restoreTabs(tabs, front: note.front),
      );
    }
    Stopwatch? taken;
    try {
      final drawn = await _ref
          .read(firstFrameProvider)
          .then((_) => true)
          .timeout(firstFrameWait, onTimeout: () => false);
      files.writeWhole(files.coverTaken, const []);
      taken = Stopwatch()..start();
      appLog(
        drawn
            ? 'opened covered: cover taken after the first frame'
            : 'opened covered: cover taken without a first frame in '
                  '${firstFrameWait.inSeconds} s',
        name: 'updates',
      );
      await Future<void>.delayed(_launcherSteps);
      if (!updated) {
        appLog(
          'the update to ${note.to} didn\'t happen: still on '
          '${installation.version}',
          name: 'updates',
          level: LogLevel.warn,
        );
        _showWaiting(installation);
      }
      await cover
          .uncover(
            squareHome: _home(),
            updated: updated,
            version: installation.version,
            onFold: () =>
                _ref.read(updateSquareHeldProvider.notifier).set(false),
          )
          .timeout(_uncoverWatchdog);
    } on TimeoutException {
      appLog("the cover didn't go in time: taken away", name: 'updates');
    } on FileSystemException catch (error) {
      appLog(
        "can't write cover.taken: ${error.message}",
        name: 'updates',
        level: LogLevel.warn,
      );
    } finally {
      _ref.read(updateSquareHeldProvider.notifier).set(false);
      cover.dismiss();
      final left = _takenFor - (taken?.elapsed ?? _takenFor);
      if (left > Duration.zero) await Future<void>.delayed(left);
      files.removeAll();
    }
  }

  /// The update is still waiting: the rail's square is back for it.
  void _showWaiting(Installation installation) {
    try {
      final waiting = _ref
          .read(updateCoreProvider)
          .waitingVersion(root: installation.root.path);
      if (waiting != null) _ref.read(updateReadyProvider.notifier).set(waiting);
    } on RepoException catch (error) {
      appLog(
        "can't read the waiting update: ${error.message}",
        name: 'updates',
        level: LogLevel.warn,
      );
    }
  }
}

void _remove(File file) {
  try {
    file.deleteSync();
  } on FileSystemException {
    // Not there, or the launcher has it: either way not a stale one.
  }
}
