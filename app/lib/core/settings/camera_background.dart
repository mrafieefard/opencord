import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/model/video.dart';
import 'package:opencord/core/settings/key_value_store.dart';
import 'package:opencord/core/settings/local_prefs.dart';

/// What stands behind the person in this device's camera, and the picture
/// for it, kept while another choice is in use.
@immutable
class CameraBackgroundPrefs {
  const CameraBackgroundPrefs({
    this.background = CameraBackground.none,
    this.picture,
  });

  factory CameraBackgroundPrefs.fromJson(Object? json) {
    if (json is! Map) return const CameraBackgroundPrefs();
    final picture = json['picture'];
    final path = picture is String && picture.isNotEmpty ? picture : null;
    final background = CameraBackground.values
        .where((background) => background.name == json['background'])
        .firstOrNull;
    return CameraBackgroundPrefs(
      background: switch (background) {
        null => CameraBackground.none,
        // Its picture is missing: still hide the room.
        CameraBackground.picture when path == null => CameraBackground.blur,
        final background => background,
      },
      picture: path,
    );
  }

  final CameraBackground background;

  /// The copy the core keeps ([CameraBackground.picture]); null before one
  /// was chosen.
  final String? picture;

  Map<String, Object?> toJson() => {
    'background': background.name,
    'picture': picture,
  };

  @override
  bool operator ==(Object other) =>
      other is CameraBackgroundPrefs &&
      other.background == background &&
      other.picture == picture;

  @override
  int get hashCode => Object.hash(background, picture);
}

const cameraBackgroundKey = 'ui.camera_background';

class CameraBackgroundNotifier extends Notifier<CameraBackgroundPrefs> {
  @override
  CameraBackgroundPrefs build() => CameraBackgroundPrefs.fromJson(
    readJson(ref.watch(keyValueStoreProvider), cameraBackgroundKey),
  );

  /// The room or the blur; [CameraBackground.picture] uses the picture
  /// chosen last, and does nothing without one.
  void choose(CameraBackground background) {
    if (background == CameraBackground.picture && state.picture == null) {
      return;
    }
    _save(
      CameraBackgroundPrefs(background: background, picture: state.picture),
    );
  }

  /// Puts the picture kept at [path] behind the person.
  void usePicture(String path) => _save(
    CameraBackgroundPrefs(background: CameraBackground.picture, picture: path),
  );

  /// The picture can't be opened any more: blurs the room instead.
  void pictureLost() =>
      _save(const CameraBackgroundPrefs(background: CameraBackground.blur));

  void _save(CameraBackgroundPrefs prefs) {
    state = prefs;
    ref
        .read(keyValueStoreProvider)
        .write(cameraBackgroundKey, jsonEncode(prefs.toJson()));
  }
}

/// Applied at once, in the settings too: like the camera's own choice
/// beside it, it doesn't wait for the save bar.
final cameraBackgroundProvider =
    NotifierProvider<CameraBackgroundNotifier, CameraBackgroundPrefs>(
      CameraBackgroundNotifier.new,
    );
