import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/model/voice.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/settings/key_value_store.dart';

export 'package:opencord/core/settings/keybinds.dart';

/// Decodes the JSON saved under [key], or null when it is missing or
/// damaged.
Object? readJson(KeyValueStore store, String key) {
  final saved = store.read(key);
  if (saved == null) return null;
  try {
    return jsonDecode(saved);
  } on FormatException {
    return null;
  }
}

/// What a server or channel notifies about.
enum NotifyLevel {
  all('All messages'),
  mentions('Only mentions'),
  none('Nothing');

  const NotifyLevel(this.label);

  final String label;

  static NotifyLevel? parse(Object? name) =>
      values.where((level) => level.name == name).firstOrNull;
}

/// Notification choices (§4.1, §4.2) per server and per channel. A channel
/// without a choice follows its server, a server without one the "Only for
/// mentions" setting. Anything chosen below "All messages" counts as muted:
/// it shows quiet and does not add to the window title.
@immutable
class NotificationPrefs {
  const NotificationPrefs({this.servers = const {}, this.channels = const {}});

  final Map<String, NotifyLevel> servers;
  final Map<String, Map<int, NotifyLevel>> channels;

  NotifyLevel? _chosen(String server, int channel) =>
      channels[server]?[channel] ?? servers[server];

  /// The level that applies to a channel; [fallback] when nothing is chosen.
  NotifyLevel level(
    String server,
    int channel, {
    NotifyLevel fallback = NotifyLevel.all,
  }) => _chosen(server, channel) ?? fallback;

  NotifyLevel serverLevel(
    String server, {
    NotifyLevel fallback = NotifyLevel.all,
  }) => servers[server] ?? fallback;

  bool serverMuted(String server) => serverLevel(server) != NotifyLevel.all;

  /// Muted directly or through its server.
  bool muted(String server, int channel) =>
      level(server, channel) != NotifyLevel.all;

  Map<String, Object?> toJson() => {
    'serverLevels': {
      for (final MapEntry(:key, :value) in servers.entries) key: value.name,
    },
    'channelLevels': {
      for (final MapEntry(:key, :value) in channels.entries)
        key: {
          for (final MapEntry(key: id, value: level) in value.entries)
            '$id': level.name,
        },
    },
  };

  static NotificationPrefs? fromJson(Object? json) {
    if (json is! Map) return null;
    final servers = <String, NotifyLevel>{};
    final channels = <String, Map<int, NotifyLevel>>{};
    // Saved before there were levels: muted ones, which still pinged for
    // mentions.
    if (json['servers'] case final List<Object?> muted) {
      for (final server in muted.whereType<String>()) {
        servers[server] = NotifyLevel.mentions;
      }
    }
    if (json['channels'] case final Map<Object?, Object?> muted) {
      for (final MapEntry(:key, :value) in muted.entries) {
        if (key is! String || value is! List) continue;
        channels[key] = {
          for (final id in value.whereType<int>()) id: NotifyLevel.mentions,
        };
      }
    }
    if (json['serverLevels'] case final Map<Object?, Object?> saved) {
      for (final MapEntry(:key, :value) in saved.entries) {
        if ((key, NotifyLevel.parse(value)) case (
          final String server,
          final level?,
        )) {
          servers[server] = level;
        }
      }
    }
    if (json['channelLevels'] case final Map<Object?, Object?> saved) {
      for (final MapEntry(:key, :value) in saved.entries) {
        if (key is! String || value is! Map) continue;
        channels[key] = {
          for (final MapEntry(key: id, value: name) in value.entries)
            if ((int.tryParse('$id'), NotifyLevel.parse(name)) case (
              final int channel,
              final level?,
            ))
              channel: level,
        };
      }
    }
    return NotificationPrefs(servers: servers, channels: channels);
  }
}

/// Servers muted until the user decides otherwise (the mock's "Homelab").
final defaultMutedServersProvider = Provider<Set<String>>((ref) => const {});

const notificationPrefsKey = 'ui.notifications';

class NotificationPrefsNotifier extends Notifier<NotificationPrefs> {
  @override
  NotificationPrefs build() =>
      NotificationPrefs.fromJson(
        readJson(ref.watch(keyValueStoreProvider), notificationPrefsKey),
      ) ??
      NotificationPrefs(
        servers: {
          for (final server in ref.watch(defaultMutedServersProvider))
            server: NotifyLevel.mentions,
        },
      );

