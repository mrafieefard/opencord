import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/features/desktop/installation.dart';
import 'package:opencord/features/updates/restart_handoff.dart';

import '../../support/app.dart';
import '../../support/fake_updates.dart';

void main() {
  for (final ratio in [1.0, 2.0]) {
    testWidgets('the_capture_is_the_window_at_its_physical_size_x$ratio', (
      tester,
    ) async {
      // Fails if `_capture` captures something other than the whole window
      // (`UpdateCoverLayer` placed inside part of it), or at another pixel
      // ratio than the window's: the launcher would draw it 1:1 at the
      // wrong size over `physicalBounds`.
      final root = Directory.systemTemp.createTempSync('capture');
      addTearDown(() => root.deleteSync(recursive: true));
      final app = await MockApp.pump(
        tester,
        platform: TargetPlatform.linux,
        overrides: [
          installationProvider.overrideWithValue(
            FakeUpdateInstallation(root: root),
          ),
        ],
      );
      tester.view.devicePixelRatio = ratio;
      await tester.pump();
      final physical = tester.view.physicalSize;
      final picture = await tester.runAsync(
        () => app.read(coverCaptureProvider)(),
      );
      expect(picture, isNotNull);
      expect(
        Size(picture!.width.toDouble(), picture.height.toDouble()),
        physical,
      );
      expect(picture.stride, picture.width * 4);
      expect(picture.rows.length, picture.stride * picture.height);
      await app.dispose(tester);
    });
  }
}
