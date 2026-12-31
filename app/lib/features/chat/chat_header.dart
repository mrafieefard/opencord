import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/format.dart';
import 'package:opencord/core/model/channel.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/features/channels/channel_row.dart';
import 'package:opencord/features/channels/notify_menu.dart';
import 'package:opencord/features/chat/pinned_bar.dart';
import 'package:opencord/features/chat/typing_dots.dart';
import 'package:opencord/features/settings/channel_settings.dart';
import 'package:opencord/features/voice/voice_controls.dart';
import 'package:opencord/features/shell/expanded_page.dart';
import 'package:opencord/features/voice/voice_focus.dart';
import 'package:opencord/features/shell/shell_keys.dart';
import 'package:opencord/features/shell/side_slot.dart';
import 'package:opencord/ui/widgets/panel_header.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/oc_icon_button.dart';
import 'package:opencord/ui/widgets/oc_menu.dart';
import 'package:opencord/ui/widgets/popover.dart';
import 'package:opencord/ui/widgets/toast.dart';
import 'package:opencord/ui/widgets/ellipsis_text.dart';

/// The open channel's header (§4.3): its name, a subtitle with the member
/// counts and topic that turns into "Kai is typing" while someone types,
/// and the channel's buttons.
class ChatHeader extends ConsumerWidget {
  const ChatHeader({
    super.key,
    required this.channel,
    required this.onJumpTo,
    this.onOpenSidebar,
  });

  /// Null while no channel is open.
  final ChannelRef? channel;

  final ValueChanged<int> onJumpTo;
  final VoidCallback? onOpenSidebar;

