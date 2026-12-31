import 'package:flutter/material.dart';

import 'package:opencord/ui/theme/oc_colors.dart';

/// Fades [child], which scrolls up and down, at each edge that has more
/// beyond it.
class ScrollFade extends StatefulWidget {
  const ScrollFade({super.key, required this.child, this.extent = 24});

  final Widget child;

  /// How far in from an edge the fade reaches.
  final double extent;

  @override
  State<ScrollFade> createState() => _ScrollFadeState();
}

class _ScrollFadeState extends State<ScrollFade> {
  bool _above = false;
  bool _below = false;

  bool _update(ScrollMetrics metrics, int depth) {
    if (depth != 0 || metrics.axis != Axis.vertical) return false;
    final above = metrics.extentBefore > .5;
    final below = metrics.extentAfter > .5;
    if (above != _above || below != _below) {
      setState(() {
        _above = above;
        _below = below;
      });
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final solid = context.oc.text.withValues(alpha: 1);
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (n) => _update(n.metrics, n.depth),
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) => _update(n.metrics, n.depth),
        child: ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (rect) {
            final edge = (widget.extent / rect.height).clamp(0.0, .5);
            // Only the mask's alpha counts.
            return LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                _above ? Colors.transparent : solid,
                solid,
                solid,
                _below ? Colors.transparent : solid,
              ],
              stops: [0, edge, 1 - edge, 1],
            ).createShader(rect);
          },
          child: widget.child,
        ),
      ),
    );
  }
}
