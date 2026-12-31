import 'package:flutter/material.dart';

import 'package:opencord/core/model/presence.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_text.dart';

/// Up to two letters: the first letters of the first and last word.
String initialsOf(String name) {
  final words = name.trim().split(RegExp(r'\s+'));
  if (words.first.isEmpty) return '?';
  final first = words.first.characters.first;
  final last = words.length > 1 ? words.last.characters.first : '';
  return (first + last).toUpperCase();
}

/// A picture, or initials on a grey picked from the id (§5.2). Users are
/// circles; servers and channels are rounded squares.
class OcAvatar extends StatelessWidget {
  const OcAvatar({
    super.key,
    required this.id,
    required this.name,
    this.size = 36,
    this.borderRadius,
    this.inverted = false,
    this.presence,
    this.speaking = false,
    this.speakingColor,
    this.ringColor,
    this.image,
    this.backgroundColor,
    this.initialsStyle,
  });

  /// Picks the grey, so the same user or server always looks the same.
  final Object id;
  final String name;
  final double size;

  /// Rounded square with this radius; a circle when null.
  final double? borderRadius;

  /// Accent background and onAccent letters, for selected servers.
  final bool inverted;
  final Presence? presence;

  /// A 2 px ring in the text color (§5.3).
  final bool speaking;

  /// The speaking ring in another color, like the soundboard's blue.
  final Color? speakingColor;

  /// The color behind the avatar, used for the presence badge's ring.
  final Color? ringColor;

  /// A profile picture or server icon; the initials show while it loads
  /// and if it can't be read.
  final ImageProvider? image;

  /// Overrides the background color.
  final Color? backgroundColor;

  /// Overrides the initials text style.
  final TextStyle? initialsStyle;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final shape = borderRadius == null
        ? const CircleBorder()
        : RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(borderRadius!),
          );
    final initials = Text(
      initialsOf(name),
      maxLines: 1,
      overflow: TextOverflow.clip,
      textScaler: TextScaler.noScaling,
      style:
          initialsStyle ??
          OcText.bodyStrong.copyWith(
            fontSize: initialsFontSize(size),
            height: 1,
            color: inverted ? colors.onAccent : colors.text,
          ),
    );
    final image = this.image;
    final avatar = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      clipBehavior: image == null ? Clip.none : Clip.antiAlias,
      decoration: ShapeDecoration(
        shape: shape,
        color:
            backgroundColor ??
            (inverted ? colors.accent : colors.avatarShade(id)),
      ),
      foregroundDecoration: speaking
          ? ShapeDecoration(
              shape: shape.copyWith(
                side: BorderSide(color: speakingColor ?? colors.text, width: 2),
              ),
            )
          : null,
      child: image == null
          ? initials
          : Image(
              image: image,
              width: size,
              height: size,
              fit: BoxFit.cover,
              gaplessPlayback: true,
              frameBuilder: (context, child, frame, sync) =>
                  frame == null && !sync ? initials : child,
              errorBuilder: (context, error, stack) => initials,
            ),
    );
    final presence = this.presence;
    if (presence == null) return avatar;
    final badge = presenceBadgeSize(size);
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          avatar,
          Positioned(
            right: -PresenceBadge.overhang - PresenceBadge.ring,
            bottom: -PresenceBadge.overhang - PresenceBadge.ring,
            child: PresenceBadge(
              presence: presence,
              size: badge,
              ringColor: ringColor ?? colors.sidebar,
            ),
          ),
        ],
      ),
    );
  }
}

/// The initials' font size in an avatar of [size]: the design's own at the
/// sizes it uses, and the line through them for any other.
double initialsFontSize(double size) =>
    _initialsFontSizes[size] ?? 0.31 * size + 1.7;

final _initialsFontSizes = <double, double>{
  20.0: 8.0,
  22.0: 8.5,
  26.0: 9.5,
  32.0: 12.0,
  34.0: 12.0,
  36.0: 12.5,
  40.0: 13.5,
  72.0: 24.0,
};

/// Presence badge diameter for an avatar of [avatarSize].
double presenceBadgeSize(double avatarSize) => avatarSize >= 60
    ? 16
    : avatarSize >= 30
    ? 12
    : 9;

/// Presence drawn as a shape, never a color (§5.3): online is a filled
/// circle, idle has a moon cut out, do not disturb a bar, offline is a ring.
class PresenceBadge extends StatelessWidget {
  const PresenceBadge({
    super.key,
    required this.presence,
    this.size = 12,
    required this.ringColor,
  });

  /// Width of the ring that separates the badge from what is behind it.
  static const double ring = 2;

  /// How far the badge's disc reaches past the avatar's edge, not counting
  /// the ring.
  static const double overhang = 2;

  final Presence presence;
  final double size;
  final Color ringColor;

  @override
  Widget build(BuildContext context) {
    final extent = size + ring * 2;
    return Semantics(
      label: presence.label,
      child: CustomPaint(
        size: Size.square(extent),
        painter: PresencePainter(
          presence: presence,
          color: context.oc.text,
          ringColor: ringColor,
          ring: ring,
        ),
      ),
    );
  }
}

class PresencePainter extends CustomPainter {
  const PresencePainter({
    required this.presence,
    required this.color,
    required this.ringColor,
    this.ring = 0,
  });

  final Presence presence;
  final Color color;
  final Color ringColor;
  final double ring;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final outer = size.shortestSide / 2;
    final radius = outer - ring;
    if (ring > 0) {
      canvas.drawCircle(center, outer, Paint()..color = ringColor);
    }
    final fill = Paint()
      ..color = color
      ..isAntiAlias = true;
    final disc = Path()
      ..addOval(Rect.fromCircle(center: center, radius: radius));
    switch (presence) {
      case Presence.online:
        canvas.drawPath(disc, fill);
      case Presence.idle:
        final bite = Path()
          ..addOval(
            Rect.fromCircle(
              center: center.translate(-radius * 0.45, -radius * 0.45),
              radius: radius * 0.68,
            ),
          );
        canvas.drawPath(
          Path.combine(PathOperation.difference, disc, bite),
          fill,
        );
      case Presence.doNotDisturb:
        final bar = Path()
          ..addRRect(
            RRect.fromRectAndRadius(
              Rect.fromCenter(
                center: center,
                width: radius * 1.2,
                height: radius * 0.42,
              ),
              Radius.circular(radius * 0.21),
            ),
          );
        canvas.drawPath(
          Path.combine(PathOperation.difference, disc, bar),
          fill,
        );
      case Presence.offline:
        final hole = Path()
          ..addOval(Rect.fromCircle(center: center, radius: radius * 0.5));
        canvas.drawPath(
          Path.combine(PathOperation.difference, disc, hole),
          fill,
        );
    }
  }

  @override
  bool shouldRepaint(PresencePainter old) =>
      old.presence != presence ||
      old.color != color ||
      old.ringColor != ringColor ||
      old.ring != ring;
}
