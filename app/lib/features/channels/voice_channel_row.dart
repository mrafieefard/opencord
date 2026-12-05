import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/features/members/member_avatar.dart';
import 'package:opencord/core/model/channel.dart';
import 'package:opencord/core/model/misc.dart';
import 'package:opencord/core/model/permissions.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/settings/local_prefs.dart';
import 'package:opencord/features/channels/channel_row.dart';
import 'package:opencord/features/members/member_actions.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/features/tabs/voice_tabs.dart';
import 'package:opencord/features/soundboard/soundboard_ring.dart';
import 'package:opencord/features/voice/voice_controls.dart';
import 'package:opencord/features/voice/voice_focus.dart';
import 'package:opencord/features/voice/voice_layout.dart';
import 'package:opencord/features/settings/server_settings.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_motion.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/badges.dart';
import 'package:opencord/ui/widgets/hoverable.dart';
import 'package:opencord/ui/widgets/oc_menu.dart';
import 'package:opencord/ui/widgets/toast.dart';
import 'package:opencord/ui/widgets/ellipsis_text.dart';

/// Someone in voice being dragged to another voice channel: who, from
/// where, and the channels they may be moved to.
typedef VoiceMemberDrag = ({int userId, int from, Set<int> targets});

/// A voice channel (§4.2): one line, then who is in it. Moderators drag
/// people in it onto another voice channel to move them there, as in
/// Discord.
class VoiceChannelRow extends ConsumerWidget {
  const VoiceChannelRow({
    super.key,
    required this.serverKey,
    required this.channel,
    this.reorderIndex,
  });

  final String serverKey;
  final Channel channel;

  /// Its place among the channels that reorder by dragging, for people
  /// who may reorder them. Only its own line drags, not who is in it.
  final int? reorderIndex;

  void _move(BuildContext context, WidgetRef ref, VoiceMemberDrag drag) {
    final member = ref
        .read(serverProvider(serverKey))
        .data
        ?.members[drag.userId];
    if (member == null) return;
    MemberActions(
      context: context,
      ref: ref,
      serverKey: serverKey,
    ).moveTo(member, channel.id);
  }

