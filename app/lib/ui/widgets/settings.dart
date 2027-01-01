import 'package:flutter/material.dart';

import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_motion.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/hoverable.dart';
import 'package:opencord/ui/widgets/oc_radio.dart';
import 'package:opencord/ui/widgets/oc_switch.dart';
import 'package:opencord/ui/widgets/section_label.dart';
import 'package:opencord/ui/widgets/settings_outline.dart';
import 'package:opencord/ui/widgets/oc_slider.dart';
import 'package:opencord/ui/widgets/rolling_text.dart';

/// Tells a row that it is in a [SettingsSection]'s box.
class _InSection extends InheritedWidget {
  const _InSection({required super.child});

  @override
  bool updateShouldNotify(_InSection old) => false;
}

/// The space at a row's sides: inside a section, clear of its border; on its
/// own, none, so that the row lines up with whatever is above and below it.
double _sideOf(BuildContext context) =>
    context.dependOnInheritedWidgetOfExactType<_InSection>() == null
    ? 0
    : OcSpace.s16;

/// A bordered group of settings rows separated by dividers (§8).
class SettingsSection extends StatelessWidget {
  const SettingsSection({
    super.key,
    required this.children,
    this.title,
    this.titleLeading,
    this.footer,
  });

  final String? title;

  /// A small icon before the title.
  final Widget? titleLeading;
  final String? footer;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final section = _build(context);
    // A heading of the page, unless it sits in another section's box.
    final heading = title;
    if (heading == null ||
        context.getInheritedWidgetOfExactType<_InSection>() != null) {
      return section;
    }
    return OutlineHeading(title: heading, child: section);
  }

  Widget _build(BuildContext context) {
    final colors = context.oc;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (title != null)
          Row(
            children: [
              if (titleLeading case final leading?)
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: OcSpace.s8),
                  child: leading,
                ),
              Expanded(
                child: SectionLabel(
                  title!,
                  padding: const EdgeInsets.only(left: 4, bottom: OcSpace.s8),
                ),
              ),
            ],
          ),
        DecoratedBox(
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(OcRadius.section),
            border: Border.all(color: colors.border),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(OcRadius.section - 1),
            child: _InSection(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < children.length; i++) ...[
                    if (i > 0) Divider(height: 1, color: colors.border),
                    children[i],
                  ],
                ],
              ),
            ),
          ),
        ),
        if (footer != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, OcSpace.s8, 4, 0),
            child: Text(
              footer!,
              style: OcText.small.copyWith(color: colors.textMuted),
            ),
          ),
      ],
    );
  }
}

