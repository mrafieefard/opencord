import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/logs/app_log.dart';
import 'package:opencord/core/providers/voice_calls.dart';
import 'package:opencord/features/desktop/installation.dart';
import 'package:opencord/features/tabs/voice_tabs.dart';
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

/// A tab across an update restart (voice tabs): its text place, its call
/// with mute and deafen as [VoiceNote] keeps them, and Hear. Only the app
/// reads these; the launcher's `RestartNote` has no field for them and
/// ignores them.
class TabNote {
  const TabNote({this.text, this.call, this.hear = false, this.live = false});

  static TabNote? fromJson(Object? json) {
    if (json is! Map) return null;
    return TabNote(
      text: _placeFromJson(json['text']),
      call: VoiceNote.fromJson(json['call']),
      hear: json['hear'] == true,
      live: json['live'] == true,
    );
  }

  final TextPlace? text;
  final VoiceNote? call;
  final bool hear;

  /// Its call was the live one: it heard the user and had the microphone.
  final bool live;

  Map<String, Object?> toJson() => {
    'text': _placeToJson(text),
    'call': call?.toJson(),
    'hear': hear,
    'live': live,
  };

  @override
  bool operator ==(Object other) =>
      other is TabNote &&
      other.text == text &&
      other.call == call &&
      other.hear == hear &&
      other.live == live;

  @override
  int get hashCode => Object.hash(text, call, hear, live);

  @override
  String toString() => 'TabNote($text, $call, hear: $hear, live: $live)';
}

TextPlace? _placeFromJson(Object? json) {
  if (json is! Map) return null;
  return switch ((json['kind'], json['server_key'], json['channel_id'])) {
    ('channel', final String server, final int channel) => TextChannelPlace(
      server,
      channel,
    ),
    ('conversation', _, _) when json['peer'] is String => ConversationPlace(
      json['peer']! as String,
    ),
    ('friends', _, _) => const FriendsPlace(),
    _ => null,
  };
}

Map<String, Object?>? _placeToJson(TextPlace? place) => switch (place) {
  TextChannelPlace(:final serverKey, :final channelId) => {
    'kind': 'channel',
    'server_key': serverKey,
    'channel_id': channelId,
  },
  ConversationPlace(:final peer) => {'kind': 'conversation', 'peer': peer},
  FriendsPlace() => {'kind': 'friends'},
  null => null,
};

/// Every tab, in order, with its call, and the front tab's index.
({List<TabNote> tabs, int front}) tabNotesOf(
  VoiceTabsState tabs,
  VoiceCallsState calls,
) => (
  tabs: [
    for (final tab in tabs.tabs)
      switch (calls.byTab[tab.id]) {
        final call? => TabNote(
          text: tab.text,
          call: VoiceNote(
            serverKey: call.serverKey,
            channelId: call.channelId,
            // Under a deafen the mic is muted by it: keep the user's own.
            muted: call.deafened ? call.mutedBeforeDeafen : call.muted,
            deafened: call.deafened,
          ),
          hear: call.hear,
          live: calls.live?.tabId == tab.id,
        ),
        null => TabNote(text: tab.text),
      },
  ],
  front: tabs.frontIndex,
);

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
    this.tabs = const [],
    this.front = 0,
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
      tabs: [
        if (json['tabs'] case final List<Object?> tabs)
          for (final tab in tabs) ?TabNote.fromJson(tab),
      ],
      front: json['front'] is int ? json['front']! as int : 0,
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

  /// Every tab and its call (voice tabs), and the front one's index. The
  /// app writes [voice] too, the live call, for an older app to rejoin.
  final List<TabNote> tabs;
  final int front;

  /// The tabs to restore: [tabs], or for an older app's note, one tab with
  /// its [voice] call.
  List<TabNote> get allTabs => tabs.isNotEmpty
      ? tabs
      : [if (voice case final voice?) TabNote(call: voice)];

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
    if (tabs.isNotEmpty) ...{
      'tabs': [for (final tab in tabs) tab.toJson()],
      'front': front,
    },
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
