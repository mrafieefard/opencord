import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/mock/mock_repository.dart';
import 'package:opencord/core/model/channel.dart';
import 'package:opencord/core/model/permissions.dart';
import 'package:opencord/core/model/server.dart';
import 'package:opencord/core/model/user.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/settings/key_value_store.dart';
import 'package:opencord/features/home/friends_page.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/features/shell/navigation_history.dart';
import 'package:opencord/features/tabs/voice_tabs.dart';

const _a = 'server-a';
const _b = 'server-b';

const _channelsA = [
  Channel(id: 10, kind: ChannelKind.text, name: 'general', position: 0),
  Channel(id: 11, kind: ChannelKind.text, name: 'dev', position: 1),
  Channel(id: 12, kind: ChannelKind.voice, name: 'Lounge', position: 2),
  Channel(id: 13, kind: ChannelKind.voice, name: 'Studio', position: 3),
  Channel(id: 14, kind: ChannelKind.plugin, name: 'board', position: 4),
];

const _channelsB = [
  Channel(id: 20, kind: ChannelKind.text, name: 'welcome', position: 0),
  Channel(id: 21, kind: ChannelKind.text, name: 'random', position: 1),
  Channel(id: 22, kind: ChannelKind.voice, name: 'Den', position: 2),
];

ServerData _data(String name, List<Channel> channels) => ServerData(
  self: const User(id: 1000, displayName: 'Alex'),
  info: ServerInfo(name: name, ownerId: 1000, everyoneRoleId: 1),
  channels: {for (final c in channels) c.id: c},
  roles: const {
    1: Role(
      id: 1,
      name: '@everyone',
      position: 0,
      permissions: Permissions.all,
    ),
  },
  members: {
    1000: Member(
      user: const User(id: 1000, displayName: 'Alex'),
      joinedAt: DateTime.utc(2026),
    ),
  },
  serverPermissions: Permissions.all,
  channelPermissions: {for (final c in channels) c.id: Permissions.all},
);

class _Servers extends ServerListNotifier {
  @override
  List<ServerSummary> build() => const [
    ServerSummary(key: _a, name: 'Server A'),
    ServerSummary(key: _b, name: 'Server B'),
  ];
}

class _Server extends ServerNotifier {
  _Server(super.serverKey, this._state);
  final ServerState _state;

  @override
  ServerState build() => _state;
}

/// Records call changes without a world behind them.
class _Recording extends MockRepository {
  _Recording() : super(simulateLife: false);

  final calls = <String>[];

  @override
  Future<void> joinCall(
    String serverKey,
    int channelId, {
    required bool muted,
    required bool deafened,
  }) async {
    calls.add('joinCall $serverKey $channelId muted=$muted');
  }

  @override
  Future<void> leaveCall(String serverKey) async {
    calls.add('leaveCall $serverKey');
  }
}