  Future<void> _join(BuildContext context, WidgetRef ref) async {
    // A call another tab holds: go there instead of joining.
    if (await goToCall(ref, serverKey, channel.id)) return;
    if (!context.mounted) return;
    ref.read(navigationProvider.notifier).openChannel(serverKey, channel.id);
    await joinVoice(context, ref, serverKey, channel.id);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final participants = ref.watch(
      voiceProvider(
        serverKey,
      ).select((voice) => voice[channel.id] ?? const <VoiceParticipant>[]),
    );
    final selected = ref.watch(currentChannelProvider) == channel.id;
    // Its chat's unread messages (Phase 2 §12), as a text channel shows.
    final read = ref.watch(
      activityProvider(serverKey).select((a) => a.of(channel.id).read),
    );
    final muted = ref.watch(
      notificationPrefsProvider.select((p) => p.muted(serverKey, channel.id)),
    );
    final strong = selected || (read.unread > 0 && !muted);
    // Phase 1 servers have no voice: the channel shows, but only opens a
    // note that it is coming (Phase 1 §9.3).
    final voice = ref.read(repositoryProvider).capabilities.voice;
    return DragTarget<VoiceMemberDrag>(
      onWillAcceptWithDetails: (details) =>
          details.data.targets.contains(channel.id),
      onAcceptWithDetails: (details) => _move(context, ref, details.data),
      builder: (context, dropping, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(
            context,
            ref,
            participants: participants.length,
            selected: selected,
            strong: strong,
            read: read,
            muted: muted,
            voice: voice,
            dropping: dropping.isNotEmpty,
          ),
          for (final participant in participants)
            _Participant(
              serverKey: serverKey,
              channelId: channel.id,
              participant: participant,
            ),
        ],
      ),
    );
  }

  Widget _header(
    BuildContext context,
    WidgetRef ref, {
    required int participants,
    required bool selected,
    required bool strong,
    required ReadState read,
    required bool muted,
    required bool voice,
    required bool dropping,
  }) {
    final colors = context.oc;
    final header = Hoverable(
      onTap: voice
          ? () => _join(context, ref)
          : () => ref
                .read(navigationProvider.notifier)
                .openChannel(serverKey, channel.id),
      onSecondaryTap: (position) => _showMenu(context, ref, position),
      semanticLabel: voice
          ? '${channel.name}, voice, $participants connected'
                '${read.unread > 0 ? ', ${read.unread} unread' : ''}'
          : '${channel.name}, voice, coming soon',
      selected: selected,
      cursor: SystemMouseCursors.basic,
      builder: (context, state) => AnimatedContainer(
        duration: OcMotion.of(context).hover,
        height: 36,
        margin: const EdgeInsets.fromLTRB(8, 0, 8, 2),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: selected || dropping
              ? colors.selected
              : state.active
              ? colors.hover
              : null,
          borderRadius: BorderRadius.circular(10),
          border: dropping ? Border.all(color: colors.text) : null,
        ),
        child: Row(
          children: [
            Icon(
              OcIcons.volumeUp,
              size: 18,
              color: selected ? colors.text : colors.textSecondary,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: EllipsisText(
                channel.name,
                style: OcText.body.copyWith(
                  fontWeight: strong ? FontWeight.w600 : FontWeight.w500,
                  color: strong ? colors.text : colors.textSecondary,
                ),
              ),
            ),
            if (read.mentions > 0) ...[
              const MentionBadge(),
              const SizedBox(width: 4),
            ],
            if (read.unread > 0) ...[
              UnreadBadge(count: read.unread, muted: muted),
              const SizedBox(width: 4),
            ],
            if (!voice)
              Text(
                'Soon',
                style: OcText.small.copyWith(color: colors.textMuted),
              )
            else if (participants > 0)
              Text(
                '$participants',
                style: OcText.meta.copyWith(
                  fontSize: 12.5,
                  color: colors.textMuted,
                ),
              ),
          ],
        ),
      ),
    );
    return switch (reorderIndex) {
      final index? => ReorderableDragStartListener(index: index, child: header),
      null => header,
    };
  }

  Future<void> _showMenu(BuildContext context, WidgetRef ref, Offset position) {
    final manage =
        ref
            .read(serverProvider(serverKey))
            .data
            ?.can(Permissions.manageChannels) ??
        false;
    return showOcMenu(
      context: context,
      position: position,
      entries: [
        if (ref.read(repositoryProvider).capabilities.voice)
          OcMenuItem(
            label: 'Join',
            icon: OcIcons.volumeUp,
            onSelected: () => _join(context, ref),
          ),
        OcMenuItem(
          label: 'Open in view',
          icon: OcIcons.openInFull,
          onSelected: () => ref
              .read(navigationProvider.notifier)
              .openChannel(serverKey, channel.id),
        ),
        OcMenuItem(
          label: 'Copy link',
          icon: OcIcons.link,
          onSelected: () {
            Clipboard.setData(
              ClipboardData(text: channelLink(serverKey, channel.id)),
            );
            showOcToast(context, 'Link copied');
          },
        ),
        if (manage) ...[
          const OcMenuDivider(),
          OcMenuItem(
            label: 'Edit channel',
            icon: OcIcons.edit,
            onSelected: () => showServerSettings(
              context,
              ref,
              serverKey: serverKey,
              page: 'channels',
              channel: channel.id,
            ),
          ),
          OcMenuItem(
            label: 'Delete channel',
            icon: OcIcons.delete,
            onSelected: () =>
                confirmDeleteChannel(context, ref, serverKey, channel),
          ),
        ],
      ],
    );
  }
}

class _Participant extends ConsumerWidget {
  const _Participant({
    required this.serverKey,
    required this.channelId,
    required this.participant,
  });

  final String serverKey;
  final int channelId;
  final VoiceParticipant participant;