  /// Chooses a server's level. Choosing what it would do anyway
  /// ([inherited]) forgets the choice, so it keeps following the setting.
  void setServer(
    String server,
    NotifyLevel level, {
    NotifyLevel inherited = NotifyLevel.all,
  }) {
    final servers = {...state.servers}..remove(server);
    if (level != inherited) servers[server] = level;
    _save(NotificationPrefs(servers: servers, channels: state.channels));
  }

  /// Chooses a channel's level; [inherited] as for [setServer], what the
  /// channel would get from its server.
  void setChannel(
    String server,
    int channel,
    NotifyLevel level, {
    NotifyLevel inherited = NotifyLevel.all,
  }) {
    final channels = {...?state.channels[server]}..remove(channel);
    if (level != inherited) channels[channel] = level;
    _save(
      NotificationPrefs(
        servers: state.servers,
        channels: {...state.channels, server: channels},
      ),
    );
  }

  void _save(NotificationPrefs prefs) {
    state = prefs;
    ref
        .read(keyValueStoreProvider)
        .write(notificationPrefsKey, jsonEncode(prefs.toJson()));
  }
}

final notificationPrefsProvider =
    NotifierProvider<NotificationPrefsNotifier, NotificationPrefs>(
      NotificationPrefsNotifier.new,
    );

String categoryKey(String server, int category) => '$server#$category';

const collapsedCategoriesKey = 'ui.collapsed';

/// Collapsed sidebar categories, remembered (§16).
class CollapsedCategoriesNotifier extends Notifier<Set<String>> {
  @override
  Set<String> build() {
    final json = readJson(
      ref.watch(keyValueStoreProvider),
      collapsedCategoriesKey,
    );
    return json is List ? json.whereType<String>().toSet() : const {};
  }

  void toggle(String server, int category) {
    final collapsed = {...state};
    final key = categoryKey(server, category);
    if (!collapsed.remove(key)) collapsed.add(key);
    state = collapsed;
    ref
        .read(keyValueStoreProvider)
        .write(collapsedCategoriesKey, jsonEncode(collapsed.toList()));
  }
}

final collapsedCategoriesProvider =
    NotifierProvider<CollapsedCategoriesNotifier, Set<String>>(
      CollapsedCategoriesNotifier.new,
    );

const trustedLinkDomainsKey = 'ui.trustedLinkDomains';

/// Web domains whose links open without asking (§4.5).
class TrustedLinkDomainsNotifier extends Notifier<Set<String>> {
  @override
  Set<String> build() {
    final json = readJson(
      ref.watch(keyValueStoreProvider),
      trustedLinkDomainsKey,
    );
    return json is List ? json.whereType<String>().toSet() : const {};
  }

  void trust(String domain) {
    final lower = domain.toLowerCase();
    if (state.contains(lower)) return;
    state = {...state, lower};
    ref
        .read(keyValueStoreProvider)
        .write(trustedLinkDomainsKey, jsonEncode(state.toList()));
  }

  void forget(String domain) {
    if (!state.contains(domain)) return;
    state = {...state}..remove(domain);
    ref
        .read(keyValueStoreProvider)
        .write(trustedLinkDomainsKey, jsonEncode(state.toList()));
  }
}

final trustedLinkDomainsProvider =
    NotifierProvider<TrustedLinkDomainsNotifier, Set<String>>(
      TrustedLinkDomainsNotifier.new,
    );

/// The quick reactions before the user has a history (§4.5).
const defaultReactions = ['👍', '❤️', '😂', '😮', '😢', '🙏', '🎉', '🔥'];

/// The [count] emoji used most, topped up with [defaultReactions]. Ties go
/// to the default order, so the pill does not reshuffle at random.
List<String> frequentEmoji(Map<String, int> usage, {int count = 8}) {
  int place(String emoji) {
    final index = defaultReactions.indexOf(emoji);
    return index == -1 ? defaultReactions.length : index;
  }

  final used = usage.keys.toList()
    ..sort((a, b) {
      final byUse = usage[b]!.compareTo(usage[a]!);
      if (byUse != 0) return byUse;
      final byDefault = place(a).compareTo(place(b));
      return byDefault != 0 ? byDefault : a.compareTo(b);
    });
  return [
    ...used,
    ...defaultReactions.where((emoji) => !usage.containsKey(emoji)),
  ].take(count).toList();
}

