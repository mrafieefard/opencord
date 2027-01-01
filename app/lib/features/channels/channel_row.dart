import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/model/channel.dart';
import 'package:opencord/core/model/permissions.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/settings/local_prefs.dart';
import 'package:opencord/features/channels/notify_menu.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/features/settings/channel_settings.dart';
import 'package:opencord/ui/motion/oc_animated_size.dart';
import 'package:opencord/ui/theme/oc_channel_icons.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_motion.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/badges.dart';
import 'package:opencord/ui/widgets/channel_glyph.dart';
import 'package:opencord/ui/widgets/confirm_dialog.dart';
import 'package:opencord/ui/widgets/hoverable.dart';
import 'package:opencord/ui/widgets/oc_menu.dart';
import 'package:opencord/ui/widgets/toast.dart';
import 'package:opencord/ui/widgets/ellipsis_text.dart';

/// `opencord://host:port/c/123`: what "Copy link" puts on the clipboard.
String channelLink(String serverKey, int channelId) =>
    'opencord://$serverKey/c/$channelId';

/// A channel only some roles or members can see.
bool isPrivate(Channel channel, int everyoneRoleId) =>
    _everyoneDenies(channel, everyoneRoleId, Permissions.viewChannel);

/// A channel most members can read but not write in.
bool isReadOnly(Channel channel, int everyoneRoleId) =>
    _everyoneDenies(channel, everyoneRoleId, Permissions.sendMessages);

bool _everyoneDenies(Channel channel, int everyoneRoleId, Permissions denied) =>
    channel.overwrites.any(
      (overwrite) =>
          overwrite.targets(OverwriteTargetKind.role, everyoneRoleId) &&
          overwrite.deny.has(denied),
    );

/// A text, announcement or plugin channel row (§4.2): one line, as a
/// voice channel's.
class ChannelRow extends ConsumerWidget {
  const ChannelRow({super.key, required this.serverKey, required this.channel});

  final String serverKey;
  final Channel channel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(serverProvider(serverKey).select((s) => s.data));
    if (data == null) return const SizedBox.shrink();
    // Only the counts: the row no longer shows the last message.
    final read = ref.watch(
      activityProvider(serverKey).select((a) => a.of(channel.id).read),
    );
    final muted = ref.watch(
      notificationPrefsProvider.select((p) => p.muted(serverKey, channel.id)),
    );
    final selected = ref.watch(currentChannelProvider) == channel.id;
    final permissions = data.permissionsIn(channel.id);
    final isPlugin = channel.kind == ChannelKind.plugin;
    final canEdit = canEditChannel(data, channel.id);
    final unavailableReason = cannotOpenReason(channel);
    final unavailable = unavailableReason != null;

    final iconFile = watchPluginChannelIcon(ref, serverKey, channel);

    final locked = isPlugin
        ? !permissions.has(Permissions.viewChannel) ||
              isPrivate(channel, data.info.everyoneRoleId)
        : !permissions.has(Permissions.sendMessages) ||
              isPrivate(channel, data.info.everyoneRoleId) ||
              isReadOnly(channel, data.info.everyoneRoleId);

