import 'dart:math' as math;

import 'package:flutter/animation.dart';
import 'package:flutter/physics.dart';

/// SwiftUI's spring presets (design: "The restart animation"), by Apple's
/// formula: stiffness `(2π/duration)²`, damping ratio `1 − bounce`, which
/// `SpringDescription.withDurationAndBounce` uses.
///
/// `OcSpring` (`ui/motion/oc_spring.dart`) holds the app's other springs as
/// curves; these are the update square's and the restart animation's, as
/// the background updates plan names them.
abstract final class OcSprings {
  /// `.smooth`: 0.5 s, no bounce.
  static final smooth = smoothFor(const Duration(milliseconds: 500));

  /// `.snappy`: 0.5 s, bounce 0.15.
  static final snappy = SpringDescription.withDurationAndBounce(
    duration: const Duration(milliseconds: 500),
    bounce: 0.15,
  );

  /// `.bouncy`: 0.5 s, bounce 0.3.
  static final bouncy = SpringDescription.withDurationAndBounce(
    duration: const Duration(milliseconds: 500),
    bounce: 0.3,
  );

  /// `.smooth(duration:)`.
  static SpringDescription smoothFor(Duration duration) =>
      SpringDescription.withDurationAndBounce(duration: duration);

  /// A spring counts as landed once it is this close to [to], and moving
  /// this slowly, both as a share of the distance (per second for the
  /// speed). Both, so a small bounce (`.snappy` passes the end by 0.6 %)
  /// plays out instead of being cut off as it first nears the end.
  static const _settledWithin = 0.001;
  static const _stillWithin = 0.01;

  /// Runs [spring] on [controller] from [from] (where it is now, by default)
  /// to [to], carrying on at the speed it has. The controller should be
  /// unbounded, so a bounce can pass the end. It lands exactly on [to], so
  /// whatever waits for it starts on time. With [reduced] (reduce motion,
  /// `OcMotion.reduced`) it jumps to [to].
  static TickerFuture simulate(
    AnimationController controller, {
    required SpringDescription spring,
    double? from,
    required double to,
    bool reduced = false,
  }) {
    if (reduced) {
      controller.value = to;
      return TickerFuture.complete();
    }
    final start = from ?? controller.value;
    return controller.animateWith(
      SpringSimulation(
        spring,
        start,
        to,
        from == null ? controller.velocity : 0,
        snapToEnd: true,
        tolerance: Tolerance(
          distance: math.max(_settledWithin * (to - start).abs(), 1e-6),
          velocity: math.max(_stillWithin * (to - start).abs(), 1e-6),
        ),
      ),
    );
  }
}
