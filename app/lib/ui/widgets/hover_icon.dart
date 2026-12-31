import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:opencord/ui/motion/oc_spring.dart';
import 'package:opencord/ui/motion/spring_value.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icon_parts.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/widgets/icon_path.dart';

part 'hover_icon_activity.dart';
part 'hover_icon_server.dart';

/// What every animation is given.
class _Look {
  const _Look(this.icon, this.size, this.color, this.colors);

  final IconData icon;
  final double size;
  final Color color;
  final OcColors colors;

  Icon get glyph => Icon(icon, size: size, color: color);
}

typedef _Build = Widget Function(_Look look, double p);

enum _Kind { held, once, loop }

/// How an icon moves while the pointer is on it. A [held] animation follows
/// the pointer (on and off), and [p] is how far it is. A one-shot plays once
/// each time the pointer arrives, over [duration], from 0 to 1. A loop plays
/// again and again for as long as the pointer stays, and finishes its round
/// (or, with [rewind], turns back) when it leaves. One-shots and loops start
/// and end in the icon's resting drawing.
class _Spec {
  const _Spec.held(this.build, {this.spring = OcSpring.pop})
    : kind = _Kind.held,
      duration = Duration.zero,
      rewind = false;
  const _Spec.once(this.build, {required this.duration})
    : kind = _Kind.once,
      spring = OcSpring.pop,
      rewind = false;
  const _Spec.loop(this.build, {required this.duration, this.rewind = false})
    : kind = _Kind.loop,
      spring = OcSpring.pop;

  final _Kind kind;
  final OcSpring spring;
  final Duration duration;
  final bool rewind;
  final _Build build;
}

final Map<int, _Spec> _specs = {
  OcIcons.add.codePoint: const _Spec.held(_add, spring: OcSpring(0.5, 0.3)),
  OcIcons.settings.codePoint: const _Spec.held(
    _settings,
    spring: OcSpring(0.6, 0.12),
  ),
  OcIcons.activity.codePoint: const _Spec.loop(
    _activity,
    duration: Duration(milliseconds: 3000),
    rewind: true,
  ),
  OcIcons.musicNote.codePoint: const _Spec.loop(
    _music,
    duration: Duration(milliseconds: 1000),
  ),
  OcIcons.chat.codePoint: const _Spec.once(
    _chat,
    duration: Duration(milliseconds: 1000),
  ),
  OcIcons.person.codePoint: const _Spec.once(
    _person,
    duration: Duration(milliseconds: 1500),
  ),
  OcIcons.key.codePoint: const _Spec.once(
    _key,
    duration: Duration(milliseconds: 1200),
  ),
  OcIcons.lock.codePoint: const _Spec.once(
    _lock,
    duration: Duration(milliseconds: 1200),
  ),
  OcIcons.palette.codePoint: const _Spec.once(
    _palette,
    duration: Duration(milliseconds: 1300),
  ),
  OcIcons.desktopWindows.codePoint: const _Spec.held(
    _windows,
    spring: OcSpring(0.45, 0.3),
  ),
  OcIcons.notifications.codePoint: const _Spec.once(
    _bell,
    duration: Duration(milliseconds: 1100),
  ),
  OcIcons.keyboard.codePoint: const _Spec.once(
    _keyboard,
    duration: Duration(milliseconds: 900),
  ),
  OcIcons.verifiedUser.codePoint: const _Spec.once(
    _trusted,
    duration: Duration(milliseconds: 1200),
  ),
  OcIcons.info.codePoint: const _Spec.once(
    _about,
    duration: Duration(milliseconds: 1300),
  ),
  OcIcons.speaker.codePoint: const _Spec.once(
    _thump,
    duration: Duration(milliseconds: 900),
  ),
  OcIcons.graphicEq.codePoint: const _Spec.loop(
    _wave,
    duration: Duration(milliseconds: 1100),
  ),
  OcIcons.code.codePoint: const _Spec.once(
    _commands,
    duration: Duration(milliseconds: 1100),
  ),
  OcIcons.shieldPerson.codePoint: const _Spec.once(
    _roles,
    duration: Duration(milliseconds: 1300),
  ),
  OcIcons.extension.codePoint: const _Spec.once(
    _puzzle,
    duration: Duration(milliseconds: 1800),
  ),
  OcIcons.dns.codePoint: const _Spec.loop(
    _racks,
    duration: Duration(milliseconds: 900),
  ),
  OcIcons.upload.codePoint: const _Spec.loop(
    _upload,
    duration: Duration(milliseconds: 900),
  ),
  OcIcons.group.codePoint: const _Spec.held(
    _members,
    spring: OcSpring(0.45, 0.3),
  ),
  OcIcons.personAdd.codePoint: const _Spec.once(
    _invite,
    duration: Duration(milliseconds: 1500),
  ),
  OcIcons.block.codePoint: const _Spec.once(
    _ban,
    duration: Duration(milliseconds: 1000),
  ),
};

