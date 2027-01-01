part of 'hover_icon.dart';

// ---------------------------------------------------------------- activity

const double _tileRadius = 4;
const int _samples = 120;

/// Tiles: centre, and the shape each rests as (0 circle, 1 square).
const List<(double, double, int)> _tiles = [
  (17.5, 6.5, 1),
  (6.5, 17.5, 1),
  (6.5, 6.5, 0),
  (17.5, 17.5, 0),
];

/// The radius of a tile's outline at [angle] when it is shape [shape]:
/// 0 circle, 1 rounded square, 2 star, 3 back to the circle.
double _shapeRadius(double angle, double shape) {
  final k = shape % 3;
  if (k < 1) return _lerp(_circle, _square(angle), _ease(k));
  if (k < 2) return _lerp(_square(angle), _star(angle), _ease(k - 1));
  return _lerp(_star(angle), _circle, _ease(k - 2));
}

double _lerp(double a, double b, double t) => a + (b - a) * t;

const double _circle = _tileRadius;

/// A superellipse: the squircle of the set's squares.
double _square(double angle) {
  const n = 4.0;
  final c = math.cos(angle).abs();
  final s = math.sin(angle).abs();
  return _tileRadius / math.pow(math.pow(c, n) + math.pow(s, n), 1 / n);
}

/// A five pointed star, its tips and notches rounded off.
final List<double> _starRadii = () {
  const outer = 5.6, inner = 2.8;
  double sharp(double angle) {
    // The polygon's outline in polar form, between two neighbouring corners.
    final step = math.pi / 5;
    final a = angle + math.pi / 2;
    final index = (a / step).floor();
    final a0 = index * step, a1 = a0 + step;
    final r0 = index.isEven ? outer : inner;
    final r1 = index.isEven ? inner : outer;
    return math.sin(a1 - a0) / (math.sin(a1 - a) / r0 + math.sin(a - a0) / r1);
  }

  final raw = [
    for (var i = 0; i < _samples; i++)
      sharp(-math.pi / 2 + 2 * math.pi * i / _samples),
  ];
  // A wrapped moving average rounds the corners.
  const reach = 3;
  return [
    for (var i = 0; i < _samples; i++)
      [for (var j = -reach; j <= reach; j++) raw[(i + j + _samples) % _samples]]
              .reduce((a, b) => a + b) /
          (2 * reach + 1),
  ];
}();

double _star(double angle) {
  final turn = (angle + math.pi / 2) / (2 * math.pi);
  final position = (turn - turn.floorToDouble()) * _samples;
  final i = position.floor() % _samples;
  return _lerp(
    _starRadii[i],
    _starRadii[(i + 1) % _samples],
    position - position.floor(),
  );
}

/// Round and round the shapes: each tile becomes the next shape, circle to
/// square to star and back to the circle, the tiles a beat apart. The round
/// is three steps, each a change and then a rest.
Widget _activity(_Look look, double p) => _draw(look, (canvas) {
  final paint = _stroke(look.color);
  for (final (i, (cx, cy, start)) in _tiles.indexed) {
    final a = (_seg(p, 0.045 * i, 1) * 3).clamp(0.0, 3.0);
    final step = a.floor();
    final q = _ease(((a - step) / 0.62).clamp(0.0, 1.0));
    final shape = start + step + q;
    final path = Path();
    for (var s = 0; s <= _samples; s++) {
      final angle = 2 * math.pi * s / _samples;
      final r = _shapeRadius(angle, shape);
      final point = Offset(cx + r * math.cos(angle), cy + r * math.sin(angle));
      s == 0
          ? path.moveTo(point.dx, point.dy)
          : path.lineTo(point.dx, point.dy);
    }
    path.close();
    _at(
      canvas,
      () => canvas.drawPath(path, paint),
      px: cx,
      py: cy,
      angle: 0.35 * _bump(q) * (i.isEven ? 1 : -1),
      sx: 1 + 0.06 * _bump(q),
      sy: 1 + 0.06 * _bump(q),
    );
  }
});