/// A row with a title, optional subtitle and something on the right.
/// Tappable rows get a chevron unless they bring their own trailing widget.
/// Outside a section it has no space at its sides and no hover fill.
class SettingsRow extends StatelessWidget {
  const SettingsRow({
    super.key,
    required this.title,
    this.subtitle,
    this.icon,
    this.trailing,
    this.onTap,
    this.mono = false,
    this.toggled,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;
  final Widget? trailing;
  final VoidCallback? onTap;

  /// For a switch row: whether it is on.
  final bool? toggled;

  /// Shows the subtitle in the mono face, for fingerprints and addresses.
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    // A row that is itself the control speaks for its content, subtitle
    // included; otherwise what is in it (buttons too) is read as it is.
    final control = onTap != null || toggled != null;
    final side = _sideOf(context);
    final boxed = side > 0;
    return Hoverable(
      onTap: onTap,
      focusRadius: boxed
          ? BorderRadius.zero
          : BorderRadius.circular(OcRadius.row),
      semanticLabel: control ? [title, ?subtitle].join('\n') : null,
      toggled: toggled,
      cursor: SystemMouseCursors.basic,
      builder: (context, state) => AnimatedContainer(
        duration: OcMotion.of(context).hover,
        constraints: const BoxConstraints(minHeight: 52),
        padding: EdgeInsets.symmetric(horizontal: side, vertical: OcSpace.s10),
        color: boxed && onTap != null && state.active ? colors.hover : null,
        child: Row(
          children: [
            if (icon != null) ...[
              Icon(icon, size: OcSize.iconRow, color: colors.textSecondary),
              const SizedBox(width: OcSpace.s12),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(title, style: OcText.body.copyWith(color: colors.text)),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle!,
                      style: (mono ? OcText.mono : OcText.small).copyWith(
                        color: colors.textMuted,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (trailing != null) ...[
              const SizedBox(width: OcSpace.s12),
              // Its own node, so a button there is not lost in the row.
              if (control)
                trailing!
              else
                Semantics(container: true, child: trailing),
            ] else if (onTap != null)
              Icon(
                OcIcons.chevronRight,
                size: OcSize.iconRow,
                color: colors.textMuted,
              ),
          ],
        ),
      ),
    );
  }
}

class SettingsSwitchRow extends StatelessWidget {
  const SettingsSwitchRow({
    super.key,
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
    this.icon,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    return SettingsRow(
      title: title,
      subtitle: subtitle,
      icon: icon,
      onTap: onChanged == null ? null : () => onChanged!(!value),
      toggled: value,
      trailing: ExcludeSemantics(
        child: OcSwitch(value: value, onChanged: onChanged),
      ),
    );
  }
}

@immutable
class ChoiceCardOption<T> {
  const ChoiceCardOption({
    required this.value,
    required this.label,
    this.description,
    this.icon,
    this.preview,
  });

  final T value;
  final String label;
  final String? description;
  final IconData? icon;

  /// A picture of the choice, like a miniature of a theme.
  final Widget? preview;
}

/// Mutually exclusive cards; the chosen one has a 1.5 px text-colored
/// border (§4.11, §8.1).
class SettingsChoiceCards<T> extends StatelessWidget {
  const SettingsChoiceCards({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
  });

  final List<ChoiceCardOption<T>> options;
  final T value;
  final ValueChanged<T>? onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final motion = OcMotion.of(context);
    // Every card as tall as the tallest, whatever its text.
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < options.length; i++) ...[
            if (i > 0) const SizedBox(width: OcSpace.s12),
            Expanded(
              child: Semantics(
                inMutuallyExclusiveGroup: true,
                checked: options[i].value == value,
                child: Hoverable(
                  onTap: onChanged == null
                      ? null
                      : () => onChanged!(options[i].value),
                  focusRadius: BorderRadius.circular(OcRadius.section),
                  semanticLabel: options[i].label,
                  builder: (context, state) {
                    final option = options[i];
                    final chosen = option.value == value;
                    return AnimatedContainer(
                      duration: motion.hover,
                      padding: const EdgeInsets.all(OcSpace.s12),
                      decoration: BoxDecoration(
                        color: state.active ? colors.hover : colors.surface,
                        borderRadius: BorderRadius.circular(OcRadius.section),
                        border: Border.all(
                          color: chosen ? colors.text : colors.border,
                          width: chosen ? 1.5 : 1,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (option.preview != null) ...[
                            option.preview!,
                            const SizedBox(height: OcSpace.s10),
                          ],
                          Row(
                            children: [
                              if (option.icon != null) ...[
                                Icon(
                                  option.icon,
                                  size: OcSize.iconRow,
                                  color: chosen
                                      ? colors.text
                                      : colors.textSecondary,
                                ),
                                const SizedBox(width: OcSpace.s8),
                              ],
                              Expanded(
                                child: Text(
                                  option.label,
                                  style:
                                      (chosen ? OcText.bodyStrong : OcText.body)
                                          .copyWith(color: colors.text),
                                ),
                              ),
                              const SizedBox(width: OcSpace.s8),
                              OcRadio(value: chosen, pressed: state.pressed),
                            ],
                          ),
                          if (option.description != null) ...[
                            const SizedBox(height: 2),
                            Text(
                              option.description!,
                              style: OcText.small.copyWith(
                                color: colors.textMuted,
                              ),
                            ),
                          ],
                        ],
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// A whole-number slider with its value shown beside the title.
class SettingsSliderRow extends StatelessWidget {
  const SettingsSliderRow({
    super.key,
    required this.title,
    required this.value,
    required this.min,
    required this.max,
    required this.shown,
    required this.onChanged,
    this.step = 1,
  });

  final String title;
  final int value;
  final int min;
  final int max;
  final int step;
  final String shown;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final side = _sideOf(context);
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: side, vertical: OcSpace.s12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: OcText.body.copyWith(color: colors.text),
                ),
              ),
              RollingText(
                shown,
                style: OcText.small.copyWith(color: colors.textSecondary),
              ),
            ],
          ),
          const SizedBox(height: OcSpace.s6),
          OcSlider(
            value: value.clamp(min, max).toDouble(),
            min: min.toDouble(),
            max: max.toDouble(),
            divisions: (max - min) ~/ step,
            semanticFormatterCallback: (_) => shown,
            onChanged: (raw) => onChanged(raw.round()),
          ),
        ],
      ),
    );
  }
}

/// A titled control inside a settings section.
class SettingsField extends StatelessWidget {
  const SettingsField({super.key, required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final side = _sideOf(context);
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: side, vertical: OcSpace.s16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: OcText.body.copyWith(color: colors.text)),
          const SizedBox(height: OcSpace.s8),
          child,
        ],
      ),
    );
  }
}
