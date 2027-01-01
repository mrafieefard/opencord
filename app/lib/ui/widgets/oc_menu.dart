import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/ui/motion/oc_animated_size.dart';
import 'package:opencord/ui/motion/oc_spring.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_motion.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/hoverable.dart';
import 'package:opencord/ui/widgets/key_hint.dart';
import 'package:opencord/ui/widgets/oc_checkbox.dart';
import 'package:opencord/ui/widgets/oc_radio.dart';
import 'package:opencord/ui/widgets/pop_in.dart';
import 'package:opencord/ui/widgets/popup_route.dart';
import 'package:opencord/ui/widgets/state_icon.dart';

sealed class OcMenuEntry {
  const OcMenuEntry();
}

class OcMenuItem extends OcMenuEntry {
  const OcMenuItem({
    required this.label,
    this.icon,
    this.leading,
    this.shortcut,
    this.onSelected,
    this.checked,
    this.watchChecked,
    this.watchDetail,
    this.watchIcon,
    this.toggle = false,
    this.submenu,
    this.detail,
  });

  final String label;

  /// Under the label, like what a submenu has chosen; up to two lines.
  final String? detail;
  final IconData? icon;
  final Widget? leading;

  /// Shown on the right, in the platform's notation.
  final SingleActivator? shortcut;

  /// Disabled when null (and there is no [submenu]).
  final VoidCallback? onSelected;

  /// A radio on the right, filled when true: one of a set of choices. With
  /// [toggle], a checkbox.
  final bool? checked;

  /// [checked], following what it shows while the menu is open. Choosing
  /// such an item, a toggle or one of a set of choices, leaves the menu open;
  /// [onSelected] reads what it changes when it runs, not when the menu was
  /// opened.
  final bool Function(WidgetRef ref)? watchChecked;

  /// A setting that is on or off by itself, not one of a set of choices:
  /// [checked] shows as a checkbox.
  final bool toggle;

  /// [detail], following what it shows while the menu is open.
  final String Function(WidgetRef ref)? watchDetail;

  /// [icon], following what it shows while the menu is open: a change of
  /// state shows at once, the icon changing with the strike drawn on or off.
  final IconData Function(WidgetRef ref)? watchIcon;
  final List<OcMenuEntry>? submenu;

  bool get enabled => onSelected != null || submenu != null;
}

class OcMenuDivider extends OcMenuEntry {
  const OcMenuDivider();
}

/// Controls that work inside the open menu, such as a slider or toggles
/// that keep it open ([OcMenuToggle]).
class OcMenuCustom extends OcMenuEntry {
  const OcMenuCustom(this.builder);

  final WidgetBuilder builder;
}

/// Opens a context menu at [position] (global). The chosen item runs after
/// the menu has closed, so it can open dialogs of its own. A menu opened by
/// a button keeps clear of the button, or of [anchor] where one says so (a
/// global rectangle). A caller that waits before opening, or whose button has
/// parts, says what opens it with [openers]. A menu over selected text gives
/// the text's node as [keepFocus], and the selection stays.
Future<void> showOcMenu({
  required BuildContext context,
  required Offset position,
  required List<OcMenuEntry> entries,
  double? width,
  Key? key,
  Rect? anchor,
  List<OpenerZone>? openers,
  FocusNode? keepFocus,
}) async {
  final button = anchor ?? Hoverable.tappedRect;
  final action = await pushPopup<VoidCallback>(
    context,
    layout: _MenuLayout(position, button: button),
    // It grows out of its button.
    trigger: button?.center ?? position,
    openers: openers,
    keepFocus: keepFocus,
    builder: (context) => OcMenuPanel(key: key, entries: entries, width: width),
  );
  // The text has its focus back before the item works on its selection.
  if (keepFocus != null) await WidgetsBinding.instance.endOfFrame;
  action?.call();
}

/// The space between a menu and its button, or its submenu.
const double _gap = 4;

/// A menu opened by a button hangs just under it, lined up with the
/// button's outer edge so it opens toward the middle of the window. Any
/// other opens down and to the right of its point. Both turn the other way
/// where they would leave the window.
class _MenuLayout extends OcPopupLayout {
  const _MenuLayout(this.point, {this.button});

