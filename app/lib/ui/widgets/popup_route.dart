import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import 'package:opencord/ui/motion/oc_spring.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_motion.dart';
import 'package:opencord/ui/theme/oc_theme.dart';
import 'package:opencord/ui/widgets/hoverable.dart';
import 'package:opencord/ui/web_area_cover.dart';
import 'package:opencord/ui/widgets/pop_in.dart';

/// A popup's place in the window, which can move with what it was opened
/// from.
abstract class OcPopupLayout extends SingleChildLayoutDelegate {
  const OcPopupLayout();

  /// This layout with its anchor moved [by].
  OcPopupLayout shifted(Offset by);
}

/// What is under a point of the window, so that a popup opened there can
/// follow it when the window changes size.
class _Pin {
  _Pin._(this.box, this.local, this.point);

  static _Pin? at(BuildContext context, Offset point) {
    final result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(
      result,
      point,
      View.of(context).viewId,
    );
    for (final entry in result.path) {
      if (entry.target case final RenderBox box when box.hasSize) {
        return _Pin._(box, box.globalToLocal(point), point);
      }
    }
    return null;
  }

  final RenderBox box;
  final Offset local;
  final Offset point;

  /// How far it has moved; null once it is gone.
  Offset? get moved => box.attached ? box.localToGlobal(local) - point : null;
}

/// Where a popup grows from: its corner nearest the trigger, found by its
/// layout once it knows where the popup lands (§5.17).
class _Origin {
  Alignment corner = Alignment.topLeft;
}

/// [inner]'s layout, noting the popup's corner nearest [trigger].
class _GrowFrom extends SingleChildLayoutDelegate {
  _GrowFrom(this.inner, this.trigger, this.origin);

  final SingleChildLayoutDelegate inner;
  final Offset trigger;
  final _Origin origin;

  @override
  Size getSize(BoxConstraints constraints) => inner.getSize(constraints);

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      inner.getConstraintsForChild(constraints);

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final at = inner.getPositionForChild(size, childSize);
    final popup = at & childSize;
    origin.corner = Alignment(
      trigger.dx <= popup.center.dx ? -1 : 1,
      trigger.dy <= popup.center.dy ? -1 : 1,
    );
    return at;
  }

  @override
  bool shouldRelayout(_GrowFrom old) =>
      old.trigger != trigger ||
      old.inner.runtimeType != inner.runtimeType ||
      inner.shouldRelayout(old.inner);
}

class _WindowObserver with WidgetsBindingObserver {
  _WindowObserver(this.onResize);

  final VoidCallback onResize;

  @override
  void didChangeMetrics() => onResize();
}

/// A popup placed by a layout delegate: the base of menus and popovers. A
/// press outside or Escape closes it. The press goes on to what it landed
/// on, except on what opened the popup, so that pressing that again only
/// closes (see [OpenerZone]).
class OcPopupRoute<T> extends PopupRoute<T> {
  OcPopupRoute({
    required this.builder,
    required this.layout,
    this.trigger,
    Duration? duration,
    this.reducedMotion = false,
    required this.themes,
    this.keepFocus,
  }) : duration =
           duration ?? (reducedMotion ? Duration.zero : OcSpring.pop.settle),
       super(requestFocus: keepFocus == null ? null : false);

  /// A text that stays focused under the popup, so that what is selected in
  /// it stays selected. The popup's own focus hangs under it.
  final FocusNode? keepFocus;

  final WidgetBuilder builder;
  final OcPopupLayout layout;

  /// Where it was opened from, global: it grows from its corner nearest
  /// this, wherever [layout] puts it.
  final Offset? trigger;
  final Duration duration;
  final bool reducedMotion;
  final CapturedThemes themes;
  final _origin = _Origin();
  final _shift = ValueNotifier(Offset.zero);
  late final _window = _WindowObserver(_followNextFrame);

  /// What it was opened from, to follow when the window changes size.
  _Pin? _pin;

  /// What was pressed to open it.
  List<OpenerZone> _openers = const [];

  @override
  void install() {
    super.install();
    WidgetsBinding.instance.addObserver(_window);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(_window);
    _shift.dispose();
    super.dispose();
  }

  void _followNextFrame() =>
      WidgetsBinding.instance.addPostFrameCallback((_) => _follow());

  /// Moves with what it was opened from, and closes if that has gone.
  void _follow() {
    final pin = _pin;
    if (pin == null || !isActive) return;
    final moved = pin.moved;
    if (moved == null) {
      navigator?.removeRoute(this);
    } else if (moved != _shift.value) {
      _shift.value = moved;
      // The panels may still be on their way to their new places.
      _followNextFrame();
    }
  }

  void _close() {
    if (isActive) navigator?.removeRoute(this);
  }

