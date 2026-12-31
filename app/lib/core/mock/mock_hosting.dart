import 'package:opencord/core/model/hosting.dart';
import 'package:opencord/core/repository/repository.dart';

/// One server's settings in the mock: every setting the real server has,
/// with its default, its limits and the sentence it refuses a bad value
/// with. Tests tell it which settings the environment holds, why local
/// voice didn't start and how many other voice nodes are online.
class MockHosting {
  MockHosting({this.isOwner = true});

  /// Whether the member is the server's owner; Manage server alone sees
  /// fewer settings.
  final bool isOwner;

  /// The environment variable holding each held setting, by key.
  final Map<String, String> held = {};

  /// Why local voice didn't start; empty when it did.
  String voiceProblem = '';
  String musicProblem = '';
  int otherNodesOnline = 0;

  final Map<String, String> _values = {
    for (final def in _defs) def.key: def.defaultValue,
  };

  /// What the running server uses. A change to a setting that needs a
  /// restart differs from it until the server restarts.
  final Map<String, String> _running = {
    for (final def in _defs) def.key: def.defaultValue,
  };

  HostingSettings read() => HostingSettings(
    settings: [
      for (final def in _defs)
        if (isOwner || !def.ownerOnly)
          HostingSetting(
            key: def.key,
            value: held.containsKey(def.key)
                ? _running[def.key]!
                : _values[def.key]!,
            defaultValue: def.defaultValue,
            kind: def.kind,
            lockedBy: held[def.key],
            restartNeeded:
                !held.containsKey(def.key) &&
                _values[def.key] != _running[def.key],
            min: def.min,
            max: def.max,
          ),
    ],
    localVoice: LocalVoice(
      running: _values['voice.local'] == 'true' && voiceProblem.isEmpty,
      problem: voiceProblem,
      musicProblem: musicProblem,
      otherNodesOnline: otherNodesOnline,
    ),
  );

  /// Checks every change, then saves them together: one refused change
  /// refuses the request. A null value goes back to the default.
  HostingSettings update(Map<String, String?> changes) {
    final planned = <String, String>{};
    for (final MapEntry(:key, :value) in changes.entries) {
      final def = _defs.where((def) => def.key == key).firstOrNull;
      if (def == null) {
        throw RepoException(
          RepoErrorKind.invalidArgument,
          'there is no setting called $key',
        );
      }
      if (def.ownerOnly && !isOwner) {
        throw RepoException(
          RepoErrorKind.forbidden,
          'only the server\'s owner can change ${def.label}',
        );
      }
      final name = held[key];
      if (name != null) {
        throw RepoException(
          RepoErrorKind.conflict,
          '${def.label} is set by the server\'s environment ($name)',
        );
      }
      final next = value ?? def.defaultValue;
      final problem = def.check(next);
      if (problem != null) {
        throw RepoException(RepoErrorKind.invalidArgument, problem);
      }
      planned[key] = next;
    }
    for (final MapEntry(:key, :value) in planned.entries) {
      _values[key] = value;
      if (!_restartKeys.contains(key)) _running[key] = value;
    }
    return read();
  }
}

class _Def {
  const _Def(
    this.key,
    this.label,
    this.kind,
    this.defaultValue, {
    this.min = 0,
    this.max = 0,
    this.ownerOnly = false,
  });

  final String key;
  final String label;
  final HostingKind kind;
  final String defaultValue;
  final int min;
  final int max;
  final bool ownerOnly;

  /// The server's sentence for a value it refuses, or null.
  String? check(String value) {
    switch (kind) {
      case HostingKind.toggle:
        return value == 'true' || value == 'false'
            ? null
            : '$label must be true or false';
      case HostingKind.number:
        return _inRange(value) ? null : '$label must be between $min and $max';
      case HostingKind.optionalNumber:
        return value.isEmpty || _inRange(value)
            ? null
            : '$label must be between $min and $max';
      case HostingKind.text:
        return value.isEmpty ? '$label must not be empty' : null;
    }
  }

  bool _inRange(String value) {
    final number = int.tryParse(value);
    return number != null && number >= min && number <= max;
  }
}

