import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/ui/theme/oc_update_colors.dart';

void main() {
  test('the 150° line is CSS’s, for a square and a wide box', () {
    // Fails if `CssLinearGradient.line` measures the angle from another
    // axis, turns it the other way, or keeps the line the box's height
    // (CSS lengthens it to reach the corners).
    final sin = math.sin(150 * math.pi / 180); // 0.5
    final cos = math.cos(150 * math.pi / 180); // −0.866
    final direction = Offset(sin, -cos);

    const square = Rect.fromLTWH(0, 0, 46, 46);
    final squareLength = 46 * (sin.abs() + cos.abs());
    final (start, end) = CssLinearGradient.line(square, 150);
    expect(start.dx, closeTo(23 - direction.dx * squareLength / 2, 1e-9));
    expect(start.dy, closeTo(23 - direction.dy * squareLength / 2, 1e-9));
    expect(end.dx, closeTo(23 + direction.dx * squareLength / 2, 1e-9));
    expect(end.dy, closeTo(23 + direction.dy * squareLength / 2, 1e-9));
    // Down and to the right, as 150° in CSS points.
    expect(end.dx, greaterThan(start.dx));
    expect(end.dy, greaterThan(start.dy));

    const wide = Rect.fromLTWH(10, 20, 200, 100);
    final wideLength = 200 * sin.abs() + 100 * cos.abs();
    final (from, to) = CssLinearGradient.line(wide, 150);
    expect((to - from).distance, closeTo(wideLength, 1e-9));
    expect((from + to) / 2, wide.center);
  });
}
