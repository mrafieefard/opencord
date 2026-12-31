import 'package:flutter/material.dart';
import 'package:opencord_blocks/opencord_blocks.dart';

import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_motion.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/hoverable.dart';

/// The app's radio circle. The row around it takes the press, and says with
/// [pressed] that it is being pressed.
class OcRadio extends StatelessWidget {
  const OcRadio({
    super.key,
    required this.value,
    this.enabled = true,
    this.pressed = false,
  });

  final bool value;
  final bool enabled;
  final bool pressed;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    return Opacity(
      opacity: enabled ? 1 : 0.5,
      child: AnimatedScale(
        scale: pressed ? 0.97 : 1,
        duration: OcMotion.of(context).press,
        curve: OcMotion.curve,
        child: RadioDot(
          value: value,
          dot: colors.accent,
          border: colors.textMuted,
        ),
      ),
    );
  }
}

/// One choice among a few, a radio before each: expiry times, use limits,
/// settings with a few values. Tabs and filters are [ChoiceChips].
class OcRadioGroup<T> extends StatelessWidget {
  const OcRadioGroup({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
    this.iconOf,
    this.isEnabled,
  });

  final List<(T, String)> options;

  /// The chosen option; none of them when it is not among [options].
  final T? value;
  final ValueChanged<T> onChanged;

  /// An icon before an option's label, when it has one.
  final IconData? Function(T option)? iconOf;

  /// Options that cannot be picked are shown muted; all can by default.
  final bool Function(T option)? isEnabled;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    return Wrap(
      spacing: OcSpace.s16,
      runSpacing: OcSpace.s4,
      children: [
        for (final (option, label) in options)
          _option(context, colors, option, label),
      ],
    );
  }

  Widget _option(
    BuildContext context,
    OcColors colors,
    T option,
    String label,
  ) {
    final enabled = isEnabled?.call(option) ?? true;
    final chosen = option == value;
    return Semantics(
      inMutuallyExclusiveGroup: true,
      checked: chosen,
      child: Hoverable(
        onTap: enabled ? () => onChanged(option) : null,
        button: false,
        semanticLabel: label,
        focusRadius: BorderRadius.circular(6),
        builder: (context, state) => Padding(
          padding: const EdgeInsets.symmetric(vertical: OcSpace.s6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              OcRadio(value: chosen, enabled: enabled, pressed: state.pressed),
              const SizedBox(width: OcSpace.s8),
              if (iconOf?.call(option) case final icon?) ...[
                Icon(icon, size: 14, color: colors.textSecondary),
                const SizedBox(width: OcSpace.s4),
              ],
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: OcText.body.copyWith(
                    color: enabled ? colors.text : colors.textMuted,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
