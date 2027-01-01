part of 'hover_icon.dart';

// How the server settings' icons move.

Color _faded(Color color, double alpha) =>
    color.withValues(alpha: color.a * alpha.clamp(0.0, 1.0));

// -------------------------------------------------------------------- wave

/// Each bar's middle and half its length at rest, left to right.
const List<(double, double)> _bars = [
  (4, 1),
  (8, 5),
  (12, 8),
  (16, 5),
  (20, 1),
];

/// A wave runs through the bars.
Widget _wave(_Look look, double p) => _draw(look, (canvas) {
  final paint = _stroke(look.color);
  for (final (i, (x, rest)) in _bars.indexed) {
    final phase = -1.2 * i;
    final half =
        (rest + 3.2 * (math.sin(2 * math.pi * p + phase) - math.sin(phase)))
            .clamp(0.8, 8.0);
    canvas.drawLine(Offset(x, 12 - half), Offset(x, 12 + half), paint);
  }
});

// ---------------------------------------------------------------- commands

/// The brackets open, the slash is rubbed out and typed again, and they close
/// on it.
Widget _commands(_Look look, double p) => _draw(look, (canvas) {
  final parts = _parts('code');
  final paint = _fill(look.color);
  final open = p < 0.5
      ? Curves.easeOutBack.transform(_seg(p, 0, 0.25))
      : 1 - Curves.easeInBack.transform(_seg(p, 0.72, 1));
  _at(canvas, () => canvas.drawPath(parts[1], paint), dx: -1.6 * open);
  _at(canvas, () => canvas.drawPath(parts[2], paint), dx: 1.6 * open);
  final typed = p < 0.3
      ? 1 - _ease(_seg(p, 0.12, 0.28))
      : _ease(_seg(p, 0.38, 0.68));
  if (typed <= 0) return;
  canvas
    ..save()
    // From the foot up, as it is written.
    ..clipRect(Rect.fromLTRB(8, 21 - 17 * typed, 16, 21));
  canvas.drawPath(parts[0], paint);
  canvas.restore();
});

// ------------------------------------------------------------------- roles

/// The shield is drawn round, then the person is put in it.
Widget _roles(_Look look, double p) => _draw(look, (canvas) {
  final parts = _parts('shieldPerson');
  final paint = _fill(look.color);
  if (p < 0.08) {
    for (final part in parts) {
      canvas.drawPath(part, _fill(_faded(look.color, 1 - p / 0.08)));
    }
    return;
  }

  final sweep = _ease(_seg(p, 0.08, 0.55)) * 2 * math.pi;
  canvas.save();
  if (sweep < 2 * math.pi) {
    canvas.clipPath(
      Path()
        ..moveTo(12, 12)
        ..lineTo(12, -4)
        ..arcTo(
          Rect.fromCircle(center: const Offset(12, 12), radius: 16),
          -math.pi / 2,
          sweep,
          false,
        )
        ..close(),
    );
  }
  canvas.drawPath(parts[2], paint);
  canvas.restore();

  final head = Curves.easeOutBack.transform(_seg(p, 0.52, 0.74));
  if (head > 0) {
    _at(
      canvas,
      () => canvas.drawPath(parts[0], paint),
      py: 9,
      sx: head,
      sy: head,
    );
  }
  final body = Curves.easeOutBack.transform(_seg(p, 0.66, 0.9));
  if (body > 0) {
    _at(
      canvas,
      () => canvas.drawPath(parts[1], paint),
      py: 15,
      sx: body,
      sy: body,
    );
  }
});

// ----------------------------------------------------------------- plugins

/// A jigsaw's knob on the seam from [from] to [to], bulging towards [out].
void _knob(Path path, Offset from, Offset to, Offset out) {
  final along = (to - from) / (to - from).distance;
  final middle = (from + to) / 2;
  final start = middle - along * 1.3;
  final end = middle + along * 1.3;
  path
    ..lineTo(start.dx, start.dy)
    ..arcToPoint(
      end,
      radius: const Radius.circular(1.6),
      largeArc: true,
      clockwise: along.dx * out.dy - along.dy * out.dx < 0,
    )
    ..lineTo(to.dx, to.dy);
}

