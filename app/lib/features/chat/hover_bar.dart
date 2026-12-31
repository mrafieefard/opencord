import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:opencord/ui/emoji/emoji.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/theme/oc_theme.dart';
import 'package:opencord/ui/widgets/hoverable.dart';
import 'package:opencord/ui/widgets/oc_icon_button.dart';
import 'package:opencord/ui/widgets/popover.dart';

/// The small bar on a hovered message (§4.5, Discord): recent reactions ·
/// React · Edit · Reply · More, each only when given. While Shift is held,
/// Pin, Copy text, Copy link and Copy ID come before them, and Delete takes
/// More's place. Each callback gets the button's global rectangle to anchor
/// to.
///
/// The bar names the hovered button itself instead of using tooltips: a
/// tooltip is an overlay of its own, and nested inside the bar's overlay it
/// breaks when the message disappears under the pointer.
class HoverActionBar extends StatefulWidget {
  const HoverActionBar({
    super.key,
    this.recent = const [],
    this.onQuickReact,
    this.onReact,
    this.onEdit,
    this.onReply,
    this.pinned = false,
    this.onPin,
    this.onCopyText,
    this.onCopyLink,
    this.onCopyId,
    this.onDelete,
    this.onMore,
  });

  /// The emoji used lately, one button each before React.
  final List<String> recent;
  final ValueChanged<String>? onQuickReact;
  final ValueChanged<Rect>? onReact;
  final VoidCallback? onEdit;
  final VoidCallback? onReply;

  /// Whether the message is pinned, for the name of [onPin].
  final bool pinned;

  // Only with Shift held.
  final VoidCallback? onPin;
  final VoidCallback? onCopyText;
  final VoidCallback? onCopyLink;
  final VoidCallback? onCopyId;
  final VoidCallback? onDelete;
  final ValueChanged<Rect>? onMore;

  /// How many buttons the bar shows without Shift.
  int get buttons =>
      (onQuickReact == null ? 0 : recent.length) +
      [onReact, onEdit, onReply, onMore].nonNulls.length;

  /// How wide the bar is with [buttons] buttons.
  static double widthFor(int buttons) =>
      buttons * OcSize.hitCompact + 2 * OcSpace.s2 + 2;

  static const double height = OcSize.hitCompact + 2 * OcSpace.s2 + 2;

  /// How far the bar reaches over the edge it sits on: half of it, so its
  /// middle is on the highlight's edge.
  static const double overlap = height / 2;

  @override
  State<HoverActionBar> createState() => _HoverActionBarState();
}

/// One button of the bar: an icon, or a reaction's [emoji].
typedef _BarButton = ({
  String label,
  IconData? icon,
  String? emoji,
  ValueChanged<Rect> onTap,
});

class _HoverActionBarState extends State<HoverActionBar> {
  /// The label of the button under the pointer.
  String? _hovered;
  bool _shift = HardwareKeyboard.instance.isShiftPressed;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    super.dispose();
  }

  bool _onKey(KeyEvent event) {
    final shift = HardwareKeyboard.instance.isShiftPressed;
    if (shift != _shift) setState(() => _shift = shift);
    return false;
  }

  @override
  Widget build(BuildContext context) => OcRaised(child: Builder(builder: _bar));

  List<_BarButton> _buttons() {
    _BarButton icon(IconData icon, String label, ValueChanged<Rect> onTap) =>
        (label: label, icon: icon, emoji: null, onTap: onTap);
    return [
      // First, so the bar only grows to the left: no button moves from
      // under the pointer when Shift goes down.
      if (_shift) ...[
        if (widget.onPin case final onPin?)
          icon(
            OcIcons.pushPin,
            widget.pinned ? 'Unpin' : 'Pin',
            (_) => onPin(),
          ),
        if (widget.onCopyText case final onCopyText?)
          icon(OcIcons.contentCopy, 'Copy text', (_) => onCopyText()),
        if (widget.onCopyLink case final onCopyLink?)
          icon(OcIcons.link, 'Copy message link', (_) => onCopyLink()),
        if (widget.onCopyId case final onCopyId?)
          icon(OcIcons.badge, 'Copy message ID', (_) => onCopyId()),
      ],
      if (widget.onQuickReact case final onQuickReact?)
        for (final emoji in widget.recent)
          (
            label: 'React with ${emojiForChar(emoji)?.name ?? emoji}',
            icon: null,
            emoji: emoji,
            onTap: (_) => onQuickReact(emoji),
          ),
      if (widget.onReact case final onReact?)
        icon(OcIcons.addReaction, 'Add reaction', onReact),
      if (widget.onEdit case final onEdit?)
        icon(OcIcons.edit, 'Edit', (_) => onEdit()),
      if (widget.onReply case final onReply?)
        icon(OcIcons.reply, 'Reply', (_) => onReply()),
      // Where More was: whoever may not delete keeps More.
      if (widget.onDelete case final onDelete? when _shift)
        icon(OcIcons.delete, 'Delete', (_) => onDelete())
      else if (widget.onMore case final onMore?)
        icon(OcIcons.moreHoriz, 'More', onMore),
    ];
  }

  Widget _button(BuildContext context, _BarButton button) {
    void tap() => button.onTap(globalRectOf(context));
    if (button.emoji case final emoji?) {
      final colors = context.oc;
      return Hoverable(
        onTap: tap,
        semanticLabel: button.label,
        focusRadius: BorderRadius.circular(8),
        builder: (context, state) => Container(
          width: OcSize.hitCompact,
          height: OcSize.hitCompact,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: state.active ? colors.hover : null,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            emoji,
            style: const TextStyle(
              fontFamily: OcText.emojiFamily,
              fontSize: 16,
            ),
          ),
        ),
      );
    }
    return OcIconButton(
      icon: button.icon!,
      tooltip: button.label,
      showTooltip: false,
      size: OcIconButtonSize.compact,
      onPressed: tap,
    );
  }

  Widget _bar(BuildContext context) {
    final colors = context.oc;
    final buttons = _buttons();
    final at = buttons.indexWhere((button) => button.label == _hovered);
    final hovered = at == -1 ? null : at;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Container(
          padding: const EdgeInsets.all(OcSpace.s2),
          decoration: BoxDecoration(
            color: colors.elevated,
            borderRadius: BorderRadius.circular(OcRadius.menu),
            border: Border.all(color: colors.border),
            boxShadow: OcShadows.menu(colors),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final button in buttons)
                MouseRegion(
                  key: ValueKey(button.label),
                  onEnter: (_) => setState(() => _hovered = button.label),
                  onExit: (_) => setState(() {
                    if (_hovered == button.label) _hovered = null;
                  }),
                  child: Builder(
                    builder: (context) => _button(context, button),
                  ),
                ),
            ],
          ),
        ),
        if (hovered != null)
          Positioned(
            left:
                OcSpace.s2 +
                1 +
                hovered * OcSize.hitCompact +
                OcSize.hitCompact / 2,
            bottom: OcSize.hitCompact + 2 * OcSpace.s2 + 2 + OcSpace.s4,
            child: FractionalTranslation(
              translation: const Offset(-0.5, 0),
              child: IgnorePointer(
                child: ExcludeSemantics(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: OcSpace.s8,
                      vertical: OcSpace.s4,
                    ),
                    decoration: BoxDecoration(
                      color: colors.elevated,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: colors.border),
                    ),
                    child: Text(
                      buttons[hovered].label,
                      maxLines: 1,
                      style: OcText.small.copyWith(color: colors.text),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
