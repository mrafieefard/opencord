import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/model/permissions.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/features/plugins/website_agreement.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_motion.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/ellipsis_text.dart';
import 'package:opencord/ui/widgets/hoverable.dart';
import 'package:opencord/ui/widgets/oc_button.dart';
import 'package:opencord/ui/widgets/oc_dialog.dart';
import 'package:opencord/ui/widgets/toast.dart';

/// The activity a row of the picker chose, and the call it was chosen in.
typedef _Pick = ({String server, int channel, PluginActivity activity});

/// Whether the Activities button shows (§15.2): the call's server has a
/// registered activity and the member may start one in its channel.
bool watchCanStartActivity(WidgetRef ref) {
  final voice = ref.watch(voiceSessionProvider);
  final server = voice.serverKey;
  final channel = voice.channelId;
  if (!ref.watch(repositoryProvider).capabilities.activities ||
      server == null ||
      channel == null) {
    return false;
  }
  return ref.watch(
    serverProvider(server).select(
      (state) =>
          (state.data?.pluginActivities.isNotEmpty ?? false) &&
          (state.data
                  ?.permissionsIn(channel)
                  .has(Permissions.startActivities) ??
              false),
    ),
  );
}

/// Opens the activity dialog (design §15.2) for this device's call. The
/// activity chosen starts there once the dialog has closed; why it couldn't
/// shows as a toast.
Future<void> showActivityPicker(BuildContext context) async {
  final pick = await showOcDialog<_Pick>(
    context: context,
    builder: (_) => const ActivityPicker(),
  );
  if (pick == null || !context.mounted) return;
  final container = ProviderScope.containerOf(context, listen: false);
  final repository = container.read(repositoryProvider);
  try {
    // Its screen is agreed to before it starts: Cancel starts nothing.
    final agreed = await agreeToWebsitesFirst(
      context,
      container,
      server: pick.server,
      pluginId: pick.activity.pluginId,
    );
    if (!agreed || !context.mounted) return;
    // A running one comes back as it is: the server answers with it.
    await repository.startActivity(
      pick.server,
      pick.channel,
      pick.activity.pluginId,
      pick.activity.activityKey,
    );
  } on RepoException catch (error) {
    if (!context.mounted) return;
    showOcToast(context, switch (error.kind) {
      RepoErrorKind.pluginUnavailable =>
        "This activity isn't available right now.",
      RepoErrorKind.pluginLimit =>
        'This call already has $activitySessionsPerCall activities.',
      RepoErrorKind.forbidden =>
        "You don't have permission to start activities here.",
      _ => error.message,
    });
  }
}

/// The dialog of this server's registered activities, a preview tile each,
/// like the share dialog's sources: choose one, then start it.
class ActivityPicker extends ConsumerStatefulWidget {
  const ActivityPicker({super.key});

  @override
  ConsumerState<ActivityPicker> createState() => _ActivityPickerState();
}

class _ActivityPickerState extends ConsumerState<ActivityPicker> {
  /// The tile chosen: its plugin and activity.
  (String, String)? _chosen;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final voice = ref.watch(voiceSessionProvider);
    final server = voice.serverKey;
    final channel = voice.channelId;
    final cancel = OcButton(
      label: 'Cancel',
      onPressed: () => Navigator.pop(context),
    );
    if (server == null || channel == null) {
      return OcDialog(
        title: 'Start an activity',
        width: 480,
        actions: [cancel],
        child: const Text('Join a voice channel to start an activity.'),
      );
    }
    final activities = [
      ...?ref.watch(serverProvider(server)).data?.pluginActivities,
    ]..sort(_byPluginThenName);
    final running = [
      for (final session in ref.watch(activitySessionsProvider(server)).values)
        if (session.channelId == channel) session,
    ];
    bool isRunning(PluginActivity activity) => running.any(
      (session) =>
          session.pluginId == activity.pluginId &&
          session.activityKey == activity.activityKey,
    );
    final full = running.length >= activitySessionsPerCall;
    bool enabled(PluginActivity activity) => !full || isRunning(activity);
    final chosen = activities
        .where((a) => (a.pluginId, a.activityKey) == _chosen && enabled(a))
        .firstOrNull;

