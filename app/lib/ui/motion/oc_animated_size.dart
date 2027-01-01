import 'package:flutter/widgets.dart';

/// An [AnimatedSize] that changes at once when [duration] is zero, as under
/// reduced motion. A zero-length [AnimatedSize] finishes inside its own
/// layout, which Flutter refuses ("mutated in its own performLayout").
class OcAnimatedSize extends StatelessWidget {
  const OcAnimatedSize({
    super.key,
    required this.duration,
    this.curve = Curves.linear,
    this.alignment = Alignment.center,
    required this.child,
  });

  final Duration duration;
  final Curve curve;
  final AlignmentGeometry alignment;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (duration == Duration.zero) return child;
    return AnimatedSize(
      duration: duration,
      curve: curve,
      alignment: alignment,
      child: child,
    );
  }
}
