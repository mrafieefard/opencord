import 'package:flutter/material.dart';

import 'package:opencord/core/settings/local_prefs.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/section_label.dart';
import 'package:opencord/ui/widgets/oc_slider.dart';
import 'package:opencord/ui/widgets/rolling_text.dart';

/// A volume, labelled, with its percentage: a microphone's or speakers',
/// up to [AudioSettings.maxVolume], or another's up to [max].
class VolumeSlider extends StatelessWidget {
  const VolumeSlider({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    this.max = AudioSettings.maxVolume,
  });

  final String label;
  final int value;
  final ValueChanged<int> onChanged;
  final int max;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: SectionLabel(label)),
            RollingText(
              '$value%',
              style: OcText.small.copyWith(color: colors.textSecondary),
            ),
          ],
        ),
        const SizedBox(height: OcSpace.s6),
        OcSlider(
          value: value.toDouble(),
          max: max.toDouble(),
          divisions: max,
          semanticFormatterCallback: (value) => '${value.round()}%',
          onChanged: (value) => onChanged(value.round()),
        ),
      ],
    );
  }
}
