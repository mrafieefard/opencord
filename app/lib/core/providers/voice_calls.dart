import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/model/voice.dart';
import 'package:opencord/core/repository/repository.dart';

/// One of the user's own voice calls, held by a tab (voice tabs spec §3.3).
@immutable
class OwnCall {
  const OwnCall({
    required this.tabId,
    required this.serverKey,
    required this.channelId,
    this.muted = false,
    this.deafened = false,
    this.mutedBeforeDeafen = false,
    this.hear = false,
    this.camera = false,
    this.screensharing = false,
    this.reconnecting = false,
  });

  final int tabId;
  final String serverKey;
  final int channelId;

  /// The user's own mute and deafen for this call, sent while it is live.
  final bool muted;
  final bool deafened;

  /// Restored when undeafening.
  final bool mutedBeforeDeafen;

  /// Heard while another call is live (the tab menu's Hear in background).
  final bool hear;

  /// What the user turned on in this call; the core pauses them while the
  /// call isn't live.
  final bool camera;
  final bool screensharing;

  /// The connection dropped and is coming back.
  final bool reconnecting;

  OwnCall copyWith({
    int? tabId,
    int? channelId,
    bool? muted,
    bool? deafened,
    bool? mutedBeforeDeafen,
    bool? hear,
    bool? camera,
    bool? screensharing,
    bool? reconnecting,
  }) => OwnCall(
    tabId: tabId ?? this.tabId,
    serverKey: serverKey,
    channelId: channelId ?? this.channelId,
    muted: muted ?? this.muted,
    deafened: deafened ?? this.deafened,
    mutedBeforeDeafen: mutedBeforeDeafen ?? this.mutedBeforeDeafen,
    hear: hear ?? this.hear,
    camera: camera ?? this.camera,
    screensharing: screensharing ?? this.screensharing,
    reconnecting: reconnecting ?? this.reconnecting,
  );

  @override
  bool operator ==(Object other) =>
      other is OwnCall &&
      other.tabId == tabId &&
      other.serverKey == serverKey &&
      other.channelId == channelId &&
      other.muted == muted &&
      other.deafened == deafened &&
      other.mutedBeforeDeafen == mutedBeforeDeafen &&
      other.hear == hear &&
      other.camera == camera &&
      other.screensharing == screensharing &&
      other.reconnecting == reconnecting;

  @override
  int get hashCode => Object.hash(
    tabId,
    serverKey,
    channelId,
    muted,
    deafened,
    mutedBeforeDeafen,
    hear,
    camera,
    screensharing,
    reconnecting,
  );

  @override
  String toString() =>
      'OwnCall(tab $tabId, $serverKey/$channelId, muted: $muted, '
      'deafened: $deafened, hear: $hear)';
}

/// Every call of the user's, by the tab holding it, and which is live
/// (spec §3.4, §3.5).
@immutable
class VoiceCallsState {
  const VoiceCallsState({
    this.byTab = const {},
    this.frontTab = 1,
    this.liveOrder = const [],
    this.muted = false,
    this.deafened = false,
    this.mutedBeforeDeafen = false,
    this.heldLive,
  });

  final Map<int, OwnCall> byTab;
  final int frontTab;

  /// Tabs whose call was live, the most recent first.
  final List<int> liveOrder;

  /// While an update restart's calls come back, the tab whose call was
  /// live before: until its call is back, no other call is live unless it
  /// is the front tab's. A call back first would otherwise be live and
  /// take the microphone, in a call that heard the user muted.
  final int? heldLive;

  /// Mute and deafen outside voice: what the next new call starts with.
  final bool muted;
  final bool deafened;
  final bool mutedBeforeDeafen;

  /// The call that hears and gets the microphone: the front tab's, else
  /// the one live most recently that still exists.
  OwnCall? get live {
    if (byTab[frontTab] case final call?) return call;
    if (heldLive case final tab?) return byTab[tab];
    for (final tab in liveOrder) {
      if (byTab[tab] case final call?) return call;
    }
    return null;
  }

  /// Whether [call] reaches the user's ears. Deafening the live call (or,
  /// with none, outside voice) silences every call.
  bool hears(OwnCall call) {
    final live = this.live;
    if (live != null && live.tabId == call.tabId) return !live.deafened;
    return call.hear && !(live?.deafened ?? deafened);
  }

