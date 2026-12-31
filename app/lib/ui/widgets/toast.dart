import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

import 'package:opencord/ui/motion/oc_animated_size.dart';
import 'package:opencord/ui/motion/oc_spring.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_motion.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/theme/oc_theme.dart';
import 'package:opencord/ui/widgets/hoverable.dart';
import 'package:opencord/ui/web_area_cover.dart';

/// How long a toast stays: 1.8 s (§4.12), or 5 s when it offers an action
/// such as Undo, so there is time to reach it.
const toastDuration = Duration(milliseconds: 1800);
const toastWithActionDuration = Duration(seconds: 5);

/// Gap between a toast and the top of a one-line composer's float: past
/// the 8 px between floats, the toast sits 24 px up inside the chat, clear
/// of its bottom edge. Pages without a composer keep the same place.
const double toastGap = 32;

/// How far a toast's bottom is from the bottom of the main column (the
/// [ToastAnchor]): a one-line composer's float, then [toastGap].
const double toastLift = OcFloats.bottom + toastGap;

/// How far below its place a toast starts as it rises in.
const double toastRise = 24;

/// The height of a toast's pill and the size of its round buttons.
const double toastHeight = 36;

/// Space between the pill and the buttons beside it.
const double toastButtonGap = 3;

/// The radius of the sides that face a neighbour: between the close
/// button, the pill and the action buttons. Outer ends stay fully round.
const double toastInnerRadius = 6;

/// The corners of a toast part: fully round on a free side, [toastInnerRadius]
/// on a side that faces another part.
BorderRadius _toastCorners({required bool left, required bool right}) {
  const round = Radius.circular(toastHeight / 2);
  const inner = Radius.circular(toastInnerRadius);
  return BorderRadius.horizontal(
    left: left ? inner : round,
    right: right ? inner : round,
  );
}

