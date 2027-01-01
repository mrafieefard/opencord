import 'package:flutter/material.dart';

import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';

/// A 52 px panel header with a 1 px bottom border line.
///
/// Does not drag the window (§5.8).
class PanelHeader extends StatelessWidget {
  const PanelHeader({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.only(left: 16, right: 8),
    this.color,
    this.onDoubleTap,
  });

  final Widget child;
  final EdgeInsets padding;
  final Color? color;

  /// A double click where [child] takes no pointer. It lies behind it, so
  /// its buttons answer at once.
  final VoidCallback? onDoubleTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    return Container(
      constraints: const BoxConstraints(minHeight: OcFloats.header),
      decoration: BoxDecoration(
        color: color ?? colors.sidebar,
        border: Border(bottom: BorderSide(color: colors.border)),
      ),
      child: Stack(
        alignment: Alignment.centerLeft,
        children: [
          if (onDoubleTap != null)
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onDoubleTap: onDoubleTap,
              ),
            ),
          // Fills the width, as the content did before it had a layer under it.
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(padding: padding, child: child),
          ),
        ],
      ),
    );
  }
}
