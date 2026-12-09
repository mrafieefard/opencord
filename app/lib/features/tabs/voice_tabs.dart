import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/logs/app_log.dart';
import 'package:opencord/core/model/channel_kind.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/src/rust/api/logs.dart' show LogLevel;
import 'package:opencord/features/home/friends_page.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/features/shell/navigation_history.dart';

const maxTabs = 6, maxClosedTabs = 10;

/// The last text-like place opened in a tab: what a tab without a call
/// shows (voice tabs spec §3.3).
sealed class TextPlace {
  const TextPlace();
}

final class TextChannelPlace extends TextPlace {
  const TextChannelPlace(this.serverKey, this.channelId);

  final String serverKey;
  final int channelId;

  @override
  bool operator ==(Object other) =>
      other is TextChannelPlace &&
      other.serverKey == serverKey &&
      other.channelId == channelId;

  @override
  int get hashCode => Object.hash(serverKey, channelId);

  @override
  String toString() => 'TextChannelPlace($serverKey, $channelId)';
}

final class ConversationPlace extends TextPlace {
  const ConversationPlace(this.peer);

  final String peer;

  @override
  bool operator ==(Object other) =>
      other is ConversationPlace && other.peer == peer;

  @override
  int get hashCode => peer.hashCode;

  @override
  String toString() => 'ConversationPlace($peer)';
}

final class FriendsPlace extends TextPlace {
  const FriendsPlace();

  @override
  bool operator ==(Object other) => other is FriendsPlace;

  @override
  int get hashCode => (FriendsPlace).hashCode;

  @override
  String toString() => 'FriendsPlace()';
}

/// The last plugin channel opened in a tab: the page the tab keeps alive.
final class PluginChannelPlace {
  const PluginChannelPlace(this.serverKey, this.channelId);

  final String serverKey;
  final int channelId;

  @override
  bool operator ==(Object other) =>
      other is PluginChannelPlace &&
      other.serverKey == serverKey &&
      other.channelId == channelId;

  @override
  int get hashCode => Object.hash(serverKey, channelId);

  @override
  String toString() => 'PluginChannelPlace($serverKey, $channelId)';
}

/// A tab: its place, history, text place and plugin page. For the front tab the place
/// and history live in `navigationProvider`, `friendsTabProvider` and
/// `navigationHistoryProvider`; these copies are read only for the others.
@immutable
class VoiceTab {
  const VoiceTab({
    required this.id,
    this.text,
    this.pluginPage,
    this.selection = const Selection(),
    this.history = const HistoryState(entries: [], index: -1),
    this.friendsTab = FriendsTab.online,
  });

  final int id;
  final TextPlace? text;
  final PluginChannelPlace? pluginPage;
  final Selection selection;
  final HistoryState history;
  final FriendsTab friendsTab;

  VoiceTab copyWith({
    TextPlace? text,
    PluginChannelPlace? pluginPage,
    Selection? selection,
    HistoryState? history,
    FriendsTab? friendsTab,
  }) => VoiceTab(
    id: id,
    text: text ?? this.text,
    pluginPage: pluginPage ?? this.pluginPage,
    selection: selection ?? this.selection,
    history: history ?? this.history,
    friendsTab: friendsTab ?? this.friendsTab,
  );

  @override
  String toString() => 'VoiceTab($id, $text)';
}

@immutable
class VoiceTabsState {
  const VoiceTabsState({required this.tabs, required this.front});

  final List<VoiceTab> tabs;

  /// The id of the tab in front.
  final int front;

  int get frontIndex => tabs.indexWhere((t) => t.id == front);

  VoiceTab? byId(int id) => tabs.where((t) => t.id == id).firstOrNull;
}

/// A closed tab, kept for Reopen Closed Tab in this session.
@immutable
class ClosedTab {
  const ClosedTab(this.tab, this.index, this.call);

  final VoiceTab tab;
  final int index;
  final OwnCall? call;
}

