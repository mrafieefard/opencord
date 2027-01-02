import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:opencord/core/model/plugins.dart';
import 'package:opencord/features/plugins/activity_picker_parts.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/ellipsis_text.dart';
import 'package:opencord/ui/widgets/hoverable.dart';
import 'package:opencord/ui/widgets/oc_button.dart';
import 'package:opencord/ui/widgets/section_label.dart';

/// Design 3, Spotlight: the list on the left, the one chosen on the right in
/// the shape of its window, with what it is and whether it runs. Up and Down
/// choose, Enter starts it; a search on top.
class ActivitySpotlight extends StatefulWidget {
  const ActivitySpotlight({
    super.key,
    required this.choices,
    required this.onPick,
  });

  final ActivityChoices choices;
  final ValueChanged<PluginActivity> onPick;

  @override
  State<ActivitySpotlight> createState() => _ActivitySpotlightState();
}

class _ActivitySpotlightState extends State<ActivitySpotlight> {
  final _query = TextEditingController();

  /// The tag the list is cut to, or null for all.
  String? _tag;

  /// The one chosen: its plugin and key.
  (String, String)? _chosen;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  PluginActivity? _current(List<PluginActivity> shown) {
    final choices = widget.choices;
    return shown
            .where((a) => (a.pluginId, a.activityKey) == _chosen)
            .firstOrNull ??
        shown.where(choices.enabled).firstOrNull ??
        shown.firstOrNull;
  }

  void _move(List<PluginActivity> shown, int by) {
    if (shown.isEmpty) return;
    final current = _current(shown);
    final index = current == null ? 0 : shown.indexOf(current);
    final next = shown[(index + by).clamp(0, shown.length - 1)];
    setState(() => _chosen = (next.pluginId, next.activityKey));
  }

  KeyEventResult _key(List<PluginActivity> shown, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      _move(shown, 1);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      _move(shown, -1);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final choices = widget.choices;
    final shown = choices.matching(_query.text, tag: _tag);
    final current = _current(shown);
    // Read when pressed, not when drawn: what was typed since counts.
    void start() {
      final now = _current(choices.matching(_query.text, tag: _tag));
      if (now != null && choices.enabled(now)) widget.onPick(now);
    }

    return Focus(
      canRequestFocus: false,
      onKeyEvent: (_, event) => _key(shown, event),
      child: SizedBox(
        height: 380,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: 240,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ActivitySearchField(
                    controller: _query,
                    onChanged: (_) => setState(() {}),
                    onSubmitted: (_) => start(),
                  ),
                  const SizedBox(height: OcSpace.s8),
                  if (choices.filterable) ...[
                    ActivityTagBar(
                      tags: choices.tags,
                      selected: _tag,
                      onSelected: (tag) => setState(() => _tag = tag),
                    ),
                    const SizedBox(height: OcSpace.s8),
                  ],
                  Expanded(
                    child: shown.isEmpty
                        ? ActivityNoMatch(query: _query.text, tag: _tag)
                        : ListView(
                            children: [
                              for (final (index, (plugin, activities))
                                  in groupByPlugin(shown).indexed) ...[
                                SectionLabel(
                                  plugin,
                                  padding: EdgeInsets.only(
                                    top: index == 0 ? OcSpace.s4 : OcSpace.s12,
                                    bottom: OcSpace.s4,
                                  ),
                                ),
                                for (final activity in activities)
                                  _ListItem(
                                    choices: choices,
                                    activity: activity,
                                    selected: activity == current,
                                    onTap: () => setState(
                                      () => _chosen = (
                                        activity.pluginId,
                                        activity.activityKey,
                                      ),
                                    ),
                                  ),
                              ],
                            ],
                          ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: OcSpace.s16),
            VerticalDivider(width: 1, color: colors.border),
            const SizedBox(width: OcSpace.s16),
            Expanded(
              child: current == null
                  ? const SizedBox.shrink()
                  : _Detail(
                      choices: choices,
                      activity: current,
                      onStart: choices.enabled(current) ? start : null,
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ListItem extends StatelessWidget {
  const _ListItem({
    required this.choices,
    required this.activity,
    required this.selected,
    required this.onTap,
  });

  final ActivityChoices choices;
  final PluginActivity activity;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final running = choices.isRunning(activity);
    final enabled = choices.enabled(activity);
    return Hoverable(
      onTap: onTap,
      selected: selected,
      semanticLabel: running ? '${activity.name}, running' : activity.name,
      focusRadius: BorderRadius.circular(OcRadius.row),
      builder: (context, state) => Opacity(
        opacity: enabled ? 1 : 0.4,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: selected
                ? colors.selected
                : state.active
                ? colors.hover
                : Colors.transparent,
            borderRadius: BorderRadius.circular(OcRadius.row),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: OcSpace.s6,
              vertical: OcSpace.s6,
            ),
            child: Row(
              children: [
                ActivityArt(
                  server: choices.server,
                  activity: activity,
                  size: 28,
                ),
                const SizedBox(width: OcSpace.s8),
                Expanded(
                  child: EllipsisText(
                    activity.name,
                    style: OcText.body.copyWith(
                      color: colors.text,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                ),
                if (running)
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: colors.text,
                      shape: BoxShape.circle,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Detail extends StatelessWidget {
  const _Detail({
    required this.choices,
    required this.activity,
    required this.onStart,
  });

  final ActivityChoices choices;
  final PluginActivity activity;

  /// Null when this one can't start now.
  final VoidCallback? onStart;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final session = choices.sessionOf(activity);
    final people = session?.viewerIds.length ?? 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AspectRatio(
          aspectRatio: 16 / 9,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(OcRadius.tile),
              border: Border.all(color: colors.border),
            ),
            child: Stack(
              alignment: Alignment.center,
              children: [
                ActivityArt(
                  server: choices.server,
                  activity: activity,
                  size: 64,
                ),
                if (session != null)
                  const Positioned(
                    left: OcSpace.s8,
                    top: OcSpace.s8,
                    child: ActivityRunningMark(),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: OcSpace.s12),
        EllipsisText(
          activity.name,
          style: OcText.title.copyWith(color: colors.text),
        ),
        Text(
          activity.pluginName,
          style: OcText.small.copyWith(color: colors.textMuted),
        ),
        if (activity.tags.isNotEmpty) ...[
          const SizedBox(height: OcSpace.s8),
          ActivityTagChips(tags: activity.tags, max: 5),
        ],
        const SizedBox(height: OcSpace.s8),
        Expanded(
          child: SingleChildScrollView(
            child: Text(
              activity.description.isEmpty
                  ? 'Opens for everyone in the call.'
                  : activity.description,
              style: OcText.body.copyWith(color: colors.textSecondary),
            ),
          ),
        ),
        // Full, only what runs can be opened.
        if (!choices.enabled(activity)) const ActivityFullNote(),
        const SizedBox(height: OcSpace.s8),
        Row(
          children: [
            Expanded(
              child: Text(switch (people) {
                _ when session == null => '',
                0 => 'Running, no one has it open',
                1 => 'Running, 1 person has it open',
                _ => 'Running, $people people have it open',
              }, style: OcText.small.copyWith(color: colors.textMuted)),
            ),
            OcButton.primary(
              label: choices.actionOf(activity),
              onPressed: onStart,
            ),
          ],
        ),
      ],
    );
  }
}
