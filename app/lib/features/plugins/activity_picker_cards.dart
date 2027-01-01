import 'package:flutter/material.dart';

import 'package:opencord/core/model/plugins.dart';
import 'package:opencord/features/plugins/activity_picker_parts.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_motion.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/ellipsis_text.dart';
import 'package:opencord/ui/widgets/hoverable.dart';

/// Design 2, Cinema: every activity a card in the shape of its window (a
/// screen's 16:9), its icon large on the surface, its name and what it is
/// under it. The pointer brings up what pressing does; one press starts it.
class ActivityCards extends StatefulWidget {
  const ActivityCards({super.key, required this.choices, required this.onPick});

  final ActivityChoices choices;
  final ValueChanged<PluginActivity> onPick;

  @override
  State<ActivityCards> createState() => _ActivityCardsState();
}

class _ActivityCardsState extends State<ActivityCards> {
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
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (choices.activities.length > 4) ...[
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
          const SizedBox(height: OcSpace.s12),
        ],
        Flexible(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 440),
            child: shown.isEmpty
                ? ActivityNoMatch(query: _query.text)
                : LayoutBuilder(
                    builder: (context, constraints) {
                      final columns = constraints.maxWidth >= 520 ? 2 : 1;
                      return GridView.builder(
                        shrinkWrap: true,
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: columns,
                          crossAxisSpacing: OcSpace.s12,
                          mainAxisSpacing: OcSpace.s16,
                          // The picture, then two lines.
                          mainAxisExtent:
                              (constraints.maxWidth -
                                      (columns - 1) * OcSpace.s12) /
                                  columns *
                                  9 /
                                  16 +
                              OcSpace.s8 +
                              40,
                        ),
                        itemCount: shown.length,
                        itemBuilder: (context, index) {
                          final activity = shown[index];
                          return _Card(
                            choices: choices,
                            activity: activity,
                            onTap: choices.enabled(activity)
                                ? () => widget.onPick(activity)
                                : null,
                          );
                        },
                      );
                    },
                  ),
          ),
        ),
        if (choices.full) const ActivityFullNote(),
      ],
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({
    required this.choices,
    required this.activity,
    required this.onTap,
  });

  final ActivityChoices choices;
  final PluginActivity activity;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final running = choices.isRunning(activity);
    final subtitle = activity.description.isEmpty
        ? activity.pluginName
        : activity.description;
    return Hoverable(
      onTap: onTap,
      cursor: onTap != null
          ? SystemMouseCursors.click
          : SystemMouseCursors.basic,
      semanticLabel: running ? '${activity.name}, running' : activity.name,
      focusRadius: BorderRadius.circular(OcRadius.tile),
      builder: (context, state) => Opacity(
        opacity: onTap != null ? 1 : 0.4,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: 16 / 9,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.surface,
                  borderRadius: BorderRadius.circular(OcRadius.tile),
                  border: Border.all(
                    color: state.active && onTap != null
                        ? colors.text
                        : colors.border,
                  ),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(OcRadius.tile - 1),
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      ActivityArt(
                        server: choices.server,
                        activity: activity,
                        size: 56,
                      ),
                      if (running)
                        const Positioned(
                          left: OcSpace.s8,
                          top: OcSpace.s8,
                          child: ActivityRunningMark(),
                        ),
                      Positioned.fill(
                        child: AnimatedOpacity(
                          duration: OcMotion.of(context).hover,
                          opacity: state.active && onTap != null ? 1 : 0,
                          child: ColoredBox(
                            color: colors.scrim,
                            child: Center(
                              child: ActivityActionPill(
                                label: choices.actionOf(activity),
                                active: true,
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
            const SizedBox(height: OcSpace.s8),
            EllipsisText(
              activity.name,
              style: OcText.bodyStrong.copyWith(color: colors.text),
            ),
            EllipsisText(
              subtitle,
              style: OcText.small.copyWith(color: colors.textMuted),
            ),
          ],
        ),
      ),
    );
  }
}
