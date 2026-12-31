import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/features/servers/rail_popover.dart';
import 'package:opencord/ui/widgets/popup_route.dart';
import 'package:opencord/ui/theme/oc_update_colors.dart';
import 'package:opencord/features/updates/restart_handoff.dart';
import 'package:opencord/features/updates/update_restart.dart';
import 'package:opencord/features/updates/update_service.dart';
import 'package:opencord/ui/motion/oc_spring.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_motion.dart';
import 'package:opencord/ui/theme/oc_springs.dart';
import 'package:opencord/ui/widgets/oc_float.dart';
import 'package:opencord/ui/web_area_cover.dart';

/// The float, as the rail is wide (design: "The square").
const _floatSize = OcFloats.rail;
const _tileSize = 46.0;
const _tileRadius = 14.0;
const _iconSize = 26.0;

/// How far the square rises as it arrives, and the arrow drops in.
const _rise = 14.0;
const _arrowDrop = 8.0;

/// How far the arrow drops on hover.
const _hoverDrop = 2.0;
const _pressScale = 0.96;

/// The mockup's arrow drops in once the square is mostly in
/// (`uc-drop … 380ms`).
const _arrowDelay = Duration(milliseconds: 380);

/// The share of the arrival by which the square is opaque (the mockup's
/// 60 % keyframe).
const _opaqueAt = 0.6;

/// The update square under the server rail (design: "The square", C3):
/// shown while an update waits, never dismissed. Clicking it, or Enter or
/// Space on it, calls [onActivate].
class UpdateSquare extends ConsumerStatefulWidget {
  const UpdateSquare({super.key, this.onActivate});

  /// What activating it does; without one, the app restarts on the waiting
  /// update through the launcher.
  final VoidCallback? onActivate;

  /// The square's float, while it shows.
  static const floatKey = Key('update-square');

  /// The fade around its popover.
  static const popoverKey = Key('update-square-popover');

  @override
  ConsumerState<UpdateSquare> createState() => _UpdateSquareState();
}