  /// Clicking LIVE joins the channel if needed and watches the stream
  /// (§9.5).
  Future<void> _watch(BuildContext context, WidgetRef ref) async {
    if (!await goToCall(ref, serverKey, channelId)) {
      if (!context.mounted) return;
      ref.read(navigationProvider.notifier).openChannel(serverKey, channelId);
      await joinVoice(context, ref, serverKey, channelId);
    }
    if (!context.mounted) return;
    final stream = ref
        .read(streamsProvider(serverKey))
        .values
        .where(
          (stream) =>
              stream.userId == participant.userId &&
              stream.channelId == channelId,
        )
        .firstOrNull;
    final self = ref.read(serverProvider(serverKey)).data?.self.id;
    if (stream == null || participant.userId == self) return;
    await watchStream(
      context,
      ref,
      stream.key,
      opened: () => ref
          .read(
            voiceFocusProvider((
              server: serverKey,
              channel: channelId,
            )).notifier,
          )
          .focus(personTile(participant.userId, screen: true)),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.oc;
    final member = ref.watch(
      serverProvider(
        serverKey,
      ).select((s) => s.data?.members[participant.userId]),
    );
    final author = ref.watch(
      serverProvider(
        serverKey,
      ).select((s) => s.data?.authorOf(participant.userId)),
    );
    final speaking = ref.watch(
      speakingProvider(serverKey).select((s) => s.contains(participant.userId)),
    );
    final sound = playingSound(ref, serverKey, participant.userId);
    final mutedHere = ref.watch(
      userAudioProvider((
        server: serverKey,
        user: participant.userId,
      )).select((audio) => audio.muted),
    );
    final name = author?.name ?? 'Someone';
    final state = [
      if (mutedHere) 'muted by you',
      if (participant.muted) 'muted',
      if (participant.serverMuted) 'server muted',
      if (participant.deafened) 'deafened',
      if (participant.serverDeafened) 'server deafened',
      if (participant.camera) 'camera on',
      if (participant.screensharing) 'sharing their screen',
      if (speaking) 'speaking',
      if (sound != null) 'playing ${sound.name}',
    ];
    final actions = MemberActions(
      context: context,
      ref: ref,
      serverKey: serverKey,
    );
    // Click for the profile, right-click for the member menu with the voice
    // controls (desktop UI plan §17.3), like the member list.
    final row = Hoverable(
      onTap: member == null ? null : () => actions.profile(member),
      onSecondaryTap: member == null
          ? null
          : (position) => actions.showMenu(member, position),
      semanticLabel: state.isEmpty ? name : '$name, ${state.join(', ')}',
      cursor: SystemMouseCursors.basic,
      builder: (context, hover) => Container(
        height: 30,
        margin: const EdgeInsets.fromLTRB(42, 0, 16, 0),
        decoration: BoxDecoration(
          color: hover.active ? colors.hover : null,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          children: [
            SoundboardRing(
              playing: sound != null,
              child: MemberAvatar(
                serverKey: serverKey,
                userId: participant.userId,
                name: name,
                size: 22,
                speaking: speaking,
              ),
            ),
            const SizedBox(width: 8),
            Flexible(
              child: EllipsisText(
                name,
                style: OcText.small.copyWith(
                  fontSize: 13,
                  color: speaking ? colors.text : colors.textSecondary,
                ),
              ),
            ),
            if (sound?.emoji case final emoji?)
              Padding(
                padding: const EdgeInsets.only(left: 4),
                child: ExcludeSemantics(
                  child: Text(emoji, style: const TextStyle(fontSize: 13)),
                ),
              ),
            const Spacer(),
            for (final icon in [
              if (mutedHere) OcIcons.volumeOff,
              if (participant.muted || participant.serverMuted) OcIcons.micOff,
              if (participant.deafened || participant.serverDeafened)
                OcIcons.headsetOff,
              if (participant.camera) OcIcons.videocam,
            ])
              Padding(
                padding: const EdgeInsets.only(left: 4),
                child: Icon(icon, size: 16, color: colors.textMuted),
              ),
            if (participant.screensharing) ...[
              const SizedBox(width: 4),
              Hoverable(
                onTap: () => _watch(context, ref),
                semanticLabel: 'Watch $name',
                focusRadius: BorderRadius.circular(5),
                builder: (context, state) =>
                    LivePill(paused: participant.screenPaused),
              ),
            ],
          ],
        ),
      ),
    );
    final targets = member == null
        ? const <Channel>[]
        : actions.moveTargets(member, channelId);
    if (targets.isEmpty) return row;
    return Draggable<VoiceMemberDrag>(
      data: (
        userId: participant.userId,
        from: channelId,
        targets: {for (final channel in targets) channel.id},
      ),
      dragAnchorStrategy: pointerDragAnchorStrategy,
      feedback: _DragFeedback(
        serverKey: serverKey,
        userId: participant.userId,
        name: name,
      ),
      childWhenDragging: Opacity(opacity: 0.4, child: row),
      child: row,
    );
  }
}

/// Who is being dragged, under the pointer.
class _DragFeedback extends StatelessWidget {
  const _DragFeedback({
    required this.serverKey,
    required this.userId,
    required this.name,
  });

  final String serverKey;
  final int userId;
  final String name;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    return Transform.translate(
      offset: const Offset(OcSpace.s12, OcSpace.s4),
      child: Material(
        color: colors.elevated,
        borderRadius: BorderRadius.circular(OcRadius.row),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: OcSpace.s8,
            vertical: OcSpace.s4,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              MemberAvatar(
                serverKey: serverKey,
                userId: userId,
                name: name,
                size: OcSize.voiceAvatar,
              ),
              const SizedBox(width: OcSpace.s8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 200),
                child: EllipsisText(
                  name,
                  style: OcText.small.copyWith(color: colors.text),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
