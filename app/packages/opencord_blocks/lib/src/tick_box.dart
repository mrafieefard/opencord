import 'package:flutter/widgets.dart';

/// The square of a checkbox, after Animate UI's (animate-ui.com): the fill
/// grows in from 70 % while it fades, then the mark draws itself; unchecking
/// takes the mark back along its path. Only a change moves: one already
/// checked starts at rest. With reduced motion the mark only fades.
///
/// It draws and no more: the row it sits in takes the press and says what it
/// is to screen readers.
class TickBox extends StatefulWidget {
  const TickBox({
    super.key,
    required this.value,
    required this.fill,
    required this.mark,
    required this.border,
    this.size = 18,
  });

  final bool value;

  /// The box when checked, the mark on it, and its outline when not.
  final Color fill, mark, border;

  final double size;

  @override
  State<TickBox> createState() => _TickBoxState();
}

class _TickBoxState extends State<TickBox> with TickerProviderStateMixin {
  static const _grow = Duration(milliseconds: 300);
  static const _wait = Duration(milliseconds: 200);
  static const _draw = Duration(milliseconds: 300);
  static const _fade = Duration(milliseconds: 150);

  late final _box = AnimationController(
    vsync: this,
    duration: _grow,
    value: widget.value ? 1 : 0,
  );

  /// How much of the mark is drawn, or how clear it is with reduced motion.
  late final _stroke = AnimationController(
    vsync: this,
    value: widget.value ? 1 : 0,
  );

  @override
  void didUpdateWidget(TickBox old) {
    super.didUpdateWidget(old);
    if (old.value == widget.value) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _box.value = widget.value ? 1 : 0;
      _stroke.animateTo(widget.value ? 1 : 0, duration: _fade);
    } else if (widget.value) {
      _box.forward();
      final whole = _wait + _draw;
      _stroke.animateTo(
        1,
        duration: whole,
        curve: Interval(
          _wait.inMicroseconds / whole.inMicroseconds,
          1,
          curve: Curves.easeOut,
        ),
      );
    } else {
      _box.reverse();
      _stroke.animateTo(0, duration: _draw, curve: Curves.easeOut);
    }
  }

  @override
  void dispose() {
    _box.dispose();
    _stroke.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: Size.square(widget.size),
      painter: _TickPainter(
        box: _box,
        stroke: _stroke,
        fill: widget.fill,
        mark: widget.mark,
        border: widget.border,
        fadeOnly: MediaQuery.disableAnimationsOf(context),
      ),
    );
  }
}

class _TickPainter extends CustomPainter {
  _TickPainter({
    required this.box,
    required this.stroke,
    required this.fill,
    required this.mark,
    required this.border,
    required this.fadeOnly,
  }) : super(repaint: Listenable.merge([box, stroke]));

  final Animation<double> box, stroke;
  final Color fill, mark, border;
  final bool fadeOnly;

  @override
  void paint(Canvas canvas, Size size) {
    // The original's proportions: an 18 px box, a 5 px corner, a 12 px mark.
    final side = size.shortestSide;
    final corner = Radius.circular(side * 5 / 18);
    final rect = Offset.zero & Size.square(side);

    canvas.drawRRect(
      RRect.fromRectAndRadius(rect.deflate(0.75), corner),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = border,
    );

    final t = box.value;
    if (t > 0) {
      final grown = side * (0.7 + 0.3 * Curves.ease.transform(t));
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: rect.center, width: grown, height: grown),
          corner,
        ),
        // Opaque within the first 120 of the 300 ms.
        Paint()..color = fill.withValues(alpha: fill.a * (t * 2.5).clamp(0, 1)),
      );
    }

    final drawn = stroke.value;
    if (drawn <= 0) return;
    // M4.5 12.75l6 6 9-13.5 in a 24 px square, centred at two thirds.
    final unit = side * 2 / 3 / 24;
    final origin = side / 6;
    Offset at(double x, double y) =>
        Offset(origin + x * unit, origin + y * unit);
    final path = Path()
      ..moveTo(at(4.5, 12.75).dx, at(4.5, 12.75).dy)
      ..lineTo(at(10.5, 18.75).dx, at(10.5, 18.75).dy)
      ..lineTo(at(19.5, 5.25).dx, at(19.5, 5.25).dy);
    final measure = path.computeMetrics().first;
    canvas.drawPath(
      fadeOnly ? path : measure.extractPath(0, measure.length * drawn),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.5 * unit
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = mark.withValues(alpha: mark.a * drawn.clamp(0, 1)),
    );
  }

  @override
  bool shouldRepaint(_TickPainter old) =>
      old.fill != fill ||
      old.mark != mark ||
      old.border != border ||
      old.fadeOnly != fadeOnly;
}