/// Whether [icon] moves on hover.
bool movesOnHover(IconData icon) => _specs.containsKey(icon.codePoint);

/// An icon that moves while the pointer is on it. An icon with no movement
/// is drawn as it is. At rest the font's own glyph is drawn, so the icon
/// looks the same as everywhere else.
///
/// [replay] plays a one-shot again when it turns on: a settings page picked
/// with a click.
class HoverIcon extends StatefulWidget {
  const HoverIcon(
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
  final bool hovered;
  final bool replay;

  @override
  State<HoverIcon> createState() => _HoverIconState();
}

class _HoverIconState extends State<HoverIcon>
    with SingleTickerProviderStateMixin {
  AnimationController? _once;

  _Spec? get _spec => _specs[widget.icon.codePoint];

  AnimationController get _controller =>
      _once ??= AnimationController(vsync: this)
        ..addStatusListener((status) {
          // Back to rest, ready for the next arrival.
          if (status == AnimationStatus.completed) _once!.value = 0;
        });

  @override
  void didUpdateWidget(HoverIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    final spec = _spec;
    if (spec == null || spec.kind == _Kind.held) return;
    if (MediaQuery.disableAnimationsOf(context)) return;
    if (spec.kind == _Kind.loop) {
      if (widget.hovered && !oldWidget.hovered) {
        _controller
          ..duration = spec.duration
          ..repeat();
      } else if (!widget.hovered && oldWidget.hovered) {
        _settle(spec);
      }
      return;
    }
    final started =
        (widget.hovered && !oldWidget.hovered) ||
        (widget.replay && !oldWidget.replay);
    if (!started || _controller.isAnimating) return;
    _controller
      ..duration = spec.duration
      ..forward(from: 0);
  }

  /// The pointer left a loop: it finishes its round, or turns back.
  void _settle(_Spec spec) {
    final controller = _once;
    if (controller == null || !controller.isAnimating) return;
    final value = controller.value;
    if (!spec.rewind) {
      controller.animateTo(
        1,
        duration: spec.duration * (1 - value),
        curve: Curves.linear,
      );
    } else if (value < 0.5) {
      controller.animateBack(
        0,
        duration: const Duration(milliseconds: 400),
        curve: Curves.easeInOut,
      );
    } else {
      controller.animateTo(
        1,
        duration: const Duration(milliseconds: 400),
        curve: Curves.easeInOut,
      );
    }
  }

  @override
  void dispose() {
    _once?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final spec = _spec;
    final glyph = Icon(widget.icon, size: widget.size, color: widget.color);
    if (spec == null) return glyph;
    final look = _Look(widget.icon, widget.size, widget.color, context.oc);
    if (spec.kind == _Kind.held) {
      return SpringValue(
        target: widget.hovered ? 1 : 0,
        spring: spec.spring,
        builder: (context, p, _) =>
            p.abs() < 0.002 ? glyph : spec.build(look, p),
      );
    }
    final once = _once;
    if (once == null) return glyph;
    return AnimatedBuilder(
      animation: once,
      builder: (context, _) =>
          once.value == 0 ? glyph : spec.build(look, once.value),
    );
  }
}

// ---------------------------------------------------------------- helpers

double _seg(double p, double from, double to) =>
    ((p - from) / (to - from)).clamp(0.0, 1.0);

double _ease(double t) => Curves.easeInOutCubic.transform(t);
double _easeIn(double t) => Curves.easeInQuad.transform(t);

/// 0 at both ends, 1 in the middle.
double _bump(double t) => math.sin(math.pi * t.clamp(0.0, 1.0));

final Map<String, List<Path>> _built = {};

List<Path> _parts(String name) =>
    _built[name] ??= [for (final data in iconParts[name]!) pathFromData(data)];

class _Drawing extends CustomPainter {
  const _Drawing(this.draw);

