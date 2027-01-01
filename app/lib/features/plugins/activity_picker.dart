import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/model/permissions.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/features/plugins/activity_picker_cards.dart';
import 'package:opencord/features/plugins/activity_picker_parts.dart';
import 'package:opencord/features/plugins/activity_picker_rows.dart';
import 'package:opencord/features/plugins/activity_picker_spotlight.dart';
import 'package:opencord/features/plugins/website_agreement.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/widgets/oc_dialog.dart';
import 'package:opencord/ui/widgets/oc_segmented.dart';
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

/// Which design of the picker shows. The three are being compared in the
/// running app; once one is chosen the others and this go.
final activityPickerDesign = ValueNotifier<int>(0);

/// The dialog of this server's registered activities: choose one and it
/// starts, in the call, for everyone.
class ActivityPicker extends ConsumerWidget {
  const ActivityPicker({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final voice = ref.watch(voiceSessionProvider);
    final server = voice.serverKey;
    final channel = voice.channelId;
    if (server == null || channel == null) {
      return OcDialog(
        title: 'Start an activity',
        width: 480,
        child: const Text('Join a voice channel to start an activity.'),
      );
    }
    final choices = ActivityChoices(
      server: server,
      activities: [...?ref.watch(serverProvider(server)).data?.pluginActivities]
        ..sort(_byPluginThenName),
      running: [
        for (final session
            in ref.watch(activitySessionsProvider(server)).values)
          if (session.channelId == channel) session,
      ],
    );
    void pick(PluginActivity activity) => Navigator.pop<_Pick>(context, (
      server: server,
      channel: channel,
      activity: activity,
    ));
    return ValueListenableBuilder<int>(
      valueListenable: activityPickerDesign,
      builder: (context, design, _) => OcDialog(
        title: 'Start an activity',
        width: const [460.0, 600.0, 720.0][design],
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Temporary: to compare the designs.
            Align(
              alignment: Alignment.centerLeft,
              child: OcSegmented<int>(
                options: const [(0, 'Rows'), (1, 'Cinema'), (2, 'Spotlight')],
                value: design,
                onChanged: (value) => activityPickerDesign.value = value,
              ),
            ),
            const SizedBox(height: OcSpace.s16),
            switch (design) {
              1 => ActivityCards(choices: choices, onPick: pick),
              2 => ActivitySpotlight(choices: choices, onPick: pick),
              _ => ActivityRows(choices: choices, onPick: pick),
            },
          ],
        ),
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