/// The emoji used last, newest first, filled up with the default reactions.
List<String> recentEmoji(Map<String, int> usage, {int count = 3}) => [
  ...usage.keys.toList().reversed,
  ...defaultReactions.where((emoji) => !usage.containsKey(emoji)),
].take(count).toList();

const emojiUsageKey = 'ui.emojiUsage';

/// How often each emoji was picked, for "frequently used" in the picker
/// and the quick reaction pill.
class EmojiUsageNotifier extends Notifier<Map<String, int>> {
  @override
  Map<String, int> build() {
    final json = readJson(ref.watch(keyValueStoreProvider), emojiUsageKey);
    return {
      if (json is Map)
        for (final MapEntry(:key, :value) in json.entries)
          if (key is String && value is int && value > 0) key: value,
    };
  }

  /// Counts [emoji] and puts it last, so the order says how recent each is.
  void use(String emoji) {
    final count = state[emoji] ?? 0;
    state = {
      for (final MapEntry(:key, :value) in state.entries)
        if (key != emoji) key: value,
      emoji: count + 1,
    };
    ref.read(keyValueStoreProvider).write(emojiUsageKey, jsonEncode(state));
  }
}

final emojiUsageProvider =
    NotifierProvider<EmojiUsageNotifier, Map<String, int>>(
      EmojiUsageNotifier.new,
    );

const favoriteEmojiKey = 'ui.favoriteEmoji';

/// The emoji marked as favorites in the picker, in the order they were
/// added, without skin tones.
class FavoriteEmojiNotifier extends Notifier<List<String>> {
  @override
  List<String> build() {
    final json = readJson(ref.watch(keyValueStoreProvider), favoriteEmojiKey);
    return [if (json is List) ...json.whereType<String>()];
  }

  void toggle(String emoji) {
    state = state.contains(emoji)
        ? [
            for (final other in state)
              if (other != emoji) other,
          ]
        : [...state, emoji];
    ref.read(keyValueStoreProvider).write(favoriteEmojiKey, jsonEncode(state));
  }
}

final favoriteEmojiProvider =
    NotifierProvider<FavoriteEmojiNotifier, List<String>>(
      FavoriteEmojiNotifier.new,
    );

const skinToneKey = 'ui.skinTone';

/// The skin tone of hands and faces: 1 (light) to 5 (dark), or 0 for the
/// default yellow.
class SkinToneNotifier extends Notifier<int> {
  @override
  int build() {
    final json = readJson(ref.watch(keyValueStoreProvider), skinToneKey);
    return json is int && json >= 0 && json <= 5 ? json : 0;
  }

  void choose(int tone) {
    state = tone;
    ref.read(keyValueStoreProvider).write(skinToneKey, jsonEncode(tone));
  }
}

final skinToneProvider = NotifierProvider<SkinToneNotifier, int>(
  SkinToneNotifier.new,
);

const selfPresenceKey = 'ui.presence';

/// The presence the user chose for themselves (§4.2 user panel). The
/// repository is told when it changes and at startup.
class SelfPresenceNotifier extends Notifier<SelfPresence> {
  @override
  SelfPresence build() {
    final saved = ref.watch(keyValueStoreProvider).read(selfPresenceKey);
    return SelfPresence.values.where((p) => p.name == saved).firstOrNull ??
        SelfPresence.online;
  }

  void choose(SelfPresence presence) {
    state = presence;
    ref.read(keyValueStoreProvider).write(selfPresenceKey, presence.name);
    if (ref.exists(repositoryProvider)) {
      ref.read(repositoryProvider).updatePresence(presence);
    }
  }
}

final selfPresenceProvider =
    NotifierProvider<SelfPresenceNotifier, SelfPresence>(
      SelfPresenceNotifier.new,
    );

enum InputMode {
  voiceActivity('Voice activity'),
  pushToTalk('Push to talk');

  const InputMode(this.label);

  final String label;
}

/// Audio choices reachable from the quick audio menu (§4.2, §17.1), saved
/// on this device; voice media follows them (Phase 2 plan §7.12).
@immutable
class AudioSettings {
  const AudioSettings({
    this.inputDevice,
    this.inputDeviceName,
    this.outputDevice,
    this.outputDeviceName,
    this.inputMode = InputMode.voiceActivity,
    this.pushToTalkRelease = defaultRelease,
    this.automaticSensitivity = true,
    this.sensitivityDbfs = defaultSensitivityDbfs,
    this.echoCancellation = true,
    this.noiseSuppression,
    this.automaticGain = true,
    this.inputVolume = 100,
    this.outputVolume = 100,
    this.attenuationPercent = 0,
    this.attenuateWhenOthersSpeak = true,
    this.attenuateWhenISpeak = false,
  });

