import 'package:flutter/material.dart';

import 'package:opencord/core/model/plugins.dart';
import 'package:opencord/features/plugins/activity_picker.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_text.dart';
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

  /// The activities whose name, plugin or description has [query] in it.
  List<PluginActivity> matching(String query) {
    final words = query.toLowerCase().split(' ').where((w) => w.isNotEmpty);
    if (words.isEmpty) return activities;
    return [
      for (final activity in activities)
        if (words.every(
          (word) =>
              activity.name.toLowerCase().contains(word) ||
              activity.pluginName.toLowerCase().contains(word) ||
              activity.description.toLowerCase().contains(word),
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
  const ActivityNoMatch({super.key, required this.query});

  final String query;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: OcSpace.s24),
    child: Center(
      child: Text(
        'No activity matches "$query".',
        style: OcText.small.copyWith(color: context.oc.textMuted),
      ),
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

/// A pill that says what pressing does ("Start" or "Open"): filled while
/// [active], the row or card under the pointer or the keyboard.
class ActivityActionPill extends StatelessWidget {
  const ActivityActionPill({
    super.key,
    required this.label,
    required this.active,
    this.enabled = true,
  });

  final String label;
  final bool active;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final filled = active && enabled;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      padding: const EdgeInsets.symmetric(
        horizontal: OcSpace.s12,
        vertical: OcSpace.s6,
      ),
      decoration: BoxDecoration(
        color: filled ? colors.text : Colors.transparent,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: filled ? colors.text : colors.border),
      ),
      child: Text(
        label,
        style: OcText.small.copyWith(
          fontWeight: FontWeight.w600,
          color: filled ? colors.chat : colors.textSecondary,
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