    return Hoverable(
      onTap: () => openChannelWithToast(context, ref, serverKey, channel.id),
      onSecondaryTap: (position) => _showMenu(context, ref, position),
      semanticLabel: isPlugin
          ? channel.name
          : '${channel.name}, ${read.unread} unread'
                '${read.mentions > 0 ? ', ${read.mentions} mentions' : ''}',
      selected: selected,
      cursor: SystemMouseCursors.basic,
      builder: (context, state) {
        final rowView = ChannelRowView(
          kind: channel.kind,
          name: channel.name,
          unread: isPlugin ? 0 : read.unread,
          mentions: isPlugin ? 0 : read.mentions,
          muted: muted,
          locked: locked,
          selected: selected,
          hovered: state.active,
          unavailable: unavailable,
          iconFile: iconFile,
          icon: channel.icon,
          onSettings: canEdit ? () => _openSettings(context, ref) : null,
        );
        if (unavailableReason != null) {
          return Tooltip(message: unavailableReason, child: rowView);
        }
        return rowView;
      },
    );
  }

  void _openSettings(BuildContext context, WidgetRef ref) =>
      openChannelSettings(context, ref, serverKey, channel.id);

  Future<void> _showMenu(BuildContext context, WidgetRef ref, Offset position) {
    final data = ref.read(serverProvider(serverKey)).data;
    final manage = data?.can(Permissions.manageChannels) ?? false;
    final isPlugin = channel.kind == ChannelKind.plugin;
    return showOcMenu(
      context: context,
      position: position,
      entries: [
        if (!isPlugin) ...[
          OcMenuItem(
            label: 'Mark as read',
            icon: OcIcons.markChatRead,
            onSelected: () => ref
                .read(activityProvider(serverKey).notifier)
                .markRead(channel.id),
          ),
          notifyMenu(ref, serverKey, channel: channel.id),
        ],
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

/// Whether the user may edit [channelId]: what its settings and the server
/// both ask for.
bool canEditChannel(ServerData data, int channelId) =>
    data.can(Permissions.manageChannels) &&
    data.permissionsIn(channelId).has(Permissions.manageChannels);

/// Asks before deleting a channel for everyone (§4.11, §16).
/// True once it is deleted. A category's channels stay, outside any
/// category.
Future<bool> confirmDeleteChannel(
  BuildContext context,
  WidgetRef ref,
  String serverKey,
  Channel channel,
) async {
  final name = channel.kind.isTextLike ? '#${channel.name}' : channel.name;
  final delete = channel.isCategory
      ? await confirmAction(
          context,
          title: 'Delete the ${channel.name} category?',
          message: 'Its channels stay, outside any category.',
          action: 'Delete category',
        )
      : await confirmAction(
          context,
          title: 'Delete $name?',
          message: 'This deletes $name and its messages for everyone.',
          action: 'Delete channel',
        );
  if (!delete) return false;
  try {
    await ref.read(repositoryProvider).deleteChannel(serverKey, channel.id);
    return true;
  } on RepoException catch (error) {
    if (context.mounted) showOcToast(context, error.message);
    return false;
  }
}

/// The look of a channel row in each of its states, apart from its data:
/// one 36 px line for every kind (§4.2), its icon, its name and its badges.
/// [trailing] goes at the end, such as how many people are in a voice
/// channel.
class ChannelRowView extends StatelessWidget {
  const ChannelRowView({
    super.key,
    required this.kind,
    required this.name,
    this.unread = 0,
    this.mentions = 0,
    this.muted = false,
    this.locked = false,
    this.selected = false,
    this.hovered = false,
    this.unavailable = false,
    this.dropping = false,
    this.iconFile,
    this.icon = '',
    this.trailing,
    this.onChat,
    this.onSettings,
  });

  /// The height of a channel line, without its 2 px gap below.
  static const double height = 36;

  final ChannelKind kind;
  final String name;
  final int unread;
  final int mentions;
  final bool muted;
  final bool locked;
  final bool selected;
  final bool hovered;
  final bool unavailable;

  /// Someone is being dragged onto it.
  final bool dropping;
  final String? iconFile;

  /// The icon the channel was given, if any.
  final String icon;
  final Widget? trailing;

  /// Opens a voice channel's chat in the main view: a chat icon before the
  /// gear while the row is hovered or selected.
  final VoidCallback? onChat;

  /// Opens the channel's settings, for people who may edit it: a gear at
  /// the end of the row while it is hovered or selected.
  final VoidCallback? onSettings;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final background = selected || dropping
        ? colors.selected
        : hovered
        ? colors.hover
        : colors.sidebar;
    final strong = !unavailable && (selected || (unread > 0 && !muted));
    return AnimatedContainer(
      duration: OcMotion.of(context).hover,
      height: height,
      margin: const EdgeInsets.fromLTRB(8, 0, 8, 2),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(10),
        border: dropping ? Border.all(color: colors.text) : null,
      ),
      child: Row(
        children: [
          ChannelLineIcon(
            kind: kind,
            selected: selected,
            locked: locked,
            unavailable: unavailable,
            iconFile: iconFile,
            icon: icon,
            ringColor: background,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: EllipsisText(
              name,
              style: OcText.body.copyWith(
                fontWeight: strong ? FontWeight.w600 : FontWeight.w500,
                color: unavailable
                    ? colors.textMuted
                    : strong
                    ? colors.text
                    : colors.textSecondary,
              ),
            ),
          ),
          // Only mentions are counted; other news just bolds the name.
          if (mentions > 0) ...[
            const SizedBox(width: 4),
            UnreadBadge(count: mentions),
          ],
          if (trailing case final trailing?) ...[
            const SizedBox(width: 4),
            trailing,
          ],
          if (onChat case final onChat?)
            _RowButton(
              key: const ValueKey('channel-chat'),
              icon: OcIcons.chat,
              tooltip: 'Open chat',
              semanticLabel: 'Open the chat of $name',
              shown: hovered || selected,
              onTap: onChat,
            ),
          if (onSettings case final onSettings?)
            _RowButton(
              key: const ValueKey('channel-settings'),
              icon: OcIcons.settings,
              tooltip: 'Edit channel',
              semanticLabel: 'Edit $name',
              shown: hovered || selected,
              onTap: onSettings,
            ),
        ],
      ),
    );
  }
}

/// A button at the end of a channel row, as its gear: slides in while the
/// row is hovered or selected. Hidden, it takes no room and no Tab stop;
/// the row's menu offers the same for the keyboard. Its [key] goes on the
/// button itself.
class _RowButton extends StatelessWidget {
  const _RowButton({
    required Key key,
    required this.icon,
    required this.tooltip,
    required this.semanticLabel,
    required this.shown,
    required this.onTap,
  }) : _buttonKey = key;

  final Key _buttonKey;
  final IconData icon;
  final String tooltip;
  final String semanticLabel;
  final bool shown;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final motion = OcMotion.of(context);
    return OcAnimatedSize(
      duration: motion.hover,
      curve: OcMotion.curve,
      alignment: Alignment.centerLeft,
      child: ExcludeFocus(
        excluding: !shown,
        child: IgnorePointer(
          ignoring: !shown,
          child: AnimatedOpacity(
            opacity: shown ? 1 : 0,
            duration: motion.hover,
            curve: OcMotion.curve,
            child: SizedBox(
              width: shown ? 24 : 0,
              height: 20,
              child: Align(
                alignment: Alignment.centerRight,
                child: Tooltip(
                  message: tooltip,
                  child: Hoverable(
                    key: _buttonKey,
                    onTap: onTap,
                    semanticLabel: semanticLabel,
                    focusRadius: BorderRadius.circular(5),
                    builder: (context, state) => SizedBox.square(
                      dimension: 20,
                      child: Icon(
                        icon,
                        size: 16,
                        color: state.active ? colors.text : colors.textMuted,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The local file of a plugin channel's own icon, the one its type came
/// with, once it has been fetched. Null for other channels.
String? watchPluginChannelIcon(
  WidgetRef ref,
  String serverKey,
  Channel channel,
) {
  if (channel.kind != ChannelKind.plugin) return null;
  final path = ref.watch(
    serverProvider(serverKey).select(
      (state) => state.data?.pluginChannelTypes
          .where(
            (type) =>
                type.pluginId == channel.pluginId &&
                type.typeKey == channel.typeKey,
          )
          .firstOrNull
          ?.icon,
    ),
  );
  if (path == null || path.isEmpty) return null;
  return ref
      .watch(
        pluginAssetFileProvider(
          PluginAssetRef(
            serverKey: serverKey,
            pluginId: channel.pluginId ?? '',
            path: path,
          ),
        ),
      )
      .value;
}

/// A channel line's 18 px icon: the channel's own, else the plugin's or
/// the kind's, with a small lock cut out of its corner for read-only or private channels.
class ChannelLineIcon extends StatelessWidget {
  const ChannelLineIcon({
    super.key,
    required this.kind,
    this.selected = false,
    this.locked = false,
    this.unavailable = false,
    this.iconFile,
    this.icon = '',
    this.ringColor,
  });

  static const double size = 18;

  final ChannelKind kind;
  final bool selected;
  final bool locked;
  final bool unavailable;
  final String? iconFile;

  /// The icon the channel was given, if any; it wins over [iconFile].
  final String icon;

  /// The color behind the icon, which the lock is cut out of.
  final Color? ringColor;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final color = unavailable
        ? colors.textMuted
        : selected
        ? colors.text
        : colors.textSecondary;
    final fallback = Icon(channelIcon(kind, icon), size: size, color: color);
    final file = channelIconSet.containsKey(icon) ? null : iconFile;
    final glyph = switch (file) {
      final path? when path.isNotEmpty => Image.file(
        File(path),
        width: size,
        height: size,
        color: unavailable ? colors.textMuted : null,
        errorBuilder: (_, _, _) => fallback,
      ),
      _ => fallback,
    };
    if (!locked) return glyph;
    return SizedBox.square(
      dimension: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          glyph,
          Positioned(
            right: -4,
            bottom: -3,
            child: Container(
              key: const ValueKey('channel-lock'),
              width: 12,
              height: 12,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: ringColor ?? colors.sidebar,
              ),
              alignment: Alignment.center,
              child: Icon(OcIcons.lockFilled, size: 9, color: color),
            ),
          ),
        ],
      ),
    );
  }
}
