import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/model/sound.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/ui/theme/oc_colors.dart';

/// The sound [userId] is playing on [serverKey] now, if any (§11.6).
SoundPlay? playingSound(WidgetRef ref, String serverKey, int userId) =>
    ref.watch(soundPlaysProvider(serverKey).select((plays) => plays[userId]));

/// A blue 2 px ring just inside [child]'s edge while a sound plays (Phase 2
/// plan §11.6): where the speaking ring goes, which gives way to it. A circle
/// around avatars; around tiles a rounded rectangle of [radius].
class SoundboardRing extends StatelessWidget {
  const SoundboardRing({
    super.key,
    required this.playing,
    required this.child,
    this.radius,
  });

  final bool playing;
  final Widget child;

  /// A rounded rectangle with this radius; a circle when null.
  final double? radius;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      foregroundPainter: playing
          ? _Ring(color: context.oc.soundboardRing, radius: radius)
          : null,
      child: child,
    );
  }
}

class _Ring extends CustomPainter {
  const _Ring({required this.color, required this.radius});

  final Color color;
  final double? radius;

  static const _width = 2.0;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(_width / 2);
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = _width;
    if (radius case final radius?) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, Radius.circular(radius - _width / 2)),
        paint,
      );
    } else {
      canvas.drawOval(rect, paint);
    }
  }

  @override
  bool shouldRepaint(_Ring old) => old.color != color || old.radius != radius;
}