  final void Function(Canvas canvas) draw;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24);
    draw(canvas);
  }

  @override
  bool shouldRepaint(_Drawing oldDelegate) => true;
}

/// A drawing in a 24 unit square, [look.size] on a side, centred.
Widget _draw(_Look look, void Function(Canvas canvas) draw) => Center(
  child: SizedBox.square(
    dimension: look.size,
    child: CustomPaint(painter: _Drawing(draw)),
  ),
);

Paint _fill(Color color) => Paint()
  ..style = PaintingStyle.fill
  ..isAntiAlias = true
  ..color = color;

Paint _stroke(Color color, [double width = 1.5]) => Paint()
  ..style = PaintingStyle.stroke
  ..strokeWidth = width
  ..strokeCap = StrokeCap.round
  ..strokeJoin = StrokeJoin.round
  ..isAntiAlias = true
  ..color = color;

/// [draw] moved by ([dx], [dy]), then turned and scaled about ([px], [py]).
void _at(
  Canvas canvas,
  void Function() draw, {
  double dx = 0,
  double dy = 0,
  double angle = 0,
  double sx = 1,
  double sy = 1,
  double px = 12,
  double py = 12,
}) {
  canvas
    ..save()
    ..translate(px + dx, py + dy)
    ..rotate(angle)
    ..scale(sx, sy)
    ..translate(-px, -py);
  draw();
  canvas.restore();
}

// --------------------------------------------------------------------- add

/// The plus turns a quarter turn, which it looks the same after, and swells
/// a little on the way.
Widget _add(_Look look, double p) => Transform.scale(
  scale: 1 + 0.1 * math.sin(p.clamp(0.0, 1.0) * math.pi),
  child: Transform.rotate(angle: p * math.pi / 2, child: look.glyph),
);

// --------------------------------------------------------------- settings

/// The plain nut becomes the toothed gear as it turns half a turn. Both look
/// the same half a turn on, so each rests looking as it was drawn.
Widget _settings(_Look look, double p) {
  final gear = _ease(_seg(p, 0.15, 0.85));
  return Transform.rotate(
    angle: p * math.pi,
    child: Stack(
      alignment: Alignment.center,
      children: [
        Opacity(opacity: 1 - gear, child: look.glyph),
        Opacity(
          opacity: gear,
          child: Icon(OcIcons.settingsGear, size: look.size, color: look.color),
        ),
      ],
    ),
  );
}

// ------------------------------------------------------------------- music

/// The note hops twice and sways, like it is keeping time.
Widget _music(_Look look, double p) {
  final unit = look.size / 24;
  final hop = math.sin(2 * math.pi * p).abs() * (1 - 0.4 * p);
  final sway = 0.2 * math.sin(4 * math.pi * p) * (1 - p);
  return Transform.translate(
    offset: Offset(0, -2.6 * unit * hop),
    child: Transform.rotate(
      angle: sway,
      alignment: const Alignment(0, 0.8),
      child: look.glyph,
    ),
  );
}

// -------------------------------------------------------------------- chat

