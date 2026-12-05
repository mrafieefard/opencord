import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/features/desktop/installation.dart';

/// Runs the launcher with [args] and waits for it to exit, giving its exit
/// code.
///
/// On macOS it goes through Launch Services (`open -n -g -W`), as
/// [Installation.restart] does, so it doesn't run inside this app's
/// sandbox. `open` doesn't pass the launcher's exit code on: callers there
/// read the result from the install folder instead.
Future<int> runLauncher(Installation installation, List<String> args) async {
  final launcher = installation.launcher;
  if (launcher == null) {
    throw ProcessException('launcher', args, 'the app has no launcher');
  }
  final bundle = installation.launcherBundle;
  final result = bundle != null
      ? await Process.run('/usr/bin/open', [
          '-n',
          '-g',
          '-W',
          bundle,
          '--args',
          ...args,
        ])
      : await Process.run(launcher, args);
  return result.exitCode;
}

typedef LauncherRunner =
    Future<int> Function(Installation installation, List<String> args);

final launcherRunnerProvider = Provider<LauncherRunner>((ref) => runLauncher);