  static const maxVolume = 200;

  /// Push-to-talk's release delay: 200 ms unless chosen, up to 2 s (plan
  /// §7.4).
  static const defaultRelease = Duration(milliseconds: 200);
  static const maxRelease = Duration(seconds: 2);

  /// Manual sensitivity's level, from -100 to 0 dBFS.
  static const defaultSensitivityDbfs = -45.0;
  static const minSensitivityDbfs = -100.0;

  /// A device id; null follows the system's default.
  final String? inputDevice;

  /// The chosen device's name, shown while it is unplugged.
  final String? inputDeviceName;
  final String? outputDevice;
  final String? outputDeviceName;
  final InputMode inputMode;
  final Duration pushToTalkRelease;
  final bool automaticSensitivity;
  final double sensitivityDbfs;
  final bool echoCancellation;

  /// Null until the first run's benchmark chooses High or Standard (plan
  /// §7.3).
  final NoiseSuppression? noiseSuppression;
  final bool automaticGain;

  /// Microphone gain, 0–200 %.
  final int inputVolume;

  /// Everything you hear, 0–200 %.
  final int outputVolume;

  /// How much other apps are lowered while people talk, 0–100 %; 0 is
  /// off (Phase 2 §12, Discord's attenuation).
  final int attenuationPercent;
  final bool attenuateWhenOthersSpeak;
  final bool attenuateWhenISpeak;

  /// The microphone to use; null for the system's default.
  AudioSettings withInput(AudioDevice? device) =>
      _copy(inputDevice: () => device?.id, inputDeviceName: () => device?.name);

  /// The speaker to use; null for the system's default.
  AudioSettings withOutput(AudioDevice? device) => _copy(
    outputDevice: () => device?.id,
    outputDeviceName: () => device?.name,
  );

  AudioSettings copyWith({
    InputMode? inputMode,
    Duration? pushToTalkRelease,
    bool? automaticSensitivity,
    double? sensitivityDbfs,
    bool? echoCancellation,
    NoiseSuppression? noiseSuppression,
    bool? automaticGain,
    int? inputVolume,
    int? outputVolume,
    int? attenuationPercent,
    bool? attenuateWhenOthersSpeak,
    bool? attenuateWhenISpeak,
  }) => _copy(
    inputMode: inputMode,
    pushToTalkRelease: pushToTalkRelease,
    automaticSensitivity: automaticSensitivity,
    sensitivityDbfs: sensitivityDbfs,
    echoCancellation: echoCancellation,
    noiseSuppression: noiseSuppression,
    automaticGain: automaticGain,
    inputVolume: inputVolume,
    outputVolume: outputVolume,
    attenuationPercent: attenuationPercent,
    attenuateWhenOthersSpeak: attenuateWhenOthersSpeak,
    attenuateWhenISpeak: attenuateWhenISpeak,
  );

  AudioSettings _copy({
    String? Function()? inputDevice,
    String? Function()? inputDeviceName,
    String? Function()? outputDevice,
    String? Function()? outputDeviceName,
    InputMode? inputMode,
    Duration? pushToTalkRelease,
    bool? automaticSensitivity,
    double? sensitivityDbfs,
    bool? echoCancellation,
    NoiseSuppression? noiseSuppression,
    bool? automaticGain,
    int? inputVolume,
    int? outputVolume,
    int? attenuationPercent,
    bool? attenuateWhenOthersSpeak,
    bool? attenuateWhenISpeak,
  }) {
    final release = pushToTalkRelease ?? this.pushToTalkRelease;
    return AudioSettings(
      inputDevice: inputDevice == null ? this.inputDevice : inputDevice(),
      inputDeviceName: inputDeviceName == null
          ? this.inputDeviceName
          : inputDeviceName(),
      outputDevice: outputDevice == null ? this.outputDevice : outputDevice(),
      outputDeviceName: outputDeviceName == null
          ? this.outputDeviceName
          : outputDeviceName(),
      inputMode: inputMode ?? this.inputMode,
      pushToTalkRelease: release < Duration.zero
          ? Duration.zero
          : (release > maxRelease ? maxRelease : release),
      automaticSensitivity: automaticSensitivity ?? this.automaticSensitivity,
      sensitivityDbfs: (sensitivityDbfs ?? this.sensitivityDbfs)
          .clamp(minSensitivityDbfs, 0)
          .toDouble(),
      echoCancellation: echoCancellation ?? this.echoCancellation,
      noiseSuppression: noiseSuppression ?? this.noiseSuppression,
      automaticGain: automaticGain ?? this.automaticGain,
      inputVolume: (inputVolume ?? this.inputVolume).clamp(0, maxVolume),
      outputVolume: (outputVolume ?? this.outputVolume).clamp(0, maxVolume),
      attenuationPercent: (attenuationPercent ?? this.attenuationPercent).clamp(
        0,
        100,
      ),
      attenuateWhenOthersSpeak:
          attenuateWhenOthersSpeak ?? this.attenuateWhenOthersSpeak,
      attenuateWhenISpeak: attenuateWhenISpeak ?? this.attenuateWhenISpeak,
    );
  }

