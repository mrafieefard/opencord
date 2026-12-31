import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/features/channels/notify_menu.dart';
import 'package:opencord/features/members/member_avatar.dart';
import 'package:opencord/core/model/channel.dart';
import 'package:opencord/core/model/misc.dart';
import 'package:opencord/core/model/permissions.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/settings/local_prefs.dart';
import 'package:opencord/core/settings/voice_view_prefs.dart';
import 'package:opencord/features/channels/channel_row.dart';
import 'package:opencord/features/members/member_actions.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/features/tabs/voice_tabs.dart';
import 'package:opencord/features/soundboard/soundboard_ring.dart';
import 'package:opencord/features/voice/voice_controls.dart';
import 'package:opencord/features/voice/voice_focus.dart';
import 'package:opencord/features/voice/voice_layout.dart';
import 'package:opencord/features/settings/channel_settings.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/motion/oc_animated_size.dart';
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
    this.dragHeader,
  });

  final String serverKey;
  final Channel channel;

  /// Makes its own line draggable, for people who may move channels. Only
  /// the line drags, not who is in it: they drag to other channels.
  final Widget Function(Widget header)? dragHeader;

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

  /// Opens its chat in the main view, without joining the call.
  void _openChat(WidgetRef ref) {
    ref.read(navigationProvider.notifier).openChannel(serverKey, channel.id);
    ref.read(memberPanelProvider.notifier).close();
    ref.read(voiceViewPrefsProvider.notifier).showChat();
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
    // Phase 1 servers have no voice: the channel shows, but only opens a
    // note that it is coming (Phase 1 §9.3).
    final voice = ref.read(repositoryProvider).capabilities.voice;
    final canEdit = ref.watch(
      serverProvider(
        serverKey,
      ).select((s) => s.data != null && canEditChannel(s.data!, channel.id)),
    );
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
            read: read,
            muted: muted,
            voice: voice,
            canEdit: canEdit,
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
    required ReadState read,
    required bool muted,
    required bool voice,
    required bool canEdit,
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
                '${channel.userLimit > 0 ? ', limit ${channel.userLimit}' : ''}'
                '${read.unread > 0 ? ', ${read.unread} unread' : ''}'
          : '${channel.name}, voice, coming soon',
      selected: selected,
      cursor: SystemMouseCursors.basic,
      builder: (context, state) => ChannelRowView(
        kind: ChannelKind.voice,
        icon: channel.icon,
        name: channel.name,
        unread: read.unread,
        mentions: read.mentions,
        muted: muted,
        selected: selected,
        hovered: state.active,
        dropping: dropping,
        // Its text chat, when it has one (Phase 2 §12).
        onChat: voice && channel.textInVoice ? () => _openChat(ref) : null,
        onSettings: canEdit
            ? () => openChannelSettings(context, ref, serverKey, channel.id)
            : null,
        // Who is in it shows below; a count only against a limit (§4.2).
        trailing: !voice
            ? Text(
                'Soon',
                style: OcText.small.copyWith(color: colors.textMuted),
              )
            : channel.userLimit > 0
            // Gives its place to the row's buttons: on hover, and for
            // people who can edit the channel whenever the gear shows.
            ? OcAnimatedSize(
                duration: OcMotion.of(context).hover,
                curve: OcMotion.curve,
                alignment: Alignment.centerRight,
                child: state.active || (selected && canEdit)
                    ? const SizedBox.shrink()
                    : LimitBadge(count: participants, limit: channel.userLimit),
              )
            : null,
      ),
    );
    return dragHeader?.call(header) ?? header;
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
        if (ref.read(repositoryProvider).capabilities.voice &&
            channel.textInVoice)
          OcMenuItem(
            label: 'Open chat',
            icon: OcIcons.chat,
            onSelected: () => _openChat(ref),
          ),
        if (channel.textInVoice)
          notifyMenu(ref, serverKey, channel: channel.id),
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
            onSelected: () =>
                openChannelSettings(context, ref, serverKey, channel.id),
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
        // The picture and the badges keep off the hover background's
        // rounded ends.
        padding: const EdgeInsets.symmetric(horizontal: 6),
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
                // The soundboard's ring takes its place.
                speaking: speaking && sound == null,
              ),
            ),
            const SizedBox(width: 8),
            // The name and the sound playing take the free space, so the
            // badges after them sit at the end of the row.
            Expanded(
              child: Row(
                children: [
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
                        child: Text(
                          emoji,
                          style: const TextStyle(
                            fontFamily: OcText.emojiFamily,
                            fontSize: 13,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            // A moderator's mute or deafen is red, apart from their own.
            for (final (icon, byServer) in [
              if (mutedHere) (OcIcons.volumeOff, false),
              if (participant.muted || participant.serverMuted)
                (OcIcons.micOff, participant.serverMuted),
              if (participant.deafened || participant.serverDeafened)
                (OcIcons.headsetOff, participant.serverDeafened),
              if (participant.camera) (OcIcons.videocam, false),
            ])
              Padding(
                padding: const EdgeInsets.only(left: 4),
                child: Icon(
                  icon,
                  size: 16,
                  color: byServer ? colors.recording : colors.textMuted,
                ),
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
