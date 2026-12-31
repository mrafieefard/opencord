import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:opencord/core/model/hosting.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/oc_button.dart';
import 'package:opencord/ui/widgets/oc_switch.dart';
import 'package:opencord/ui/widgets/oc_text_field.dart';
import 'package:opencord/ui/widgets/settings.dart';

/// One of the server's settings on a page: [key] says which, the rest is
/// what the member reads. The setting's kind, limits and state come from
/// the server.
@immutable
class HostingRow {
  const HostingRow({
    required this.key,
    required this.title,
    this.subtitle,
    this.unit,
  });

  final String key;
  final String title;
  final String? subtitle;

  /// Shown after a number: `ms`, `MB`, `days`.
  final String? unit;
}

/// Asked before a change is made; false leaves the setting as it was.
typedef HostingConfirm =
    Future<bool> Function(
      BuildContext context,
      HostingSetting setting,
      String value,
    );

/// A setting's row: a switch, a number or a text, with the line saying who
/// holds it when the server's environment does, `Restart needed` when the
/// saved value waits for a restart, and Reset when it isn't the default.
class HostingTile extends StatelessWidget {
  const HostingTile({
    super.key,
    required this.row,
    required this.setting,
    required this.value,
    required this.onChanged,
    required this.onReset,
    this.confirm,
    this.reserveUnit = false,
  });

  final HostingRow row;
  final HostingSetting setting;

  /// What the row shows: the edit, or what is saved.
  final String value;
  final ValueChanged<String> onChanged;
  final VoidCallback onReset;
  final HostingConfirm? confirm;

  /// Keeps the room of a unit when this row has none, so the numbers of
  /// a section end at the same edge.
  final bool reserveUnit;

  static const _unitWidth = 56.0;
  static const _numberWidth = 96.0;
  static const _textWidth = 200.0;

  bool get _locked => setting.lockedBy != null;

  Future<void> _toggle(BuildContext context, bool on) async {
    final next = '$on';
    if (confirm != null && !await confirm!(context, setting, next)) return;
    if (!context.mounted) return;
    onChanged(next);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final subtitle = switch (setting.lockedBy) {
      final name? => "Set by the server's environment ($name).",
      null => row.subtitle,
    };
    final reset = !_locked && value != setting.defaultValue
        ? [
            OcButton.ghost(label: 'Reset', dense: true, onPressed: onReset),
            const SizedBox(width: OcSpace.s8),
          ]
        : const <Widget>[];
    final tile = switch (setting.kind) {
      HostingKind.toggle => _switchRow(context, subtitle, reset),
      _ => SettingsRow(
        title: row.title,
        subtitle: subtitle,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ...reset,
            SizedBox(
              width: setting.kind == HostingKind.text
                  ? _textWidth
                  : _numberWidth,
              child: Opacity(
                opacity: _locked ? 0.5 : 1,
                child: HostingField(
                  value: value,
                  label: row.title,
                  numeric: setting.kind != HostingKind.text,
                  enabled: !_locked,
                  hint: setting.kind == HostingKind.optionalNumber
                      ? 'Not set'
                      : null,
                  onChanged: onChanged,
                ),
              ),
            ),
            if (row.unit case final unit?) ...[
              const SizedBox(width: OcSpace.s8),
              SizedBox(
                width: _unitWidth,
                child: Text(
                  unit,
                  style: OcText.small.copyWith(color: colors.textSecondary),
                ),
              ),
            ] else if (reserveUnit && setting.kind != HostingKind.text)
              const SizedBox(width: OcSpace.s8 + _unitWidth),
          ],
        ),
      ),
    };
    if (!setting.restartNeeded) return tile;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        tile,
        // Up under the subtitle, past the row's own bottom padding.
        Transform.translate(
          offset: const Offset(0, -OcSpace.s8),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(OcSpace.s16, 0, OcSpace.s16, 2),
            child: Text(
              'Restart needed',
              style: OcText.small.copyWith(color: colors.textSecondary),
            ),
          ),
        ),
      ],
    );
  }

  Widget _switchRow(
    BuildContext context,
    String? subtitle,
    List<Widget> reset,
  ) {
    final on = value == 'true';
    return SettingsRow(
      title: row.title,
      subtitle: subtitle,
      onTap: _locked ? null : () => _toggle(context, !on),
      toggled: on,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ...reset,
          ExcludeSemantics(
            child: OcSwitch(
              value: on,
              onChanged: _locked ? null : (next) => _toggle(context, next),
            ),
          ),
        ],
      ),
    );
  }
}

/// A text or number field whose controller lives here and takes [value]
/// only when it changed from outside (Reset, Discard, another admin): a
/// controller set on every build would move the caret on every key.
class HostingField extends StatefulWidget {
  const HostingField({
    super.key,
    required this.value,
    required this.label,
    required this.onChanged,
    this.numeric = false,
    this.enabled = true,
    this.hint,
  });

  final String value;
  final String label;
  final ValueChanged<String> onChanged;

  /// Digits only: the server says when the number is out of range.
  final bool numeric;
  final bool enabled;
  final String? hint;

  @override
  State<HostingField> createState() => _HostingFieldState();
}

class _HostingFieldState extends State<HostingField> {
  late final _controller = TextEditingController(text: widget.value);

  @override
  void didUpdateWidget(HostingField old) {
    super.didUpdateWidget(old);
    if (widget.value != old.value && widget.value != _controller.text) {
      _controller.text = widget.value;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => OcTextField(
    controller: _controller,
    semanticLabel: widget.label,
    hint: widget.hint,
    enabled: widget.enabled,
    readOnly: !widget.enabled,
    keyboardType: widget.numeric ? TextInputType.number : null,
    inputFormatters: widget.numeric
        ? [FilteringTextInputFormatter.digitsOnly]
        : null,
    onChanged: widget.onChanged,
  );
}
