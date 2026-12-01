import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/logs/app_log.dart';
import 'package:opencord/features/desktop/installation.dart';
import 'package:opencord/src/rust/api/logs.dart' show LogLevel;

/// How long a restart note stays fresh: `opencord_update::restart::RESTART_FOR`.
const restartFor = Duration(minutes: 2);

/// The voice channel to rejoin after the restart:
/// `opencord_update::restart::VoiceNote`.
class VoiceNote {
  const VoiceNote({
    required this.serverKey,
    required this.channelId,
    this.muted = false,
    this.deafened = false,
  });

  static VoiceNote? fromJson(Object? json) {
    if (json is! Map) return null;
    final (serverKey, channelId) = (json['server_key'], json['channel_id']);
    if (serverKey is! String || channelId is! int) return null;
    return VoiceNote(
      serverKey: serverKey,
      channelId: channelId,
      // An older app's note has neither: unmuted, as Rust's
      // `#[serde(default)]` reads it.
      muted: json['muted'] == true,
      deafened: json['deafened'] == true,
    );
  }

  final String serverKey;
  final int channelId;

  /// The mic's mute before the restart. Under a deafen, the mute to go
  /// back to when undeafened.
  final bool muted;
  final bool deafened;

  Map<String, Object?> toJson() => {
    'server_key': serverKey,
    'channel_id': channelId,
    'muted': muted,
    'deafened': deafened,
  };

  @override
  bool operator ==(Object other) =>
      other is VoiceNote &&
      other.serverKey == serverKey &&
      other.channelId == channelId &&
      other.muted == muted &&
      other.deafened == deafened;

  @override
  int get hashCode => Object.hash(serverKey, channelId, muted, deafened);
}

/// The window's place and size in physical pixels, where the launcher
/// opens its cover: `opencord_update::restart::WindowNote`.
class WindowNote {
  const WindowNote({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  });

  static WindowNote? fromJson(Object? json) {
    if (json is! Map) return null;
    final (x, y, width, height) = (
      json['x'],
      json['y'],
      json['width'],
      json['height'],
    );
    if (x is! int || y is! int || width is! int || height is! int) {
      return null;
    }
    return WindowNote(x: x, y: y, width: width, height: height);
  }

  final int x;
  final int y;
  final int width;
  final int height;

  Map<String, Object?> toJson() => {
    'x': x,
    'y': y,
    'width': width,
    'height': height,
  };
}

/// `restart.json`, which the app writes just before an update restart and
/// the new app reads as it starts (design: "New files in the install
/// folder"): `opencord_update::restart::RestartNote`, field for field.
class RestartNote {
  const RestartNote({
    required this.from,
    required this.to,
    required this.at,
    this.voice,
    this.window,
    required this.cover,
  });

  static RestartNote? fromJson(Object? json) {
    if (json is! Map) return null;
    final (from, to, at, cover) = (
      json['from'],
      json['to'],
      json['at'],
      json['cover'],
    );
    if (from is! String || to is! String || at is! int || cover is! bool) {
      return null;
    }
    return RestartNote(
      from: from,
      to: to,
      at: at,
      voice: VoiceNote.fromJson(json['voice']),
      window: WindowNote.fromJson(json['window']),
      cover: cover,
    );
  }

  /// The version restarting, and the one it restarts onto.
  final String from;
  final String to;

  /// When it was written, in milliseconds since the epoch.
  final int at;
  final VoiceNote? voice;
  final WindowNote? window;

  /// Whether the launcher holds the cover (false on Wayland).
  final bool cover;

  /// As `RestartNote::is_fresh`: one written in the future counts as fresh
  /// (`saturating_sub`).
  bool isFresh(DateTime now) =>
      now.millisecondsSinceEpoch - at < restartFor.inMilliseconds;

  Map<String, Object?> toJson() => {
    'from': from,
    'to': to,
    'at': at,
    'voice': voice?.toJson(),
    'window': window?.toJson(),
    'cover': cover,
  };
}

/// A covered frame for `cover.rgba`: [height] rows of [stride] bytes, the
/// first `width × 4` of each RGBA pixels, in physical pixels.
class CoverPicture {
  const CoverPicture({
    required this.width,
    required this.height,
    required this.stride,
    required this.rows,
  });

  final int width;
  final int height;
  final int stride;
  final Uint8List rows;
}

/// `cover.rgba` as the launcher reads it (`cover.rs`): `OCCV`, then the
/// width, the height and the stride as little-endian 32-bit words, then
/// the rows.
Uint8List encodeCover(CoverPicture picture) {
  final header = ByteData(16)
    ..setUint8(0, 0x4F) // O
    ..setUint8(1, 0x43) // C
    ..setUint8(2, 0x43) // C
    ..setUint8(3, 0x56) // V
    ..setUint32(4, picture.width, Endian.little)
    ..setUint32(8, picture.height, Endian.little)
    ..setUint32(12, picture.stride, Endian.little);
  return Uint8List.fromList([...header.buffer.asUint8List(), ...picture.rows]);
}

/// The hand-off's files in the install folder. The new app removes all of
/// them once it has uncovered; an old note is removed when read.
class HandoffFiles {
  HandoffFiles(Directory root) : _root = root.path;

  final String _root;

  File _file(String name) => File('$_root${Platform.pathSeparator}$name');

  File get restart => _file('restart.json');
  File get coverImage => _file('cover.rgba');
  File get coverShown => _file('cover.shown');
  File get coverTaken => _file('cover.taken');

  /// Writes [file] whole: through `<file>.partial` and a rename, as every
  /// file in the install folder is. Synchronous: these are written while
  /// the window is already covered, just before the app exits.
  void writeWhole(File file, List<int> bytes) {
    final partial = File('${file.path}.partial');
    partial.writeAsBytesSync(bytes, flush: true);
    partial.renameSync(file.path);
  }

  RestartNote? readNote() {
    try {
      return RestartNote.fromJson(jsonDecode(restart.readAsStringSync()));
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  void writeNote(RestartNote note) =>
      writeWhole(restart, utf8.encode(jsonEncode(note.toJson())));

  /// Removes `restart.json` and the `cover.*` files.
  void removeAll() {
    for (final file in [restart, coverImage, coverShown, coverTaken]) {
      try {
        file.deleteSync();
      } on PathNotFoundException {
        // Already gone.
      } on FileSystemException catch (error) {
        appLog(
          "can't remove ${file.path}: ${error.message}",
          name: 'updates',
          level: LogLevel.warn,
        );
      }
    }
  }
}

/// The note of the update restart this start comes from, when it is fresh
/// (design: "The launcher holds the cover", step 5). An old one is removed
/// with the cover files, and none is null.
RestartNote? takeRestartNote(Installation? installation, DateTime now) {
  if (installation == null) return null;
  final files = HandoffFiles(installation.root);
  if (!files.restart.existsSync()) return null;
  final note = files.readNote();
  if (note != null && note.isFresh(now)) return note;
  appLog(
    note == null
        ? 'an unreadable restart.json: removed'
        : 'an old restart.json (from ${note.from}): removed',
    name: 'updates',
  );
  files.removeAll();
  return null;
}

/// The fresh restart note this start found, read once. `startApp` reads it
/// before the window is configured and overrides this with it.
final restartNoteProvider = Provider<RestartNote?>(
  (ref) => takeRestartNote(ref.watch(installationProvider), DateTime.now()),
);