  /// What voice media takes.
  AudioConfig get config => AudioConfig(
    inputDevice: inputDevice,
    outputDevice: outputDevice,
    pushToTalk: inputMode == InputMode.pushToTalk,
    pushToTalkRelease: pushToTalkRelease,
    automaticSensitivity: automaticSensitivity,
    sensitivityDbfs: sensitivityDbfs,
    echoCancellation: echoCancellation,
    noiseSuppression: noiseSuppression ?? NoiseSuppression.standard,
    automaticGain: automaticGain,
    inputVolume: inputVolume,
    outputVolume: outputVolume,
    attenuationPercent: attenuationPercent,
    attenuateWhenOthersSpeak: attenuateWhenOthersSpeak,
    attenuateWhenISpeak: attenuateWhenISpeak,
  );

  Map<String, Object?> toJson() => {
    'inputDevice': inputDevice,
    'inputDeviceName': inputDeviceName,
    'outputDevice': outputDevice,
    'outputDeviceName': outputDeviceName,
    'inputMode': inputMode.name,
    'pushToTalkReleaseMs': pushToTalkRelease.inMilliseconds,
    'automaticSensitivity': automaticSensitivity,
    'sensitivityDbfs': sensitivityDbfs,
    'echoCancellation': echoCancellation,
    'noiseSuppression': noiseSuppression?.name,
    'automaticGain': automaticGain,
    'inputVolume': inputVolume,
    'outputVolume': outputVolume,
    'attenuationPercent': attenuationPercent,
    'attenuateWhenOthersSpeak': attenuateWhenOthersSpeak,
    'attenuateWhenISpeak': attenuateWhenISpeak,
  };

  static AudioSettings fromJson(Object? json) {
    const defaults = AudioSettings();
    if (json is! Map) return defaults;
    // Ids look like "host:device"; Phase 1 saved stand-in names instead,
    // which mean the default device now.
    String? id(Object? value) =>
        value is String && value.contains(':') ? value : null;
    String? name(Object? value) => value is String ? value : null;
    bool? flag(Object? value) => value is bool ? value : null;
    final inputDevice = id(json['inputDevice']);
    final outputDevice = id(json['outputDevice']);
    final releaseMs = json['pushToTalkReleaseMs'];
    final sensitivity = json['sensitivityDbfs'];
    return AudioSettings(
      inputDevice: inputDevice,
      inputDeviceName: inputDevice == null
          ? null
          : name(json['inputDeviceName']),
      outputDevice: outputDevice,
      outputDeviceName: outputDevice == null
          ? null
          : name(json['outputDeviceName']),
    ).copyWith(
      inputMode: InputMode.values
          .where((m) => m.name == json['inputMode'])
          .firstOrNull,
      pushToTalkRelease: releaseMs is int
          ? Duration(milliseconds: releaseMs)
          : null,
      automaticSensitivity: flag(json['automaticSensitivity']),
      sensitivityDbfs: sensitivity is num ? sensitivity.toDouble() : null,
      echoCancellation: flag(json['echoCancellation']),
      noiseSuppression: NoiseSuppression.values
          .where((mode) => mode.name == json['noiseSuppression'])
          .firstOrNull,
      automaticGain: flag(json['automaticGain']),
      inputVolume: json['inputVolume'] is int
          ? json['inputVolume'] as int
          : null,
      outputVolume: json['outputVolume'] is int
          ? json['outputVolume'] as int
          : null,
      attenuationPercent: json['attenuationPercent'] is int
          ? json['attenuationPercent'] as int
          : null,
      attenuateWhenOthersSpeak: flag(json['attenuateWhenOthersSpeak']),
      attenuateWhenISpeak: flag(json['attenuateWhenISpeak']),
    );
  }
}

