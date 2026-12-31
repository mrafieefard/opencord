import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

/// The update square's and the restart animation's colours (background
/// updates plan, Global Constraints). The same in both themes.
abstract final class UpdateColors {
  /// The title row's update button: its icon, in both themes.
  static const button = Color(0xFF2EA043);

  /// The arrow's gradient, and the tile's wash at [washRest] or
  /// [washHover] opacity.
  static const iconFrom = Color(0xFF3D85F7);
  static const iconTo = Color(0xFF8B5CF6);

  /// The arrow's stops, from the mockup's `linear-gradient(150deg, … 15%,
  /// … 85%)`.
  static const iconStops = [0.15, 0.85];

  static const washRest = 0.16;
  static const washHover = 0.24;

  /// The fill that covers the window during an update restart.
  static const fillFrom = Color(0xFF2F9A62);
  static const fillTo = Color(0xFF1C7A64);

  /// The native window's background on the covered path: the fill's middle.
  static const windowBackground = Color(0xFF268A63);

  /// The arrow's own colour under its gradient: any opaque colour, as the
  /// gradient replaces it (`BlendMode.srcIn`).
  static const iconMask = Color(0xFFFFFFFF);

  /// While the window is covered (design: "The restart animation"): the
  /// square, its icon and the captions are white on the fill.
  static const onFill = Color(0xFFFFFFFF);

  /// The square's float on the fill (the mockup's `rgba(255,255,255,.12)`).
  static final onFillFloat = onFill.withValues(alpha: 0.12);

  /// The tile on the fill (`rgba(255,255,255,.14)`).
  static final onFillTile = onFill.withValues(alpha: 0.14);

  /// The ring ahead of the wave's edge (`rgba(255,255,255,.45)`).
  static final ring = onFill.withValues(alpha: 0.45);

  /// The caption's second line (`opacity: .75`).
  static final captionMuted = onFill.withValues(alpha: 0.75);

  /// Every gradient here runs at 150°, as CSS measures it.
  static const degrees = 150.0;

  static const icon = CssLinearGradient(
    degrees: degrees,
    colors: [iconFrom, iconTo],
    stops: iconStops,
  );

  static CssLinearGradient wash(double opacity) => CssLinearGradient(
    degrees: degrees,
    colors: [
      iconFrom.withValues(alpha: opacity),
      iconTo.withValues(alpha: opacity),
    ],
  );

  static const fill = CssLinearGradient(
    degrees: degrees,
    colors: [fillFrom, fillTo],
  );
}

/// CSS's `linear-gradient(<degrees>deg, …)` over whatever box it paints:
/// 0° points up and angles turn clockwise, and the line is just long enough
/// that the first and last colours reach the box's corners.
class CssLinearGradient extends Gradient {
  const CssLinearGradient({
    required this.degrees,
    required super.colors,
    super.stops,
  });

  final double degrees;

  /// Where the gradient line starts and ends over [rect].
  static (Offset, Offset) line(Rect rect, double degrees) {
    final radians = degrees * math.pi / 180;
    final direction = Offset(math.sin(radians), -math.cos(radians));
    final length =
        (rect.width * direction.dx).abs() + (rect.height * direction.dy).abs();
    final half = direction * (length / 2);
    return (rect.center - half, rect.center + half);
  }

  @override
  Shader createShader(Rect rect, {TextDirection? textDirection}) {
    final (start, end) = line(rect, degrees);
    return ui.Gradient.linear(start, end, colors, _stops());
  }

  List<double>? _stops() {
    if (stops case final stops?) return stops;
    if (colors.length == 2) return null;
    return [for (var i = 0; i < colors.length; i++) i / (colors.length - 1)];
  }

  @override
  CssLinearGradient scale(double factor) => withOpacity(factor);

  @override
  CssLinearGradient withOpacity(double opacity) => CssLinearGradient(
    degrees: degrees,
    colors: [
      for (final color in colors) color.withValues(alpha: color.a * opacity),
    ],
    stops: stops,
  );
}