/// The dots rise and fall in a wave, left to right.
Widget _chat(_Look look, double p) => _draw(look, (canvas) {
  final parts = _parts('chat');
  final paint = _fill(look.color);
  canvas.drawPath(parts[0], paint);
  final envelope = _bump(p);
  for (var i = 0; i < 3; i++) {
    final dy = -2.0 * envelope * math.sin(2 * math.pi * 1.5 * p - i * 1.2);
    _at(canvas, () => canvas.drawPath(parts[1 + i], paint), dy: dy);
  }
});

// ----------------------------------------------------------------- profile

/// The head crouches, jumps, falls back onto the shoulders and bounces on
/// them, lower each time, then settles back in its place. The fall and the
/// bounces follow gravity (a drop's time goes with the square root of its
/// height), and the head stretches as it falls and squashes as it lands.
Widget _person(_Look look, double p) => _draw(look, (canvas) {
  final parts = _parts('person');
  final paint = _fill(look.color);

  // The moments of the run: the head's height above its place is 1.8 at the
  // top of the jump, and it lands on the shoulders 1.5 below its place.
  const crouch = 0.06, top = 0.23, land = 0.461, rest1 = 0.715, rest2 = 0.854;

  // How far down the head is from its place.
  double drop() {
    if (p < crouch) return 0;
    if (p < top) {
      final t = _seg(p, crouch, top);
      return -1.8 * (1 - (1 - t) * (1 - t));
    }
    if (p < land) {
      final t = _seg(p, top, land);
      return -1.8 + 3.3 * t * t;
    }
    if (p < rest1) {
      final t = _seg(p, land, rest1);
      return 1.5 - 1.0 * 4 * t * (1 - t);
    }
    if (p < rest2) {
      final t = _seg(p, rest1, rest2);
      return 1.5 - 0.3 * 4 * t * (1 - t);
    }
    return 1.5 * (1 - _ease(_seg(p, rest2, 1)));
  }

  // 1 as the head lands, fading over the next moments; smaller each time.
  double impact() {
    var s = 0.0;
    for (final (at, force) in const [
      (land, 1.0),
      (rest1, 0.55),
      (rest2, 0.3),
    ]) {
      s = math.max(s, force * (1 - (p - at).abs() / 0.045));
    }
    return s.clamp(0.0, 1.0);
  }

  final hit = impact();
  var stretch = 0.0;
  if (p > top && p < land) stretch = 0.12 * _seg(p, top, land);
  if (p < crouch) stretch = -0.12 * _bump(_seg(p, 0, crouch));
  if (p >= crouch && p < top) stretch = 0.08 * (1 - _seg(p, crouch, top));
  final sy = 1 - 0.2 * hit + stretch;
  final sx = 1 + 0.16 * hit - stretch * 0.5;

  _at(
    canvas,
    () => canvas.drawPath(parts[1], paint),
    py: 22.75,
    sy: 1 - 0.05 * hit,
  );
  _at(
    canvas,
    () => canvas.drawPath(parts[0], paint),
    py: 10.75,
    dy: drop(),
    sx: sx,
    sy: sy,
  );
});

// --------------------------------------------------------------------- key

/// The key is pushed in, turned part of a turn about its own length like it
/// is opening a lock (a little past the stop, then it settles), turned back
/// and drawn out.
Widget _key(_Look look, double p) {
  final push = _ease(_seg(p, 0, 0.2)) * (1 - _ease(_seg(p, 0.82, 1)));
  final turnIn = Curves.easeOutBack.transform(_seg(p, 0.2, 0.42));
  final turnOut = _ease(_seg(p, 0.62, 0.82));
  // About 60 degrees.
  final turn = 1.05 * turnIn * (1 - turnOut);
  // The key lies from the top right to the bottom left, so its length points
  // 135 degrees round.
  const along = 3 * math.pi / 4;
  final shift = 1.4 * push * look.size / 24;
  return Transform.translate(
    offset: Offset(-shift * math.sqrt1_2, shift * math.sqrt1_2),
    child: Transform(
      alignment: Alignment.center,
      transform: Matrix4.identity()
        ..setEntry(3, 2, 1 / (look.size * 3.5))
        ..rotateZ(along)
        ..rotateX(turn)
        ..rotateZ(-along),
      child: look.glyph,
    ),
  );
}