/// The four pieces of a square jigsaw: top left, top right, bottom left and
/// bottom right, sharing their seams.
final List<Path> _pieces = () {
  const low = 2.5, mid = 12.0, high = 21.5;
  const up = Offset(0, -1), down = Offset(0, 1);
  const left = Offset(-1, 0), right = Offset(1, 0);
  const top = Offset(mid, low), bottom = Offset(mid, high);
  const west = Offset(low, mid), east = Offset(high, mid);
  const centre = Offset(mid, mid);

  final topLeft = Path()
    ..moveTo(low, low)
    ..lineTo(mid, low);
  _knob(topLeft, top, centre, right);
  _knob(topLeft, centre, west, down);
  topLeft.close();

  final topRight = Path()
    ..moveTo(mid, low)
    ..lineTo(high, low)
    ..lineTo(high, mid);
  _knob(topRight, east, centre, up);
  _knob(topRight, centre, top, right);
  topRight.close();

  final bottomLeft = Path()..moveTo(low, mid);
  _knob(bottomLeft, west, centre, down);
  _knob(bottomLeft, centre, bottom, left);
  bottomLeft
    ..lineTo(low, high)
    ..close();

  final bottomRight = Path()..moveTo(mid, mid);
  _knob(bottomRight, centre, east, up);
  bottomRight
    ..lineTo(high, high)
    ..lineTo(mid, high);
  _knob(bottomRight, bottom, centre, left);
  bottomRight.close();

  return [topLeft, topRight, bottomLeft, bottomRight];
}();

/// The piece becomes the corner of a puzzle: one comes in above it, one to its
/// left and one left of the top one; then they leave it as it was.
Widget _puzzle(_Look look, double p) {
  final leaving = _ease(_seg(p, 0.82, 0.96));
  final assembled = _ease(_seg(p, 0, 0.14)) * (1 - leaving);
  final jigsaw = _draw(look, (canvas) {
    // Each piece, where it flies in from, and when.
    for (final (index, from, at) in const [
      (3, Offset.zero, 0.0),
      (1, Offset(0, -6), 0.14),
      (2, Offset(-6, 0), 0.28),
      (0, Offset(-5, -5), 0.42),
    ]) {
      final in_ = Curves.easeOutBack.transform(_seg(p, at, at + 0.24));
      final shown = from == Offset.zero
          ? assembled
          : _seg(p, at, at + 0.1) * (1 - leaving);
      if (shown <= 0) continue;
      final away = from * (1 - in_ + leaving);
      _at(
        canvas,
        () => canvas.drawPath(
          _pieces[index],
          _stroke(_faded(look.color, shown), 1.3),
        ),
        dx: away.dx,
        dy: away.dy,
      );
    }
  });
  return Stack(
    alignment: Alignment.center,
    children: [
      if (assembled < 1) Opacity(opacity: 1 - assembled, child: look.glyph),
      jigsaw,
    ],
  );
}

// ----------------------------------------------------------------- domains

/// The racks move down a place, a new one coming in on top: round and round,
/// as if the stack never ended.
Widget _racks(_Look look, double p) => _draw(look, (canvas) {
  final rack = _parts('dns')[0];
  const step = 11.0;
  final moved = _ease(_seg(p, 0, 0.85));
  for (final (place, alpha) in [(-1, moved), (0, 1.0), (1, 1 - moved)]) {
    if (alpha <= 0) continue;
    _at(
      canvas,
      () => canvas.drawPath(rack, _fill(_faded(look.color, alpha))),
      dy: (place + moved) * step,
      // The one coming and the one going are a little further off.
      sx: 0.8 + 0.2 * alpha,
      py: 6.25,
    );
  }
});

// ----------------------------------------------------------------- uploads

/// The arrow flies up and out, and the next one rises from the tray.
Widget _upload(_Look look, double p) => _draw(look, (canvas) {
  final parts = _parts('upload');
  canvas.drawPath(parts[1], _fill(look.color));
  final leaving = p < 0.5;
  final t = leaving ? _easeIn(_seg(p, 0, 0.45)) : _ease(_seg(p, 0.45, 0.95));
  final alpha = leaving ? 1 - t : t;
  if (alpha <= 0) return;
  _at(
    canvas,
    () => canvas.drawPath(parts[0], _fill(_faded(look.color, alpha))),
    dy: leaving ? -7 * t : 6 * (1 - t),
  );
});

// ----------------------------------------------------------------- members