void main() {
  late ProviderContainer container;
  late _Recording repo;

  NavigationNotifier nav() => container.read(navigationProvider.notifier);
  VoiceTabsNotifier tabs() => container.read(voiceTabsProvider.notifier);
  VoiceCallsNotifier calls() => container.read(voiceCallsProvider.notifier);
  VoiceTabsState tabsState() => container.read(voiceTabsProvider);
  HistoryState history() => container.read(navigationHistoryProvider);

  setUp(() {
    repo = _Recording();
    container = ProviderContainer(
      overrides: [
        repositoryProvider.overrideWithValue(repo),
        keyValueStoreProvider.overrideWithValue(MemoryKeyValueStore()),
        serverListProvider.overrideWith(_Servers.new),
        serverProvider(_a).overrideWith(
          () => _Server(
            _a,
            ServerState(key: _a, data: _data('Server A', _channelsA)),
          ),
        ),
        serverProvider(_b).overrideWith(
          () => _Server(
            _b,
            ServerState(key: _b, data: _data('Server B', _channelsB)),
          ),
        ),
      ],
    );
    container.listen(navigationHistoryProvider, (_, _) {});
    container.listen(voiceTabsProvider, (_, _) {});
  });

  tearDown(() => container.dispose());

  // Fails if _followPlugin clears pluginPage when the tab shows something
  // else: the page would be let go on every visit to a text channel.
  test('a_tab_remembers_its_last_plugin_channel', () {
    VoiceTab front() => tabsState().byId(tabsState().front)!;
    expect(front().pluginPage, isNull);
    nav().openChannel(_a, 14);
    expect(front().pluginPage, const PluginChannelPlace(_a, 14));
    nav().openChannel(_a, 10);
    expect(front().pluginPage, const PluginChannelPlace(_a, 14));
    nav().openChannel(_a, 12);
    expect(front().pluginPage, const PluginChannelPlace(_a, 14));
  });

  // Fails if build() starts the first tab without the plugin channel the
  // app opened on.
  test('a_plugin_channel_open_at_the_start_is_remembered', () {
    nav().openChannel(_a, 14);
    container.invalidate(voiceTabsProvider);
    expect(tabsState().byId(1)!.pluginPage, const PluginChannelPlace(_a, 14));
  });

  // Fails if add() copies the plugin page to the new tab.
  test('a_new_tab_starts_without_a_plugin_page', () {
    nav().openChannel(_a, 14);
    final second = tabs().add();
    expect(tabsState().byId(second)!.pluginPage, isNull);
    expect(tabsState().byId(1)!.pluginPage, const PluginChannelPlace(_a, 14));
  });

  test('activating a tab restores its place and history', () {
    nav().openChannel(_a, 10);
    nav().openChannel(_a, 11);
    final second = tabs().add();
    nav().openChannel(_b, 20);

    tabs().activate(1);
    final first = (container.read(navigationProvider), history());
    tabs().activate(second);

    expect(first.$1.server, _a);
    expect(first.$1.channels[_a], 11);
    expect(first.$2.entries, const [
      ChannelEntry(_a, 10),
      ChannelEntry(_a, 11),
    ]);
    expect(first.$2.backTarget, const ChannelEntry(_a, 10));
    expect(container.read(navigationProvider).server, _b);
    expect(history().entries, const [
      ChannelEntry(_a, 11),
      ChannelEntry(_b, 20),
    ]);
    expect(history().backTarget, const ChannelEntry(_a, 11));
  });

  test('a tab on message requests comes back with its own history', () {
    nav().openFriends();
    container.read(friendsTabProvider.notifier).select(FriendsTab.requests);
    final saved = history().entries;
    tabs().add();

    tabs().activate(1);

    expect(saved, const [FriendsEntry(), RequestsEntry()]);
    expect(history().entries, saved);
    expect(container.read(friendsTabProvider), FriendsTab.requests);
  });

  test('a new tab opens on the text place of the tab it came from', () {
    nav().openChannel(_a, 10);
    nav().openChannel(_a, 12);

    final id = tabs().add();

    expect(tabsState().front, id);
    expect(tabsState().byId(id)?.text, const TextChannelPlace(_a, 10));
    expect(container.read(navigationProvider).channels[_a], 10);
    expect(history().entries, const [ChannelEntry(_a, 10)]);
  });

  test('opening a voice channel keeps the text place', () {
    nav().openChannel(_a, 11);
    nav().openChannel(_a, 12);

    expect(tabsState().byId(1)?.text, const TextChannelPlace(_a, 11));

    nav().openConversation('peer-1');
    expect(tabsState().byId(1)?.text, const ConversationPlace('peer-1'));
    nav().openFriends();
    expect(tabsState().byId(1)?.text, const FriendsPlace());
  });

  test('a seventh tab is refused', () {
    for (var i = 0; i < 5; i++) {
      tabs().add();
    }

    final seventh = tabs().add();

    expect(seventh, -1);
    expect(tabsState().tabs, hasLength(maxTabs));
  });

  test('closing the front tab brings its right neighbour, or its left when '
      'last', () {
    final two = tabs().add();
    final three = tabs().add();
    tabs().activate(two);

    tabs().close(two);
    final afterMiddle = tabsState().front;
    tabs().close(three);

    expect(afterMiddle, three);
    expect(tabsState().front, 1);
    expect(tabsState().tabs.map((t) => t.id), [1]);
    tabs().close(1);
    expect(tabsState().tabs, hasLength(1));
  });

  test('closing a tab leaves its call', () async {
    await calls().join(1, _a, 12);
    tabs().add();

    tabs().close(1);

    expect(repo.calls.last, 'leaveCall $_a');
    expect(container.read(voiceCallsProvider).byTab, isEmpty);
  });

  test('next and previous wrap; activateIndex(8) is the last tab', () {
    tabs().add();
    final three = tabs().add();

    tabs().next();
    final wrapped = tabsState().front;
    tabs().previous();
    final back = tabsState().front;
    tabs().activateIndex(0);
    final first = tabsState().front;
    tabs().activateIndex(8);
    final last = tabsState().front;
    tabs().activateIndex(4);

    expect((wrapped, back, first, last), (1, three, 1, three));
    expect(tabsState().front, three);
  });

  test(
    'reopening brings the tab back at its place and rejoins its call',
    () async {
      final two = tabs().add();
      tabs().add();
      tabs().activate(two);
      nav().openChannel(_b, 21);
      await calls().join(two, _b, 22);
      await calls().toggleMute();
      calls().setHear(two, true);
      tabs().close(two);

      final reopened = tabs().reopenClosed();
      await Future<void>.delayed(Duration.zero);

      expect(reopened, two);
      expect(tabsState().tabs.map((t) => t.id).toList().indexOf(two), 1);
      expect(tabsState().front, two);
      expect(container.read(navigationProvider).channels[_b], 21);
      expect(history().entries.last, const ChannelEntry(_b, 21));
      expect(repo.calls.last, 'joinCall $_b 22 muted=true');
      final call = container.read(voiceCallsProvider).byTab[two];
      expect((call?.muted, call?.hear), (true, true));
    },
  );

  test(
    'reopening skips the call when another tab has one on that server',
    () async {
      final two = tabs().add();
      await calls().join(two, _a, 12);
      tabs().close(two);
      await calls().join(1, _a, 13);
      repo.calls.clear();

      tabs().reopenClosed();
      await Future<void>.delayed(Duration.zero);

      expect(repo.calls, isEmpty);
      expect(container.read(voiceCallsProvider).byTab[two], isNull);
      expect(container.read(voiceCallsProvider).byTab[1]?.serverKey, _a);
    },
  );
}