// -------------------------------------------------------------------- lock

/// The shackle springs open, hangs there, and snaps shut with a small jolt.
Widget _lock(_Look look, double p) => _draw(look, (canvas) {
  final parts = _parts('lock');
  final paint = _fill(look.color);
  final open = p < 0.5
      ? Curves.easeOutBack.transform(_seg(p, 0, 0.3))
      : 1 - _easeIn(_seg(p, 0.5, 0.7));
  final jolt = 0.45 * _bump(_seg(p, 0.68, 0.84));
  _at(canvas, () {
    canvas.drawPath(parts[1], paint);
    _at(
      canvas,
      () => canvas.drawPath(parts[0], paint),
      px: 18,
      py: 9.25,
      dy: -2.2 * open,
      angle: 0.55 * open,
    );
  }, dy: jolt);
});

// ----------------------------------------------------------------- palette

/// The swatches fan out from the bottom left corner. They fold shut, one
/// behind the next, and open out again with a little overshoot.
Widget _palette(_Look look, double p) => _draw(look, (canvas) {
  final parts = _parts('palette');
  final paint = _fill(look.color);
  // 0 open, 1 shut.
  double shut(double at) {
    final t = at.clamp(0.0, 1.0);
    if (t < 0.5) return _ease(_seg(t, 0, 0.38));
    return 1 - Curves.easeOutBack.transform(_seg(t, 0.5, 0.88));
  }

  // The swatches from the back (the bottom one) to the front (the left one):
  // each hides what is behind it, so they stack like paper.
  final angles = [0.0, -0.52 * shut(p), -1.05 * shut(p - 0.04)];
  canvas.saveLayer(const Rect.fromLTWH(-4, -4, 32, 32), Paint());
  for (final k in const [2, 1, 0]) {
    _at(
      canvas,
      () {
        canvas.drawPath(
          parts[2 * k + 1],
          Paint()
            ..style = PaintingStyle.fill
            ..blendMode = BlendMode.clear,
        );
        canvas.drawPath(parts[2 * k], paint);
      },
      px: 6,
      py: 18,
      angle: angles[k],
    );
  }
  canvas.drawPath(parts[6], paint);
  canvas.restore();
});

// ----------------------------------------------------------------- windows

/// A small window opens on the screen while the pointer is on it.
Widget _windows(_Look look, double p) {
  final window = _draw(look, (canvas) {
    final scale = p.clamp(0.0, 1.2);
    final paint = _stroke(look.color, 1.3);
    const width = 11.0, height = 6.4;
    _at(
      canvas,
      () {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCenter(
              center: const Offset(12, 7.6),
              width: width,
              height: height,
            ),
            const Radius.circular(1.6),
          ),
          _fill(look.colors.surface),
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCenter(
              center: const Offset(12, 7.6),
              width: width,
              height: height,
            ),
            const Radius.circular(1.6),
          ),
          paint,
        );
        canvas.drawLine(const Offset(7.6, 6.2), const Offset(16.4, 6.2), paint);
      },
      px: 12,
      py: 7.6,
      sx: scale,
      sy: scale,
    );
  });
  return Stack(alignment: Alignment.center, children: [look.glyph, window]);
}

// -------------------------------------------------------------------- bell

/// A damped swing from the top, the clapper a beat behind.
Widget _bell(_Look look, double p) => _draw(look, (canvas) {
  final parts = _parts('bell');
  final paint = _fill(look.color);
  double swing(double at) {
    final t = (at).clamp(0.0, 1.0);
    return 0.42 *
        math.exp(-2.4 * t) *
        math.sin(2 * math.pi * 3 * t) *
        (1 - _seg(t, 0.85, 1));
  }

  _at(
    canvas,
    () {
      canvas.drawPath(parts[0], paint);
      _at(
        canvas,
        () => canvas.drawPath(parts[1], paint),
        px: 12,
        py: 17.5,
        angle: -0.6 * swing(p - 0.05),
      );
    },
    px: 12,
    py: 1.5,
    angle: swing(p),
  );
});

