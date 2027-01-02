import 'dart:convert';

import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/model/video.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/settings/camera_background.dart';
import 'package:opencord/core/settings/key_value_store.dart';
import 'package:opencord/features/settings/settings_dialog.dart';
import 'package:opencord/features/voice/voice_dock.dart';
import 'package:opencord/ui/widgets/oc_icon_button.dart';

import '../../support/app.dart';
import '../../support/floating_scenes.dart';

/// Gives [path] for every file asked for; null when the user cancels.
class _Picker extends FileSelectorPlatform {
  _Picker(this.path);

  final String? path;

  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => path == null ? null : XFile(path!);
}

void _pickerGives(String? path) {
  final before = FileSelectorPlatform.instance;
  FileSelectorPlatform.instance = _Picker(path);
  addTearDown(() => FileSelectorPlatform.instance = before);
}

Future<void> _pumpFor(WidgetTester tester, int milliseconds) async {
  for (var waited = 0; waited < milliseconds; waited += 50) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

const _unreadable = RepoException(
  RepoErrorKind.invalidArgument,
  'not a picture',
);

KeyValueStore _stored(CameraBackgroundPrefs prefs) =>
    MemoryKeyValueStore()
      ..write(cameraBackgroundKey, jsonEncode(prefs.toJson()));

Future<void> _openBackgroundMenu(WidgetTester tester) async {
  await tester.tap(
    find.descendant(
      of: find.byType(VoiceDock),
      matching: find.bySemanticsLabel('Camera options'),
    ),
  );
  await _pumpFor(tester, 300);
  await tester.tap(find.text('Background'));
  await _pumpFor(tester, 400);
}

Future<void> _openVideoSettings(WidgetTester tester) async {
  await tester.tap(
    find.byWidgetPredicate(
      (widget) => widget is OcIconButton && widget.tooltip == 'User settings',
    ),
  );
  await _pumpFor(tester, 200);
  await tester.tap(_inSettings(find.text('Voice & Video')));
  await _pumpFor(tester, 200);
  await tester.ensureVisible(_inSettings(find.text('Background')));
  await _pumpFor(tester, 100);
}

Finder _inSettings(Finder finder) =>
    find.descendant(of: find.byType(SettingsDialog), matching: finder);

void main() {
  const blurred = CameraBackgroundPrefs(background: CameraBackground.blur);
  const pictured = CameraBackgroundPrefs(
    background: CameraBackground.picture,
    picture: '/data/beach.jpg',
  );

  // Fails if the room shows until the user opens a menu.
  testWidgets('the kept choice is in force before a camera starts', (
    tester,
  ) async {
    final app = await MockApp.pump(tester, store: _stored(pictured));

    expect(app.repository.cameraBackground, (
      CameraBackground.picture,
      '/data/beach.jpg',
    ));
    await app.dispose(tester);
  });

  // It went while the app was closed, so the core says so before there is
  // a window to say it in.
  testWidgets('a picture that is gone at the start blurs the room and says '
      'so once', (tester) async {
    final app = await MockApp.pump(
      tester,
      store: _stored(pictured),
      cameraBackgroundError: _unreadable,
    );
    await _pumpFor(tester, 500);

    expect(app.read(cameraBackgroundProvider), blurred);
    expect(find.textContaining('Your room is blurred instead'), findsOneWidget);
    await _pumpFor(tester, 6000);
    await app.dispose(tester);
  });

  // Fails if an error that isn't about the file forgets the user's picture.
  testWidgets('another error keeps the chosen picture', (tester) async {
    final app = await MockApp.pump(
      tester,
      store: _stored(pictured),
      cameraBackgroundError: const RepoException(RepoErrorKind.other, 'busy'),
    );
    await _pumpFor(tester, 500);

    expect(app.read(cameraBackgroundProvider), pictured);
    expect(find.textContaining('blurred instead'), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('the camera menu blurs the background', (tester) async {
    final app = await MockApp.pump(tester);
    await openVoicePage(SceneDriver(tester));
    await _openBackgroundMenu(tester);
    // There is no picture to go back to yet.
    expect(find.text('Picture'), findsNothing);
    await tester.tap(find.text('Blur'));
    await _pumpFor(tester, 200);

    expect(app.repository.cameraBackground, (CameraBackground.blur, null));
    await app.dispose(tester);
  });

  testWidgets('the camera menu takes a picture from a file', (tester) async {
    _pickerGives('/home/me/beach.png');
    final app = await MockApp.pump(tester);
    await openVoicePage(SceneDriver(tester));
    await _openBackgroundMenu(tester);
    await tester.tap(find.text('Choose a picture…'));
    await _pumpFor(tester, 200);

    expect(app.repository.cameraBackground, (
      CameraBackground.picture,
      '/home/me/beach.png',
    ));
    await app.dispose(tester);
  });

  testWidgets('the settings ask for a picture only when there is none', (
    tester,
  ) async {
    _pickerGives('/home/me/beach.png');
    final app = await MockApp.pump(tester);
    await _openVideoSettings(tester);
    await tester.tap(_inSettings(find.text('Picture')));
    await _pumpFor(tester, 200);
    expect(app.repository.cameraBackground.$2, '/home/me/beach.png');

    await tester.tap(_inSettings(find.text('Blur')));
    await _pumpFor(tester, 100);
    _pickerGives('/home/me/other.png');
    await tester.tap(_inSettings(find.text('Picture')));
    await _pumpFor(tester, 100);
    expect(app.repository.cameraBackground.$2, '/home/me/beach.png');

    await tester.tap(_inSettings(find.text('Change')));
    await _pumpFor(tester, 200);
    expect(app.repository.cameraBackground.$2, '/home/me/other.png');
    await app.dispose(tester);
  });

  testWidgets('a cancelled or unreadable file changes nothing', (tester) async {
    _pickerGives(null);
    final app = await MockApp.pump(tester, store: _stored(blurred));
    await _openVideoSettings(tester);
    await tester.tap(_inSettings(find.text('Picture')));
    await _pumpFor(tester, 200);
    expect(app.read(cameraBackgroundProvider), blurred);

    _pickerGives('/home/me/notes.txt');
    app.repository.cameraBackgroundError = _unreadable;
    await tester.tap(_inSettings(find.text('Picture')));
    await _pumpFor(tester, 200);
    expect(app.read(cameraBackgroundProvider), blurred);
    expect(find.textContaining("couldn't be opened"), findsOneWidget);
    await _pumpFor(tester, 5000);
    await app.dispose(tester);
  });
}
