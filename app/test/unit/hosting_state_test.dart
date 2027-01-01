import 'dart:math';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/mock/mock_hosting.dart';
import 'package:opencord/core/mock/mock_repository.dart';
import 'package:opencord/core/model/hosting.dart';
import 'package:opencord/core/model/network.dart';
import 'package:opencord/core/providers/hosting_state.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/settings/key_value_store.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/ui/theme/oc_icons.dart';

// The server's settings in the app (server settings plan, Task 9): the
// provider reads them, keeps what the server answered and reads again on a
// new session.

final _base = DateTime(2026, 12, 31, 10);
const _upload = 'uploads.max_file_mb';

void _withApp(
  void Function(
    FakeAsync async,
    ProviderContainer container,
    MockRepository repo,
    String server,
  )
  body,
) {
  fakeAsync((async) {
    final repo = MockRepository(
      clock: () => _base.add(async.elapsed),
      random: Random(3),
      simulateLife: false,
    );
    final container = ProviderContainer(
      overrides: [
        repositoryProvider.overrideWithValue(repo),
        keyValueStoreProvider.overrideWithValue(MemoryKeyValueStore()),
        clockProvider.overrideWithValue(() => _base.add(async.elapsed)),
      ],
    );
    container.read(eventPumpProvider);
    repo.start();
    async.elapse(const Duration(seconds: 2));
    body(async, container, repo, repo.servers.first.key);
    container.dispose();
    repo.dispose();
    async.flushTimers(flushPeriodicTimers: false);
  });
}

void main() {
  test('the provider reads again after a reconnect', () {
    _withApp((async, container, repo, server) {
      final subscription = container.listen(
        hostingProvider(server),
        (previous, next) {},
      );
      async.elapse(const Duration(seconds: 1));
      expect(subscription.read().value![_upload]!.value, '4096');

      // Someone else changes it while this app is away.
      repo.hostingOf(server).update({_upload: '100'});
      repo.debugDisconnect(server);
      async.elapse(const Duration(seconds: 1));
      repo.debugReconnect(server);
      async.elapse(const Duration(seconds: 3));

      expect(subscription.read().value![_upload]!.value, '100');
      subscription.close();
    });
  });

  test('a refused change keeps the old values', () {
    _withApp((async, container, repo, server) {
      final subscription = container.listen(
        hostingProvider(server),
        (previous, next) {},
      );
      async.elapse(const Duration(seconds: 1));
      final notifier = container.read(hostingProvider(server).notifier);

      Object? error;
      notifier
          .change({_upload: '0'})
          .then<void>((_) {}, onError: (Object e) => error = e);
      // The state is still the old one while the answer is on its way.
      expect(subscription.read().value![_upload]!.value, '4096');
      async.elapse(const Duration(seconds: 1));

      expect(error, isA<RepoException>());
      expect(
        (error! as RepoException).message,
        'The largest upload must be between 1 and 102400',
      );
      expect(subscription.read().value![_upload]!.value, '4096');

      // A change that is accepted is kept, and a reset goes back.
      notifier.change({_upload: '100'});
      async.elapse(const Duration(seconds: 1));
      expect(subscription.read().value![_upload]!.value, '100');
      notifier.change({_upload: null});
      async.elapse(const Duration(seconds: 1));
      expect(subscription.read().value![_upload]!.value, '4096');
      expect(subscription.read().value!.localVoice, isA<LocalVoice>());
      subscription.close();
    });
  });

  test('every setting in the mock can go back to its default', () {
    final hosting = MockHosting();
    final keys = [for (final setting in hosting.read().settings) setting.key];
    expect(keys, isNotEmpty);
    for (final key in keys) {
      // A reset is refused when the default is outside the setting's own
      // limits.
      final after = hosting.update({key: null});
      expect(after[key]!.value, after[key]!.defaultValue, reason: key);
    }
  });

  // The offline notice's button (Task 11). Change that must fail it: using
  // the server in front instead of the one that sent the notice.
  test('the button turns local voice on for that server', () {
    _withApp((async, container, repo, server) {
      // The notice comes from the owned server while another is in front.
      final front = repo.servers.last.key;
      expect(front, isNot(server));
      container.read(navigationProvider.notifier).openServer(front);
      repo.hostingOf(server).update({'voice.local': 'false'});

      repo.debugNotice(
        server,
        const ServerNotice(
          key: 'voice.offline',
          title: 'No voice node is online',
          body: 'Nobody can join a call until one connects.',
          action: NoticeAction.turnOnLocalVoice,
        ),
      );
      async.elapse(const Duration(seconds: 1));
      final notice = container.read(audioNoticeProvider)!;
      expect(
        notice.message,
        'No voice node is online. Nobody can join a call until one connects.',
      );
      expect(notice.actionLabel, 'Turn on local voice');
      expect(notice.actionIcon, OcIcons.dns);
      notice.onAction!();
      async.elapse(const Duration(seconds: 1));

      expect(repo.hostingOf(server).read()['voice.local']!.value, 'true');
      // The one in front was never asked, or it would have refused: its
      // member isn't the owner.
      expect(container.read(audioNoticeProvider)!.actionLabel, isNotNull);
    });
  });

  test('a refused button shows the reason', () {
    _withApp((async, container, repo, server) {
      repo.hostingOf(server)
        ..update({'voice.local': 'false'})
        ..held['voice.local'] = 'OPENCORD_VOICE_MODE';

      repo.debugNotice(
        server,
        const ServerNotice(
          key: 'voice.offline',
          title: 'No voice node is online',
          body: 'Nobody can join a call until one connects.',
          action: NoticeAction.turnOnLocalVoice,
        ),
      );
      async.elapse(const Duration(seconds: 1));
      container.read(audioNoticeProvider)!.onAction!();
      async.elapse(const Duration(seconds: 1));

      final shown = container.read(audioNoticeProvider)!;
      expect(shown.message, contains('OPENCORD_VOICE_MODE'));
      expect(shown.actionLabel, isNull);
    });
  });
}
