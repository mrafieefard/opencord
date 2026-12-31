import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/model/permissions.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/features/settings/server/channel_editor.dart';
import 'package:opencord/features/settings/server/channel_permissions.dart';
import 'package:opencord/features/settings/settings_dialog.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/ellipsis_text.dart';

/// Opens a channel's or category's own settings (§8.2): Overview and
/// Permissions, from its row in the channel list. It takes Manage channels.
Future<void> openChannelSettings(
  BuildContext context,
  WidgetRef ref,
  String serverKey,
  int channelId,
) async {
  final data = ref.read(serverProvider(serverKey)).data;
  final channel = data?.channels[channelId];
  if (data == null || channel == null) return;
  if (!data.can(Permissions.manageChannels)) return;
  final group = channel.isCategory ? 'Category' : 'Channel';
  await showSettingsDialog(
    context,
    title: channel.name,
    heading: _ChannelName(serverKey: serverKey, channelId: channelId),
    pages: [
      SettingsPage(
        id: 'overview',
        label: 'Overview',
        icon: OcIcons.info,
        group: group,
        builder: (_) =>
            ChannelOverviewPage(serverKey: serverKey, channelId: channelId),
      ),
      SettingsPage(
        id: 'permissions',
        label: 'Permissions',
        icon: OcIcons.shieldPerson,
        group: group,
        fills: true,
        builder: (_) =>
            ChannelPermissionsPage(serverKey: serverKey, channelId: channelId),
      ),
    ],
    binding: _CloseWhenGone(serverKey: serverKey, channelId: channelId),
  );
}

/// The channel's name over the pages, following a rename.
class _ChannelName extends ConsumerWidget {
  const _ChannelName({required this.serverKey, required this.channelId});

  final String serverKey;
  final int channelId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final name = ref.watch(
      serverProvider(
        serverKey,
      ).select((state) => state.data?.channels[channelId]?.name),
    );
    return EllipsisText(
      name ?? '',
      style: OcText.title.copyWith(color: context.oc.text),
    );
  }
}

/// Closes the dialog once there is nothing left to edit: the channel is
/// deleted, here or by someone else, or Manage channels is taken away.
class _CloseWhenGone extends ConsumerWidget {
  const _CloseWhenGone({required this.serverKey, required this.channelId});

  final String serverKey;
  final int channelId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final gone = ref.watch(
      serverProvider(serverKey).select((state) {
        // No data while reconnecting: unsaved edits stay.
        final data = state.data;
        return data != null &&
            (!data.channels.containsKey(channelId) ||
                !data.can(Permissions.manageChannels));
      }),
    );
    if (gone) {
      // The route itself, as a question may be open over it.
      final route = ModalRoute.of(context);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (route == null || !route.isActive) return;
        // Animated when nothing is over it.
        if (route.isCurrent) {
          route.navigator?.pop();
        } else {
          route.navigator?.removeRoute(route);
        }
      });
    }
    return const SizedBox.shrink();
  }
}
