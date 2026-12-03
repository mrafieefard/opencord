import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/model/channel.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/settings/key_value_store.dart';
import 'package:opencord/ui/widgets/toast.dart';

/// A category (or the loose channels above all categories) with its
/// channels in display order.
@immutable
class ChannelGroup {
  const ChannelGroup(this.category, this.channels);

  /// Null for channels without a (visible) category.
  final Channel? category;
  final List<Channel> channels;
}

int _byPosition(Channel a, Channel b) {
  final order = a.position.compareTo(b.position);
  return order != 0 ? order : a.id.compareTo(b.id);
}

/// Channels as the sidebar shows them: loose channels first, then each
/// category; inside a group, text channels before voice channels.
List<ChannelGroup> channelTree(Iterable<Channel> channels) {
  final categories = channels.where((c) => c.isCategory).toList()
    ..sort(_byPosition);
  final categoryIds = {for (final category in categories) category.id};
  List<Channel> sorted(Iterable<Channel> group) => [
    ...group
        .where((c) => c.kind.isTextLike || c.kind == ChannelKind.plugin)
        .toList()
      ..sort(_byPosition),
    ...group.where((c) => c.kind == ChannelKind.voice).toList()
      ..sort(_byPosition),
  ];
  final loose = sorted(
    channels.where((c) => !c.isCategory && !categoryIds.contains(c.parentId)),
  );
  return [
    if (loose.isNotEmpty) ChannelGroup(null, loose),
    for (final category in categories)
      ChannelGroup(
        category,
        sorted(channels.where((c) => c.parentId == category.id)),
      ),
  ];
}

/// Text, announcement and plugin channels in sidebar order: what Alt+↑/↓ steps
/// through (§7).
List<Channel> navigableChannels(Iterable<Channel> channels) => [
  for (final group in channelTree(channels))
    ...group.channels.where(
      (c) => c.kind.isTextLike || c.kind == ChannelKind.plugin,
    ),
];

/// Why a channel cannot be opened, or null if it can.
String? cannotOpenReason(Channel channel) {
  if (channel.kind != ChannelKind.plugin) return null;
  return switch (channel.pluginState) {
    PluginChannelState.available => null,
    PluginChannelState.typeGone =>
      'This plugin no longer provides this channel',
    PluginChannelState.pluginStopped || null => 'This channel is unavailable',
  };
}

/// Checks whether [channel] can be opened, displaying a toast if not.
bool canOpen(BuildContext context, Channel channel) {
  final reason = cannotOpenReason(channel);
  if (reason != null) {
    showOcToast(context, reason);
    return false;
  }
  return true;
}

/// Navigates to [channelId] on [serverKey], displaying a toast if unavailable.
bool openChannelWithToast(
  BuildContext context,
  WidgetRef ref,
  String serverKey,
  int channelId,
) {
  final serverData = ref.read(serverProvider(serverKey)).data;
  final channel = serverData?.channels[channelId];
  if (channel != null) {
    final reason = cannotOpenReason(channel);
    if (reason != null) {
      showOcToast(context, reason);
      return false;
    }
  }
  ref.read(navigationProvider.notifier).openChannel(serverKey, channelId);
  return true;
}

/// The item [delta] steps from [current], wrapping around; the first item
/// when [current] is not in [order].
T? neighbor<T>(List<T> order, T? current, int delta) {
  if (order.isEmpty) return null;
  final index = order.indexOf(current as T);
  if (index == -1) return order.first;
  return order[(index + delta) % order.length];
}

/// The nearest item in direction [delta] that passes [test], wrapping
/// around and skipping [current] itself.
T? neighborWhere<T>(
  List<T> order,
  T? current,
  int delta,
  bool Function(T item) test,
) {
  if (order.isEmpty) return null;
  final start = order.indexOf(current as T);
  for (var step = 1; step <= order.length; step++) {
    final index = ((start == -1 ? 0 : start) + delta * step) % order.length;
    final item = order[index];
    if (item != current && test(item)) return item;
  }
  return null;
}

/// Which server is open and the last channel opened on each (§16).
@immutable
class Selection {
  const Selection({
    this.server,
    this.channels = const {},
    this.home = false,
    this.peer,
  });

  final String? server;
  final Map<String, int> channels;
  final bool home;
  final String? peer;
}

const navigationKey = 'ui.navigation';

class NavigationNotifier extends Notifier<Selection> {
  @override
  Selection build() {
    final saved = ref.watch(keyValueStoreProvider).read(navigationKey);
    if (saved == null) return const Selection();
    try {
      final json = jsonDecode(saved);
      if (json is! Map<String, Object?>) return const Selection();
      final channels = json['channels'];
      return Selection(
        server: json['server'] is String ? json['server']! as String : null,
        channels: {
          if (channels is Map<String, Object?>)
            for (final MapEntry(:key, :value) in channels.entries)
              if (value is int) key: value,
        },
        home: json['home'] is bool ? json['home']! as bool : false,
        peer: json['peer'] is String ? json['peer']! as String : null,
      );
    } on FormatException {
      return const Selection();
    }
  }

  void openHome() {
    state = Selection(
      server: state.server,
      channels: state.channels,
      home: true,
      peer: state.peer,
    );
    _save();
  }

  void openFriends() {
    state = Selection(
      server: state.server,
      channels: state.channels,
      home: true,
      peer: null,
    );
    _save();
  }