  final Offset point;
  final Rect? button;

  @override
  _MenuLayout shifted(Offset by) =>
      _MenuLayout(point + by, button: button?.shift(by));

  /// The button the menu hangs under, when [point] was taken from it; null
  /// for a menu placed elsewhere, as by a right click or above the button.
  Rect? get _under {
    final button = this.button;
    if (button == null) return null;
    final under =
        point.dy >= button.bottom - 1 &&
        point.dx >= button.left - 1 &&
        point.dx <= button.right + 1;
    return under ? button : null;
  }

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.loose(
        constraints.biggest,
      ).deflate(const EdgeInsets.all(popupMargin));

  @override
  Offset getPositionForChild(Size size, Size child) {
    final under = _under;
    var x = point.dx;
    var y = point.dy;
    if (under != null) {
      final rightHalf = under.center.dx > size.width / 2;
      x = rightHalf ? under.right - child.width : under.left;
      if (x < popupMargin) x = under.left;
      y = under.bottom + _gap;
    }
    if (x + child.width > size.width - popupMargin) {
      x = (button?.right ?? point.dx) - child.width;
    }
    if (y + child.height > size.height - popupMargin) {
      final above =
          (button == null ? point.dy : button!.top - _gap) - child.height;
      y = above >= popupMargin
          ? above
          : size.height - popupMargin - child.height;
    }
    return Offset(
      x.clamp(popupMargin, math.max(popupMargin, size.width - child.width)),
      math.max(popupMargin, y),
    );
  }

  @override
  bool shouldRelayout(_MenuLayout old) =>
      old.point != point || old.button != button;
}

/// A submenu beside [menus], the area its parent menus take: to their right,
/// or to their left where there is no room, and never over them.
class _SubmenuLayout extends SingleChildLayoutDelegate {
  const _SubmenuLayout({
    required this.menus,
    required this.item,
    required this.upward,
  });

  final Rect menus;
  final Rect item;

  /// 0 hangs down from the item, 1 stands up from it.
  final double upward;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final room = math.max(
      constraints.maxWidth - popupMargin - menus.right - _gap,
      menus.left - _gap - popupMargin,
    );
    return BoxConstraints.loose(
      Size(math.max(0, room), constraints.maxHeight - 2 * popupMargin),
    );
  }

  @override
  Offset getPositionForChild(Size size, Size child) {
    final right = menus.right + _gap;
    final x = right + child.width <= size.width - popupMargin
        ? right
        : menus.left - _gap - child.width;
    // Level with the item that opens it: downwards from it in the upper half
    // of the window, upwards from it in the lower half.
    const edge = _MenuItemTile.panelPadding + 1;
    var y = lerpDouble(
      item.top - edge,
      item.bottom + edge - child.height,
      upward,
    )!;
    if (y + child.height > size.height - popupMargin) {
      y = size.height - popupMargin - child.height;
    }
    return Offset(math.max(popupMargin, x), math.max(popupMargin, y));
  }

  @override
  bool shouldRelayout(_SubmenuLayout old) =>
      old.menus != menus || old.item != item || old.upward != upward;
}

/// The menu surface. Arrow keys move between items; Enter chooses; Escape
/// or Left (in a submenu) closes. A submenu opens when its item is hovered,
/// and closes with its menu.
class OcMenuPanel extends StatefulWidget {
  const OcMenuPanel({super.key, required this.entries, this.width})
    : _autofocus = true,
      _scope = null,
      _around = null,
      _upward = false,
      _swapped = false;

  const OcMenuPanel._submenu(
    this.entries,
    this._scope,
    this._around,
    this._upward,
    this._swapped,
  ) : width = null,
      _autofocus = false;

  final List<OcMenuEntry> entries;
  final double? width;
  final bool _autofocus;
  final FocusScopeNode? _scope;

  /// The area the menus before this one take.
  final Rect? _around;

  /// A submenu: whether it stands up from its item, and whether it took
  /// another's place.
  final bool _upward;
  final bool _swapped;

  @override
  State<OcMenuPanel> createState() => _OcMenuPanelState();
}

class _OcMenuPanelState extends State<OcMenuPanel> {
  /// How long the pointer rests on an item before its submenu opens.
  static const _openDelay = Duration(milliseconds: 100);

