import 'package:flutter/material.dart';

import 'package:opencord/core/model/plugins.dart';
import 'package:opencord/features/plugins/activity_picker.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/hoverable.dart';
import 'package:opencord/ui/widgets/oc_text_field.dart';

/// What the activity picker offers for one call: the server's registered
/// activities, and which of them already run in the call. Every design of
/// the picker reads this and nothing else.
class ActivityChoices {
  const ActivityChoices({
    required this.server,
    required this.activities,
    required this.running,
  });

  final String server;

  /// By plugin, then name.
  final List<PluginActivity> activities;

  /// The call's sessions.
  final List<ActivitySession> running;

  ActivitySession? sessionOf(PluginActivity activity) => running
      .where(
        (session) =>
            session.pluginId == activity.pluginId &&
            session.activityKey == activity.activityKey,
      )
      .firstOrNull;

  bool isRunning(PluginActivity activity) => sessionOf(activity) != null;

  /// The call already has all it may: only what runs can be opened.
  bool get full => running.length >= activitySessionsPerCall;

  bool enabled(PluginActivity activity) => !full || isRunning(activity);

  /// What a press on [activity] does.
  String actionOf(PluginActivity activity) =>
      isRunning(activity) ? 'Open' : 'Start';

  /// Every tag the activities carry, once each (the first spelling), the
  /// most used first, then by name.
  List<String> get tags {
    final counts = <String, (String, int)>{};
    for (final activity in activities) {
      for (final tag in activity.tags) {
        final key = tag.toLowerCase();
        counts[key] = (counts[key]?.$1 ?? tag, (counts[key]?.$2 ?? 0) + 1);
      }
    }
    final all = counts.values.toList()
      ..sort((a, b) {
        final byCount = b.$2.compareTo(a.$2);
        return byCount != 0
            ? byCount
            : a.$1.toLowerCase().compareTo(b.$1.toLowerCase());
      });
    return [for (final (tag, _) in all) tag];
  }

  /// Tags are worth filtering by once there are a few activities to filter.
  bool get filterable => activities.length >= 3 && tags.isNotEmpty;

  /// The activities that carry [tag] (when given) and whose name, plugin,
  /// description or tags have every word of [query] in them.
  List<PluginActivity> matching(String query, {String? tag}) {
    final words = query.toLowerCase().split(' ').where((w) => w.isNotEmpty);
    final wanted = tag?.toLowerCase();
    return [
      for (final activity in activities)
        if ((wanted == null ||
                activity.tags.any((t) => t.toLowerCase() == wanted)) &&
            words.every(
              (word) =>
                  activity.name.toLowerCase().contains(word) ||
                  activity.pluginName.toLowerCase().contains(word) ||
                  activity.description.toLowerCase().contains(word) ||
                  activity.tags.any((t) => t.toLowerCase().contains(word)),
            ))
          activity,
    ];
  }
}

/// [activities] (already sorted by plugin) in runs of one plugin.
List<(String, List<PluginActivity>)> groupByPlugin(
  List<PluginActivity> activities,
) {
  final groups = <(String, List<PluginActivity>)>[];
  for (final activity in activities) {
    if (groups.isNotEmpty && groups.last.$1 == activity.pluginName) {
      groups.last.$2.add(activity);
    } else {
      groups.add((activity.pluginName, [activity]));
    }
  }
  return groups;
}

/// The search field on top of a list of many activities.
class ActivitySearchField extends StatelessWidget {
  const ActivitySearchField({
    super.key,
    required this.controller,
    required this.onChanged,
    this.onSubmitted,
    this.autofocus = true,
  });

  final TextEditingController controller;
  final ValueChanged<String> onChanged;
  final ValueChanged<String>? onSubmitted;
  final bool autofocus;

  @override
  Widget build(BuildContext context) => OcTextField(
    controller: controller,
    hint: 'Search activities',
    prefixIcon: OcIcons.search,
    autofocus: autofocus,
    semanticLabel: 'Search activities',
    onChanged: onChanged,
    onSubmitted: onSubmitted,
  );
}