  OwnCall? onServer(String key) =>
      byTab.values.where((c) => c.serverKey == key).firstOrNull;

  OwnCall? inChannel(String key, int channelId) => byTab.values
      .where((c) => c.serverKey == key && c.channelId == channelId)
      .firstOrNull;

  VoiceCallsState copyWith({
    Map<int, OwnCall>? byTab,
    int? frontTab,
    List<int>? liveOrder,
    bool? muted,
    bool? deafened,
    bool? mutedBeforeDeafen,
    int? Function()? heldLive,
  }) => VoiceCallsState(
    byTab: byTab ?? this.byTab,
    frontTab: frontTab ?? this.frontTab,
    liveOrder: liveOrder ?? this.liveOrder,
    muted: muted ?? this.muted,
    deafened: deafened ?? this.deafened,
    mutedBeforeDeafen: mutedBeforeDeafen ?? this.mutedBeforeDeafen,
    heldLive: heldLive == null ? this.heldLive : heldLive(),
  );

  @override
  bool operator ==(Object other) =>
      other is VoiceCallsState &&
      mapEquals(other.byTab, byTab) &&
      other.frontTab == frontTab &&
      listEquals(other.liveOrder, liveOrder) &&
      other.muted == muted &&
      other.deafened == deafened &&
      other.mutedBeforeDeafen == mutedBeforeDeafen &&
      other.heldLive == heldLive;

  @override
  int get hashCode => Object.hash(
    Object.hashAllUnordered(byTab.values),
    frontTab,
    Object.hashAll(liveOrder),
    muted,
    deafened,
    mutedBeforeDeafen,
    heldLive,
  );
}

/// What the core is told: each call's self flags, which are heard, and
/// which gets the microphone (spec §3.5's table).
VoiceFocus focusOf(VoiceCallsState s) {
  final live = s.live;
  final calls = s.byTab.values.toList()
    ..sort((a, b) => a.tabId.compareTo(b.tabId));
  return VoiceFocus(
    micServer: live?.serverKey,
    calls: [
      for (final call in calls)
        if (call.tabId == live?.tabId)
          VoiceFocusCall(
            serverKey: call.serverKey,
            selfMute: call.muted,
            selfDeaf: call.deafened,
            audible: s.hears(call),
          )
        else
          VoiceFocusCall(
            serverKey: call.serverKey,
            selfMute: true,
            selfDeaf: !s.hears(call),
            audible: s.hears(call),
          ),
    ],
  );
}

class VoiceCallsNotifier extends Notifier<VoiceCallsState> {
  /// Servers with a join in flight, so its own voice update isn't taken
  /// for a call made elsewhere.
  final _joining = <String>{};

  /// How often each tab was closed, so a join that ends after its tab
  /// closed knows it (a reopened tab keeps its id).
  final _closes = <int, int>{};

  @override
  VoiceCallsState build() => const VoiceCallsState();

  OpencordRepository get _repository => ref.read(repositoryProvider);

  /// Sets the state with the live call (the front tab's, or a held one)
  /// at the head of `liveOrder`.
  void _set(VoiceCallsState next) {
    final front = next.frontTab;
    final live = next.live?.tabId;
    bool rest(int tab) => tab != front && tab != live;
    final order = [
      if (next.byTab.containsKey(front)) front,
      if (live != null && live != front) live,
      for (final tab in next.liveOrder)
        if (rest(tab) && next.byTab.containsKey(tab)) tab,
      // A call that was never live waits behind the ones that were.
      for (final tab in next.byTab.keys)
        if (rest(tab) && !next.liveOrder.contains(tab)) tab,
    ];
    state = next.copyWith(liveOrder: order);
  }

  /// While an update restart's calls come back: only [tabId]'s call may
  /// be live, unless the front tab has one ([VoiceCallsState.heldLive]).
  void holdLive(int tabId) => _set(state.copyWith(heldLive: () => tabId));

  /// The held call is back, or won't be: the usual rule again.
  void releaseLive() {
    if (state.heldLive == null) return;
    _set(state.copyWith(heldLive: () => null));
  }

