import 'dart:async';

import 'package:flutter/material.dart';

import 'package:opencord/ui/motion/oc_spring.dart';
import 'package:opencord/ui/motion/spring_value.dart';
import 'package:opencord/ui/theme/oc_icon_states.dart';
import 'package:opencord/ui/theme/oc_motion.dart';
import 'package:opencord/ui/widgets/hover_icon.dart';
import 'package:opencord/ui/widgets/icon_path.dart';

/// Where an icon sits among the pairs: its shapes, and whether it is the
/// pair's other state.
typedef _Place = ({
  IconStates states,
  IconData plain,
  IconData other,
  bool isOther,
});

final Map<int, _Place> _places = {
  for (final (plain, other, states) in iconStates) ...{
    plain.codePoint: (
      states: states,
      plain: plain,
      other: other,
      isOther: false,
    ),
    other.codePoint: (
      states: states,
      plain: plain,
      other: other,
      isOther: true,
    ),
  },
};

/// An icon that changes between two states (microphone, muted microphone).
/// It animates only what differs: a [IconStates.sweep] wipes the one drawing
/// into the other along the diagonal, like a strike drawn on; otherwise what
/// the new state adds fades in and what it drops fades out. Nothing moves or
/// changes size: the icon stays where it was.
///
/// An icon that is part of no pair is drawn as it is, and a change to a
/// different icon is instant. At rest the font's own glyph is drawn.
class StateIcon extends StatefulWidget {
  const StateIcon(
    this.icon, {
    super.key,
    required this.size,
    required this.color,
    this.hovered = false,
    this.replay = false,
  });

  final IconData icon;
  final double size;
  final Color color;

  /// The pointer is on the icon (or its button): icons that move then do.
  final bool hovered;

  /// Plays an icon's one-shot movement again when it turns on.
  final bool replay;

  @override
  State<StateIcon> createState() => _StateIconState();
}

/// A spring is within this of its end when it has only its tail left. The
/// icon is drawn at rest there, and the change spreads over what lies between,
/// so it starts and ends exactly at the rest drawings and no speck of the
/// strike lingers in the tail.
const double _rest = 0.06;

class _StateIconState extends State<StateIcon> {
  /// Set while the icon changed to one of another pair: not animated.
  bool _snap = false;

  /// The colour drawn. A new colour is taken half way through the button's
  /// background fade, not at once and not blended: a light icon turning dark
  /// on a background turning light would otherwise sit grey on grey, or
  /// vanish into the old background, for a moment.
  late Color _shown = widget.color;
  Timer? _recolour;

  @override
  void didUpdateWidget(StateIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    _snap =
        _places[widget.icon.codePoint]?.states !=
        _places[oldWidget.icon.codePoint]?.states;
    if (widget.color != oldWidget.color) _takeColour();
  }

  void _takeColour() {
    _recolour?.cancel();
    final wait = OcMotion.of(context).hover ~/ 2;
    if (wait == Duration.zero) {
      _shown = widget.color;
      return;
    }
    _recolour = Timer(wait, () {
      if (mounted) setState(() => _shown = widget.color);
    });
  }

  @override
  void dispose() {
    _recolour?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final place = _places[widget.icon.codePoint];
    if (place == null) {
      return HoverIcon(
        widget.icon,
        size: widget.size,
        color: _shown,
        hovered: widget.hovered,
        replay: widget.replay,
      );
    }
    final states = place.states;
    return SpringValue(
      target: place.isOther ? 1 : 0,
      spring: OcSpring.pane,
      falling: OcSpring.paneOut,
      immediate: _snap,
      builder: (context, t, _) {
        if (t < _rest) {
          return HoverIcon(
            place.plain,
            size: widget.size,
            color: _shown,
            hovered: widget.hovered,
            replay: widget.replay,
          );
        }
        if (t > 1 - _rest) {
          return Icon(place.other, size: widget.size, color: _shown);
        }
        // Centred, so a tight box from the parent (a button's) doesn't
        // stretch the drawing past the icon's size.
        return Center(
          child: SizedBox.square(
            dimension: widget.size,
            child: CustomPaint(
              painter: _StatePainter(
                states,
                (t - _rest) / (1 - 2 * _rest),
                _shown,
              ),
            ),
          ),
        );
      },
    );
  }
}

/// The shapes of one pair as paths, made once.
class _Shapes {
  _Shapes(IconStates states)
    : plain = pathFromData(states.plain),
      other = pathFromData(states.other),
      common = pathFromData(states.common),
      removed = pathFromData(states.removed),
      added = pathFromData(states.added);

  static final _made = Expando<_Shapes>();

  static _Shapes of(IconStates states) => _made[states] ??= _Shapes(states);

  final Path plain;
  final Path other;
  final Path common;
  final Path removed;
  final Path added;
}

const double _units = 24;

class _StatePainter extends CustomPainter {
  const _StatePainter(this.states, this.t, this.color);

  final IconStates states;
  final double t;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final shapes = _Shapes.of(states);
    canvas.scale(size.width / _units);
    final paint = Paint()
      ..style = PaintingStyle.fill
      ..isAntiAlias = true
      ..color = color;
    if (states.sweep) {
      _sweep(canvas, shapes, paint);
    } else {
      _pop(canvas, shapes, paint);
    }
  }

  /// The pair drawn as two whole icons either side of a diagonal front that
  /// travels from the top left corner: the other state behind it.
  void _sweep(Canvas canvas, _Shapes shapes, Paint paint) {
    final progress = t.clamp(0.0, 1.0);
    final front =
        states.sweepFrom + (states.sweepTo - states.sweepFrom) * progress;
    const far = 400.0;
    final behind = Path()
      ..moveTo(-far, front + far)
      ..lineTo(front + far, -far)
      ..lineTo(-far, -far)
      ..close();
    final ahead = Path()
      ..moveTo(-far, front + far)
      ..lineTo(front + far, -far)
      ..lineTo(far, far)
      ..close();
    canvas
      ..save()
      ..clipPath(ahead)
      ..drawPath(shapes.plain, paint)
      ..restore()
      ..save()
      ..clipPath(behind)
      ..drawPath(shapes.other, paint)
      ..restore();
  }

  /// What both states share stays still; what only the other has fades in,
  /// what only the plain one has fades out.
  void _pop(Canvas canvas, _Shapes shapes, Paint paint) {
    canvas.drawPath(shapes.common, paint);
    _faded(canvas, shapes.removed, 1 - t);
    _faded(canvas, shapes.added, t);
  }

  void _faded(Canvas canvas, Path path, double amount) {
    final alpha = amount.clamp(0.0, 1.0);
    if (alpha <= 0.001) return;
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.fill
        ..isAntiAlias = true
        ..color = color.withValues(alpha: color.a * alpha),
    );
  }

  @override
  bool shouldRepaint(_StatePainter old) =>
      old.t != t || old.color != color || old.states != states;
}