/// A round button beside a toast, like Undo. [label] is its tooltip and
/// what screen readers say.
@immutable
class ToastAction {
  const ToastAction({
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;
}

/// The key of a toast's round button for the action called [label].
Key toastActionKey(String label) => ValueKey(('toast-action', label));

/// What a toast says and offers. A new one each time a toast is asked for,
/// even with the same words, so the toast on screen notices.
class _ToastContent {
  _ToastContent(this.message, this.actions);

  final String message;
  final List<ToastAction> actions;

  Duration get duration =>
      actions.isEmpty ? toastDuration : toastWithActionDuration;
}

/// The toast on an overlay: what it shows, whether it is on its way out,
/// and how to take it away (safe to call twice).
class _ToastHandle {
  _ToastHandle(_ToastContent content) : content = ValueNotifier(content);

  final ValueNotifier<_ToastContent> content;
  bool leaving = false;
  late final VoidCallback remove;
}

final _currentToast = Expando<_ToastHandle>('toast');

typedef OcToaster = void Function(String message, {List<ToastAction> actions});

/// Shows a toast just above the composer ([ToastAnchor]), or at the bottom
/// of the window when there is none: a close button whose border runs down
/// the time left, the message, then a button for each of [actions]. With a
/// toast already showing, that one changes into the new one: its message
/// and buttons move to their new size, and its time starts again.
void showOcToast(
  BuildContext context,
  String message, {
  List<ToastAction> actions = const [],
}) => ocToaster(context)(message, actions: actions);

/// [showOcToast], for later: it keeps working once [context] has gone, as a
/// toast's action may need.
OcToaster ocToaster(BuildContext context) {
  final overlay = Overlay.of(context, rootOverlay: true);
  final themes = InheritedTheme.capture(from: context, to: overlay.context);
  return (message, {actions = const []}) {
    if (overlay.mounted) _showToast(overlay, themes, message, actions);
  };
}

void _showToast(
  OverlayState overlay,
  CapturedThemes themes,
  String message,
  List<ToastAction> actions,
) {
  final content = _ToastContent(message, actions);
  final current = _currentToast[overlay];
  if (current != null && !current.leaving) {
    current.content.value = content;
    return;
  }
  // One on its way out makes room at once for the new one.
  current?.remove();
  final handle = _ToastHandle(content);
  late final OverlayEntry entry;
  var removed = false;
  handle.remove = () {
    if (removed) return;
    removed = true;
    if (_currentToast[overlay] == handle) _currentToast[overlay] = null;
    entry.remove();
    handle.content.dispose();
  };
  entry = OverlayEntry(
    builder: (context) => themes.wrap(_Toast(handle: handle)),
  );
  _currentToast[overlay] = handle;
  overlay.insert(entry);
}

/// Marks the main column: every toast sits [toastLift] above its bottom,
/// centred across it, whatever the page, so toasts always show in one
/// place. The newest anchor drawn wins; with none, toasts sit as far up
/// from the window's bottom, centred across the window.
class ToastAnchor extends SingleChildRenderObjectWidget {
  const ToastAnchor({super.key, required Widget super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderToastAnchor();
}

/// The anchors on screen, newest last, and where the newest one is, in
/// global coordinates.
final List<_RenderToastAnchor> _anchors = [];
final ValueNotifier<Rect?> _anchorRect = ValueNotifier(null);

void _publishAnchor() {
  // The newest anchor that has been drawn: one built but hidden has no
  // place yet.
  final rect = _anchors.reversed
      .map((anchor) => anchor._rect)
      .nonNulls
      .firstOrNull;
  if (_anchorRect.value != rect) _anchorRect.value = rect;
}

class _RenderToastAnchor extends RenderProxyBox {
  Rect? _rect;
  bool _scheduled = false;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _anchors.add(this);
  }

  @override
  void detach() {
    _anchors.remove(this);
    _rect = null;
    _later();
    super.detach();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    final rect = localToGlobal(Offset.zero) & size;
    if (rect != _rect) {
      _rect = rect;
      _later();
    }
  }

  /// Toasts rebuild after the frame: not while this one paints.
  void _later() {
    if (_scheduled) return;
    _scheduled = true;
    SchedulerBinding.instance
      ..addPostFrameCallback((_) {
        _scheduled = false;
        _publishAnchor();
      })
      ..scheduleFrame();
  }
}

class _Toast extends StatefulWidget {
  const _Toast({required this.handle});

  final _ToastHandle handle;

  @override
  State<_Toast> createState() => _ToastState();
}

class _ToastState extends State<_Toast> with TickerProviderStateMixin {
  /// Rises in on [OcSpring.tile] and drops away in `exit`.
  late final AnimationController _show = AnimationController(
    vsync: this,
    duration: OcSpring.tile.settle,
  );
  late final Animation<double> _rise = CurvedAnimation(
    parent: _show,
    curve: OcSpring.tile.curve,
    reverseCurve: OcMotion.curveIn,
  );
  late final Animation<double> _fade = CurvedAnimation(
    parent: _show,
    curve: OcMotion.curve,
    reverseCurve: OcMotion.curveIn,
  );

  /// The time the toast has had, 0 to 1; the close button's border shows
  /// what is left, and the toast goes when it ends.
  late final AnimationController _life = AnimationController(
    vsync: this,
    duration: _content.duration,
  );

  /// Under the pointer: the time stops and its border hides, and both
  /// start again from the full time when the pointer leaves.
  bool _hovered = false;

  _ToastContent get _content => widget.handle.content.value;

  @override
  void initState() {
    super.initState();
    widget.handle.content.addListener(_changed);
    _life
      ..addStatusListener((status) {
        if (status == AnimationStatus.completed) unawaited(_dismiss());
      })
      ..forward();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final motion = OcMotion.of(context);
    _show.reverseDuration = motion.exit;
    final leaving = widget.handle.leaving;
    if (motion.reduced) {
      if (!leaving) _show.value = 1;
    } else if (_show.isDismissed && !leaving) {
      unawaited(_show.forward());
    }
  }

  /// A new toast came while this one shows: it becomes the new one, with
  /// the new one's time.
  void _changed() {
    setState(() {});
    _life
      ..stop()
      ..duration = _content.duration
      ..value = 0;
    if (!_hovered) unawaited(_life.forward());
  }

  void _hover(bool hovered) {
    if (hovered == _hovered || widget.handle.leaving) return;
    setState(() => _hovered = hovered);
    if (hovered) {
      _life.stop();
    } else {
      unawaited(_life.forward(from: 0));
    }
  }

  Future<void> _dismiss() async {
    final handle = widget.handle;
    if (handle.leaving || !mounted) return;
    handle.leaving = true;
    _life.stop();
    if (OcMotion.of(context).reduced) {
      _show.value = 0;
    } else {
      await _show.reverse();
    }
    handle.remove();
  }

  @override
  void dispose() {
    widget.handle.content.removeListener(_changed);
    _life.dispose();
    _show.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.oc.raised;
    final motion = OcMotion.of(context);
    final content = _content;
    final resize = motion.reduced ? Duration.zero : OcSpring.move.settle;
    final pill = Semantics(
      liveRegion: true,
      child: AnimatedContainer(
        key: const Key('toast-pill'),
        duration: resize,
        curve: OcSpring.move.curve,
        // No alignment: that would stretch the pill, and the layer it
        // sits in, across the window, over what is beneath.
        constraints: const BoxConstraints(minHeight: toastHeight),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
        decoration: BoxDecoration(
          color: colors.elevated,
          borderRadius: _toastCorners(
            left: true,
            right: content.actions.isNotEmpty,
          ),
          border: Border.all(color: colors.border),
          boxShadow: OcShadows.menu(colors),
        ),
        // The pill grows or shrinks to the new message as the old one
        // fades into it.
        child: OcAnimatedSize(
          duration: resize,
          curve: OcSpring.move.curve,
          child: AnimatedSwitcher(
            duration: motion.reduced ? Duration.zero : motion.fade,
            layoutBuilder: (current, previous) => Stack(
              alignment: Alignment.center,
              children: [
                // The old message is drawn, centred, but takes no room, so
                // the pill sizes to the new one.
                for (final old in previous)
                  Positioned.fill(
                    child: OverflowBox(maxWidth: double.infinity, child: old),
                  ),
                ?current,
              ],
            ),
            child: Text(
              content.message,
              key: ValueKey(content.message),
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: OcText.body.copyWith(
                color: colors.text,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ),
      ),
    );
    final row = AnimatedBuilder(
      animation: _show,
      builder: (context, child) =>
          Opacity(opacity: _fade.value.clamp(0.0, 1.0), child: child),
      // Plugin pages under it hide behind a picture of themselves, but
      // keep the keys typed meanwhile.
      child: WebAreaCover(
        onlyShows: true,
        child: MouseRegion(
        key: const Key('toast'),
        onEnter: (_) => _hover(true),
        onExit: (_) => _hover(false),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _ToastButton(
              key: const Key('toast-close'),
              icon: OcIcons.close,
              label: 'Dismiss',
              life: _life,
              timing: !_hovered,
              corners: _toastCorners(left: false, right: true),
              onPressed: _dismiss,
            ),
            const SizedBox(width: toastButtonGap),
            Flexible(child: pill),
            _ToastActions(
              actions: content.actions,
              onPressed: (action) {
                action.onPressed();
                unawaited(_dismiss());
              },
            ),
          ],
        ),
      ),
      ),
    );
    return Positioned.fill(
      child: ValueListenableBuilder<Rect?>(
        valueListenable: _anchorRect,
        builder: (context, anchor, child) => LayoutBuilder(
          builder: (context, constraints) {
            final window = Offset.zero & constraints.biggest;
            final box =
                Overlay.of(
                      context,
                      rootOverlay: true,
                    ).context.findRenderObject()
                    as RenderBox?;
            // The anchor in the overlay's coordinates; off screen counts as
            // no anchor.
            final place = anchor == null || box == null || !box.attached
                ? null
                : box.globalToLocal(anchor.topLeft) & anchor.size;
            final over = place != null && window.overlaps(place) ? place : null;
            // The whole layer moves, not the toast inside it, so a toast
            // still rising takes taps where it is drawn.
            return AnimatedBuilder(
              animation: _rise,
              builder: (context, child) => Transform.translate(
                offset: Offset(0, (1 - _rise.value) * toastRise),
                child: child,
              ),
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  math.max(0, over?.left ?? 0) + 16,
                  0,
                  math.max(0, over == null ? 0 : window.right - over.right) +
                      16,
                  // Without the shell, the window's edge stands in for the
                  // main column's, a gap inside it.
                  math.max(
                        0,
                        over == null
                            ? OcFloats.gap
                            : window.bottom - over.bottom,
                      ) +
                      toastLift,
                ),
                child: Align(alignment: Alignment.bottomCenter, child: child),
              ),
            );
          },
        ),
        child: row,
      ),
    );
  }
}

/// One action button and how far it is in: 0 gone, 1 in place.
class _ActionSlot {
  _ActionSlot(this.action, this.presence);

  ToastAction action;
  final AnimationController presence;
  bool leaving = false;
}

/// The buttons right of the pill. When a toast changes into another, the
/// buttons it no longer has shrink away and new ones grow in beside the
/// rest; one it keeps stays where it is.
class _ToastActions extends StatefulWidget {
  const _ToastActions({required this.actions, required this.onPressed});

  final List<ToastAction> actions;
  final ValueChanged<ToastAction> onPressed;

  @override
  State<_ToastActions> createState() => _ToastActionsState();
}

class _ToastActionsState extends State<_ToastActions>
    with TickerProviderStateMixin {
  final List<_ActionSlot> _slots = [];

  @override
  void initState() {
    super.initState();
    // The first buttons come in with the toast itself.
    for (final action in widget.actions) {
      _slots.add(_ActionSlot(action, _controller()..value = 1));
    }
  }

  AnimationController _controller() =>
      AnimationController(vsync: this, duration: OcSpring.move.settle);

  @override
  void didUpdateWidget(_ToastActions old) {
    super.didUpdateWidget(old);
    final motion = OcMotion.of(context);
    final wanted = {for (final action in widget.actions) action.label: action};
    for (final slot in _slots) {
      final action = wanted.remove(slot.action.label);
      if (action != null) {
        // Kept, or back before it had gone.
        slot
          ..action = action
          ..leaving = false;
        _arrive(slot, motion);
      } else if (!slot.leaving) {
        slot.leaving = true;
        _leave(slot, motion);
      }
    }
    for (final action in wanted.values) {
      final slot = _ActionSlot(action, _controller());
      _slots.add(slot);
      _arrive(slot, motion);
    }
  }

  void _arrive(_ActionSlot slot, OcMotion motion) {
    if (motion.reduced) {
      slot.presence.value = 1;
    } else {
      slot.presence.duration = OcSpring.move.settle;
      unawaited(slot.presence.forward());
    }
  }

  void _leave(_ActionSlot slot, OcMotion motion) {
    void gone() {
      if (!mounted || !slot.leaving) return;
      setState(() => _slots.remove(slot));
      slot.presence.dispose();
    }

    if (motion.reduced) {
      slot.presence.value = 0;
      // After this build, which still lists it.
      WidgetsBinding.instance.addPostFrameCallback((_) => gone());
      return;
    }
    slot.presence.reverseDuration = motion.exit;
    unawaited(slot.presence.reverse().then((_) => gone()));
  }

  @override
  void dispose() {
    for (final slot in _slots) {
      slot.presence.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final staying = _slots.where((slot) => !slot.leaving).toList();
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final slot in _slots)
          _ActionSlotView(
            key: ObjectKey(slot),
            slot: slot,
            last: slot == staying.lastOrNull,
            onPressed: () => widget.onPressed(slot.action),
          ),
      ],
    );
  }
}