    return OcDialog(
      title: 'Start an activity',
      width: 480,
      actions: [
        cancel,
        OcButton.primary(
          label: chosen != null && isRunning(chosen) ? 'Open' : 'Start',
          onPressed: chosen == null
              ? null
              : () => Navigator.pop<_Pick>(context, (
                  server: server,
                  channel: channel,
                  activity: chosen,
                )),
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 330),
            child: GridView.builder(
              shrinkWrap: true,
              padding: const EdgeInsets.symmetric(vertical: OcSpace.s4),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                crossAxisSpacing: OcSpace.s12,
                mainAxisSpacing: OcSpace.s12,
                childAspectRatio: 4 / 3.4,
              ),
              itemCount: activities.length,
              itemBuilder: (context, index) {
                final activity = activities[index];
                return _ActivityTile(
                  server: server,
                  activity: activity,
                  running: isRunning(activity),
                  chosen: activity == chosen,
                  onTap: enabled(activity)
                      ? () => setState(
                          () => _chosen = (
                            activity.pluginId,
                            activity.activityKey,
                          ),
                        )
                      : null,
                );
              },
            ),
          ),
          if (full) ...[
            const SizedBox(height: OcSpace.s8),
            Text(
              'This call already has $activitySessionsPerCall activities.',
              style: OcText.small.copyWith(color: colors.textMuted),
            ),
          ],
        ],
      ),
    );
  }
}

int _byPluginThenName(PluginActivity a, PluginActivity b) {
  final byPlugin = a.pluginName.toLowerCase().compareTo(
    b.pluginName.toLowerCase(),
  );
  if (byPlugin != 0) return byPlugin;
  return a.name.toLowerCase().compareTo(b.name.toLowerCase());
}

/// One activity: a preview of it, its name and what it is.
class _ActivityTile extends StatelessWidget {
  const _ActivityTile({
    required this.server,
    required this.activity,
    required this.running,
    required this.chosen,
    required this.onTap,
  });

  final String server;
  final PluginActivity activity;
  final bool running;
  final bool chosen;

  /// Null when this one can't be started now.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final subtitle = activity.description.isEmpty
        ? activity.pluginName
        : activity.description;
    return Hoverable(
      onTap: onTap,
      cursor: onTap != null
          ? SystemMouseCursors.click
          : SystemMouseCursors.basic,
      selected: chosen,
      semanticLabel: running ? '${activity.name}, running' : activity.name,
      focusRadius: BorderRadius.circular(10),
      builder: (context, state) => Opacity(
        opacity: onTap != null ? 1 : 0.4,
        child: AnimatedContainer(
          duration: OcMotion.of(context).hover,
          curve: OcMotion.curve,
          decoration: BoxDecoration(
            color: onTap != null && state.active
                ? colors.hover
                : colors.surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: chosen ? colors.accent : colors.border,
              width: chosen ? 2 : 1,
            ),
          ),
          padding: const EdgeInsets.all(OcSpace.s6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: ColoredBox(
                    color: colors.elevated,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        PluginActivityIcon(
                          serverKey: server,
                          pluginId: activity.pluginId,
                          icon: activity.icon,
                          size: 56,
                          radius: 14,
                        ),
                        if (running)
                          Positioned(
                            left: OcSpace.s6,
                            top: OcSpace.s6,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: colors.selected,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: OcSpace.s6,
                                  vertical: 2,
                                ),
                                child: Text(
                                  'Running',
                                  style: OcText.small.copyWith(
                                    color: colors.textSecondary,
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: OcSpace.s6),
              EllipsisText(
                activity.name,
                style: OcText.small.copyWith(
                  color: colors.text,
                  fontWeight: chosen ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
              EllipsisText(
                subtitle,
                style: OcText.small.copyWith(color: colors.textMuted),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// An activity's icon: the plugin's asset at [icon], or the extension glyph
/// when it has none, while it loads, or when it fails to load. Square,
/// [size] wide, with [radius] corners.
class PluginActivityIcon extends ConsumerWidget {
  const PluginActivityIcon({
    super.key,
    required this.serverKey,
    required this.pluginId,
    required this.icon,
    required this.size,
    required this.radius,
  });

  final String serverKey;
  final String pluginId;

  /// A path under the plugin's `assets/`, or empty.
  final String icon;
  final double size;
  final double radius;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.oc;
    final file = icon.isEmpty
        ? null
        : ref
              .watch(
                pluginAssetFileProvider(
                  PluginAssetRef(
                    serverKey: serverKey,
                    pluginId: pluginId,
                    path: icon,
                  ),
                ),
              )
              .value;
    final fallback = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: colors.selected,
        borderRadius: BorderRadius.circular(radius),
      ),
      alignment: Alignment.center,
      child: Icon(OcIcons.extension, size: size / 2, color: colors.text),
    );
    if (file == null || file.isEmpty) return fallback;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: Image.file(
        File(file),
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => fallback,
      ),
    );
  }
}
