import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:opencord/features/soundboard/sound_span.dart';
import 'package:opencord/features/soundboard/sound_timeline.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_text.dart';

/// What the time line is drawn with.
@immutable
class TimelineColors {
  const TimelineColors({
    required this.bars,
    required this.chosen,
    required this.window,
    required this.edge,
    required this.onEdge,
    required this.ruler,
  });

  TimelineColors.of(OcColors colors)
    : bars = colors.textMuted.withValues(alpha: 0.55),
      chosen = colors.text,
      window = colors.selected,
      edge = colors.text,
      onEdge = colors.elevated,
      ruler = colors.textMuted;

  final Color bars;
  final Color chosen;
  final Color window;
  final Color edge;
  final Color onEdge;
  final Color ruler;

  @override
  bool operator ==(Object other) =>
      other is TimelineColors &&
      other.bars == bars &&
      other.chosen == chosen &&
      other.window == window &&
      other.edge == edge &&
      other.onEdge == onEdge &&
      other.ruler == ruler;

  @override
  int get hashCode => Object.hash(bars, chosen, window, edge, onEdge, ruler);
}

/// Bars for [waveform] from [view], between [top] and [bottom]: each the
/// loudest of the slices under it, so nothing is skipped when zoomed out.
void _paintBars(
  Canvas canvas, {
  required List<double> waveform,
  required int total,
  required SoundSpan span,
  required SoundView view,
  required TimelineColors colors,
  required double width,
  required double top,
  required double bottom,
}) {
  if (waveform.isEmpty || total <= 0) return;
  const pitch = 3.0;
  final middle = (top + bottom) / 2;
  final reach = (bottom - top) / 2 * 0.92;
  final paint = Paint()
    ..strokeWidth = 2
    ..strokeCap = StrokeCap.round;
  final perPixel = view.length / width;
  final perMs = waveform.length / total;
  for (var x = pitch / 2; x < width; x += pitch) {
    final time = view.start + x * perPixel;
    final first = ((time - pitch / 2 * perPixel) * perMs).floor().clamp(
      0,
      waveform.length - 1,
    );
    final after = ((time + pitch / 2 * perPixel) * perMs).ceil().clamp(
      first + 1,
      waveform.length,
    );
    var peak = 0.0;
    for (var i = first; i < after; i++) {
      peak = math.max(peak, waveform[i]);
    }
    final half = math.max(1.0, peak.clamp(0.0, 1.0) * reach);
    paint.color = time >= span.start && time <= span.end
        ? colors.chosen
        : colors.bars;
    canvas.drawLine(Offset(x, middle - half), Offset(x, middle + half), paint);
  }
}

/// The ruler, the chosen part with its two handles, and the bars.
class TimelinePainter extends CustomPainter {
  TimelinePainter({
    required this.waveform,
    required this.total,
    required this.span,
    required this.view,
    required this.colors,
  });

  final List<double> waveform;
  final int total;
  final SoundSpan span;
  final SoundView view;
  final TimelineColors colors;

  /// Time between labelled marks, the first that leaves them room.
  static const _steps = [100, 200, 500, 1000, 2000, 5000, 10000, 15000, 30000];
  static const _room = 64.0;

  static const handleWidth = 9.0;

  /// A handle goes outside the part, so as not to cover it, unless the part
  /// reaches that side of the view and it would be cut off there.
  static bool startHandleInside(double left) => left > -1 && left < handleWidth;

  static bool endHandleInside(double right, double width) =>
      right < width + 1 && right > width - handleWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final perPixel = view.length / size.width;
    double x(num time) => (time - view.start) / perPixel;
    const top = SoundTimeline.rulerHeight;
    final left = x(span.start);
    final right = x(span.end);
    canvas.drawRect(
      Rect.fromLTRB(left, top, right, size.height),
      Paint()..color = colors.window,
    );
    _paintRuler(canvas, size, perPixel);
    _paintBars(
      canvas,
      waveform: waveform,
      total: total,
      span: span,
      view: view,
      colors: colors,
      width: size.width,
      top: top + 6,
      bottom: size.height - 6,
    );
    final fill = Paint()..color = colors.edge;
    final grip = Paint()
      ..color = colors.onEdge
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round;
    final handles = [
      (startHandleInside(left) ? left : left - handleWidth, -1.0),
      (endHandleInside(right, size.width) ? right - handleWidth : right, 1.0),
    ];
    for (final (from, side) in handles) {
      const round = Radius.circular(5);
      final rect = Rect.fromLTWH(from, top, handleWidth, size.height - top);
      canvas.drawRRect(
        RRect.fromRectAndCorners(
          rect,
          topLeft: side < 0 ? round : Radius.zero,
          bottomLeft: side < 0 ? round : Radius.zero,
          topRight: side > 0 ? round : Radius.zero,
          bottomRight: side > 0 ? round : Radius.zero,
        ),
        fill,
      );
      final middle = (top + size.height) / 2;
      canvas.drawLine(
        Offset(rect.center.dx, middle - 9),
        Offset(rect.center.dx, middle + 9),
        grip,
      );
    }
  }

  void _paintRuler(Canvas canvas, Size size, double perPixel) {
    final step = _steps.firstWhere(
      (step) => step / perPixel >= _room,
      orElse: () => 60000,
    );
    final minor = step / 5;
    final line = Paint()
      ..color = colors.ruler.withValues(alpha: 0.5)
      ..strokeWidth = 1;
    for (var i = (view.start / minor).ceil(); i * minor <= view.end; i++) {
      final time = i * minor;
      final at = (time - view.start) / perPixel;
      final major = i % 5 == 0;
      canvas.drawLine(
        Offset(at, SoundTimeline.rulerHeight - (major ? 7 : 3)),
        Offset(at, SoundTimeline.rulerHeight - 1),
        line,
      );
      if (!major) continue;
      final label = TextPainter(
        text: TextSpan(
          text: rulerLabel(time.round(), step),
          style: OcText.meta.copyWith(fontSize: 10, color: colors.ruler),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      if (at + 3 + label.width <= size.width) {
        label.paint(canvas, Offset(at + 3, 2));
      }
      label.dispose();
    }
  }

  @override
  bool shouldRepaint(TimelinePainter old) =>
      old.waveform != waveform ||
      old.span != span ||
      old.view != view ||
      old.colors != colors;
}

/// `0:05`, or `0:05.5` where the marks are under a second apart.
String rulerLabel(int ms, int step) {
  final minutes = ms ~/ 60000;
  final rest = (ms - minutes * 60000) / 1000;
  final seconds = step < 1000
      ? rest.toStringAsFixed(1).padLeft(4, '0')
      : rest.round().toString().padLeft(2, '0');
  return '$minutes:$seconds';
}

/// Where the sound is while it plays.
class PlayheadPainter extends CustomPainter {
  PlayheadPainter({
    required this.playback,
    required this.span,
    required this.view,
    required this.color,
  }) : super(repaint: playback);

  final Animation<double> playback;
  final SoundSpan span;
  final SoundView view;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (!playback.isAnimating) return;
    final time = span.start + playback.value * span.length;
    final x = (time - view.start) / view.length * size.width;
    canvas.drawLine(
      Offset(x, 0),
      Offset(x, size.height),
      Paint()
        ..color = color
        ..strokeWidth = 2,
    );
    canvas.drawCircle(
      Offset(x, SoundTimeline.rulerHeight - 4),
      4,
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(PlayheadPainter old) =>
      old.span != span || old.view != view || old.color != color;
}