// ---------------------------------------------------------------- keyboard

const List<(double, double)> _keyCentres = [
  (6, 9),
  (6, 12),
  (9, 12),
  (9, 9),
  (12, 9),
  (12, 12),
  (15, 9),
  (15, 12),
  (18, 9),
  (18, 12),
];

/// The keys are pressed in a run from left to right.
Widget _keyboard(_Look look, double p) => _draw(look, (canvas) {
  final parts = _parts('keyboard');
  final paint = _fill(look.color);
  canvas.drawPath(parts[0], paint);
  for (final (i, (x, y)) in _keyCentres.indexed) {
    final delay = (x - 6) / 12 * 0.5;
    final press = _bump(_seg(p, delay, delay + 0.3));
    _at(
      canvas,
      () => canvas.drawPath(parts[1 + i], paint),
      px: x,
      py: y,
      dy: 1.1 * press,
      sx: 1 - 0.3 * press,
      sy: 1 - 0.3 * press,
    );
  }
});

// ----------------------------------------------------------------- trusted

/// The shield swells, the tick is rubbed out and drawn again.
Widget _trusted(_Look look, double p) => _draw(look, (canvas) {
  final parts = _parts('verifiedUser');
  final paint = _fill(look.color);
  _at(
    canvas,
    () => canvas.drawPath(parts[1], paint),
    sx: 1 + 0.05 * _bump(_seg(p, 0.05, 0.5)),
    sy: 1 + 0.05 * _bump(_seg(p, 0.05, 0.5)),
  );
  final drawn = p < 0.3
      ? 1 - _ease(_seg(p, 0, 0.15))
      : _ease(_seg(p, 0.3, 0.7));
  final pop = 1 + 0.25 * _bump(_seg(p, 0.66, 0.95));
  if (drawn <= 0) return;
  canvas
    ..save()
    ..clipRect(Rect.fromLTRB(8, 8, 8 + 8.5 * drawn, 16));
  _at(
    canvas,
    () => canvas.drawPath(parts[0], paint),
    px: 12,
    py: 12,
    sx: pop,
    sy: pop,
  );
  canvas.restore();
});

// ------------------------------------------------------------------- about

/// The icon is rubbed out, the circle is drawn round, then the stroke and
/// the dot are put in.
Widget _about(_Look look, double p) => _draw(look, (canvas) {
  final parts = _parts('info');
  final erase = 1 - _seg(p, 0, 0.1);
  Color shade(double alpha) =>
      look.color.withValues(alpha: look.color.a * alpha);

  if (p < 0.1) {
    for (final part in parts) {
      canvas.drawPath(part, _fill(shade(erase)));
    }
    return;
  }

  final sweep = _ease(_seg(p, 0.12, 0.62)) * 2 * math.pi;
  canvas.save();
  if (sweep < 2 * math.pi) {
    final wedge = Path()
      ..moveTo(12, 12)
      ..lineTo(12, -4)
      ..arcTo(
        Rect.fromCircle(center: const Offset(12, 12), radius: 16),
        -math.pi / 2,
        sweep,
        false,
      )
      ..close();
    canvas.clipPath(wedge);
  }
  canvas.drawPath(parts[2], _fill(look.color));
  canvas.restore();

  final stem = _ease(_seg(p, 0.62, 0.82));
  if (stem > 0) {
    canvas
      ..save()
      ..clipRect(Rect.fromLTRB(10, 10, 14, 10 + 8 * stem));
    canvas.drawPath(parts[0], _fill(look.color));
    canvas.restore();
  }

  final dot = Curves.easeOutBack.transform(_seg(p, 0.8, 0.95));
  if (dot > 0) {
    _at(
      canvas,
      () => canvas.drawPath(parts[1], _fill(look.color)),
      px: 12,
      py: 8,
      sx: dot,
      sy: dot,
    );
  }
});