/// Settings whose change waits for a restart, as the real server's table
/// says.
const _restartKeys = {
  'gateway.heartbeat_interval_ms',
  'voice.enabled',
  'voice.udp_port',
  'music.audio_udp_port',
  'plugins.enabled',
  'plugins.max_plugins',
  'plugins.max_package_mb',
  'plugins.memory_mb',
  'plugins.handler_ms',
  'plugins.database_mb',
  'plugins.files_mb',
  'plugins.thinking_secs',
};

const _defs = [
  _Def(
    'server.public_host',
    'The public host',
    HostingKind.text,
    'localhost',
    ownerOnly: true,
  ),
  _Def(
    'server.public_port',
    'The public port',
    HostingKind.optionalNumber,
    '',
    min: 1,
    max: 65535,
    ownerOnly: true,
  ),
  _Def(
    'gateway.heartbeat_interval_ms',
    'The heartbeat interval',
    HostingKind.number,
    '30000',
    min: 1000,
    max: 300000,
  ),
  _Def(
    'gateway.identify_per_minute',
    'The sign-ins per minute',
    HostingKind.number,
    '5',
    min: 1,
    max: 100000,
  ),
  _Def('log.filter', 'The log filter', HostingKind.text, 'info'),
  _Def('voice.enabled', 'Voice', HostingKind.toggle, 'true'),
  _Def(
    'voice.local',
    'The local voice server',
    HostingKind.toggle,
    'true',
    ownerOnly: true,
  ),
  _Def(
    'voice.udp_port',
    'The voice port',
    HostingKind.number,
    '7711',
    min: 1,
    max: 65535,
    ownerOnly: true,
  ),
  _Def(
    'voice.public_address',
    'The voice address',
    HostingKind.text,
    'auto',
    ownerOnly: true,
  ),
  _Def(
    'voice.max_participants_per_channel',
    'The voice channel size',
    HostingKind.number,
    '99',
    min: 1,
    max: 500,
  ),
  _Def(
    'music.audio_udp_port',
    'The music port',
    HostingKind.number,
    '7712',
    min: 1,
    max: 65535,
    ownerOnly: true,
  ),
  _Def(
    'uploads.max_file_mb',
    'The largest upload',
    HostingKind.number,
    '4096',
    min: 1,
    max: 102400,
  ),
  _Def(
    'private_messages.undelivered_days',
    'The days to keep undelivered messages',
    HostingKind.number,
    '30',
    min: 1,
    max: 365,
  ),
  _Def(
    'private_messages.max_pending_per_device',
    'The messages held per device',
    HostingKind.number,
    '5000',
    min: 100,
    max: 100000,
  ),
  _Def(
    'private_messages.device_expiry_days',
    'The days before a device expires',
    HostingKind.number,
    '60',
    min: 7,
    max: 365,
  ),
  _Def('plugins.enabled', 'Plugins', HostingKind.toggle, 'true'),
  _Def(
    'plugins.max_plugins',
    'The number of plugins',
    HostingKind.number,
    '50',
    min: 1,
    max: 200,
  ),
  _Def(
    'plugins.max_package_mb',
    'The plugin package size',
    HostingKind.number,
    '50',
    min: 1,
    max: 500,
  ),
  _Def(
    'plugins.memory_mb',
    'The plugin memory',
    HostingKind.number,
    '128',
    min: 16,
    max: 1024,
  ),
  _Def(
    'plugins.handler_ms',
    'The plugin handler time',
    HostingKind.number,
    '100',
    min: 10,
    max: 5000,
  ),
  _Def(
    'plugins.database_mb',
    'The plugin database size',
    HostingKind.number,
    '1024',
    min: 16,
    max: 10240,
  ),
  _Def(
    'plugins.files_mb',
    'The plugin files size',
    HostingKind.number,
    '5120',
    min: 16,
    max: 102400,
  ),
  _Def(
    'plugins.thinking_secs',
    'The plugin thinking time',
    HostingKind.number,
    '900',
    min: 10,
    max: 3600,
  ),
];