  /// With one open, another item takes over at once, unless the pointer is
  /// on its way into the open one: then only when it stops for this long.
  static const _aimDelay = Duration(milliseconds: 120);

  /// How many pointer places back its direction is read from, and how far
  /// past the submenu's corners still counts as heading into it.
  static const _trailLength = 4;
  static const _aimSlack = 6.0;

  final _submenuScope = FocusScopeNode();
  Timer? _timer;

  /// What takes the open submenu's place, while the pointer may yet reach it.
  VoidCallback? _next;
  final _trail = <Offset>[];

  /// The open submenu's place on screen.
  final _submenuKey = GlobalKey();

  /// Whether it took another's place: then its items fade in.
  bool _swapped = false;

  Size? _window;

  /// The entry whose submenu is open, its row, where it is and where the
  /// menus are.
  int? _open;
  BuildContext? _openTile;
  Rect _openItem = Rect.zero;
  Rect _menus = Rect.zero;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // The menu moves when the window changes size, and its submenu's place
    // with it: close that until it is asked for again.
    final window = MediaQuery.sizeOf(context);
    if (_window != null && _window != window) {
      _forget();
      _open = null;
    }
    _window = window;
  }

  @override
  void didUpdateWidget(OcMenuPanel old) {
    super.didUpdateWidget(old);
    // A submenu stays while its items change for another item's.
    if (identical(old.entries, widget.entries)) return;
    _forget();
    _trail.clear();
    _open = null;
  }

  @override
  void dispose() {
    _timer?.cancel();
    _submenuScope.dispose();
    super.dispose();
  }

  void _openSubmenu(int index, BuildContext item) {
    _forget();
    if (!mounted || !item.mounted) return;
    setState(() {
      _swapped = _open != null;
      _open = index;
      _openTile = item;
      _measure(item);
    });
  }

  /// In the layer's coordinates, where the submenu is placed.
  void _measure(BuildContext item) {
    final origin = layerOrigin(context);
    final panel = globalRectOf(context).shift(-origin);
    _openItem = globalRectOf(item).shift(-origin);
    _menus = widget._around?.expandToInclude(panel) ?? panel;
  }

  /// A row grew or shrank with what it shows: the open submenu keeps to its
  /// own.
  bool _remeasure(SizeChangedLayoutNotification _) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final item = _openTile;
      if (!mounted || _open == null || item == null || !item.mounted) return;
      setState(() => _measure(item));
    });
    return true;
  }

  void _closeSubmenu() {
    _forget();
    if (mounted && _open != null) setState(() => _open = null);
  }

  void _forget() {
    _timer?.cancel();
    _next = null;
  }

  void _takeNext() {
    final next = _next;
    _forget();
    next?.call();
  }

  void _pointTo(VoidCallback next, Offset at) {
    _forget();
    _next = next;
    if (_aiming(at)) {
      _timer = Timer(_aimDelay, _takeNext);
    } else {
      _takeNext();
    }
  }

  /// Whether the pointer, now [at], moves toward the open submenu: it is in
  /// the triangle between where it was and the submenu's near side.
  bool _aiming(Offset at) {
    final submenu = _submenuKey.currentContext;
    if (submenu == null || _trail.isEmpty) return false;
    final menu = globalRectOf(submenu);
    final from = _trail.first;
    final near = menu.center.dx > from.dx ? menu.left : menu.right;
    final top = Offset(near, menu.top - _aimSlack);
    final bottom = Offset(near, menu.bottom + _aimSlack);
    double side(Offset a, Offset b) =>
        (b.dx - a.dx) * (at.dy - a.dy) - (b.dy - a.dy) * (at.dx - a.dx);
    final sides = [side(from, top), side(top, bottom), side(bottom, from)];
    return sides.every((s) => s >= 0) || sides.every((s) => s <= 0);
  }

  void _moved(PointerHoverEvent event) {
    if (_next case final next?) _pointTo(next, event.position);
    _trail.add(event.position);
    if (_trail.length > _trailLength) _trail.removeAt(0);
  }

  void _hover(
    int index,
    OcMenuItem item,
    BuildContext tile,
    Offset at,
    bool hovered,
  ) {
    if (!hovered) {
      if (_open != index) _forget();
      return;
    }
    _forget();
    if (_open == index) return;
    final opens = item.submenu != null && item.enabled;
    if (_open == null) {
      if (opens) _timer = Timer(_openDelay, () => _openSubmenu(index, tile));
      return;
    }
    _pointTo(() => opens ? _openSubmenu(index, tile) : _closeSubmenu(), at);
  }

  /// The pointer is off the items: an open submenu closes.
  void _leaveSubmenu(Offset at) {
    _forget();
    if (_open != null) _pointTo(_closeSubmenu, at);
  }

  /// A click or a key on an item with a submenu; from the keyboard the
  /// focus moves into it.
  void _enter(int index, BuildContext tile) {
    final byKey = HardwareKeyboard.instance.logicalKeysPressed.isNotEmpty;
    if (_open != index) _openSubmenu(index, tile);
    if (!byKey) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _open != index) return;
      _submenuScope
        ..requestFocus()
        ..nextFocus();
    });
  }

  Widget _morphing(BuildContext context, Widget items) {
    final reduced = OcMotion.of(context).reduced;
    return OcAnimatedSize(
      duration: reduced ? Duration.zero : OcSpring.paneOut.settle,
      curve: OcSpring.paneOut.curve,
      alignment: widget._upward ? Alignment.bottomLeft : Alignment.topLeft,
      child: TweenAnimationBuilder<double>(
        key: ObjectKey(widget.entries),
        tween: Tween(begin: widget._swapped && !reduced ? 0 : 1, end: 1),
        duration: OcSpring.paneOut.settle,
        builder: (context, opacity, child) =>
            Opacity(opacity: opacity, child: child),
        child: items,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final width = widget.width;
    final open = _open;
    final content = Column(
      key: ObjectKey(widget.entries),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, entry) in widget.entries.indexed)
          switch (entry) {
            OcMenuItem() => _MenuItemTile(
              item: entry,
              open: _open == index,
              onHover: (tile, at, hovered) =>
                  _hover(index, entry, tile, at, hovered),
              onSubmenu: (tile) => _enter(index, tile),
            ),
            OcMenuDivider() => Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              child: SizedBox(
                height: 1,
                child: ColoredBox(color: colors.border),
              ),
            ),
            OcMenuCustom(:final builder) => MouseRegion(
              onEnter: (event) => _leaveSubmenu(event.position),
              onExit: (_) => _forget(),
              child: Builder(builder: builder),
            ),
          },
        if (open != null)
          if (widget.entries[open] case OcMenuItem(:final submenu?))
            _Submenu(
              entries: submenu,
              scope: _submenuScope,
              menus: _menus,
              item: _openItem,
              panelKey: _submenuKey,
              swapped: _swapped,
              // The pointer made it across.
              onEnter: () {
                _forget();
                _trail.clear();
              },
              onClose: _closeSubmenu,
            ),
      ],
    );
    Widget body = NotificationListener<SizeChangedLayoutNotification>(
      onNotification: _remeasure,
      child: width != null ? content : IntrinsicWidth(child: content),
    );
    if (widget._scope != null) body = _morphing(context, body);
    return Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.arrowDown): NextFocusIntent(),
        SingleActivator(LogicalKeyboardKey.arrowUp): PreviousFocusIntent(),
        SingleActivator(LogicalKeyboardKey.arrowLeft): DismissIntent(),
      },
      child: FocusScope(
        node: widget._scope,
        autofocus: widget._autofocus,
        child: MouseRegion(
          onHover: _moved,
          child: Container(
            constraints: width != null
                ? BoxConstraints.tightFor(width: width)
                : const BoxConstraints(minWidth: 190, maxWidth: 300),
            padding: const EdgeInsets.all(_MenuItemTile.panelPadding),
            decoration: popupDecoration(colors),
            // A menu taller than the window scrolls.
            child: SingleChildScrollView(child: body),
          ),
        ),
      ),
    );
  }
}

