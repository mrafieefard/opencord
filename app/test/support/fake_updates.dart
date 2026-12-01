import 'dart:async';
import 'dart:io';

import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/rust/update_core.dart';
import 'package:opencord/features/desktop/installation.dart';
import 'package:opencord/features/updates/restart_handoff.dart';
import 'package:opencord/features/updates/restart_note.dart';

/// The core's update calls, recorded. Like the Rust core, a check sends
/// what it found down [notices] before [checkNow] completes: the core adds
/// the event to its stream sink before it returns the call's result, and
/// the event's message reaches Dart first.
class FakeUpdateCore implements UpdateCore {
  final calls = <String>[];
  final _notices = StreamController<UpdateNotice>.broadcast();

  /// What the next [checkNow] finds.
  List<UpdateNotice> onCheck = const [];

  /// Holds [checkNow] until completed, when set.
  Completer<void>? checkGate;

  /// Thrown by [checkNow], when set.
  RepoException? checkError;

  /// Thrown by [markStarted], when set.
  RepoException? markError;

  /// What [waitingVersion] answers.
  String? waiting;

  /// Sends [notice] as the background loop would.
  void send(UpdateNotice notice) => _notices.add(notice);

  @override
  Stream<UpdateNotice> notices() => _notices.stream;

  @override
  void markStarted({required String root, required String version}) {
    calls.add('markStarted $version');
    if (markError case final error?) throw error;
  }

  @override
  void startUpdates({
    required String root,
    required String track,
    required String installed,
  }) => calls.add('startUpdates $track $installed');

  @override
  void stopUpdates() => calls.add('stopUpdates');

  @override
  Future<void> checkNow() async {
    calls.add('checkNow');
    if (checkGate case final gate?) await gate.future;
    if (checkError case final error?) throw error;
    onCheck.forEach(_notices.add);
  }

  @override
  String? waitingVersion({required String root}) => waiting;
}

/// The launcher, run: each run waits for [finish] with its exit code.
class FakeLauncher {
  final runs = <List<String>>[];
  final _pending = <Completer<int>>[];

  Future<int> call(Installation installation, List<String> args) {
    runs.add(args);
    final exit = Completer<int>();
    _pending.add(exit);
    return exit.future;
  }

  bool get running => _pending.isNotEmpty;

  /// Ends the oldest run with [code].
  void finish(int code) => _pending.removeAt(0).complete(code);
}

/// An install whose launcher lists [features], in [root].
class FakeUpdateInstallation extends Installation {
  FakeUpdateInstallation({
    required super.root,
    this.track = ReleaseTrack.beta,
    super.features = const {'prepare'},
    super.launcher = '/nowhere/opencord',
  }) : super(version: '0.0.2-beta.5');

  ReleaseTrack track;
  var restarted = false;

  /// Thrown by [restart], when set: the launcher wouldn't start.
  ProcessException? restartError;

  @override
  Future<ReleaseTrack> readTrack({
    ReleaseTrack fallback = ReleaseTrack.stable,
  }) async => track;

  @override
  Future<void> writeTrack(ReleaseTrack track) async => this.track = track;

  @override
  Future<void> restart() async {
    if (restartError case final error?) throw error;
    restarted = true;
  }
}

/// The update restart, recorded: for tests of what starts it.
class FakeRestartHandoff implements RestartHandoff {
  final restarts = <String>[];

  /// Thrown by [restart], when set: the launcher wouldn't start.
  ProcessException? error;

  @override
  Future<void> restart({required String to}) async {
    restarts.add(to);
    if (error case final error?) throw error;
  }

  @override
  Future<void> finishCovered(RestartNote note) async {}
}
