/// The server's settings that the app changes (server settings plan,
/// feature 1): what each one is, its value now and what the member may do.
library;

import 'package:flutter/foundation.dart';

/// What values a setting takes. Values travel as text.
enum HostingKind {
  /// `true` or `false`.
  toggle,

  /// A whole number from [HostingSetting.min] to [HostingSetting.max].
  number,

  /// A number like [number], or empty for "not set".
  optionalNumber,
  text,
}

@immutable
class HostingSetting {
  const HostingSetting({
    required this.key,
    required this.value,
    required this.defaultValue,
    required this.kind,
    this.lockedBy,
    this.restartNeeded = false,
    this.min = 0,
    this.max = 0,
  });

  final String key;

  /// What is saved, or held.
  final String value;
  final String defaultValue;

  /// The environment variable that holds it; null when it can be changed.
  final String? lockedBy;

  /// Saved, but the running server uses another value.
  final bool restartNeeded;
  final HostingKind kind;

  /// The limits of a number; 0 for the other kinds.
  final int min;
  final int max;

  HostingSetting copyWith({String? value, bool? restartNeeded}) =>
      HostingSetting(
        key: key,
        value: value ?? this.value,
        defaultValue: defaultValue,
        kind: kind,
        lockedBy: lockedBy,
        restartNeeded: restartNeeded ?? this.restartNeeded,
        min: min,
        max: max,
      );
}

/// The local voice server and the music bridge, as they are now.
@immutable
class LocalVoice {
  const LocalVoice({
    this.running = false,
    this.problem = '',
    this.musicProblem = '',
    this.otherNodesOnline = 0,
  });

  final bool running;

  /// Why voice didn't start; empty when it did.
  final String problem;

  /// Why the music bridge didn't start; empty when it did.
  final String musicProblem;
  final int otherNodesOnline;
}

@immutable
class HostingSettings {
  const HostingSettings({
    this.settings = const [],
    this.localVoice = const LocalVoice(),
  });

  /// Only the settings this member may change, in the server's order.
  final List<HostingSetting> settings;
  final LocalVoice localVoice;

  /// The setting called [key], or null when this member can't see it.
  HostingSetting? operator [](String key) {
    for (final setting in settings) {
      if (setting.key == key) return setting;
    }
    return null;
  }
}