/// The text place a selection shows, or null for a voice channel or a
/// place not known yet.
TextPlace? textPlaceOf(Ref ref, Selection selection) {
  if (selection.home) {
    final peer = selection.peer;
    return peer == null ? const FriendsPlace() : ConversationPlace(peer);
  }
  final server = selection.server;
  if (server == null) return null;
  final channelId = selection.channels[server];
  final channel = ref.read(serverProvider(server)).data?.channels[channelId];
  if (channelId == null || channel == null) return null;
  return channel.kind.isTextLike ? TextChannelPlace(server, channelId) : null;
}

/// The plugin channel a selection shows, or null for anything else or a
/// channel not known yet.
PluginChannelPlace? pluginPlaceOf(Ref ref, Selection selection) {
  final server = selection.server;
  if (selection.home || server == null) return null;
  final channelId = selection.channels[server];
  final channel = ref.read(serverProvider(server)).data?.channels[channelId];
  if (channelId == null || channel?.kind != ChannelKind.plugin) return null;
  return PluginChannelPlace(server, channelId);
}

class VoiceTabsNotifier extends Notifier<VoiceTabsState> {
  final _closed = <ClosedTab>[];
  var _nextId = 2;

  @override
  VoiceTabsState build() {
    ref.listen(navigationProvider, (_, next) => _follow(next));
    // A channel's kind is known once its server's data is in.
    ref.listen(currentChannelRefProvider, (_, _) {
      _follow(ref.read(navigationProvider));
    });
    final selection = ref.read(navigationProvider);
    final first = VoiceTab(
      id: 1,
      text: textPlaceOf(ref, selection),
      pluginPage: pluginPlaceOf(ref, selection),
    );
    return VoiceTabsState(tabs: [first], front: 1);
  }

  void _follow(Selection selection) {
    _followText(selection);
    _followPlugin(selection);
  }

  /// The front tab's text place follows a text-like place opened in it; a
  /// voice channel leaves it as it was.
  void _followText(Selection selection) {
    final text = textPlaceOf(ref, selection);
    if (text == null) return;
    final front = state.byId(state.front);
    if (front == null || front.text == text) return;
    _replace(front.copyWith(text: text));
  }

  /// The front tab's plugin page follows a plugin channel opened in it;
  /// anything else leaves it as it was.
  void _followPlugin(Selection selection) {
    final page = pluginPlaceOf(ref, selection);
    if (page == null) return;
    final front = state.byId(state.front);
    if (front == null || front.pluginPage == page) return;
    _replace(front.copyWith(pluginPage: page));
  }

  void _replace(VoiceTab tab) => state = VoiceTabsState(
    tabs: [for (final t in state.tabs) t.id == tab.id ? tab : t],
    front: state.front,
  );

  /// The front tab with its place and history as they are now.
  VoiceTab _snapshot() => state
      .byId(state.front)!
      .copyWith(
        selection: ref.read(navigationProvider),
        history: ref.read(navigationHistoryProvider),
        friendsTab: ref.read(friendsTabProvider),
      );

  /// Puts [tab]'s place and history into the app's navigation. History
  /// last, so the place it restores pushes nothing that stays.
  void _restore(VoiceTab tab) {
    ref.read(navigationProvider.notifier).restore(tab.selection);
    if (ref.read(friendsTabProvider) != tab.friendsTab) {
      ref.read(friendsTabProvider.notifier).select(tab.friendsTab);
    }
    ref.read(navigationHistoryProvider.notifier).restore(tab.history);
  }

  /// Brings [tabs] in with [front] in front, saving the outgoing tab.
  void _show(List<VoiceTab> tabs, VoiceTab front) {
    final outgoing = _snapshot();
    state = VoiceTabsState(
      tabs: [for (final t in tabs) t.id == outgoing.id ? outgoing : t],
      front: front.id,
    );
    _restore(front);
    ref.read(voiceCallsProvider.notifier).setFront(front.id);
  }

