import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/model/video.dart';
import 'package:opencord/core/settings/camera_background.dart';
import 'package:opencord/core/settings/key_value_store.dart';

const _path = '/data/camera/background-1.jpg';

ProviderContainer _container(KeyValueStore store) {
  final container = ProviderContainer(
    overrides: [keyValueStoreProvider.overrideWithValue(store)],
  );
  addTearDown(container.dispose);
  return container;
}

void main() {
  test('the choice and its picture are read back after a restart', () {
    final store = MemoryKeyValueStore();
    _container(store).read(cameraBackgroundProvider.notifier).usePicture(_path);

    expect(
      _container(store).read(cameraBackgroundProvider),
      const CameraBackgroundPrefs(
        background: CameraBackground.picture,
        picture: _path,
      ),
    );
  });

  test('another choice keeps the picture for later', () {
    final container = _container(MemoryKeyValueStore());
    final chosen = container.read(cameraBackgroundProvider.notifier)
      ..usePicture(_path)
      ..choose(CameraBackground.none);
    expect(container.read(cameraBackgroundProvider).picture, _path);

    chosen.choose(CameraBackground.picture);
    expect(
      container.read(cameraBackgroundProvider).background,
      CameraBackground.picture,
    );
  });

  test('a picture cannot be chosen before there is one', () {
    final container = _container(MemoryKeyValueStore());
    container.read(cameraBackgroundProvider.notifier)
      ..choose(CameraBackground.blur)
      ..choose(CameraBackground.picture);

    expect(
      container.read(cameraBackgroundProvider).background,
      CameraBackground.blur,
    );
  });

  // Fails if damaged settings show a room that was meant to be hidden.
  test('a stored picture without its path still hides the room', () {
    for (final picture in [null, '', 7]) {
      final store = MemoryKeyValueStore()
        ..write(
          cameraBackgroundKey,
          jsonEncode({'background': 'picture', 'picture': picture}),
        );
      expect(
        _container(store).read(cameraBackgroundProvider),
        const CameraBackgroundPrefs(background: CameraBackground.blur),
      );
    }
  });

  test('anything else unreadable is no background', () {
    for (final stored in ['[]', 'not json', '{"background":"sepia"}']) {
      final store = MemoryKeyValueStore()..write(cameraBackgroundKey, stored);
      expect(
        _container(store).read(cameraBackgroundProvider),
        const CameraBackgroundPrefs(),
      );
    }
  });
}