/// A submenu, drawn above the menu it belongs to and gone with it. Another
/// item's takes its place by moving and resizing it.
class _Submenu extends StatefulWidget {
  const _Submenu({
    required this.entries,
    required this.scope,
    required this.menus,
    required this.item,
    required this.panelKey,
    required this.swapped,
    required this.onEnter,
    required this.onClose,
  });

  final List<OcMenuEntry> entries;
  final FocusScopeNode scope;
  final Rect menus;
  final Rect item;
  final Key panelKey;
  final bool swapped;
  final VoidCallback onEnter;
  final VoidCallback onClose;

  @override
  State<_Submenu> createState() => _SubmenuState();
}

class _SubmenuState extends State<_Submenu> {
  final _portal = OverlayPortalController()..show();

  @override
  Widget build(BuildContext context) {
    return OverlayPortal(
      controller: _portal,
      overlayChildBuilder: (context) {
        final low =
            widget.item.center.dy > MediaQuery.sizeOf(context).height / 2;
        final move = OcMotion.of(context).reduced
            ? Duration.zero
            : OcSpring.paneOut.settle;
        final curve = OcSpring.paneOut.curve;
        return Positioned.fill(
          child: TweenAnimationBuilder<Rect?>(
            tween: RectTween(end: widget.item),
            duration: move,
            curve: curve,
            builder: (context, item, child) => TweenAnimationBuilder<double>(
              tween: Tween(end: low ? 1 : 0),
              duration: move,
              curve: curve,
              builder: (context, upward, child) => CustomSingleChildLayout(
                delegate: _SubmenuLayout(
                  menus: widget.menus,
                  item: item!,
                  upward: upward,
                ),
                child: child,
              ),
              child: child,
            ),
            child: Actions(
              // Escape or Left closes the submenu alone.
              actions: {
                DismissIntent: CallbackAction<DismissIntent>(
                  onInvoke: (_) => widget.onClose(),
                ),
              },
              child: MouseRegion(
                onEnter: (_) => widget.onEnter(),
                child: PopIn(
                  alignment: low ? Alignment.bottomLeft : Alignment.topLeft,
                  rise: 0,
                  child: KeyedSubtree(
                    key: widget.panelKey,
                    child: OcMenuPanel._submenu(
                      widget.entries,
                      widget.scope,
                      widget.menus,
                      low,
                      widget.swapped,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
      child: const SizedBox.shrink(),
    );
  }
}

class _MenuItemTile extends StatelessWidget {
  const _MenuItemTile({
    required this.item,
    required this.open,
    required this.onHover,
    required this.onSubmenu,
  });

  static const double panelPadding = 4;

  final OcMenuItem item;

  /// Lit while its submenu is open.
  final bool open;
  final void Function(BuildContext tile, Offset at, bool hovered) onHover;
  final void Function(BuildContext tile) onSubmenu;

  @override
  Widget build(BuildContext context) {
    if (item.watchChecked == null &&
        item.watchDetail == null &&
        item.watchIcon == null) {
      return _row(context, item.checked, item.detail, item.icon);
    }
    return Consumer(
      builder: (context, ref, _) => _row(
        context,
        item.watchChecked?.call(ref) ?? item.checked,
        item.watchDetail?.call(ref) ?? item.detail,
        item.watchIcon?.call(ref) ?? item.icon,
      ),
    );
  }

  Widget _row(
    BuildContext context,
    bool? checked,
    String? detail,
    IconData? icon,
  ) {
    final colors = context.oc;
    final foreground = item.enabled ? colors.text : colors.textMuted;
    final row = Hoverable(
      onTap: !item.enabled
          ? null
          : item.submenu != null
          ? () => onSubmenu(context)
          : item.watchChecked != null
          ? item.onSelected
          : () => Navigator.pop(context, item.onSelected),
      showFocusRing: false,
      focusRadius: BorderRadius.circular(6),
      semanticLabel: item.label,
      builder: (context, state) => Container(
        constraints: const BoxConstraints(minHeight: 32),
        padding: EdgeInsets.symmetric(
          horizontal: 10,
          vertical: detail == null ? 0 : 5,
        ),
        decoration: BoxDecoration(
          color: item.enabled && (open || state.active || state.focused)
              ? colors.selected
              : null,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Row(
          children: [
            if (item.leading != null) ...[
              Container(
                width: 18,
                alignment: Alignment.center,
                child: item.leading!,
              ),
              const SizedBox(width: 10),
            ] else if (icon != null) ...[
              StateIcon(
                icon,
                size: 18,
                color: item.enabled ? colors.textSecondary : colors.textMuted,
                hovered: item.enabled && state.hovered,
              ),
              const SizedBox(width: 10),
            ],
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: OcText.body.copyWith(
                      fontSize: 13.5,
                      color: foreground,
                    ),
                  ),
                  if (detail != null)
                    Text(
                      detail,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: OcText.meta.copyWith(color: colors.textMuted),
                    ),
                ],
              ),
            ),
            if (item.shortcut != null) ...[
              const SizedBox(width: 16),
              Text(
                shortcutLabel(item.shortcut!, Theme.of(context).platform),
                style: OcText.meta.copyWith(color: colors.textMuted),
              ),
            ],
            if (checked != null) ...[
              const SizedBox(width: 12),
              SizedBox(
                width: 18,
                child: item.toggle
                    ? OcCheckbox(value: checked, enabled: item.enabled)
                    : OcRadio(
                        value: checked,
                        enabled: item.enabled,
                        pressed: state.pressed,
                      ),
              ),
            ],
            if (item.submenu != null) ...[
              const SizedBox(width: 12),
              Icon(OcIcons.chevronRight, size: 18, color: colors.textMuted),
            ],
          ],
        ),
      ),
    );
    // Not [Hoverable.onHover], which would make a disabled item focusable:
    // resting on one still closes an open submenu.
    final tile = MouseRegion(
      onEnter: (event) => onHover(context, event.position, true),
      onExit: (event) => onHover(context, event.position, false),
      child: row,
    );
    if (item.submenu == null) return tile;
    return SizeChangedLayoutNotifier(child: _opening(tile));
  }

  Widget _opening(Widget tile) {
    return Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.arrowRight): ActivateIntent(),
      },
      child: tile,
    );
  }
}

/// A menu row with a check mark that flips in place, leaving the menu
/// open, for [OcMenuCustom].
class OcMenuToggle extends StatelessWidget {
  const OcMenuToggle({
    super.key,
    required this.label,
    required this.checked,
    required this.onChanged,
    this.icon,
  });

  final String label;

  /// Before the label, as an [OcMenuItem]'s.
  final IconData? icon;
  final bool checked;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final enabled = onChanged != null;
    return Semantics(
      checked: checked,
      child: Hoverable(
        onTap: enabled ? () => onChanged!(!checked) : null,
        showFocusRing: false,
        focusRadius: BorderRadius.circular(6),
        semanticLabel: label,
        builder: (context, state) => Container(
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: enabled && (state.active || state.focused)
                ? colors.selected
                : null,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Row(
            children: [
              if (icon case final icon?) ...[
                Icon(
                  icon,
                  size: 18,
                  color: enabled ? colors.textSecondary : colors.textMuted,
                ),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: OcText.body.copyWith(
                    color: enabled ? colors.text : colors.textMuted,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              OcCheckbox(value: checked, enabled: enabled),
            ],
          ),
        ),
      ),
    );
  }
}

/// A menu row that does something and closes the menu, for [OcMenuCustom]
/// where an [OcMenuItem] can't be: one that comes and goes with a setting
/// changed in the open menu.
class OcMenuAction extends StatelessWidget {
  const OcMenuAction({
    super.key,
    required this.label,
    required this.onSelected,
    this.icon,
  });

  final String label;
  final IconData? icon;

  /// Runs once the menu has closed.
  final VoidCallback onSelected;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    return Hoverable(
      onTap: () => Navigator.pop<VoidCallback>(context, onSelected),
      showFocusRing: false,
      focusRadius: BorderRadius.circular(6),
      semanticLabel: label,
      builder: (context, state) => Container(
        height: 32,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: state.active || state.focused ? colors.selected : null,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Row(
          children: [
            if (icon case final icon?) ...[
              StateIcon(
                icon,
                size: 18,
                color: colors.textSecondary,
                hovered: state.hovered,
              ),
              const SizedBox(width: 10),
            ],
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: OcText.body.copyWith(color: colors.text),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
