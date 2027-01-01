import 'package:flutter/material.dart';

import '../radio_dot.dart';
import '../tick_box.dart';
import '../view.dart';
import 'touch.dart';

/// `checkbox` (design §12.2): square check toggle with optional label.
final checkboxBlock = BlockRenderer(_checkbox);

/// `switch` (design §12.2): pill toggle switch with optional label.
final switchBlock = BlockRenderer(_switch);

/// `radio` (design §12.2): circular radio button with optional label.
final radioBlock = BlockRenderer(_radio);

Widget _checkbox(BlockBuild b) {
  final props = b.props;
  final value = props['value'] == true;
  final text = props['text'] as String?;
  final disabled = props['disabled'] == true;
  final theme = b.theme;
  final interactive = !disabled;

  final box = TickBox(
    value: value,
    fill: theme.colors['accent']!,
    mark: theme.colors['on_accent']!,
    border: theme.colors['text_muted']!,
  );

  return _wrapToggle(
    b: b,
    control: box,
    text: text,
    disabled: disabled,
    interactive: interactive,
    onTap: () => b.send('change', {'value': !value}),
  );
}

Widget _switch(BlockBuild b) {
  final props = b.props;
  final value = props['value'] == true;
  final text = props['text'] as String?;
  final disabled = props['disabled'] == true;
  final theme = b.theme;
  final interactive = !disabled;

  final track = AnimatedContainer(
    duration: const Duration(milliseconds: 150),
    width: 38,
    height: 22,
    padding: const EdgeInsets.all(2),
    decoration: BoxDecoration(
      color: value ? theme.colors['accent']! : theme.colors['selected']!,
      borderRadius: BorderRadius.circular(11),
      border: Border.all(color: theme.colors['border']!, width: 1),
    ),
    child: AnimatedAlign(
      duration: const Duration(milliseconds: 150),
      alignment: value ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        width: 16,
        height: 16,
        decoration: BoxDecoration(
          color: value
              ? theme.colors['on_accent']!
              : theme.colors['text_secondary']!,
          shape: BoxShape.circle,
        ),
      ),
    ),
  );

  return _wrapToggle(
    b: b,
    control: track,
    text: text,
    disabled: disabled,
    interactive: interactive,
    onTap: () => b.send('change', {'value': !value}),
  );
}

Widget _radio(BlockBuild b) {
  final props = b.props;
  final value = props['value'] == true;
  final text = props['text'] as String?;
  final disabled = props['disabled'] == true;
  final theme = b.theme;
  final interactive = !disabled;

  final circle = RadioDot(
    value: value,
    dot: theme.colors['accent']!,
    border: theme.colors['text_muted']!,
  );

  return _wrapToggle(
    b: b,
    control: circle,
    text: text,
    disabled: disabled,
    interactive: interactive,
    onTap: () {
      if (!value) b.send('change', {'value': true});
    },
  );
}

Widget _wrapToggle({
  required BlockBuild b,
  required Widget control,
  required String? text,
  required bool disabled,
  required bool interactive,
  required VoidCallback onTap,
}) {
  Widget row = control;
  if (text != null && text.isNotEmpty) {
    row = Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        control,
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            text,
            style: TextStyle(
              fontFamily: b.theme.text.fontFamily ?? 'Inter',
              fontSize: 14,
              color: b.theme.colors['text']!,
            ),
          ),
        ),
      ],
    );
  }

  if (disabled) {
    row = Opacity(opacity: 0.5, child: row);
  }

  return MouseRegion(
    cursor: interactive ? SystemMouseCursors.click : MouseCursor.defer,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: interactive && b.node.handles('change') ? onTap : null,
      child: touchTarget(b.theme, row),
    ),
  );
}