  /// How far the notch at its full size pushes the buttons from the header's
  /// usual right padding (§5.8).
  static const _notchClearance = 54.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final open = channel;
    final target = open == null
        ? null
        : ref.watch(
            serverProvider(
              open.server,
            ).select((state) => state.data?.channels[open.channel]),
          );
    return ValueListenableBuilder<double>(
      valueListenable:
          ShellMetrics.maybeOf(context)?.notch ??
          const AlwaysStoppedAnimation(0.0),
      builder: (context, notch, row) => PanelHeader(
        key: ShellKeys.hd,
        onDoubleTap: ref.read(pageExpandedProvider.notifier).toggle,
        padding: EdgeInsets.only(
          left: onOpenSidebar != null ? OcFloats.gap : OcSpace.s16,
          right: OcFloats.gap + _notchClearance * notch / OcFloats.notch,
        ),
        child: row!,
      ),
      child: Row(
        children: [
          if (onOpenSidebar != null) ...[
            OcIconButton(
              icon: OcIcons.menu,
              tooltip: 'Channels',
              onPressed: onOpenSidebar,
            ),
            const SizedBox(width: OcSpace.s10),
          ],
          Expanded(
            child: IgnorePointer(
              child: open == null || target == null
                  ? const SizedBox()
                  : _Title(channel: open, target: target),
            ),
          ),
          Row(
            key: ShellKeys.acts,
            mainAxisSize: MainAxisSize.min,
            spacing: 2,
            children: [
              if (open != null &&
                  target != null &&
                  target.kind == ChannelKind.voice &&
                  ref.read(repositoryProvider).capabilities.voice)
                _LargeActivityButtons(channel: open),
              // A voice channel's text chat, when it has one (§5.3).
              if (open != null &&
                  target != null &&
                  target.kind == ChannelKind.voice &&
                  target.textInVoice &&
                  ref.read(repositoryProvider).capabilities.voice)
                VoiceChatButton(channel: open),
              if (open != null && target != null)
                Builder(
                  builder: (context) => OcIconButton(
                    icon: OcIcons.moreVert,
                    tooltip: 'More',
                    onPressed: () => _showMore(context, ref, open, target),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  /// §4.3's More menu: what there is to see, the channel's own choices, then
  /// its settings.
  void _showMore(
    BuildContext context,
    WidgetRef ref,
    ChannelRef channel,
    Channel target,
  ) {
    final button = globalRectOf(context);
    final data = ref.read(serverProvider(channel.server)).data;
    final pins =
        target.kind.isTextLike &&
        ref.read(repositoryProvider).capabilities.pins;
    // Only where the channel list stands beside the page has it room to give.
    final canExpand = onOpenSidebar == null;
    final expanded = ref.read(pageExpandedProvider);
    final page = target.kind.isTextLike ? 'chat' : 'view';
    showOcMenu(
      context: context,
      position: Offset(button.right, button.bottom + OcSpace.s4),
      entries: [
        if (pins)
          OcMenuItem(
            label: 'Pinned messages',
            icon: OcIcons.pushPin,
            onSelected: () => _showPins(context, button, channel),
          ),
        if (canExpand)
          OcMenuItem(
            label: expanded ? 'Collapse $page' : 'Expand $page',
            icon: expanded ? OcIcons.closeFullscreen : OcIcons.openInFull,
            onSelected: ref.read(pageExpandedProvider.notifier).toggle,
          ),
        if (pins || canExpand) const OcMenuDivider(),
        notifyMenu(ref, channel.server, channel: channel.channel),
        OcMenuItem(
          label: 'Copy link',
          icon: OcIcons.link,
          onSelected: () {
            Clipboard.setData(
              ClipboardData(text: channelLink(channel.server, channel.channel)),
            );
            showOcToast(context, 'Link copied');
          },
        ),
        OcMenuItem(
          label: 'Mark as read',
          icon: OcIcons.markChatRead,
          onSelected: () => ref
              .read(activityProvider(channel.server).notifier)
              .markRead(channel.channel),
        ),
        if (data != null && canEditChannel(data, channel.channel)) ...[
          const OcMenuDivider(),
          OcMenuItem(
            label: 'Channel settings',
            icon: OcIcons.settings,
            onSelected: () => openChannelSettings(
              context,
              ref,
              channel.server,
              channel.channel,
            ),
          ),
        ],
      ],
    );
  }

  /// The pinned messages, under the More [button] that asked for them.
  void _showPins(BuildContext context, Rect button, ChannelRef channel) {
    showPopover<void>(
      context: context,
      anchor: button,
      alignEnd: true,
      padding: const EdgeInsets.all(OcSpace.s8),
      builder: (popover) => PinnedList(
        channel: channel,
        onJumpTo: (id) {
          Navigator.pop(popover);
          onJumpTo(id);
        },
      ),
    );
  }
}

class _Title extends ConsumerWidget {
  const _Title({required this.channel, required this.target});

  final ChannelRef channel;
  final Channel target;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.oc;
    final typing = ref.watch(
      typingProvider(channel.server).select((t) => t.users(channel.channel)),
    );
    final serverData = ref.watch(
      serverProvider(channel.server).select((state) => state.data),
    );
    final names = <String>[
      for (final id in typing) serverData?.authorOf(id).name ?? 'Someone',
    ];
    final audience = ref.watch(channelAudienceProvider(channel));
    // Voice channels count who is in them instead (§4.10).
    final connected = target.kind == ChannelKind.voice
        ? ref.watch(
            voiceProvider(
              channel.server,
            ).select((voice) => voice[channel.channel]?.length ?? 0),
          )
        : null;
    final topic = target.topic;
    final style = OcText.small.copyWith(
      fontSize: 12.5,
      fontWeight: FontWeight.w400,
      height: 1.25,
      color: colors.textSecondary,
    );
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: EllipsisText(
            target.kind.isTextLike ? '#${target.name}' : target.name,
            style: OcText.header.copyWith(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              height: 1.25,
              color: colors.text,
            ),
          ),
        ),
        if (names.isNotEmpty)
          Flexible(
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    typingLabel(names),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: style,
                  ),
                ),
                TypingDots(color: colors.textSecondary),
              ],
            ),
          )
        else
          Flexible(
            child: Text(
              switch (connected) {
                0 => 'No one connected',
                final count? => '${countLabel(count)} connected',
                null => [
                  '${countLabel(audience.members)} member'
                      '${audience.members == 1 ? '' : 's'}, '
                      '${countLabel(audience.online)} online',
                  if (topic != null && topic.isNotEmpty) topic,
                ].join(' · '),
              },
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
          ),
      ],
    );
  }
}

/// Back to grid and Close for the activity shown large on the stage. Its
/// tile has no bar of its own: the plugin's page fills it and takes every
/// press, and would be drawn over anything of the app's put on top.
class _LargeActivityButtons extends ConsumerWidget {
  const _LargeActivityButtons({required this.channel});

  final ChannelRef channel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final focus = voiceFocusProvider(channel);
    final session = ref.watch(focus)?.session;
    if (session == null ||
        !ref.watch(
          activitySessionsProvider(
            channel.server,
          ).select((sessions) => sessions.containsKey(session)),
        )) {
      return const SizedBox.shrink();
    }
    final opened = ref.watch(
      openActivitiesProvider.select((ids) => ids.contains(session)),
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 2,
      children: [
        OcIconButton(
          icon: OcIcons.closeFullscreen,
          tooltip: 'Back to grid',
          onPressed: () => ref.read(focus.notifier).clear(),
        ),
        if (opened)
          OcIconButton(
            icon: OcIcons.close,
            tooltip: 'Close activity',
            onPressed: () {
              ref.read(openActivitiesProvider.notifier).close(session);
              ref.read(focus.notifier).clear();
            },
          ),
      ],
    );
  }
}