/// What a search found nothing for.
class ActivityNoMatch extends StatelessWidget {
  const ActivityNoMatch({super.key, required this.query, this.tag});

  final String query;
  final String? tag;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: OcSpace.s24),
    child: Center(
      child: Text(switch ((query.trim().isEmpty, tag)) {
        (true, final tag?) => 'No activity is tagged "$tag".',
        (false, final tag?) => 'No "$tag" activity matches "$query".',
        _ => 'No activity matches "$query".',
      }, style: OcText.small.copyWith(color: context.oc.textMuted)),
    ),
  );
}

/// The note under the choices when the call can't take another.
class ActivityFullNote extends StatelessWidget {
  const ActivityFullNote({super.key});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: OcSpace.s8),
    child: Text(
      'This call already has $activitySessionsPerCall activities.',
      style: OcText.small.copyWith(color: context.oc.textMuted),
    ),
  );
}

/// A small "Running" mark for what already runs in the call.
class ActivityRunningMark extends StatelessWidget {
  const ActivityRunningMark({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    return DecoratedBox(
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
          style: OcText.small.copyWith(color: colors.textSecondary),
        ),
      ),
    );
  }
}

/// An activity's picture in a square of [size]: its icon on the surface.
class ActivityArt extends StatelessWidget {
  const ActivityArt({
    super.key,
    required this.server,
    required this.activity,
    required this.size,
  });

  final String server;
  final PluginActivity activity;
  final double size;

  @override
  Widget build(BuildContext context) => PluginActivityIcon(
    serverKey: server,
    pluginId: activity.pluginId,
    icon: activity.icon,
    size: size,
    radius: size * 0.24,
  );
}

/// An activity's tags as small outlined chips, in the order the plugin gave
/// them. Draws nothing without tags.
class ActivityTagChips extends StatelessWidget {
  const ActivityTagChips({super.key, required this.tags, this.max = 3});

  final List<String> tags;

  /// More than this many are cut (the filter still reaches them).
  final int max;

  @override
  Widget build(BuildContext context) {
    if (tags.isEmpty) return const SizedBox.shrink();
    return Wrap(
      spacing: OcSpace.s4,
      runSpacing: OcSpace.s4,
      children: [for (final tag in tags.take(max)) _TagChip(label: tag)],
    );
  }
}

class _TagChip extends StatelessWidget {
  const _TagChip({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: colors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: OcSpace.s6,
          vertical: 1,
        ),
        child: Text(
          label,
          style: OcText.small.copyWith(color: colors.textMuted),
        ),
      ),
    );
  }
}

/// The tags to filter by, in one row that scrolls sideways: pressing one
/// shows only what carries it, pressing it again shows all.
class ActivityTagBar extends StatelessWidget {
  const ActivityTagBar({
    super.key,
    required this.tags,
    required this.selected,
    required this.onSelected,
  });

  final List<String> tags;
  final String? selected;

  /// Null clears the filter.
  final ValueChanged<String?> onSelected;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 30,
    child: ListView.separated(
      scrollDirection: Axis.horizontal,
      itemCount: tags.length,
      separatorBuilder: (_, _) => const SizedBox(width: OcSpace.s6),
      itemBuilder: (context, index) {
        final tag = tags[index];
        final on = selected?.toLowerCase() == tag.toLowerCase();
        final colors = context.oc;
        return Center(
          child: Hoverable(
            onTap: () => onSelected(on ? null : tag),
            semanticLabel: on ? 'Tag $tag, on' : 'Tag $tag',
            focusRadius: BorderRadius.circular(999),
            builder: (context, state) => AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              padding: const EdgeInsets.symmetric(
                horizontal: OcSpace.s10,
                vertical: OcSpace.s4,
              ),
              decoration: BoxDecoration(
                color: on ? colors.text : Colors.transparent,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: on || state.active ? colors.text : colors.border,
                ),
              ),
              child: Text(
                tag,
                style: OcText.small.copyWith(
                  fontWeight: FontWeight.w600,
                  color: on ? colors.chat : colors.textSecondary,
                ),
              ),
            ),
          ),
        );
      },
    ),
  );
}