  void openConversation(String peer) {
    state = Selection(
      server: state.server,
      channels: state.channels,
      home: true,
      peer: peer,
    );
    _save();
  }

  void openServer(String serverKey) {
    state = Selection(
      server: serverKey,
      channels: state.channels,
      home: false,
      peer: state.peer,
    );
    _save();
  }

  void openChannel(String serverKey, int channelId) {
    state = Selection(
      server: serverKey,
      channels: {...state.channels, serverKey: channelId},
      home: false,
      peer: state.peer,
    );
    _save();
  }

  /// Puts back a tab's selection (voice tabs).
  void restore(Selection selection) {
    state = selection;
    _save();
  }

  void _save() => ref
      .read(keyValueStoreProvider)
      .write(
        navigationKey,
        jsonEncode({
          'server': state.server,
          'channels': state.channels,
          'home': state.home,
          'peer': state.peer,
        }),
      );
}

final navigationProvider = NotifierProvider<NavigationNotifier, Selection>(
  NavigationNotifier.new,
);

/// True when the home view (friends, direct messages) is shown: either
/// Home was opened or the user has no servers joined (§6.1, §6.2).
final homeShownProvider = Provider<bool>((ref) {
  final home = ref.watch(navigationProvider.select((s) => s.home));
  final empty = ref.watch(serverListProvider.select((s) => s.isEmpty));
  return home || empty;
});

/// The peer of the currently open private conversation, if selected and not blocked.
final currentPeerProvider = Provider<String?>((ref) {
  final peer = ref.watch(navigationProvider.select((s) => s.peer));
  if (peer == null) return null;
  final contacts = ref.watch(privateContactsProvider);
  final contact = contacts.byPeer[peer];
  if (contact != null && contact.blocked) return null;
  return peer;
});

/// The open server: the one chosen last if it still exists, else the
/// first in the rail.
final currentServerProvider = Provider<String?>((ref) {
  final servers = ref.watch(serverListProvider);
  final wanted = ref.watch(navigationProvider.select((s) => s.server));
  if (servers.any((server) => server.key == wanted)) return wanted;
  return servers.firstOrNull?.key;
});

/// The open channel of the open server: the last one opened there if it is
/// still visible, else the first text channel.
final currentChannelProvider = Provider<int?>((ref) {
  final server = ref.watch(currentServerProvider);
  if (server == null) return null;
  final channels = ref.watch(
    serverProvider(server).select((state) => state.data?.channels),
  );
  if (channels == null) return null;
  final wanted = ref.watch(
    navigationProvider.select((selection) => selection.channels[server]),
  );
  final chosen = channels[wanted];
  if (chosen != null && !chosen.isCategory) {
    return chosen.id;
  }
  return navigableChannels(
    channels.values,
  ).where((c) => cannotOpenReason(c) == null).firstOrNull?.id;
});

final currentChannelRefProvider = Provider<ChannelRef?>((ref) {
  final server = ref.watch(currentServerProvider);
  final channel = ref.watch(currentChannelProvider);
  if (server == null || channel == null) return null;
  return (server: server, channel: channel);
});

const recentChannelsKey = 'ui.recentChannels';

/// How many recent channels are remembered.
const recentChannelsLimit = 20;

/// Channels opened most recently first, across servers: what the quick
/// switcher shows before anything is typed (§4.9).
class RecentChannelsNotifier extends Notifier<List<ChannelRef>> {
  @override
  List<ChannelRef> build() {
    final saved = ref.watch(keyValueStoreProvider).read(recentChannelsKey);
    if (saved == null) return const [];
    try {
      final json = jsonDecode(saved);
      return [
        if (json is List)
          for (final entry in json)
            if (entry is Map &&
                entry['server'] is String &&
                entry['channel'] is int)
              (
                server: entry['server'] as String,
                channel: entry['channel'] as int,
              ),
      ];
    } on FormatException {
      return const [];
    }
  }

  void visit(ChannelRef channel) {
    if (state.firstOrNull == channel) return;
    state = [
      channel,
      ...state.where((visit) => visit != channel),
    ].take(recentChannelsLimit).toList();
    ref
        .read(keyValueStoreProvider)
        .write(
          recentChannelsKey,
          jsonEncode([
            for (final visit in state)
              {'server': visit.server, 'channel': visit.channel},
          ]),
        );
  }
}

final recentChannelsProvider =
    NotifierProvider<RecentChannelsNotifier, List<ChannelRef>>(
      RecentChannelsNotifier.new,
    );

const memberPanelKey = 'ui.memberPanel';

/// Whether the member list is shown (§4.3 toggle, remembered per §16).
class MemberPanelNotifier extends Notifier<bool> {
  @override
  bool build() =>
      ref.watch(keyValueStoreProvider).read(memberPanelKey) != 'false';

  void toggle() {
    state = !state;
    ref.read(keyValueStoreProvider).write(memberPanelKey, '$state');
  }

  void open() {
    if (state) return;
    state = true;
    ref.read(keyValueStoreProvider).write(memberPanelKey, 'true');
  }

  void close() {
    if (!state) return;
    state = false;
    ref.read(keyValueStoreProvider).write(memberPanelKey, 'false');
  }
}

final memberPanelProvider = NotifierProvider<MemberPanelNotifier, bool>(
  MemberPanelNotifier.new,
);
