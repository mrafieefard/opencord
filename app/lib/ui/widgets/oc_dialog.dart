import 'package:flutter/material.dart';

import 'package:opencord/ui/motion/oc_spring.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_motion.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/theme/oc_theme.dart';
import 'package:opencord/ui/widgets/oc_icon_button.dart';

class _ClampedCurve extends Curve {
  const _ClampedCurve(this.curve);
  final Curve curve;

  @override
  double transformInternal(double t) => curve.transform(t).clamp(0.0, 1.0);
}

class _OcDialogRoute<T> extends RawDialogRoute<T> {
  _OcDialogRoute({
    required super.pageBuilder,
    super.barrierDismissible = true,
    super.barrierColor,
    super.barrierLabel,
    required super.transitionDuration,
    required this.reverseDuration,
    super.transitionBuilder,
    super.settings,
  });

  final Duration reverseDuration;

  @override
  Duration get reverseTransitionDuration => reverseDuration;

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
}

/// Opens a dialog over a scrim on the pop spring (scale 0.97, fade) and closes
/// in 100ms fade (§5.17). Escape and a click on the scrim close it unless
/// [dismissible] is false. [raised] is false for what reads as part of the
/// app, not as something floating over it: it keeps the window's colors.
Future<T?> showOcDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool dismissible = true,
  bool raised = true,
  Rect? from,
  Widget? fromChild,
}) {
  final colors = context.oc;
  final motion = OcMotion.of(context);
  final navigator = Navigator.of(context, rootNavigator: true);
  return navigator.push<T>(
    _OcDialogRoute<T>(
      pageBuilder: (context, animation, secondaryAnimation) {
        final page = Builder(builder: builder);
        return raised ? OcRaised(child: page) : page;
      },
      barrierDismissible: dismissible,
      barrierLabel: 'Close',
      barrierColor: colors.scrim,
      transitionDuration: motion.reduced
          ? Duration.zero
          : from == null
          ? OcSpring.pop.settle
          : ocDialogFromOpen,
      reverseDuration: motion.reduced
          ? Duration.zero
          : from == null
          ? const Duration(milliseconds: 100)
          : ocDialogFromClose,
      transitionBuilder: (context, animation, secondaryAnimation, child) {
        if (motion.reduced) return child;
        if (from != null) {
          return _fromRect(context, animation, from, fromChild, child);
        }
        if (animation.status == AnimationStatus.reverse) {
          return FadeTransition(
            opacity: CurvedAnimation(parent: animation, curve: Curves.easeIn),
            child: child,
          );
        }
        final curved = CurvedAnimation(
          parent: animation,
          curve: OcSpring.pop.curve,
        );
        final opacityCurve = CurvedAnimation(
          parent: animation,
          curve: _ClampedCurve(OcSpring.pop.curve),
        );
        return FadeTransition(
          opacity: opacityCurve,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.97, end: 1.0).animate(curved),
            child: child,
          ),
        );
      },
    ),
  );
}

/// How long the container takes to go to the middle and become the dialog,
/// both at once, and to come back.
const Duration ocDialogFromOpen = Duration(milliseconds: 340);
const Duration ocDialogFromClose = Duration(milliseconds: 220);

/// How small the dialog is as the container turns into it: about the
/// container's size.
const double _fromScale = 0.14;

/// The dialog opening out of [from], a global rectangle (the button's float
/// that opened it): [fromChild], that float itself, travels to the middle of
/// the window while it grows into the dialog. Closing plays it backwards.
Widget _fromRect(
  BuildContext context,
  Animation<double> animation,
  Rect from,
  Widget? fromChild,
  Widget child,
) {
  final screen = MediaQuery.sizeOf(context);
  final delta = from.center - Offset(screen.width / 2, screen.height / 2);
  return AnimatedBuilder(
    animation: animation,
    child: child,
    builder: (context, child) {
      final v = animation.value;
      final move = Curves.easeOutCubic.transform(v);
      return Stack(
        fit: StackFit.expand,
        children: [
          if (fromChild != null && move < 1)
            Align(
              child: Opacity(
                opacity: (1 - v * 3).clamp(0.0, 1.0),
                child: Transform.translate(
                  offset: delta * (1 - move),
                  child: Transform.scale(
                    scale: 1 + 0.08 * move,
                    child: SizedBox.fromSize(size: from.size, child: fromChild),
                  ),
                ),
              ),
            ),
          Opacity(
            opacity: (v * 3).clamp(0.0, 1.0),
            child: Transform.translate(
              offset: delta * (1 - move),
              child: Transform.scale(
                scale: _fromScale + (1 - _fromScale) * move,
                child: child,
              ),
            ),
          ),
        ],
      );
    },
  );
}

/// The shared dialog shell (§4.11): title with a × to close, content, and
/// actions at the bottom right (secondary first, then primary).
class OcDialog extends StatelessWidget {
  const OcDialog({
    super.key,
    required this.title,
    required this.child,
    this.actions = const [],
    this.width = 440,
    this.leading,
  });

  final String title;

  /// Before the title, as a plugin's icon before its name.
  final Widget? leading;
  final Widget child;
  final List<Widget> actions;
  final double width;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(OcSpace.s24),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: width),
          child: Material(
            type: MaterialType.transparency,
            child: Container(
              padding: const EdgeInsets.all(OcSpace.s24),
              decoration: BoxDecoration(
                color: colors.elevated,
                borderRadius: BorderRadius.circular(OcRadius.dialog),
                border: Border.all(color: colors.raised.border),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      if (leading case final leading?) ...[
                        leading,
                        const SizedBox(width: OcSpace.s8),
                      ],
                      Expanded(
                        child: Semantics(
                          header: true,
                          child: Text(
                            title,
                            style: OcText.title.copyWith(color: colors.text),
                          ),
                        ),
                      ),
                      const SizedBox(width: OcSpace.s8),
                      // Every dialog has it, beside Esc and the scrim.
                      OcIconButton(
                        icon: OcIcons.close,
                        size: OcIconButtonSize.compact,
                        tooltip: 'Close',
                        onPressed: () => Navigator.maybePop(context),
                      ),
                    ],
                  ),
                  const SizedBox(height: OcSpace.s16),
                  DefaultTextStyle(
                    style: OcText.body.copyWith(color: colors.textSecondary),
                    child: child,
                  ),
                  if (actions.isNotEmpty) ...[
                    const SizedBox(height: OcSpace.s24),
                    Wrap(
                      alignment: WrapAlignment.end,
                      spacing: OcSpace.s8,
                      runSpacing: OcSpace.s8,
                      children: actions,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