/// What a device picker offers: the system's default first, then each
/// device.
List<(AudioDevice?, String)> deviceChoices(List<AudioDevice> devices) => [
  (null, 'Default'),
  for (final device in devices) (device, device.name),
];

/// The chosen device's name: from the list, or as saved while it is
/// unplugged.
String deviceLabel(String? id, String? savedName, List<AudioDevice> devices) {
  if (id == null) return 'Default';
  return devices.where((device) => device.id == id).firstOrNull?.name ??
      savedName ??
      id;
}

const audioSettingsKey = 'ui.audio';

class AudioSettingsNotifier extends Notifier<AudioSettings> {
  @override
  AudioSettings build() => AudioSettings.fromJson(
    readJson(ref.watch(keyValueStoreProvider), audioSettingsKey),
  );

  void update(AudioSettings Function(AudioSettings audio) change) {
    state = change(state);
    ref
        .read(keyValueStoreProvider)
        .write(audioSettingsKey, jsonEncode(state.toJson()));
  }
}

final audioSettingsProvider =
    NotifierProvider<AudioSettingsNotifier, AudioSettings>(
      AudioSettingsNotifier.new,
    );

/// The soundboard on this device (Phase 2 plan §11.7, User settings →
/// Sounds): its volume, "Mute all soundboards", and favourite sounds.
@immutable
class SoundboardPrefs {
  const SoundboardPrefs({
    this.volume = 100,
    this.muted = false,
    this.favorites = const {},
  });

  /// 0–100 %.
  final int volume;
  final bool muted;

  /// See [favoriteKey].
  final Set<String> favorites;

  SoundboardPrefs copyWith({
    int? volume,
    bool? muted,
    Set<String>? favorites,
  }) => SoundboardPrefs(
    volume: volume ?? this.volume,
    muted: muted ?? this.muted,
    favorites: favorites ?? this.favorites,
  );

  Map<String, Object?> toJson() => {
    'volume': volume,
    'muted': muted,
    'favorites': favorites.toList()..sort(),
  };

  static SoundboardPrefs fromJson(Object? json) {
    if (json is! Map) return const SoundboardPrefs();
    final volume = json['volume'];
    final favorites = json['favorites'];
    return SoundboardPrefs(
      volume: volume is int ? volume.clamp(0, 100) : 100,
      muted: json['muted'] == true,
      favorites: favorites is List
          ? {...favorites.whereType<String>()}
          : const {},
    );
  }

  @override
  bool operator ==(Object other) =>
      other is SoundboardPrefs &&
      other.volume == volume &&
      other.muted == muted &&
      setEquals(other.favorites, favorites);

  @override
  int get hashCode =>
      Object.hash(volume, muted, Object.hashAllUnordered(favorites));
}

/// A favourite's key: a default sound's reference, or a server's sound by
/// that server and the sound's hash (it can be played on other servers).
String favoriteKey(String soundRef, {String? serverKey}) =>
    serverKey == null ? soundRef : '$serverKey $soundRef';

const soundboardPrefsKey = 'ui.soundboard';

class SoundboardPrefsNotifier extends Notifier<SoundboardPrefs> {
  @override
  SoundboardPrefs build() => SoundboardPrefs.fromJson(
    readJson(ref.watch(keyValueStoreProvider), soundboardPrefsKey),
  );

  void update(SoundboardPrefs Function(SoundboardPrefs prefs) change) {
    state = change(state);
    ref
        .read(keyValueStoreProvider)
        .write(soundboardPrefsKey, jsonEncode(state.toJson()));
  }

  void toggleFavorite(String key) => update(
    (prefs) => prefs.copyWith(
      favorites: prefs.favorites.contains(key)
          ? ({...prefs.favorites}..remove(key))
          : {...prefs.favorites, key},
    ),
  );
}

final soundboardPrefsProvider =
    NotifierProvider<SoundboardPrefsNotifier, SoundboardPrefs>(
      SoundboardPrefsNotifier.new,
    );
