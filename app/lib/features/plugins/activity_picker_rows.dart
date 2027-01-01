import 'package:flutter/material.dart';

import 'package:opencord/core/model/plugins.dart';
import 'package:opencord/features/plugins/activity_picker_parts.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/ellipsis_text.dart';
import 'package:opencord/ui/widgets/hoverable.dart';
import 'package:opencord/ui/widgets/section_label.dart';

/// Design 1, Rows: every activity a row, under its plugin's name. The icon,
/// what it is, and what pressing does; one press starts it, with no choosing
/// first and no buttons at the bottom.
class ActivityRows extends StatefulWidget {
  const ActivityRows({super.key, required this.choices, required this.onPick});

  final ActivityChoices choices;
  final ValueChanged<PluginActivity> onPick;

  /// Above this many, a search field shows.
  static const searchFrom = 6;

  @override
  State<ActivityRows> createState() => _ActivityRowsState();
}

class _ActivityRowsState extends State<ActivityRows> {
  final _query = TextEditingController();

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final choices = widget.choices;
    final shown = choices.matching(_query.text);
    final groups = groupByPlugin(shown);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (choices.activities.length >= ActivityRows.searchFrom) ...[
          ActivitySearchField(
            controller: _query,
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) {
              final first = choices
                  .matching(_query.text)
                  .where(choices.enabled)
                  .firstOrNull;
              if (first != null) widget.onPick(first);
            },
          ),
          const SizedBox(height: OcSpace.s8),
        ],
        Flexible(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 400),
            child: shown.isEmpty
                ? ActivityNoMatch(query: _query.text)
                : ListView(
                    shrinkWrap: true,
                    children: [
                      for (final (index, (plugin, activities))
                          in groups.indexed) ...[
                        SectionLabel(
                          plugin,
                          padding: EdgeInsets.only(
                            top: index == 0 ? OcSpace.s4 : OcSpace.s16,
                            bottom: OcSpace.s4,
                          ),
                        ),
                        for (final activity in activities)
                          _Row(
                            choices: choices,
                            activity: activity,
                            onTap: choices.enabled(activity)
                                ? () => widget.onPick(activity)
                                : null,
                          ),
                      ],
                    ],
                  ),
          ),
        ),
        if (choices.full) const ActivityFullNote(),
      ],
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({
    required this.choices,
    required this.activity,
    required this.onTap,
  });

  final ActivityChoices choices;
  final PluginActivity activity;

  /// Null when this one can't start now.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final running = choices.isRunning(activity);
    return Hoverable(
      onTap: onTap,
      cursor: onTap != null
          ? SystemMouseCursors.click
          : SystemMouseCursors.basic,
      semanticLabel: running ? '${activity.name}, running' : activity.name,
      focusRadius: BorderRadius.circular(OcRadius.row),
      builder: (context, state) => Opacity(
        opacity: onTap != null ? 1 : 0.4,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: OcSpace.s8),
          child: Row(
            children: [
              ActivityArt(server: choices.server, activity: activity, size: 44),
              const SizedBox(width: OcSpace.s12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: EllipsisText(
                            activity.name,
                            style: OcText.bodyStrong.copyWith(
                              color: colors.text,
                            ),
                          ),
                        ),
                        if (running) ...[
                          const SizedBox(width: OcSpace.s8),
                          const ActivityRunningMark(),
                        ],
                      ],
                    ),
                    if (activity.description.isNotEmpty)
                      EllipsisText(
                        activity.description,
                        style: OcText.small.copyWith(
                          color: colors.textSecondary,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: OcSpace.s12),
              ActivityActionPill(
                label: choices.actionOf(activity),
                active: state.active,
                enabled: onTap != null,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
