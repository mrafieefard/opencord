import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/features/updates/update_service.dart';
import 'package:opencord/features/updates/update_square.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/widgets/oc_float.dart';

import '../support/floating_scenes.dart';
import '../support/pump.dart';

/// The left column: a rail float, the square under it, and room on the
/// right for the popover.
const _scene = Size(16 + OcFloats.rail + 240, 16 + 260 + 16);

void main() {
  for (final (name, colors) in themes) {
    for (final hovered in [false, true]) {
      final shot = hovered ? '${name}_hover' : name;
      testWidgets(
        'the update square ($shot)',
        (tester) => withRealShadows(() async {
          tester.view.physicalSize = _scene * 2;
          tester.view.devicePixelRatio = 2;
          addTearDown(tester.view.reset);
          final container = ProviderContainer();
          addTearDown(container.dispose);
          container.read(updateReadyProvider.notifier).set('0.0.2-beta.6');

          await pumpThemed(
            tester,
            colors: colors,
            background: (c) => c.rail,
            UncontrolledProviderScope(
              container: container,
              child: const Padding(
                padding: EdgeInsets.all(16),
                child: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: OcFloats.rail,
                    height: 260,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(child: OcFloat(child: SizedBox.expand())),
                        UpdateSquare(),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
          if (hovered) {
            final mouse = await tester.createGesture(
              kind: PointerDeviceKind.mouse,
            );
            await mouse.addPointer(location: Offset.zero);
            addTearDown(mouse.removePointer);
            await mouse.moveTo(
              tester.getCenter(find.byKey(UpdateSquare.floatKey)),
            );
          }
          for (var i = 0; i < 60; i++) {
            await tester.pump(const Duration(milliseconds: 16));
          }
          await expectLater(
            find.byType(MaterialApp),
            matchesGoldenFile('goldens/update_square_$shot.png'),
          );
        }),
      );
    }
  }
}
