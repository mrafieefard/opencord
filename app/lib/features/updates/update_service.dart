import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/logs/app_log.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/rust/update_core.dart';
import 'package:opencord/features/desktop/installation.dart';
import 'package:opencord/features/updates/launcher_process.dart';
import 'package:opencord/src/rust/api/logs.dart' show LogLevel;

/// What a launcher lists in `OPENCORD_LAUNCHER_FEATURES` when it can unpack
/// a download the app hands it (`--prepare`).
const prepareFeature = 'prepare';

/// The most of a prepare's `.error` file that goes into the session log.
const _errorLineLimit = 500;

/// The debug build's way to show the update square without an update.
const fakeUpdateEnv = 'OPENCORD_FAKE_UPDATE';

/// The version of the update waiting to be switched to, or null: what the
/// square and the Settings row show.
final updateReadyProvider = NotifierProvider<UpdateReadyNotifier, String?>(
  UpdateReadyNotifier.new,
);

class UpdateReadyNotifier extends Notifier<String?> {
  /// In a debug build `OPENCORD_FAKE_UPDATE=<version>` starts with an update
  /// waiting, to work on the square.
  @override
  String? build() => kDebugMode ? Platform.environment[fakeUpdateEnv] : null;

  void set(String? version) => state = version;
}

/// The background updates of an install whose launcher can `--prepare`
/// (design: "The app: checking"); null for an old launcher, a build run
/// from an archive or from source, and the phone apps.
final updateServiceProvider = Provider<UpdateService?>((ref) {
  final installation = ref.watch(installationProvider);
  if (installation == null || !installation.features.contains(prepareFeature)) {
    return null;
  }
  final service = UpdateService(
    installation: installation,
    core: ref.watch(updateCoreProvider),
    runLauncher: ref.watch(launcherRunnerProvider),
    ready: ref.read(updateReadyProvider.notifier),
  );
  ref.listen(releaseTrackProvider, (previous, next) {
    // The first read of `update.json` is no switch.
    if (previous != null && next != null && previous != next) {
      service.trackSwitched();
    }
  });
  ref.onDispose(service.dispose);
  return service;
});

class UpdateService {
  UpdateService({
    required this.installation,
    required this._core,
    required this._runLauncher,
    required this._ready,
  });

  final Installation installation;
  final UpdateCore _core;
  final LauncherRunner _runLauncher;
  final UpdateReadyNotifier _ready;

  StreamSubscription<UpdateNotice>? _notices;
  var _started = false;
  var _disposed = false;

  /// The prepare running now, if any. No check starts while it runs: the
  /// core's check lock lives in this process only, so a check started
  /// before the launcher takes `prepare.lock` would rewrite the archive the
  /// prepare reads.
  Future<void>? _preparing;

  /// Counts track switches, so a prepare that started on the old track
  /// doesn't show its update once it ends.
  var _track = 0;

  /// Counts the newer builds checks have found.
  var _found = 0;

  String get _root => installation.root.path;

  /// The app has started (design: "Started"): marks it for the launcher,
  /// then checks 15 s from now and every 4 h.
  Future<void> started() async {
    if (_started || _disposed) return;
    _started = true;
    _notices = _core.notices().listen(
      _onNotice,
      onError: (Object error, StackTrace stack) => appLog(
        'update events failed',
        name: 'updates',
        error: error,
        stackTrace: stack,
        level: LogLevel.warn,
      ),
    );
    try {
      _core.markStarted(root: _root, version: installation.version);
    } on RepoException catch (error) {
      appLog(
        'not marked started, so no update checks: ${error.message}',
        name: 'updates',
        level: LogLevel.warn,
      );
      return;
    }
    final track = await installation.readTrack();
    if (_disposed) return;
    try {
      _core.startUpdates(
        root: _root,
        track: track.name,
        installed: installation.version,
      );
      appLog(
        'update checks started on ${track.name} at ${installation.version}',
        name: 'updates',
      );
    } on RepoException catch (error) {
      appLog(
        'update checks not started: ${error.message}',
        name: 'updates',
        level: LogLevel.warn,
      );
    }
  }

  /// Checks at once, for Settings. Waits for a prepare first, and for the
  /// one this check starts, if any, so the caller sees the result in
  /// [updateReadyProvider]. True when the check found a newer build, even
  /// if its prepare then failed.
  Future<bool> checkNow() async {
    await preparesDone();
    final before = _found;
    await _core.checkNow();
    await preparesDone();
    return _found != before;
  }

  /// Completes once no prepare runs: the update restart waits for this, so
  /// the launcher never switches to a build newer than its note says.
  Future<void> preparesDone() async {
    for (
      var preparing = _preparing;
      preparing != null;
      preparing = _preparing
    ) {
      await preparing;
    }
  }

  /// The user chose another track: the waiting update was for the old one,
  /// and checks for it stop. The app restarts on the new track.
  void trackSwitched() {
    _track++;
    _ready.set(null);
    _core.stopUpdates();
    appLog('track switched: update checks stopped', name: 'updates');
  }

  void _onNotice(UpdateNotice notice) {
    switch (notice) {
      case UpdateDownloaded(:final version, :final downloadJson):
        _found++;
        // Set before anything awaits, so a check asked for now waits.
        final previous = _preparing ?? Future<void>.value();
        late final Future<void> preparing;
        preparing = previous
            .then((_) => _prepare(version, downloadJson))
            .whenComplete(() {
              if (identical(_preparing, preparing)) _preparing = null;
            });
        _preparing = preparing;
      case UpdateAlreadyWaiting(:final version):
        _found++;
        appLog('update $version already waiting', name: 'updates');
        _ready.set(version);
      case UpdateFailed(:final kind):
        appLog('update check failed: $kind', name: 'updates');
    }
  }

  /// Hands the download to `launcher --prepare` and waits for it.
  Future<void> _prepare(String version, String downloadJson) async {
    final track = _track;
    final started = DateTime.now();
    int code;
    try {
      code = await _runLauncher(installation, ['--prepare', downloadJson]);
    } on ProcessException catch (error) {
      appLog(
        "prepare of $version didn't run: ${error.message}",
        name: 'updates',
        level: LogLevel.warn,
      );
      return;
    }
    final afterMs = DateTime.now().difference(started).inMilliseconds;
    if (_disposed || track != _track) {
      appLog(
        'prepare of $version ended after a track switch: not shown',
        name: 'updates',
      );
      return;
    }
    // `open` doesn't pass the launcher's exit code on (macOS).
    final prepared = installation.launcherBundle != null
        ? _core.waitingVersion(root: _root) == version
        : code == 0;
    if (prepared) {
      appLog('update $version prepared, after_ms=$afterMs', name: 'updates');
      _ready.set(version);
      return;
    }
    appLog(
      'prepare of $version failed (exit $code), after_ms=$afterMs: '
      '${await _errorLine(downloadJson)}',
      name: 'updates',
      level: LogLevel.warn,
    );
  }

  /// The launcher's `downloads/<file>.error` beside `downloads/<file>.json`.
  Future<String> _errorLine(String downloadJson) async {
    final base = downloadJson.endsWith('.json')
        ? downloadJson.substring(0, downloadJson.length - '.json'.length)
        : downloadJson;
    try {
      final line = (await File('$base.error').readAsString()).trim();
      return line.length > _errorLineLimit
          ? line.substring(0, _errorLineLimit)
          : line;
    } on FileSystemException catch (error) {
      return 'no error file (${error.osError?.message ?? error.message})';
    }
  }

  void dispose() {
    _disposed = true;
    unawaited(_notices?.cancel());
    if (_started) _core.stopUpdates();
  }
}