  Map<int, OwnCall> _with(int tabId, OwnCall? call) => {
    for (final MapEntry(:key, :value) in state.byTab.entries)
      if (key != tabId) key: value,
    tabId: ?call,
  };

  /// The last call gone, outside voice keeps the flags it had, as a single
  /// call's did before tabs.
  VoiceCallsState _leftLast(VoiceCallsState next, OwnCall? live) {
    if (next.byTab.isNotEmpty || live == null) return next;
    return next.copyWith(
      muted: live.muted,
      deafened: live.deafened,
      mutedBeforeDeafen: live.mutedBeforeDeafen,
    );
  }

  /// Joins [channelId] from [tabId] (spec §3.4). Returns whether a call
  /// moved here from another tab. A new call starts with outside voice's
  /// flags, or with the flags and Hear of [like] (a reopened tab's call).
  Future<bool> join(
    int tabId,
    String serverKey,
    int channelId, {
    OwnCall? like,
  }) async {
    if (state.inChannel(serverKey, channelId) != null) return false;
    final here = state.byTab[tabId];
    if (here != null && here.serverKey != serverKey) await leave(tabId);
    final existing = state.onServer(serverKey);
    final muted = existing?.muted ?? like?.muted ?? state.muted;
    final deafened = existing?.deafened ?? like?.deafened ?? state.deafened;
    final closes = _closes[tabId] ?? 0;
    _joining.add(serverKey);
    try {
      await _repository.joinCall(
        serverKey,
        channelId,
        muted: muted,
        deafened: deafened,
      );
    } finally {
      _joining.remove(serverKey);
    }
    if ((_closes[tabId] ?? 0) != closes) {
      // Its tab closed while it joined: the call goes with the tab.
      unawaited(
        _repository.leaveCall(serverKey).catchError((Object error) {
          if (error is! RepoException) throw error;
        }),
      );
      return false;
    }
    // Read again: the state may have moved on while joining.
    final from = state.onServer(serverKey);
    final call =
        from?.copyWith(tabId: tabId, channelId: channelId) ??
        OwnCall(
          tabId: tabId,
          serverKey: serverKey,
          channelId: channelId,
          muted: muted,
          deafened: deafened,
          mutedBeforeDeafen:
              like?.mutedBeforeDeafen ??
              (deafened ? state.mutedBeforeDeafen : false),
          hear: like?.hear ?? false,
        );
    final byTab = {
      for (final MapEntry(:key, :value) in state.byTab.entries)
        if (value.serverKey != serverKey && key != tabId) key: value,
      tabId: call,
    };
    _set(state.copyWith(byTab: byTab));
    return from != null && from.tabId != tabId;
  }

  /// Leaves the call [tabId] holds, if any. The core forgets a call before
  /// it tells the server, so the call is gone here too even when telling
  /// fails (an unreachable server); the error still comes back.
  Future<void> leave(int tabId) async {
    final call = state.byTab[tabId];
    if (call == null) return;
    try {
      await _repository.leaveCall(call.serverKey);
    } finally {
      _drop(call.serverKey);
    }
  }

  /// Leaves every call; as [leave], they are gone here even when telling
  /// a server fails.
  Future<void> leaveAll() async {
    final live = state.live;
    try {
      await _repository.leaveVoice();
    } finally {
      _set(_leftLast(state.copyWith(byTab: const {}), live));
    }
  }

  /// Forgets the call on [serverKey], which is gone.
  void _drop(String serverKey) {
    final call = state.onServer(serverKey);
    if (call == null) return;
    final live = state.live;
    _set(_leftLast(state.copyWith(byTab: _with(call.tabId, null)), live));
  }

  void setFront(int tabId) {
    if (state.frontTab == tabId) return;
    _set(state.copyWith(frontTab: tabId));
  }

  /// The tab is closed: its call is left, and a join still on its way
  /// for it is left when it ends.
  void removeTab(int tabId) {
    _closes[tabId] = (_closes[tabId] ?? 0) + 1;
    if (state.heldLive == tabId) releaseLive();
    final call = state.byTab[tabId];
    if (call == null) return;
    unawaited(_repository.leaveCall(call.serverKey));
    _drop(call.serverKey);
  }

