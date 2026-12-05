import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/model/voice.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/settings/key_value_store.dart';
import 'package:opencord/core/settings/local_prefs.dart';

/// The voice sounds, in the groups User settings → Sounds switches.
enum CueGroup {
  joinLeave('Joining and leaving', {VoiceCue.join, VoiceCue.leave}),
  othersJoinLeave('Others joining and leaving', {
    VoiceCue.userJoin,
    VoiceCue.userLeave,
  }),
  mute('Mute and unmute', {VoiceCue.mute, VoiceCue.unmute}),
  deafen('Deafen and undeafen', {VoiceCue.deafen, VoiceCue.undeafen}),
  stream('Streams starting and ending', {
    VoiceCue.streamStart,
    VoiceCue.streamStop,
  });

  const CueGroup(this.label, this.cues);

  final String label;
  final Set<VoiceCue> cues;
}

const cuePrefsKey = 'ui.voiceCues';

/// The voice sound groups turned off; every one is on at first, as on
/// Discord.
class CuePrefsNotifier extends Notifier<Set<CueGroup>> {
  @override
  Set<CueGroup> build() {
    final json = readJson(ref.watch(keyValueStoreProvider), cuePrefsKey);
    return json is List
        ? {
            for (final name in json.whereType<String>())
              ...CueGroup.values.where((group) => group.name == name),
          }
        : const {};
  }

  void set(CueGroup group, {required bool on}) {
    state = on ? ({...state}..remove(group)) : {...state, group};
    ref
        .read(keyValueStoreProvider)
        .write(
          cuePrefsKey,
          jsonEncode([for (final group in state) group.name]..sort()),
        );
  }
}

final cuePrefsProvider = NotifierProvider<CuePrefsNotifier, Set<CueGroup>>(
  CuePrefsNotifier.new,
);

/// What the voice sounds follow: where this device is in voice, and who
/// else is there and live.
@immutable
class CueScene {
  const CueScene({
    this.serverKey,
    this.channelId,
    this.muted = false,
    this.deafened = false,
    this.others = const {},
    this.live = const {},
    this.calls,
  });

  final String? serverKey;
  final int? channelId;
  final bool muted;
  final bool deafened;

  /// Everyone else in the channel.
  final Set<int> others;

  /// Who in the channel is live, this device included.
  final Set<int> live;

  /// Every call of the user's, as `'$server|$channel'` (voice tabs); null
  /// means only the one this scene is in.
  final Set<String>? calls;

  Set<String> get allCalls =>
      calls ?? {if (channelId != null) '$serverKey|$channelId'};

  @override
  bool operator ==(Object other) =>
      other is CueScene &&
      other.serverKey == serverKey &&
      other.channelId == channelId &&
      other.muted == muted &&
      other.deafened == deafened &&
      setEquals(other.others, others) &&
      setEquals(other.live, live) &&
      setEquals(other.allCalls, allCalls);

  @override
  int get hashCode => Object.hash(
    serverKey,
    channelId,
    muted,
    deafened,
    Object.hashAllUnordered(others),
    Object.hashAllUnordered(live),
    Object.hashAllUnordered(allCalls),
  );
}

final cueSceneProvider = Provider<CueScene>((ref) {
  final session = ref.watch(voiceSessionProvider);
  final server = session.serverKey;
  final channel = session.channelId;
  final calls = ref.watch(
    voiceCallsProvider.select(
      (state) => {
        for (final call in state.byTab.values)
          '${call.serverKey}|${call.channelId}',
      },
    ),
  );
  if (server == null || channel == null) return CueScene(calls: calls);
  final self = ref.watch(
    serverProvider(server).select((state) => state.data?.self.id),
  );
  final participants = ref.watch(
    voiceProvider(server).select((voice) => voice[channel] ?? const []),
  );
  return CueScene(
    serverKey: server,
    channelId: channel,
    calls: calls,
    muted: session.muted,
    deafened: session.deafened,
    others: {
      for (final participant in participants)
        if (participant.userId != self) participant.userId,
    },
    live: {
      for (final participant in participants)
        if (participant.screensharing) participant.userId,
    },
  );
});

