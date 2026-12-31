import 'package:flutter/physics.dart';
import 'package:flutter/widgets.dart';

/// The circle of a radio button, after Animate UI's (animate-ui.com): the dot
/// springs up in place when chosen, a little past its size, and back out when
/// another is. Only a change moves: one already chosen starts at rest. With
/// reduced motion the dot only fades.
///
/// It draws and no more: the row it sits in takes the press and says what it
/// is to screen readers.
class RadioDot extends StatefulWidget {
  const RadioDot({
    super.key,
    required this.value,
    required this.dot,
    required this.border,
    this.size = 18,
  });

  final bool value;

  /// The dot when chosen, and the circle around it.
  final Color dot, border;

  final double size;

  @override
  State<RadioDot> createState() => _RadioDotState();
}

class _RadioDotState extends State<RadioDot>
    with SingleTickerProviderStateMixin {
  static const _spring = SpringDescription(
    mass: 1,
    stiffness: 200,
    damping: 16,
  );
  static const _fade = Duration(milliseconds: 150);

  /// 0 gone, 1 whole; the spring goes a little past either.
  late final _dot = AnimationController.unbounded(
    vsync: this,
    value: widget.value ? 1 : 0,
  );

  @override
  void didUpdateWidget(RadioDot old) {
    super.didUpdateWidget(old);
    if (old.value == widget.value) return;
    final to = widget.value ? 1.0 : 0.0;
    if (MediaQuery.disableAnimationsOf(context)) {
      _dot.animateTo(to, duration: _fade);
    } else {
      _dot.animateWith(
        SpringSimulation(
          _spring,
          _dot.value,
          to,
          _dot.velocity,
          snapToEnd: true,
        ),
      );
    }
  }

  @override
  void dispose() {
    _dot.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: Size.square(widget.size),
      painter: _RadioPainter(
        shown: _dot,
        dot: widget.dot,
        border: widget.border,
        fadeOnly: MediaQuery.disableAnimationsOf(context),
      ),
    );
  }
}

class _RadioPainter extends CustomPainter {
  _RadioPainter({
    required this.shown,
    required this.dot,
    required this.border,
    required this.fadeOnly,
  }) : super(repaint: shown);

  final Animation<double> shown;
  final Color dot, border;
  final bool fadeOnly;

  @override
  void paint(Canvas canvas, Size size) {
    final side = size.shortestSide;
    final center = Offset(side / 2, side / 2);
    canvas.drawCircle(
      center,
      side / 2 - 0.75,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = border,
    );
    final value = shown.value;
    if (value <= 0) return;
    // The dot is half as wide as the circle.
    canvas.drawCircle(
      center,
      side / 4 * (fadeOnly ? 1 : value),
      Paint()..color = dot.withValues(alpha: dot.a * value.clamp(0, 1)),
    );
  }

  @override
  bool shouldRepaint(_RadioPainter old) =>
      old.dot != dot || old.border != border || old.fadeOnly != fadeOnly;
}
