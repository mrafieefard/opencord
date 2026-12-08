import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:opencord_web_area/opencord_web_area.dart';

// The Linux web area without WebKitGTK (web apps plan Task 5): the plugin
// loads its WebKitGTK library on the first `create`, so with the library
// gone the app still starts and the area reports `webkit_missing`. Its own
// file, so this process has never loaded the library: the bundle's copy is
// hidden for the test and put back after it.

class _NoFiles implements WebAreaFiles {
  @override
  Future<WebAreaResponse> fetch(String url) => throw StateError(url);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  // Fails if `create` throws past the controller, the app stops, or the
  // area reports anything but `webkitMissing`.
  testWidgets('webkit_missing_is_reported_and_the_app_starts', (tester) async {
    if (!Platform.isLinux) {
      markTestSkipped('Linux only');
      return;
    }
    final library = File(
      '${File(Platform.resolvedExecutable).parent.path}/lib/'
      'libopencord_web_area_webkit.so',
    );
    final hidden = File('${library.path}.hidden');
    if (library.existsSync()) library.renameSync(hidden.path);
    final root = Directory.systemTemp.createTempSync('web-area-missing-');
    try {
      WebAreaPlatform.instance = ChannelWebAreaPlatform(storageRoot: root.path);
      const id = 'plugin--000000000000';
      final controller = WebAreaController(
        WebAreaConfig(
          storageId: id,
          origin: 'opencord-plugin://$id',
          entryUrl: 'opencord-plugin://$id/index.html',
          initScript: '',
          devTools: false,
          files: _NoFiles(),
        ),
      );
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: WebArea(controller: controller),
        ),
      );
      final end = DateTime.now().add(const Duration(seconds: 10));
      while (controller.availability.value == WebAreaAvailability.checking) {
        if (DateTime.now().isAfter(end)) fail('no answer from create');
        await tester.pump(const Duration(milliseconds: 50));
      }

      expect(controller.availability.value, WebAreaAvailability.webkitMissing);
      await controller.dispose();
    } finally {
      if (hidden.existsSync()) hidden.renameSync(library.path);
      root.deleteSync(recursive: true);
    }
  });
}