/// The sounds that going from [before] to [after] makes, in order. A new
/// call is a join, a call gone a leave; the live call moving to another
/// call the user is in makes none here ([focusCue] picks one).
List<VoiceCue> cuesBetween(CueScene before, CueScene after) {
  if (after.allCalls.difference(before.allCalls).isNotEmpty) {
    return const [VoiceCue.join];
  }
  if (before.allCalls.difference(after.allCalls).isNotEmpty) {
    return const [VoiceCue.leave];
  }
  if (after.channelId == null ||
      before.channelId != after.channelId ||
      before.serverKey != after.serverKey) {
    return const [];
  }
  final cues = <VoiceCue>[
    if (after.deafened != before.deafened)
      after.deafened ? VoiceCue.deafen : VoiceCue.undeafen
    else if (after.muted != before.muted)
      after.muted ? VoiceCue.mute : VoiceCue.unmute,
  ];
  // Deafened, others' comings and goings are still heard.
  if (after.others.difference(before.others).isNotEmpty) {
    cues.add(VoiceCue.userJoin);
  }
  if (before.others.difference(after.others).isNotEmpty) {
    cues.add(VoiceCue.userLeave);
  }
  if (after.live.difference(before.live).isNotEmpty) {
    cues.add(VoiceCue.streamStart);
  }
  if (before.live.difference(after.live).isNotEmpty) {
    cues.add(VoiceCue.streamStop);
  }
  return cues;
}

/// What reaches the user's ears across their calls (voice tabs spec
/// §3.7): the calls heard, as `'$server|$channel'`, and the call the
/// microphone reaches unmuted, or `''`.
@immutable
class EarScene {
  const EarScene({this.heard = const {}, this.talkTo = ''});

  final Set<String> heard;
  final String talkTo;

  @override
  bool operator ==(Object other) =>
      other is EarScene &&
      setEquals(other.heard, heard) &&
      other.talkTo == talkTo;

  @override
  int get hashCode => Object.hash(Object.hashAllUnordered(heard), talkTo);

  @override
  String toString() => 'EarScene(heard: $heard, talkTo: $talkTo)';
}

EarScene earOf(VoiceCallsState s) {
  final live = s.live;
  return EarScene(
    heard: {
      for (final call in s.byTab.values)
        if (s.hears(call)) '${call.serverKey}|${call.channelId}',
    },
    talkTo: live == null || live.muted || live.deafened
        ? ''
        : '${live.serverKey}|${live.channelId}',
  );
}

/// The one sound a change with none of its own makes (a tab switch, Hear,
/// going to a call's tab), from what reaches the user before and after.
VoiceCue? focusCue(EarScene before, EarScene after) {
  if (after.heard.difference(before.heard).isNotEmpty) {
    return VoiceCue.undeafen;
  }
  if (before.heard.difference(after.heard).isNotEmpty) {
    return VoiceCue.deafen;
  }
  if (after.talkTo != before.talkTo) {
    return after.talkTo.isNotEmpty ? VoiceCue.unmute : VoiceCue.mute;
  }
  return null;
}

/// The user's own sounds: a change making one of these plays only it.
const _ownCues = {
  VoiceCue.join,
  VoiceCue.leave,
  VoiceCue.mute,
  VoiceCue.unmute,
  VoiceCue.deafen,
  VoiceCue.undeafen,
};

/// The scene and the ears together, so one change is judged once.
final _cueStateProvider = Provider<(CueScene, EarScene)>(
  (ref) => (ref.watch(cueSceneProvider), earOf(ref.watch(voiceCallsProvider))),
);

/// Plays the voice sounds as the scene changes, leaving out the groups
/// turned off. Kept alive by the shell.
final voiceCuesProvider = Provider<void>((ref) {
  ref.listen(_cueStateProvider, (before, after) {
    if (before == null) return;
    final cues = cuesBetween(before.$1, after.$1);
    final own = cues.any(_ownCues.contains);
    final focus = own ? null : focusCue(before.$2, after.$2);
    final off = ref.read(cuePrefsProvider);
    final repository = ref.read(repositoryProvider);
    for (final cue in [...cues, ?focus]) {
      if (off.any((group) => group.cues.contains(cue))) continue;
      repository.playCue(cue);
    }
  });
});
