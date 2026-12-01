import 'dart:math' as math;

import 'package:flutter/animation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/ui/theme/oc_springs.dart';

double _ratio(SpringDescription spring) =>
    spring.damping / (2 * math.sqrt(spring.mass * spring.stiffness));

void main() {
  test('springs_match_swiftui', () {
    // Fails if a preset's duration or bounce differs from SwiftUI's
    // (`.smooth` 0.5 s/0, `.snappy` 0.5 s/0.15, `.bouncy` 0.5 s/0.3), or
    // `smoothFor` keeps 0.5 s.
    final stiffness = math.pow(2 * math.pi / 0.5, 2);
    for (final (spring, bounce) in [
      (OcSprings.smooth, 0.0),
      (OcSprings.snappy, 0.15),
      (OcSprings.bouncy, 0.3),
    ]) {
      expect(spring.mass, 1);
      expect(spring.stiffness, closeTo(stiffness, 1e-9));
      expect(_ratio(spring), closeTo(1 - bounce, 1e-9));
    }
    final slow = OcSprings.smoothFor(const Duration(milliseconds: 700));
    expect(slow.stiffness, closeTo(math.pow(2 * math.pi / 0.7, 2), 1e-9));
    expect(_ratio(slow), closeTo(1, 1e-9));
  });

  testWidgets('simulate passes the end on a bounce and lands on it', (
    tester,
  ) async {
    // Fails if `simulate` drops `snapToEnd` (it never lands exactly), or
    // bounds the value (a bounce can't pass 1).
    final controller = AnimationController.unbounded(vsync: const TestVSync());
    addTearDown(controller.dispose);
    var highest = 0.0;
    controller.addListener(() => highest = math.max(highest, controller.value));
    var done = false;
    OcSprings.simulate(
      controller,
      spring: OcSprings.bouncy,
      to: 1,
    ).whenComplete(() => done = true);
    for (var i = 0; i < 120 && !done; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(done, isTrue);
    expect(controller.value, 1);
    expect(highest, greaterThan(1));
  });

  testWidgets('a small bounce plays out', (tester) async {
    // Fails if `simulate` counts the spring as landed once it is near the
    // end, whatever its speed: `.snappy` would stop as it first gets there
    // and never pass 1.
    final controller = AnimationController.unbounded(vsync: const TestVSync());
    addTearDown(controller.dispose);
    var highest = 0.0;
    controller.addListener(() => highest = math.max(highest, controller.value));
    OcSprings.simulate(controller, spring: OcSprings.snappy, to: 1);
    // At 1 ms frames one lands near the end on the way up, as one may at
    // any frame rate: the spring must not stop there.
    for (var i = 0; i < 1500; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
    expect(controller.value, 1);
    expect(highest, greaterThan(1.004));
  });

  test('with reduce motion it jumps to the end', () {
    // Fails if `simulate` ignores `reduced`.
    final controller = AnimationController.unbounded(vsync: const TestVSync());
    addTearDown(controller.dispose);
    OcSprings.simulate(
      controller,
      spring: OcSprings.smooth,
      to: 1,
      reduced: true,
    );
    expect(controller.value, 1);
    expect(controller.isAnimating, isFalse);
  });
}
