import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/logs/app_log.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/rust/update_core.dart';
import 'package:opencord/features/desktop/installation.dart';
import 'package:opencord/features/updates/launcher_process.dart';
import 'package:opencord/features/updates/update_service.dart';

import '../../support/fake_updates.dart';

const _json = '/install/downloads/opencord-linux-x64.tar.gz.json';

/// Waits until [done], for up to 5 s: a failed prepare reads its `.error`
/// file from disk, which takes as long as the machine takes.
Future<void> _until(bool Function() done) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!done()) {
    if (DateTime.now().isAfter(deadline)) fail('timed out waiting');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  late Directory root;
  late FakeUpdateCore core;
  late FakeLauncher launcher;
  late List<String> logs;

  setUp(() {
    root = Directory.systemTemp.createTempSync('updates');
    core = FakeUpdateCore();
    launcher = FakeLauncher();
    logs = [];
    appLogSink = (level, area, message) => logs.add(message);
  });

  tearDown(() {
    appLogSink = null;
    root.deleteSync(recursive: true);
  });

  /// The service of [installation], started as the app starts it.
  Future<(ProviderContainer, UpdateService)> start(
    Installation installation,
  ) async {
    final container = ProviderContainer(
      overrides: [
        installationProvider.overrideWithValue(installation),
        updateCoreProvider.overrideWithValue(core),
        launcherRunnerProvider.overrideWithValue(launcher.call),
      ],
    );
    addTearDown(container.dispose);
    container.listen(updateServiceProvider, (_, _) {});
    final service = container.read(updateServiceProvider)!;
    await service.started();
    await pumpEventQueue();
    return (container, service);
  }

  test('it marks the start, then starts checks on the saved track', () async {
    // Fails if `started` calls `startUpdates` before `markStarted`, or
    // passes another track than `readTrack` gives.
    await start(FakeUpdateInstallation(root: root, track: ReleaseTrack.canary));
    expect(core.calls, [
      'markStarted 0.0.2-beta.5',
      'startUpdates canary 0.0.2-beta.5',
    ]);
  });

  test('a start it cannot mark never checks', () async {
    // Fails if `started` goes on to `startUpdates` after `markStarted`
    // threw (another Opencord holds the install).
    core.markError = const RepoException(
      RepoErrorKind.other,
      'another Opencord holds the install',
    );
    await start(FakeUpdateInstallation(root: root));
    expect(core.calls, ['markStarted 0.0.2-beta.5']);
    expect(logs.join('\n'), contains('another Opencord holds the install'));
  });

  test('a_prepared_download_sets_ready', () async {
    // Fails if `_onNotice` sets the version on `UpdateDownloaded` before the
    // prepare ends, or `_prepare` doesn't set it on exit 0.
    final (container, _) = await start(FakeUpdateInstallation(root: root));
    core.send(
      const UpdateDownloaded(version: '0.0.2-beta.6', downloadJson: _json),
    );
    await pumpEventQueue();
    expect(launcher.runs, [
      ['--prepare', _json],
    ]);
    expect(container.read(updateReadyProvider), isNull);

    launcher.finish(0);
    await pumpEventQueue();
    expect(container.read(updateReadyProvider), '0.0.2-beta.6');
  });

  test('a_failed_prepare_logs_its_error_and_stays_unset', () async {
    // Fails if `_prepare` sets the version whatever the exit code, or
    // `_errorLine` reads another file than `<file>.error` beside the
    // download's `<file>.json`.
    final downloads = Directory('${root.path}/downloads')..createSync();
    final json = '${downloads.path}/opencord-linux-x64.tar.gz.json';
    File(
      '${downloads.path}/opencord-linux-x64.tar.gz.error',
    ).writeAsStringSync('signature: the release is not signed by our key\n');
    final (container, _) = await start(FakeUpdateInstallation(root: root));

    core.send(UpdateDownloaded(version: '0.0.2-beta.6', downloadJson: json));
    await pumpEventQueue();
    launcher.finish(1);
    await _until(() => logs.any((line) => line.contains('prepare of')));

    expect(container.read(updateReadyProvider), isNull);
    expect(
      logs,
      contains(
        allOf(
          contains('prepare of 0.0.2-beta.6 failed (exit 1)'),
          contains('signature: the release is not signed by our key'),
        ),
      ),
    );
  });

  test('on macOS the waiting version says whether it prepared', () async {
    // Fails if `_prepare` trusts the exit code through `open`, which
    // doesn't pass it on.
    final (container, _) = await start(
      FakeUpdateInstallation(
        root: root,
        launcher: '/Applications/Opencord.app/Contents/MacOS/opencord',
      ),
    );
    core.send(
      const UpdateDownloaded(version: '0.0.2-beta.6', downloadJson: _json),
    );
    await pumpEventQueue();
    core.waiting = '0.0.2-beta.6';
    launcher.finish(1);
    await pumpEventQueue();
    expect(container.read(updateReadyProvider), '0.0.2-beta.6');

    // And the other side: exit 0, but nothing waits.
    core.send(
      const UpdateDownloaded(version: '0.0.2-beta.7', downloadJson: _json),
    );
    await pumpEventQueue();
    core.waiting = '0.0.2-beta.6';
    launcher.finish(0);
    await _until(
      () => logs.any((line) => line.contains('prepare of 0.0.2-beta.7')),
    );
    expect(container.read(updateReadyProvider), '0.0.2-beta.6');
  });

  test('already_waiting_sets_ready_without_a_prepare', () async {
    // Fails if `_onNotice` ignores `UpdateAlreadyWaiting` or prepares it.
    final (container, _) = await start(FakeUpdateInstallation(root: root));
    core.send(const UpdateAlreadyWaiting(version: '0.0.2-beta.6'));
    await pumpEventQueue();
    expect(container.read(updateReadyProvider), '0.0.2-beta.6');
    expect(launcher.runs, isEmpty);
  });

  test('switching_track_hides_the_square', () async {
    // Fails if the service doesn't listen to `releaseTrackProvider`, if
    // `trackSwitched` doesn't stop the checks, or if `_prepare` doesn't
    // compare `_track` after the launcher exits.
    final installation = FakeUpdateInstallation(
      root: root,
      track: ReleaseTrack.beta,
    );
    final (container, _) = await start(installation);
    expect(container.read(releaseTrackProvider), ReleaseTrack.beta);
    core.send(const UpdateAlreadyWaiting(version: '0.0.2-beta.6'));
    core.send(
      const UpdateDownloaded(version: '0.0.2-beta.7', downloadJson: _json),
    );
    await pumpEventQueue();
    expect(container.read(updateReadyProvider), '0.0.2-beta.6');
    expect(launcher.running, isTrue);

    await container
        .read(releaseTrackProvider.notifier)
        .set(ReleaseTrack.canary);
    expect(container.read(updateReadyProvider), isNull);
    expect(core.calls.last, 'stopUpdates');

    // The prepare that started on beta ends after the switch.
    launcher.finish(0);
    await pumpEventQueue();
    expect(container.read(updateReadyProvider), isNull);
  });

  test('reading the saved track at start is no switch', () async {
    // Fails if the service treats the first load of `update.json`
    // (null → beta) as a switch.
    final (container, _) = await start(FakeUpdateInstallation(root: root));
    core.send(const UpdateAlreadyWaiting(version: '0.0.2-beta.6'));
    container.read(releaseTrackProvider);
    await pumpEventQueue();
    expect(container.read(releaseTrackProvider), ReleaseTrack.beta);
    expect(container.read(updateReadyProvider), '0.0.2-beta.6');
    expect(core.calls, isNot(contains('stopUpdates')));
  });

  test('no_check_while_a_prepare_runs', () async {
    // Fails if `checkNow` calls the core before `_preparesDone`.
    final (container, service) = await start(
      FakeUpdateInstallation(root: root),
    );
    core.send(
      const UpdateDownloaded(version: '0.0.2-beta.6', downloadJson: _json),
    );
    await pumpEventQueue();

    var checked = false;
    final check = service.checkNow().then((_) => checked = true);
    await pumpEventQueue();
    expect(core.calls, isNot(contains('checkNow')));

    launcher.finish(0);
    await check;
    expect(core.calls.last, 'checkNow');
    expect(checked, isTrue);
    expect(container.read(updateReadyProvider), '0.0.2-beta.6');
  });

  test('a check waits for the prepare it starts', () async {
    // Fails if `checkNow` returns as soon as the core's check does, before
    // the prepare of what it downloaded ends.
    final (container, service) = await start(
      FakeUpdateInstallation(root: root),
    );
    core.onCheck = const [
      UpdateDownloaded(version: '0.0.2-beta.6', downloadJson: _json),
    ];
    var checked = false;
    final check = service.checkNow().then((_) => checked = true);
    await pumpEventQueue();
    expect(launcher.running, isTrue);
    expect(checked, isFalse);

    launcher.finish(0);
    await check;
    expect(container.read(updateReadyProvider), '0.0.2-beta.6');
  });

  test('started_twice_prepares_once', () async {
    // Fails if `started` lacks its `_started` guard: a second call (a new
    // `_Started` mounting on the same container) subscribes to the notices
    // again, and each download runs two prepares.
    final (_, service) = await start(FakeUpdateInstallation(root: root));
    await service.started();
    await pumpEventQueue();
    expect(core.calls.where((call) => call.startsWith('startUpdates')), [
      'startUpdates beta 0.0.2-beta.5',
    ]);
    core.send(
      const UpdateDownloaded(version: '0.0.2-beta.6', downloadJson: _json),
    );
    await pumpEventQueue();
    expect(launcher.runs, hasLength(1));
  });

  test('a_prepare_ending_after_dispose_sets_nothing', () async {
    // Fails if `_prepare` doesn't check `_disposed` once the launcher
    // exits: it would set the disposed `updateReadyProvider` (a
    // use-after-dispose error in the test's zone).
    final (container, _) = await start(FakeUpdateInstallation(root: root));
    core.send(
      const UpdateDownloaded(version: '0.0.2-beta.6', downloadJson: _json),
    );
    await pumpEventQueue();
    expect(launcher.running, isTrue);

    container.dispose();
    expect(core.calls.last, 'stopUpdates');
    launcher.finish(0);
    await pumpEventQueue();
    expect(logs.join('\n'), isNot(contains('prepared')));
  });

  test('a failed check is logged by its kind', () async {
    // Fails if `_onNotice` drops `UpdateFailed`.
    await start(FakeUpdateInstallation(root: root));
    core.send(
      const UpdateFailed(kind: 'network', message: 'connection refused'),
    );
    await pumpEventQueue();
    expect(logs, contains('update check failed: network'));
  });
}