/// One more joins: the group makes room and a third comes out on the left.
Widget _members(_Look look, double p) => _draw(look, (canvas) {
  final parts = _parts('group');
  final paint = _fill(look.color);
  final t = p.clamp(0.0, 1.2);
  _at(
    canvas,
    () {
      final joined = t.clamp(0.0, 1.0);
      if (joined > 0) {
        // The one behind, mirrored about the front one, slides out.
        canvas
          ..save()
          ..translate(18 + 5 * (1 - t), 0)
          ..scale(-1, 1);
        final third = _fill(_faded(look.color, joined));
        canvas
          ..drawPath(parts[1], third)
          ..drawPath(parts[3], third)
          ..restore();
      }
      for (final part in parts) {
        canvas.drawPath(part, paint);
      }
    },
    dx: 3 * t,
    sx: 1 - 0.1 * t,
    sy: 1 - 0.1 * t,
  );
});

// ----------------------------------------------------------------- invites

/// The invitation is sent: the plus turns into a paper plane that flies off,
/// and someone hops in where the plus comes back.
Widget _invite(_Look look, double p) => _draw(look, (canvas) {
  final parts = _parts('personAdd');
  final paint = _fill(look.color);
  final hop = _bump(_seg(p, 0.74, 0.98));
  canvas.drawPath(parts[2], paint);
  _at(
    canvas,
    () => canvas.drawPath(parts[0], paint),
    py: 10.75,
    dy: -2.2 * hop,
    sx: 1 + 0.08 * hop,
    sy: 1 + 0.08 * hop,
  );

  // The plus: turns away, and back once the plane has gone.
  final plus = p < 0.5
      ? 1 - _ease(_seg(p, 0.02, 0.2))
      : Curves.easeOutBack.transform(_seg(p, 0.66, 0.86));
  if (plus > 0) {
    _at(
      canvas,
      () => canvas.drawPath(parts[1], paint),
      px: 18,
      py: 16,
      angle: math.pi * (1 - plus),
      sx: plus,
      sy: plus,
    );
  }

  final born = Curves.easeOutBack.transform(_seg(p, 0.16, 0.32));
  final flown = _easeIn(_seg(p, 0.36, 0.68));
  if (born <= 0 || flown >= 1) return;
  // A dart, its nose to the upper right.
  final plane = Path()
    ..moveTo(21.4, 12.6)
    ..lineTo(14.4, 15.4)
    ..lineTo(17.4, 16.6)
    ..lineTo(18.6, 19.6)
    ..close();
  _at(
    canvas,
    () => canvas.drawPath(plane, _fill(_faded(look.color, 1 - flown))),
    px: 18,
    py: 16,
    dx: 11 * flown,
    // Up in a curve.
    dy: -13 * flown * flown,
    sx: born,
    sy: born,
  );
});

// -------------------------------------------------------------- soundboard

/// Two beats: the woofer jumps and the tweeter answers.
Widget _thump(_Look look, double p) => _draw(look, (canvas) {
  final parts = _parts('speaker');
  final paint = _fill(look.color);
  double beat(double from) => _bump(_seg(p, from, from + 0.3));
  canvas.drawPath(parts[0], paint);
  // Each cone: its centre's height, how late it moves and how far.
  for (final (index, height, late, by) in const [
    (1, 7.5, 0.12, 0.22),
    (2, 15.5, 0.0, 0.18),
  ]) {
    final size = 1 + by * (beat(late) + beat(late + 0.45));
    _at(
      canvas,
      () => canvas.drawPath(parts[index], paint),
      sx: size,
      sy: size,
      py: height,
    );
  }
});

// -------------------------------------------------------------------- bans

/// The line across is taken out and put back.
Widget _ban(_Look look, double p) => _draw(look, (canvas) {
  final paint = _stroke(look.color);
  canvas.drawCircle(const Offset(12, 12), 10, paint);
  const from = Offset(4.95, 19.05), to = Offset(19.05, 4.95);
  final out = _ease(_seg(p, 0, 0.35));
  final back = _ease(_seg(p, 0.5, 0.82));
  if (p < 0.5) {
    if (out < 1) canvas.drawLine(Offset.lerp(from, to, out)!, to, paint);
  } else if (back > 0) {
    canvas.drawLine(from, Offset.lerp(from, to, back)!, paint);
  }
});