class _UpdateSquareState extends ConsumerState<UpdateSquare>
    with TickerProviderStateMixin {
  /// 0 gone, 1 in place; passes 1 as it arrives on `.snappy`.
  late final AnimationController _shown;

  /// 0 above, 1 in place: the arrow dropping in.
  late final AnimationController _arrow;
  late final AnimationController _hover;
  late final AnimationController _press;

  final _popover = OverlayPortalController();
  late final AnimationController _popOpacity;
  late final AnimationController _popScale;
  Offset _popAt = Offset.zero;
  bool _popLeaving = false;

  final _focus = FocusNode(debugLabel: 'update square');
  Timer? _arrowTimer;
  Timer? _leaveTimer;

  /// The version shown, kept while the square folds away.
  String? _version;

  @override
  void initState() {
    super.initState();
    _shown = AnimationController.unbounded(vsync: this);
    _arrow = AnimationController.unbounded(vsync: this);
    _hover = AnimationController.unbounded(vsync: this);
    _press = AnimationController.unbounded(vsync: this);
    _popOpacity = AnimationController(vsync: this);
    _popScale = AnimationController.unbounded(vsync: this, value: 0.96);
    // Already waiting as the shell is built: there, without arriving.
    if (ref.read(updateReadyProvider) case final ready?) {
      _version = ready;
      _shown.value = 1;
      _arrow.value = 1;
    }
    // Opened covered: the cover's square comes home here.
    if (ref.read(updateSquareHeldProvider)) {
      _shown.value = 1;
      _arrow.value = 1;
    }
  }

  Size? _window;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // The popover is placed by where the square was.
    final window = MediaQuery.sizeOf(context);
    if (_window != null && _window != window) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _hidePopoverNow();
      });
    }
    _window = window;
  }

  @override
  void dispose() {
    _arrowTimer?.cancel();
    _leaveTimer?.cancel();
    _shown.dispose();
    _arrow.dispose();
    _hover.dispose();
    _press.dispose();
    _popOpacity.dispose();
    _popScale.dispose();
    _focus.dispose();
    super.dispose();
  }

  bool get _reduced => OcMotion.of(context).reduced;

  /// The cover lets go of the square: it shows again, or, with nothing
  /// waiting, the rail takes its room back.
  void _onHeld(bool? previous, bool held) {
    if (held) {
      _hidePopoverNow();
      setState(() {});
      return;
    }
    if (_version != null) {
      _shown.value = 1;
      _arrow.value = 1;
      setState(() {});
      return;
    }
    OcSprings.simulate(
      _shown,
      spring: OcSprings.smooth,
      to: 0,
      reduced: _reduced,
    ).whenCompleteOrCancel(() {
      if (mounted) setState(() {});
    });
  }

  void _onReady(String? previous, String? next) {
    if (ref.read(updateSquareHeldProvider)) {
      // Under the cover: in place at once, shown when it lets go.
      setState(() => _version = next);
      _shown.value = 1;
      _arrow.value = 1;
      return;
    }
    if (next == null) {
      _hidePopoverNow();
      OcSprings.simulate(
        _shown,
        spring: OcSprings.smooth,
        to: 0,
        reduced: _reduced,
      ).whenCompleteOrCancel(() {
        if (mounted && ref.read(updateReadyProvider) == null) {
          setState(() => _version = null);
        }
      });
      return;
    }
    final arriving = _version == null;
    setState(() => _version = next);
    // Coming back while it folds: it rises again from where it is.
    unawaited(
      OcSprings.simulate(
        _shown,
        spring: OcSprings.snappy,
        to: 1,
        reduced: _reduced,
      ),
    );
    if (!arriving) return;
    _arrow.value = 0;
    _arrowTimer?.cancel();
    if (_reduced) {
      _arrow.value = 1;
      return;
    }
    _arrowTimer = Timer(_arrowDelay, () {
      if (!mounted) return;
      unawaited(OcSprings.simulate(_arrow, spring: OcSprings.smooth, to: 1));
    });
  }

  void _setHover(bool on) {
    unawaited(
      OcSprings.simulate(
        _hover,
        spring: OcSprings.snappy,
        to: on ? 1 : 0,
        reduced: _reduced,
      ),
    );
    on ? _showPopover() : _hidePopover();
  }

  void _setPress(bool on) => unawaited(
    OcSprings.simulate(
      _press,
      spring: OcSprings.snappy,
      to: on ? 1 : 0,
      reduced: _reduced,
    ),
  );

  void _activate() {
    if (widget.onActivate case final onActivate?) {
      onActivate();
      return;
    }
    unawaited(_restart());
  }

  Future<void> _restart() async {
    final version = _version;
    if (version == null) return;
    final handoff = ref.read(restartHandoffProvider);
    await restartForUpdate(context, () => handoff.restart(to: version));
  }

  // The rail's popover, with the rail's timings (`ServerRail`).

  void _showPopover() {
    // As the rail's popovers: not behind a menu.
    if (ModalRoute.of(context)?.isCurrent == false) return;
    final box =
        ref.read(updateSquareHomeKeyProvider).currentContext?.findRenderObject()
            as RenderBox?;
    if (box == null || !box.attached) return;
    _leaveTimer?.cancel();
    _leaveTimer = null;
    final right = box.localToGlobal(Offset(box.size.width, 0)).dx;
    final center = box.localToGlobal(box.size.center(Offset.zero));
    final motion = OcMotion.of(context);
    if (!_popLeaving) {
      _popScale.value = 0.96;
      _popOpacity.value = 0;
    }
    _popLeaving = false;
    final at = Offset(right + OcFloats.gap, center.dy);
    setState(() => _popAt = at - layerOrigin(context));
    if (!_popover.isShowing) _popover.show();
    if (motion.reduced) {
      _popScale.value = 1;
    } else {
      _popScale.animateWith(
        OcSpring.pop.simulation(_popScale.value, 1, _popScale.velocity),
      );
    }
    _popOpacity.animateTo(1, duration: motion.railPop, curve: OcMotion.curve);
  }

  void _hidePopover() {
    _leaveTimer?.cancel();
    _leaveTimer = Timer(OcMotion.railPopWait, () {
      _leaveTimer = null;
      if (!mounted || !_popover.isShowing) return;
      final fade = OcMotion.of(context).railPop;
      _popLeaving = true;
      _popScale.animateTo(0.96, duration: fade, curve: OcMotion.curveIn);
      _popOpacity
          .animateTo(0, duration: fade, curve: OcMotion.curveIn)
          .whenCompleteOrCancel(() {
            if (mounted && _popLeaving) _hidePopoverNow();
          });
    });
  }

  void _hidePopoverNow() {
    _leaveTimer?.cancel();
    _leaveTimer = null;
    _popLeaving = false;
    _popScale.stop();
    _popOpacity.stop();
    if (_popover.isShowing) _popover.hide();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<String?>(updateReadyProvider, _onReady);
    ref.listen<bool>(updateSquareHeldProvider, _onHeld);
    final held = ref.watch(updateSquareHeldProvider);
    final version = _version;
    // Folded away: no room. Held with nothing waiting (the start after an
    // update), it keeps its room for the cover's square to come home to.
    if (version == null && !held && _shown.value <= 0) {
      return const SizedBox.shrink();
    }
    return OverlayPortal(
      controller: _popover,
      overlayChildBuilder: (_) => Positioned(
        left: _popAt.dx,
        top: _popAt.dy,
        child: FractionalTranslation(
          translation: const Offset(0, -0.5),
          child: IgnorePointer(
            child: WebAreaCover(
              onlyShows: true,
              child: FadeTransition(
                key: UpdateSquare.popoverKey,
                opacity: _popOpacity,
                child: ScaleTransition(
                  scale: _popScale,
                  alignment: Alignment.centerLeft,
                  child: const RailPopover(id: 'update'),
                ),
              ),
            ),
          ),
        ),
      ),
      child: AnimatedBuilder(
        animation: Listenable.merge([_shown, _press]),
        builder: (context, child) {
          final shown = _shown.value;
          // Layout never overshoots: the rail gives its room up smoothly.
          final room = shown.clamp(0.0, 1.0);
          return SizedBox(
            height: (OcFloats.gap + _floatSize) * room,
            child: OverflowBox(
              alignment: Alignment.topCenter,
              minHeight: 0,
              maxHeight: OcFloats.gap + _floatSize,
              child: Padding(
                padding: const EdgeInsets.only(top: OcFloats.gap),
                child: Opacity(
                  // Held: the cover's square stands in for it.
                  opacity: held ? 0 : (shown / _opaqueAt).clamp(0.0, 1.0),
                  child: Transform.translate(
                    offset: Offset(0, _rise * (1 - shown)),
                    child: Transform.scale(
                      scale: 1 - (1 - _pressScale) * _press.value,
                      child: child,
                    ),
                  ),
                ),
              ),
            ),
          );
        },
        child: IgnorePointer(
          ignoring: held,
          child: ExcludeSemantics(
            excluding: held,
            child: Semantics(
              container: true,
              button: true,
              label: 'Update ready. Restart to update to ${version ?? ''}.',
              onTap: _activate,
              child: ExcludeSemantics(
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  onEnter: (_) => _setHover(true),
                  onExit: (_) => _setHover(false),
                  child: GestureDetector(
                    onTapDown: (_) => _setPress(true),
                    onTapUp: (_) => _setPress(false),
                    onTapCancel: () => _setPress(false),
                    onTap: _activate,
                    child: FocusableActionDetector(
                      focusNode: _focus,
                      shortcuts: const {
                        SingleActivator(LogicalKeyboardKey.enter):
                            ActivateIntent(),
                        SingleActivator(LogicalKeyboardKey.numpadEnter):
                            ActivateIntent(),
                        SingleActivator(LogicalKeyboardKey.space):
                            ActivateIntent(),
                      },
                      actions: {
                        ActivateIntent: CallbackAction<ActivateIntent>(
                          onInvoke: (_) {
                            _activate();
                            return null;
                          },
                        ),
                      },
                      onShowFocusHighlight: (on) =>
                          on ? _showPopover() : _hidePopover(),
                      child: SizedBox(
                        key: ref.read(updateSquareHomeKeyProvider),
                        height: _floatSize,
                        child: OcFloat(
                          key: UpdateSquare.floatKey,
                          child: Center(
                            child: _Tile(hover: _hover, arrow: _arrow),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The 46 px tile as the square shows it: the theme's colour, deeper on
/// hover, and the arrow dropping in.
class _Tile extends AnimatedWidget {
  _Tile({required this.hover, required this.arrow})
    : super(listenable: Listenable.merge([hover, arrow]));

  final Animation<double> hover;
  final Animation<double> arrow;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final h = hover.value.clamp(0.0, 1.0);
    return UpdateTileFace(
      color: Color.lerp(UpdateTileFace.restColor(colors), colors.selected, h)!,
      wash:
          UpdateColors.washRest +
          (UpdateColors.washHover - UpdateColors.washRest) * h,
      arrowOpacity: arrow.value.clamp(0.0, 1.0),
      arrowShift: -_arrowDrop * (1 - arrow.value) + _hoverDrop * hover.value,
    );
  }
}

/// The 46 px tile: [color] with the gradient's [wash] over it, and [icon]
/// filled with the gradient, or white as far as [white] goes (on the
/// restart animation's fill). Shared by the square and the cover's square.
class UpdateTileFace extends StatelessWidget {
  const UpdateTileFace({
    super.key,
    required this.color,
    required this.wash,
    this.icon = OcIcons.download,
    this.arrowOpacity = 1,
    this.arrowShift = 0,
    this.iconScale = 1,
    this.white = 0,
  });

  /// The tile at rest: `elevated` in the dark theme, `hover` in the light.
  static Color restColor(OcColors colors) =>
      colors.isDark ? colors.elevated : colors.hover;

  final Color color;
  final double wash;
  final IconData icon;
  final double arrowOpacity;
  final double arrowShift;
  final double iconScale;
  final double white;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(_tileRadius);
    Widget glyph(Color color) => Icon(icon, size: _iconSize, color: color);
    final whiteness = white.clamp(0.0, 1.0);
    return Container(
      width: _tileSize,
      height: _tileSize,
      decoration: BoxDecoration(color: color, borderRadius: radius),
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: UpdateColors.wash(wash),
          borderRadius: radius,
        ),
        child: Center(
          child: Opacity(
            opacity: arrowOpacity,
            child: Transform.translate(
              offset: Offset(0, arrowShift),
              child: Transform.scale(
                scale: iconScale,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    if (whiteness < 1)
                      Opacity(
                        opacity: 1 - whiteness,
                        child: ShaderMask(
                          blendMode: BlendMode.srcIn,
                          shaderCallback: UpdateColors.icon.createShader,
                          child: glyph(UpdateColors.iconMask),
                        ),
                      ),
                    if (whiteness > 0)
                      Opacity(
                        opacity: whiteness,
                        child: glyph(UpdateColors.onFill),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
