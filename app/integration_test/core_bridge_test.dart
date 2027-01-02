import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:opencord/src/rust/api/client.dart' as core;
import 'package:opencord/src/rust/api/system.dart';
import 'package:opencord/src/rust/api/types.dart' as core;
import 'package:opencord/src/rust/frb_generated.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async => await RustLib.init());

  test('the Rust core reports its version', () {
    expect(
      coreVersion(),
      matches(RegExp(r'^\d+\.\d+\.\d+(-[a-z]+\.\d+)? \(protocol v\d+\)$')),
    );
  });

  // The picture's formats are decoded by the core, so a build without one
  // of them fails here.
  test("the camera's background picture is kept and opened", () async {
    final dir = Directory.systemTemp.createTempSync('camera-background-');
    addTearDown(() => dir.deleteSync(recursive: true));
    core.init(appDataDir: dir.path);
    final picture = File('${dir.path}/beach.png')
      ..writeAsBytesSync(await _png(1600, 900));

    final kept = await core.cameraBackgroundKeep(path: picture.path);
    await core.cameraBackground(
      background: core.CameraBackground.picture(path: kept),
    );
    await core.cameraBackground(background: const core.CameraBackground.blur());
    await core.cameraBackground(background: const core.CameraBackground.none());

    final codec = await ui.instantiateImageCodec(File(kept).readAsBytesSync());
    final image = (await codec.getNextFrame()).image;
    expect((image.width, image.height), (1280, 720));

    final notes = File('${dir.path}/notes.png')..writeAsStringSync('no');
    await expectLater(
      core.cameraBackgroundKeep(path: notes.path),
      throwsA(isA<core.CoreError>()),
    );
    expect(File(kept).existsSync(), isTrue);
    File(kept).deleteSync();
    await expectLater(
      core.cameraBackground(
        background: core.CameraBackground.picture(path: kept),
      ),
      throwsA(isA<core.CoreError>()),
    );
  });
}

Future<List<int>> _png(int width, int height) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(const ui.Color(0xff3377aa), ui.BlendMode.src);
  final image = await recorder.endRecording().toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}
