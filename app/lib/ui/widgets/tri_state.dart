import 'package:flutter/material.dart';

import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_motion.dart';
import 'package:opencord/ui/widgets/hoverable.dart';

/// What a channel overwrite says about one permission.
enum TriState {
  deny('Deny', OcIcons.close),
  inherit('Inherit', OcIcons.remove),
  allow('Allow', OcIcons.check);

  const TriState(this.label, this.icon);

  final String label;
  final IconData icon;
}

/// Deny · Inherit · Allow as ✕ / – / ✓ in one joined group (§8.2): a chosen
/// Deny or Allow is inverted, so what is set stands out from what is
/// inherited. [enabled] says which segments can be chosen.
class TriStateControl extends StatelessWidget {
  const TriStateControl({
    super.key,
    required this.value,
    required this.onChanged,
    this.enabled = const {TriState.deny, TriState.inherit, TriState.allow},
    this.label,
  });

  final TriState value;
  final ValueChanged<TriState>? onChanged;
  final Set<TriState> enabled;

  /// What the control is about, for screen readers.
  final String? label;

  static const double _radius = 8;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    Color fill(TriState state) =>
        state == TriState.inherit ? colors.selected : colors.accent;
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(_radius),
        border: Border.all(color: colors.border),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(_radius - 1),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final state in TriState.values) ...[
              if (state.index > 0)
                SizedBox(
                  width: 1,
                  height: 28,
                  child: ColoredBox(color: colors.border),
                ),
              Opacity(
                opacity: onChanged == null || enabled.contains(state)
                    ? 1
                    : 0.35,
                child: Hoverable(
                  onTap: onChanged == null || !enabled.contains(state)
                      ? null
                      : () => onChanged!(state),
                  semanticLabel: label == null
                      ? state.label
                      : '${state.label} $label',
                  selected: state == value,
                  focusRadius: BorderRadius.circular(_radius - 1),
                  builder: (context, hover) {
                    final chosen = state == value;
                    return AnimatedContainer(
                      duration: OcMotion.of(context).hover,
                      width: 34,
                      height: 28,
                      color: chosen
                          ? fill(state)
                          : hover.active
                          ? colors.hover
                          : fill(state).withValues(alpha: 0),
                      child: Icon(
                        state.icon,
                        size: 16,
                        color: !chosen
                            ? colors.textMuted
                            : state == TriState.inherit
                            ? colors.text
                            : colors.onAccent,
                      ),
                    );
                  },
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