  /// Acts on the live call; with none, on outside voice. Unmuting while
  /// deafened also undeafens.
  Future<void> toggleMute() async {
    final live = state.live;
    if (live == null) {
      _set(
        state.deafened
            ? state.copyWith(muted: false, deafened: false)
            : state.copyWith(muted: !state.muted),
      );
      return _pushOutside();
    }
    _setCall(
      live.deafened
          ? live.copyWith(muted: false, deafened: false)
          : live.copyWith(muted: !live.muted),
    );
  }

  /// Acts on the live call; with none, on outside voice. Deafening
  /// remembers the mute, undeafening restores it.
  Future<void> toggleDeafen() async {
    final live = state.live;
    if (live == null) {
      _set(
        state.deafened
            ? state.copyWith(deafened: false, muted: state.mutedBeforeDeafen)
            : state.copyWith(
                deafened: true,
                mutedBeforeDeafen: state.muted,
                muted: true,
              ),
      );
      return _pushOutside();
    }
    _setCall(
      live.deafened
          ? live.copyWith(deafened: false, muted: live.mutedBeforeDeafen)
          : live.copyWith(
              deafened: true,
              mutedBeforeDeafen: live.muted,
              muted: true,
            ),
    );
  }

  /// Mute and deafen as an update restart left them, before rejoining.
  /// [muted] is the user's own mute, under a deafen when [deafened].
  Future<void> restoreSelf({
    required bool muted,
    required bool deafened,
  }) async {
    _set(
      deafened
          ? state.copyWith(
              deafened: true,
              muted: true,
              mutedBeforeDeafen: muted,
            )
          : state.copyWith(deafened: false, muted: muted),
    );
    await _pushOutside();
  }

  /// Outside voice's flags go to the core, which keeps them for a join.
  Future<void> _pushOutside() =>
      _repository.setVoiceSelf(muted: state.muted, deafened: state.deafened);

  void setHear(int tabId, bool on) {
    final call = state.byTab[tabId];
    if (call == null || call.hear == on) return;
    _setCall(call.copyWith(hear: on));
  }

  void _setCall(OwnCall call) {
    if (state.byTab[call.tabId] == call) return;
    _set(state.copyWith(byTab: _with(call.tabId, call)));
  }

  /// The server moved this device's call on [OwnVoiceChanged.serverKey],
  /// or it is no longer in voice there.
  void apply(OwnVoiceChanged event) {
    final call = state.onServer(event.serverKey);
    final channelId = event.channelId;
    if (channelId == null) {
      _drop(event.serverKey);
      return;
    }
    if (call != null) {
      if (call.channelId != channelId) {
        _setCall(call.copyWith(channelId: channelId));
      }
      return;
    }
    // A call this app didn't make (a rejoin by the core): the front tab
    // takes it if it has none.
    if (_joining.contains(event.serverKey)) return;
    if (state.byTab.containsKey(state.frontTab)) return;
    _set(
      state.copyWith(
        byTab: _with(
          state.frontTab,
          OwnCall(
            tabId: state.frontTab,
            serverKey: event.serverKey,
            channelId: channelId,
            muted: state.muted,
            deafened: state.deafened,
            mutedBeforeDeafen: state.mutedBeforeDeafen,
          ),
        ),
      ),
    );
  }

  void connectionChanged(String serverKey, bool reconnecting) {
    final call = state.onServer(serverKey);
    if (call == null) return;
    _setCall(call.copyWith(reconnecting: reconnecting));
  }

  void cameraChanged(String serverKey, {required bool on}) {
    final call = state.onServer(serverKey);
    if (call == null) return;
    _setCall(call.copyWith(camera: on));
  }

  void screenShareChanged(String serverKey, {required bool on}) {
    final call = state.onServer(serverKey);
    if (call == null) return;
    _setCall(call.copyWith(screensharing: on));
  }

  /// Sets what the user turned on in the live call.
  void setLiveVideo({bool? camera, bool? screensharing}) {
    final live = state.live;
    if (live == null) return;
    _setCall(live.copyWith(camera: camera, screensharing: screensharing));
  }
}

final voiceCallsProvider =
    NotifierProvider<VoiceCallsNotifier, VoiceCallsState>(
      VoiceCallsNotifier.new,
    );