/// A button growing in from nothing, or shrinking back to it: its room
/// opens beside the pill as it scales and fades in.
class _ActionSlotView extends StatelessWidget {
  const _ActionSlotView({
    super.key,
    required this.slot,
    required this.last,
    required this.onPressed,
  });

  final _ActionSlot slot;
  final bool last;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final grow = CurvedAnimation(
      parent: slot.presence,
      curve: OcSpring.move.curve,
      reverseCurve: OcMotion.curveIn,
    );
    final fade = CurvedAnimation(
      parent: slot.presence,
      curve: OcMotion.curve,
      reverseCurve: OcMotion.curveIn,
    );
    // As tall as the toast: a sideways SizeTransition would otherwise take
    // all the height it is offered, and with it taps above and below.
    return SizedBox(
      height: toastHeight,
      child: SizeTransition(
        sizeFactor: grow,
        axis: Axis.horizontal,
        alignment: AlignmentDirectional.centerStart,
        child: IgnorePointer(
          ignoring: slot.leaving,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(width: toastButtonGap),
              FadeTransition(
                opacity: fade,
                child: ScaleTransition(
                  scale: Tween(begin: 0.6, end: 1.0).animate(grow),
                  child: _ToastButton(
                    key: slot.leaving
                        ? null
                        : toastActionKey(slot.action.label),
                    icon: slot.action.icon,
                    label: slot.action.label,
                    corners: _toastCorners(left: true, right: !last),
                    onPressed: onPressed,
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

/// A button beside a toast's pill, round on its free side and less so on
/// the side facing the pill ([corners]). With [life], its border is the
/// time left: a line round its edge that runs down as the toast's timer
/// does, while [timing]; otherwise a plain border like the other buttons.
class _ToastButton extends StatelessWidget {
  const _ToastButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    required this.corners,
    this.life,
    this.timing = true,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final BorderRadius corners;
  final Animation<double>? life;
  final bool timing;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc.raised;
    final motion = OcMotion.of(context);
    final life = this.life;
    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      child: Hoverable(
        onTap: onPressed,
        semanticLabel: label,
        focusRadius: corners,
        builder: (context, state) {
          final circle = AnimatedContainer(
            duration: motion.hover,
            curve: OcMotion.curve,
            width: toastHeight,
            height: toastHeight,
            decoration: BoxDecoration(
              borderRadius: corners,
              color: state.active
                  ? Color.alphaBlend(colors.hover, colors.elevated)
                  : colors.elevated,
              border: life != null && timing
                  ? Border.all(color: Colors.transparent)
                  : Border.all(color: colors.border),
              boxShadow: OcShadows.menu(colors),
            ),
            child: Icon(
              icon,
              size: 18,
              color: life != null && !state.active
                  ? colors.textSecondary
                  : colors.text,
            ),
          );
          if (life == null) return circle;
          // The time's line fades out under the pointer, and the plain
          // border fades in beneath it.
          return Stack(
            children: [
              circle,
              Positioned.fill(
                child: IgnorePointer(
                  child: AnimatedOpacity(
                    opacity: timing ? 1 : 0,
                    duration: motion.hover,
                    curve: OcMotion.curve,
                    child: CustomPaint(
                      key: const Key('toast-time'),
                      painter: _TimeLeftRing(
                        life: life,
                        corners: corners,
                        track: colors.border,
                        left: colors.textSecondary,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// The close button's border: the whole edge in [track], and over it the
/// time [left], from the middle of the top edge, clockwise, shrinking as
/// [life] runs.
class _TimeLeftRing extends CustomPainter {
  _TimeLeftRing({
    required this.life,
    required this.corners,
    required this.track,
    required this.left,
  }) : super(repaint: life);

  final Animation<double> life;
  final BorderRadius corners;
  final Color track;
  final Color left;

  static const double stroke = 2;

  /// The edge, starting at the middle of the top and going clockwise.
  static Path edge(Rect rect, BorderRadius corners) {
    final tr = corners.topRight.x, br = corners.bottomRight.x;
    final bl = corners.bottomLeft.x, tl = corners.topLeft.x;
    return Path()
      ..moveTo(rect.center.dx, rect.top)
      ..lineTo(rect.right - tr, rect.top)
      ..arcToPoint(
        Offset(rect.right, rect.top + tr),
        radius: Radius.circular(tr),
      )
      ..lineTo(rect.right, rect.bottom - br)
      ..arcToPoint(
        Offset(rect.right - br, rect.bottom),
        radius: Radius.circular(br),
      )
      ..lineTo(rect.left + bl, rect.bottom)
      ..arcToPoint(
        Offset(rect.left, rect.bottom - bl),
        radius: Radius.circular(bl),
      )
      ..lineTo(rect.left, rect.top + tl)
      ..arcToPoint(
        Offset(rect.left + tl, rect.top),
        radius: Radius.circular(tl),
      )
      ..close();
  }

  @override
  void paint(Canvas canvas, Size size) {
    const inset = stroke / 2;
    final rect = (Offset.zero & size).deflate(inset);
    // The corners shrink with the line's inset, so it runs along the edge.
    final inner = BorderRadius.only(
      topLeft: Radius.circular(math.max(0, corners.topLeft.x - inset)),
      topRight: Radius.circular(math.max(0, corners.topRight.x - inset)),
      bottomLeft: Radius.circular(math.max(0, corners.bottomLeft.x - inset)),
      bottomRight: Radius.circular(math.max(0, corners.bottomRight.x - inset)),
    );
    final path = edge(rect, inner);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(path, paint..color = track);
    final remaining = 1 - life.value.clamp(0.0, 1.0);
    if (remaining <= 0) return;
    final metric = path.computeMetrics().first;
    canvas.drawPath(
      metric.extractPath(0, metric.length * remaining),
      paint..color = left,
    );
  }

  @override
  bool shouldRepaint(_TimeLeftRing old) =>
      old.life != life ||
      old.corners != corners ||
      old.track != track ||
      old.left != left;
}