  /// Takes no press from what is under it, only hears of it.
  @override
  Widget buildModalBarrier() {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _pressedOutside,
      // The wheel does not move what is under the popup.
      onPointerSignal: (event) =>
          GestureBinding.instance.pointerSignalResolver.register(event, (_) {}),
    );
  }

  void _pressedOutside(PointerDownEvent event) {
    final right = event.buttons & kSecondaryButton != 0;
    final closesOnly = _openers.any(
      (opener) =>
          (right || opener.primary) &&
          opener.rect.shift(_shift.value).contains(event.position),
    );
    _close();
    // Cancelled, the press does nothing to what it landed on.
    if (closesOnly) GestureBinding.instance.cancelPointer(event.pointer);
  }

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => 'Close';

  @override
  Duration get transitionDuration => duration;

  @override
  Duration get reverseTransitionDuration => Duration.zero;

  @override
  TickerFuture didPush() {
    if (transitionDuration == Duration.zero) {
      controller?.value = 1.0;
      return TickerFuture.complete();
    }
    return super.didPush();
  }

  @override
  bool didPop(T? result) {
    final popped = super.didPop(result);
    if (reverseTransitionDuration == Duration.zero) {
      controller?.value = 0.0;
      controller?.stop();
    }
    return popped;
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    Widget content = OcRaised(child: Builder(builder: builder));
    if (keepFocus case final under?) {
      content = _UnderFocus(under: under, child: content);
    }
    if (!reducedMotion && duration > Duration.zero) {
      content = PopTransition(
        animation: animation,
        alignment: () => _origin.corner,
        rise: -2,
        child: content,
      );
    }
    return themes.wrap(
      ValueListenableBuilder(
        valueListenable: _shift,
        child: WebAreaCover(inflate: popupMargin, child: content),
        builder: (context, shift, child) {
          // Callers measure in the window; the layout is in the layer.
          final by = shift - layerOrigin(context);
          final moved = layout.shifted(by);
          final at = trigger;
          return CustomSingleChildLayout(
            delegate: at == null ? moved : _GrowFrom(moved, at + by, _origin),
            child: child,
          );
        },
      ),
    );
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    return child;
  }
}

/// Pushes [route] above everything, including dialogs, with the caller's
/// theme so a menu opened from a light surface stays light. It grows from
/// its corner nearest [trigger] (global), or its top left without one.
Future<T?> pushPopup<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  required OcPopupLayout layout,
  Offset? trigger,
  Duration? duration,
  List<OpenerZone>? openers,
  FocusNode? keepFocus,
}) {
  // Read before anything else runs: it is only known during the press.
  final pressed = openers ?? [?Hoverable.pressed];
  final navigator = Navigator.of(context, rootNavigator: true);
  final motion = OcMotion.of(context);
  // What opened it stays lit, with whatever it shows on hover.
  final release = Hoverable.holdOpener();
  final route = OcPopupRoute<T>(
    builder: builder,
    layout: layout,
    trigger: trigger,
    duration: duration,
    reducedMotion: motion.reduced,
    themes: InheritedTheme.capture(from: context, to: navigator.context),
    keepFocus: keepFocus,
  );
  route._openers = pressed;
  // Found now, while nothing covers it.
  if (trigger != null) route._pin = _Pin.at(context, trigger);
  return navigator.push<T>(route).whenComplete(release);
}

/// A popup's focus as a child of [under], the text it was opened over: the
/// text counts as focused while the keyboard works the popup. Keys stop
/// here, so that none reaches the text, or what listens around it.
class _UnderFocus extends StatefulWidget {
  const _UnderFocus({required this.under, required this.child});

  final FocusNode under;
  final Widget child;

  @override
  State<_UnderFocus> createState() => _UnderFocusState();
}

class _UnderFocusState extends State<_UnderFocus> {
  final _scope = FocusScopeNode(debugLabel: 'popup over text');

  @override
  void initState() {
    super.initState();
    // Autofocus passes over a place that already has the focus.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_scope.hasFocus) _scope.requestFocus();
    });
  }

  @override
  void dispose() {
    _scope.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextFieldTapRegion(
    child: Focus(
      parentNode: widget.under,
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, _) => KeyEventResult.handled,
      child: Shortcuts(
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
          SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.tab): NextFocusIntent(),
          SingleActivator(LogicalKeyboardKey.tab, shift: true):
              PreviousFocusIntent(),
        },
        child: FocusScope(node: _scope, child: widget.child),
      ),
    ),
  );
}

/// Where the popup layer starts in the window. It is not the window's
/// corner while the window floats: the frame's margin is around it (see
/// WindowFrame). Whatever is placed in the layer from a global position
/// takes this off.
Offset layerOrigin(BuildContext context) {
  final box = Overlay.of(context, rootOverlay: true).context.findRenderObject();
  return box is RenderBox && box.attached && box.hasSize
      ? box.localToGlobal(Offset.zero)
      : Offset.zero;
}

/// The global rectangle a widget occupies.
Rect globalRectOf(BuildContext context) {
  final box = context.findRenderObject()! as RenderBox;
  return box.localToGlobal(Offset.zero) & box.size;
}

/// Space kept between popups and the window edges.
const double popupMargin = 8;

/// The elevated surface shared by menus and popovers.
BoxDecoration popupDecoration(OcColors colors) => BoxDecoration(
  color: colors.elevated,
  borderRadius: BorderRadius.circular(OcRadius.menu),
  border: Border.all(color: colors.raised.border),
  boxShadow: OcShadows.menu(colors),
);