  /// A new tab after the last, in front, on the text place of the tab it
  /// came from. Returns its id, or -1 at [maxTabs].
  int add() {
    if (state.tabs.length >= maxTabs) return -1;
    final from = _snapshot();
    final selection = from.selection;
    final place = from.text;
    final (opened, entry) = switch (place) {
      TextChannelPlace(:final serverKey, :final channelId) => (
        Selection(
          server: serverKey,
          channels: {...selection.channels, serverKey: channelId},
          peer: selection.peer,
        ),
        ChannelEntry(serverKey, channelId) as NavEntry,
      ),
      ConversationPlace(:final peer) => (
        Selection(
          server: selection.server,
          channels: selection.channels,
          home: true,
          peer: peer,
        ),
        PeerEntry(peer),
      ),
      FriendsPlace() || null => (
        Selection(
          server: selection.server,
          channels: selection.channels,
          home: true,
        ),
        const FriendsEntry(),
      ),
    };
    final tab = VoiceTab(
      id: _nextId++,
      text: place,
      selection: opened,
      history: HistoryState(entries: [entry], index: 0),
      friendsTab: from.friendsTab == FriendsTab.requests
          ? FriendsTab.online
          : from.friendsTab,
    );
    _show([...state.tabs, tab], tab);
    return tab.id;
  }

  void activate(int id) {
    if (id == state.front) return;
    final tab = state.byId(id);
    if (tab == null) return;
    _show(state.tabs, tab);
  }

  /// Tab [index] by position; 8 is the last. Past the end, nothing.
  void activateIndex(int index) {
    final tabs = state.tabs;
    if (index == 8) return activate(tabs.last.id);
    if (index < 0 || index >= tabs.length) return;
    activate(tabs[index].id);
  }

  void next() => _step(1);

  void previous() => _step(-1);

  void _step(int delta) {
    final tabs = state.tabs;
    if (tabs.length < 2) return;
    final index = (state.frontIndex + delta) % tabs.length;
    activate(tabs[index].id);
  }

  /// Closes [id], leaving its call; refused for the only tab. Closing the
  /// front tab brings its right neighbour, or its left when it was last.
  void close(int id) {
    final tabs = state.tabs;
    final index = tabs.indexWhere((t) => t.id == id);
    if (tabs.length < 2 || index == -1) return;
    if (id == state.front) {
      final next = index + 1 < tabs.length ? tabs[index + 1] : tabs[index - 1];
      activate(next.id);
    }
    final calls = ref.read(voiceCallsProvider.notifier);
    _closed.add(
      ClosedTab(state.byId(id)!, index, ref.read(voiceCallsProvider).byTab[id]),
    );
    if (_closed.length > maxClosedTabs) _closed.removeAt(0);
    state = VoiceTabsState(
      tabs: [
        for (final t in state.tabs)
          if (t.id != id) t,
      ],
      front: state.front,
    );
    calls.removeTab(id);
  }

  /// Whether [reopenClosed] has a tab to bring back and room for it.
  bool get canReopen => _closed.isNotEmpty && state.tabs.length < maxTabs;

  /// Brings back the last closed tab at its old index, in front, with its
  /// place and history, and rejoins its call unless another tab has one on
  /// that server. Returns its id, or -1.
  int reopenClosed() {
    if (_closed.isEmpty || state.tabs.length >= maxTabs) return -1;
    final ClosedTab(:tab, :index, :call) = _closed.removeLast();
    final tabs = [...state.tabs]
      ..insert(index.clamp(0, state.tabs.length), tab);
    _show(tabs, tab);
    final calls = ref.read(voiceCallsProvider.notifier);
    if (call != null &&
        ref.read(voiceCallsProvider).onServer(call.serverKey) == null) {
      unawaited(
        calls
            .join(tab.id, call.serverKey, call.channelId, like: call)
            .then(
              (_) {},
              onError: (Object error) {
                if (error is! RepoException) throw error;
                appLog(
                  'A reopened tab could not rejoin its call: $error',
                  name: 'voice',
                  level: LogLevel.warn,
                );
              },
            ),
      );
    }
    return tab.id;
  }
}

final voiceTabsProvider = NotifierProvider<VoiceTabsNotifier, VoiceTabsState>(
  VoiceTabsNotifier.new,
);

/// Goes to the tab holding the user's call in [channelId], if one does,
/// and opens the call there (spec §3.4). Returns whether it did.
Future<bool> goToCall(WidgetRef ref, String serverKey, int channelId) async {
  final call = ref.read(voiceCallsProvider).inChannel(serverKey, channelId);
  if (call == null) return false;
  ref.read(voiceTabsProvider.notifier).activate(call.tabId);
  ref.read(navigationProvider.notifier).openChannel(serverKey, channelId);
  return true;
}
