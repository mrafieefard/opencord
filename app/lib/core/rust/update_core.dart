import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/src/rust/api/updates.dart' as core;

/// What the core's background checks report (background updates plan,
/// Task 10).
sealed class UpdateNotice {
  const UpdateNotice();
}

/// The newest build is downloaded; [downloadJson] is
/// `downloads/<file>.json`, which `launcher --prepare` takes.
final class UpdateDownloaded extends UpdateNotice {
  const UpdateDownloaded({required this.version, required this.downloadJson});

  final String version;
  final String downloadJson;
}

/// `pending.json` already names the newest build: nothing to download.
final class UpdateAlreadyWaiting extends UpdateNotice {
  const UpdateAlreadyWaiting({required this.version});

  final String version;
}

/// A check or a download failed; the next check tries again.
final class UpdateFailed extends UpdateNotice {
  const UpdateFailed({required this.kind, required this.message});

  final String kind;
  final String message;
}

/// The core's update calls, behind an interface so tests can stand in for
/// the core. Errors come out as [RepoException].
abstract interface class UpdateCore {
  /// What the checks report, from the moment this is listened to.
  Stream<UpdateNotice> notices();

  /// Writes `started.json` and holds `app.lock` until the app exits.
  void markStarted({required String root, required String version});

  /// Checks 15 s from now, then every 4 h, until [stopUpdates].
  void startUpdates({
    required String root,
    required String track,
    required String installed,
  });

  void stopUpdates();

  /// Checks at once. Whatever it finds is sent to [notices] before this
  /// completes.
  Future<void> checkNow();

  /// The version `pending.json` names, if any.
  String? waitingVersion({required String root});
}

/// [UpdateCore] on the Rust core.
class FrbUpdateCore implements UpdateCore {
  const FrbUpdateCore();

  @override
  Stream<UpdateNotice> notices() => core.updateEvents().map(
    (event) => switch (event) {
      core.UpdateEvent_Downloaded(:final version, :final downloadJson) =>
        UpdateDownloaded(version: version, downloadJson: downloadJson),
      core.UpdateEvent_AlreadyWaiting(:final version) => UpdateAlreadyWaiting(
        version: version,
      ),
      core.UpdateEvent_Failed(:final kind, :final message) => UpdateFailed(
        kind: kind,
        message: message,
      ),
    },
  );

  @override
  void markStarted({required String root, required String version}) =>
      _now(() => core.markStarted(root: root, version: version));

  @override
  void startUpdates({
    required String root,
    required String track,
    required String installed,
  }) => _now(
    () => core.startUpdates(root: root, track: track, installed: installed),
  );

  @override
  void stopUpdates() => core.stopUpdates();

  @override
  Future<void> checkNow() async {
    try {
      await core.checkUpdatesNow();
    } on String catch (message) {
      throw RepoException(RepoErrorKind.other, message);
    }
  }

  @override
  String? waitingVersion({required String root}) =>
      core.waitingVersion(root: root);
}

/// The core's update calls return their errors as plain strings.
void _now(void Function() call) {
  try {
    call();
  } on String catch (message) {
    throw RepoException(RepoErrorKind.other, message);
  }
}

final updateCoreProvider = Provider<UpdateCore>((ref) => const FrbUpdateCore());
