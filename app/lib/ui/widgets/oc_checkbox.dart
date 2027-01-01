import 'package:flutter/widgets.dart';
import 'package:opencord_blocks/opencord_blocks.dart';

import 'package:opencord/ui/theme/oc_colors.dart';

/// The app's checkbox square. The row around it takes the press.
class OcCheckbox extends StatelessWidget {
  const OcCheckbox({super.key, required this.value, this.enabled = true});

  final bool value;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    return Opacity(
      opacity: enabled ? 1 : 0.5,
      child: TickBox(
        value: value,
        fill: colors.accent,
        mark: colors.onAccent,
        border: colors.textMuted,
      ),
    );
  }
}
