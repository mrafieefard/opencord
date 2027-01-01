import 'package:flutter/material.dart';
import 'package:opencord_blocks/opencord_blocks.dart';

import 'package:opencord/ui/theme/oc_colors.dart';

/// Every slider in the app: a [PillSlider] in the theme's colours, as wide as
/// the label above it. A regular one has a [track] thick, [height] to the
/// pointer. A [compact] one, for media controls, is thinner and takes the
/// height its place gives it.
class OcSlider extends StatelessWidget {
  const OcSlider({
    super.key,
    required this.value,
    required this.onChanged,
    this.onChangeStart,
    this.onChangeEnd,
    this.min = 0,
    this.max = 1,
    this.divisions,
    this.semanticFormatterCallback,
    this.fill,
    this.track,
  }) : compact = false;

  const OcSlider.compact({
    super.key,
    required this.value,
    required this.onChanged,
    this.onChangeStart,
    this.onChangeEnd,
    this.min = 0,
    this.max = 1,
    this.divisions,
    this.semanticFormatterCallback,
    this.fill,
    this.track,
  }) : compact = true;

  static const height = 28.0, regularTrack = 20.0, compactTrack = 10.0;

  final double value, min, max;
  final int? divisions;
  final ValueChanged<double>? onChanged, onChangeStart, onChangeEnd;
  final SemanticFormatterCallback? semanticFormatterCallback;

  /// In place of the theme's, for a muted slider or one over video.
  final Color? fill, track;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    return PillSlider(
      value: value,
      min: min,
      max: max,
      divisions: divisions,
      onChanged: onChanged,
      onChangeStart: onChangeStart,
      onChangeEnd: onChangeEnd,
      semanticFormatterCallback: semanticFormatterCallback,
      trackHeight: compact ? compactTrack : regularTrack,
      boxHeight: compact ? null : height,
      fill: fill ?? colors.accent,
      track: track ?? colors.selected,
      handle: colors.onAccent,
      disabledFill: colors.textMuted,
      focus: colors.textSecondary,
    );
  }
}
