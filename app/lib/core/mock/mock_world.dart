import 'dart:convert';
import 'dart:typed_data';

import 'package:opencord/core/mock/mock_commands.dart';
import 'package:opencord/core/model/private.dart';
import 'package:opencord/core/model/attachment.dart';
import 'package:opencord/core/model/commands.dart';
import 'package:opencord/core/model/stream.dart';
import 'package:opencord/core/model/channel.dart';
import 'package:opencord/core/model/lavalink.dart';
import 'package:opencord/core/model/message.dart';
import 'package:opencord/core/model/misc.dart';
import 'package:opencord/core/model/music.dart';
import 'package:opencord/core/model/network.dart';
import 'package:opencord/core/model/permissions.dart';
import 'package:opencord/core/model/plugins.dart';
import 'package:opencord/core/model/presence.dart';
import 'package:opencord/core/model/server.dart';
import 'package:opencord/core/model/snapshot.dart';
import 'package:opencord/core/model/sound.dart';
import 'package:opencord/core/model/storage.dart';
import 'package:opencord/core/model/user.dart';
import 'package:opencord/core/model/voice.dart';

/// Snowflake-like ids: newer is larger, and two ids made in the same
/// millisecond still differ.
class MockIds {
  int _sequence = 0;

  int at(DateTime time) =>
      time.millisecondsSinceEpoch * 1024 + (_sequence++ & 1023);
}

/// One server as the mock knows it. Unlike the UI state, it holds every
/// channel and message, and it changes in place.
class MockServer {
  MockServer({
    required this.key,
    required this.info,
    required this.selfId,
    required this.fingerprint,
    this.unreachable = false,
  });

  final String key;
  ServerInfo info;
  final int selfId;

  /// Lowercase hex SHA-256 of the (pretend) certificate.
  final String fingerprint;

  /// Never connects; shows its cached state while it keeps retrying.
  bool unreachable;

  final Map<int, Channel> channels = {};
  final Map<int, Role> roles = {};
  final Map<int, Member> members = {};
  final Map<int, Presence> presences = {};
  final Map<int, String> activities = {};

  /// Oldest first, per channel.
  final Map<int, List<Message>> messages = {};
  final Map<int, List<VoiceParticipant>> voice = {};
  final Map<int, ReadState> readStates = {};
  final List<Invite> invites = [];
  final List<Ban> bans = [];
  VoiceSettings voiceSettings = const VoiceSettings();
  UploadSettings uploadSettings = const UploadSettings(
    blockedExtensions: [],
    voiceMessageMaxSeconds: 1800,
    maxFileBytes: 50 * 1024 * 1024,
    maxAttachments: 10,
  );
  StorageInfo storage = const StorageInfo(
    backends: [
      StorageBackend(
        id: 1,
        kind: StorageKind.local,
        name: 'Local disk',
        active: true,
      ),
    ],
    tempFreeBytes: 10 * 1024 * 1024 * 1024,
  );

  /// Where the server is reached, and each domain's checks, newest first.
  ServerAddresses addresses = const ServerAddresses();
  final Map<int, List<DomainCheck>> domainChecks = {};

  /// The Lavalink nodes (Phase 3 plan §12), and their passwords, which only
  /// the mock server knows.
  LavalinkNodes lavalink = const LavalinkNodes(
    bridge: LavalinkBridge(
      enabled: true,
      url: 'wss://chat.example.com:7710',
      trustedCertificate: true,
      audioAddress: '203.0.113.10:7712',
      audioPort: 7712,
      audioListening: true,
    ),
  );
  final Map<int, String> lavalinkPasswords = {};

  /// Music settings and members blocked from music (Phase 3 plan §16.2).
  MusicSettings music = const MusicSettings(
    availableSources: ['youtube_music', 'youtube', 'soundcloud', 'bandcamp'],
  );
  final Map<int, MusicBlock> musicBlocks = {};

  /// Every chat command, on or off (Phase 3 plan §17).
  CommandList commands = CommandList(commands: mockCommandSpecs);
  bool privateMessages = true;
  ServerPrivateSettings privateSettings = const ServerPrivateSettings(
    enabled: true,
  );

  /// What members can use: enabled, with music set up.
  CommandList get availableCommands => CommandList(
    commands: [
      for (final spec in commands.commands)
        if (spec.enabled && (spec.feature != 'music' || music.configured)) spec,
    ],
    resultsPublic: commands.resultsPublic,
  );

  /// Domains & network, as the owner sees it (Phase 3).
  NetworkInfo network = const NetworkInfo(
    publicAddress: PublicAddress(
      ipv4: '203.0.113.10',
      detectedIpv4: '203.0.113.10',
    ),
    listeningPort: 7710,
    ports: [
      PortStatus(
        purpose: PortPurpose.main,
        protocol: PortProtocol.tcp,
        port: 7710,
        state: PortState.listening,
      ),
      PortStatus(
        purpose: PortPurpose.voice,
        protocol: PortProtocol.udp,
        port: 7711,
        state: PortState.listening,
      ),
      PortStatus(
        purpose: PortPurpose.music,
        protocol: PortProtocol.udp,
        port: 7712,
        state: PortState.listening,
      ),
      PortStatus(
        purpose: PortPurpose.acmeHttp,
        protocol: PortProtocol.tcp,
        port: 80,
        state: PortState.notPermitted,
      ),
    ],
    acme: AcmeAccount(termsUrl: 'https://letsencrypt.org/repository/'),
    tunnel: TunnelStatus(cloudflaredVersion: '2026.10.0'),
  );

  /// The soundboard, by id.
  final Map<int, Sound> sounds = {};

  final Map<String, Plugin> plugins = {};
  final Map<String, PluginReview> pluginReviews = {};
  final Map<int, PluginUser> pluginUsers = {};
  final List<PluginChannelType> pluginChannelTypes = [];

  /// The activities running plugins register, and the sessions running in
  /// voice channels by id (plugins M3).
  final List<PluginActivity> pluginActivities = [];
  final Map<int, ActivitySession> activitySessions = {};
  final Map<String, List<PluginLogLine>> pluginLogs = {};
  final List<PluginDevToken> pluginDevTokens = [];

  ServerSummary get summary => ServerSummary(
    key: key,
    name: info.name,
    fingerprint: fingerprint,
    userId: selfId,
  );

  Member get self => members[selfId]!;

  PermissionContext contextOf(int userId) {
    final member = members[userId];
    return PermissionContext(
      userId: userId,
      isOwner: info.ownerId == userId,
      everyoneRoleId: info.everyoneRoleId,
      everyone: roles[info.everyoneRoleId]!.permissions,
      roles: [
        for (final id in member?.roleIds ?? const <int>[])
          if (roles[id] case final role?)
            RoleGrant(
              id: role.id,
              position: role.position,
              permissions: role.permissions,
            ),
      ],
    );
  }

  Permissions get selfPermissions => contextOf(selfId).base;

  /// The current user's permissions in every channel they can view.
  Map<int, Permissions> get selfChannelPermissions {
    final context = contextOf(selfId);
    return {
      for (final channel in channels.values)
        if (context.inChannel(channel.overwrites) case final resolved
            when resolved.has(Permissions.viewChannel))
          channel.id: resolved,
    };
  }

  ReadySnapshot snapshot() {
    final visible = selfChannelPermissions;
    return ReadySnapshot(
      self: self.user,
      info: info,
      channels: [
        for (final channel in channels.values)
          if (visible.containsKey(channel.id)) channel,
      ],
      roles: roles.values.toList(),
      members: members.values.toList(),
      presences: Map.of(presences),
      activities: Map.of(activities),
      serverPermissions: selfPermissions,
      channelPermissions: visible,
      voice: {
        for (final MapEntry(:key, :value) in voice.entries)
          if (visible.containsKey(key)) key: List.of(value),
      },
      streams: {
        for (final MapEntry(:key, :value) in voice.entries)
          if (visible.containsKey(key))
            for (final participant in value)
              if (participant.screensharing)
                mockStreamKey(key, participant.userId): LiveStream(
                  key: mockStreamKey(key, participant.userId),
                  channelId: key,
                  userId: participant.userId,
                  resolution: voiceSettings.screenShareMaxResolution,
                  fps: voiceSettings.screenShareMaxFps,
                  hasAudio: true,
                ),
      },
      voiceSettings: voiceSettings,
      sounds: Map.of(sounds),
      lastMessages: {
        for (final MapEntry(:key, :value) in messages.entries)
          if (visible.containsKey(key) && value.isNotEmpty) key: value.last,
      },
      readStates: {
        for (final MapEntry(:key, :value) in readStates.entries)
          if (visible.containsKey(key)) key: value,
      },
      addresses: addresses,
      commands: availableCommands,
      uploadSettings: uploadSettings,
      privateMessages: privateMessages,
      hostingSettings: true,
      privateSettings: privateSettings,
      pluginUsers: pluginUsers.values.toList(),
      pluginChannelTypes: List.unmodifiable(pluginChannelTypes),
      pluginActivities: List.unmodifiable(pluginActivities),
      activitySessions: {
        for (final MapEntry(:key, :value) in activitySessions.entries)
          if (visible.containsKey(value.channelId)) key: value,
      },
    );
  }
}

class MockWorld {
  MockWorld(this.servers, this.ids);

  final List<MockServer> servers;
  final MockIds ids;
}

const selfName = 'Alex Rivera';

/// Servers that start muted (plan §11: the reconnecting one).
const mockMutedServers = {'homelab.local:7710'};
const selfFingerprint = 'KQ7M-3XPA-ZR2D-W9TB';

/// What every text file in the mock holds.
final Uint8List mockTextBytes = utf8.encode('''
# Theme cards: review notes
- Each card shows a miniature of its theme.
- The chosen one has a text-colored border.
- Hover lifts the border, not the card.

## Still open

- The miniature needs a message with a reaction.
- Dark and light share one layout.

## Later

A third theme for high contrast.
''');

/// A 640x360 pure grey (128, 128, 128) PNG for testing and mock data.
final Uint8List mockGreyPngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAoAAAAFoCAAAAADiWRWNAAACkElEQVR42u3SQREAAAzCMKQjHRl7LJHQ'
  'awqHIgEGxIBgQAwIBsSAYEAMCAbEgGBADAgGxIBgQAwIBsSAYEAMCAbEgGBADAgGxIBgQAwIBsSAYEAM'
  'iAHBgBgQDIgBwYAYEAyIAcGAGBAMiAHBgBgQDIgBwYAYEAyIAcGAGBAMiAHBgBgQDIgBwYAYEAyIATEg'
  'GBADggExIBgQA4IBMSAYEAOCATEgGBADggExIBgQA4IBMSAYEAOCATEgGBADggExIBgQA2JAMCAGBANi'
  'QDAgBgQDYkAwIAYEA2JAMCAGBANiQDAgBgQDYkAwIAYEA2JAMCAGBANiQDAgBgQDYkAMCAbEgGBADAgG'
  'xIBgQAwIBsSAYEAMCAbEgGBADAgGxIBgQAwIBsSAYEAMCAbEgGBADAgGxIBgQAyIAcGAGBAMiAHBgBgQ'
  'DIgBwYAYEAyIAcGAGBAMiAHBgBgQDIgBwYAYEAyIAcGAGBAMiAHBgBgQA4IBMSAYEAOCATEgGBADggEx'
  'IBgQA4IBMSAYEAOCATEgGBADggExIBgQA4IBMSAYEAOCATEgGBADYkAwIAYEA2JAMCAGBANiQDAgBgQD'
  'YkAwIAYEA2JAMCAGBANiQDAgBgQDYkAwIAYEA2JAMCAGxIASYEAMCAbEgGBADAgGxIBgQAwIBsSAYEAM'
  'CAbEgGBADAgGxIBgQAwIBsSAYEAMCAbEgGBADAgGxIAYEAyIAcGAGBAMiAHBgBgQDIgBwYAYEAyIAcGAG'
  'BAMiAHBgBgQDIgBwYAYEAyIAcGAGBAMiAHBgBgQA4IBMSAYEAOCATEgGBADggExIBgQA4IBMSAYEAOC'
  'ATEgGBADggExIBgQA4IBMSAYEAOCATEgBgQDYkAwIN8MBC4aX1xS0jYAAAAASUVORK5CYII=',
);

/// Builds the three servers of plan §11 around [now].
MockWorld buildMockWorld(DateTime now) {
  final ids = MockIds();
  final dev = _opencordDev(now, ids);
  _seedSounds(dev, now);
  return MockWorld([dev, _rustBerlin(now, ids), _homelab(now, ids)], ids);
}

/// The core's default sounds (Phase 2 plan §11.8), as the mock offers them.
const mockDefaultSounds = [
  DefaultSound(
    id: 'chime',
    name: 'Chime',
    emoji: '🔔',
    duration: Duration(milliseconds: 1400),
  ),
  DefaultSound(
    id: 'tada',
    name: 'Ta-da',
    emoji: '🎉',
    duration: Duration(milliseconds: 1600),
  ),
  DefaultSound(
    id: 'air-horn',
    name: 'Air horn',
    emoji: '📯',
    duration: Duration(milliseconds: 1750),
  ),
  DefaultSound(
    id: 'rimshot',
    name: 'Ba dum tss',
    emoji: '🥁',
    duration: Duration(milliseconds: 1600),
  ),
  DefaultSound(
    id: 'applause',
    name: 'Applause',
    emoji: '👏',
    duration: Duration(milliseconds: 3000),
  ),
  DefaultSound(
    id: 'sad-trombone',
    name: 'Sad trombone',
    emoji: '🎺',
    duration: Duration(milliseconds: 2800),
  ),
  DefaultSound(
    id: 'boing',
    name: 'Boing',
    emoji: '🪀',
    duration: Duration(milliseconds: 900),
  ),
  DefaultSound(
    id: 'crickets',
    name: 'Crickets',
    emoji: '🦗',
    duration: Duration(milliseconds: 2500),
  ),
];

void _seedSounds(MockServer server, DateTime now) {
  final sounds = [
    ('Bruh', '💀', 1200, 100),
    ('Drum roll', '🥁', 4200, 80),
    ('Wow', '😮', 900, 100),
    ('Ship it', null, 2600, 60),
  ];
  for (final (index, (name, emoji, ms, volume)) in sounds.indexed) {
    final id = 900 + index;
    server.sounds[id] = Sound(
      id: id,
      name: name,
      emoji: emoji,
      volume: volume,
      sha256: fakeFingerprint('sound $name'),
      duration: Duration(milliseconds: ms),
      uploaderId: server.selfId,
      createdAt: now.subtract(Duration(days: 9 - index)),
    );
  }
}

String fakeFingerprint(String seed) {
  // FNV-1a over the whole seed, then stretched to 64 hex digits.
  var hash = 0x811c9dc5;
  for (final unit in seed.codeUnits) {
    hash = ((hash ^ unit) * 0x01000193) & 0xffffffff;
  }
  final buffer = StringBuffer();
  for (var i = 0; buffer.length < 64; i++) {
    hash = ((hash ^ i) * 0x01000193) & 0xffffffff;
    buffer.write(hash.toRadixString(16).padLeft(8, '0'));
  }
  return buffer.toString().substring(0, 64);
}

String _keyFingerprint(int seed) {
  const alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  var value = seed * 2654435761 & 0xffffffffffff;
  final chars = <String>[];
  for (var i = 0; i < 16; i++) {
    chars.add(alphabet[value % alphabet.length]);
    value = (value ~/ alphabet.length) ^ (seed * (i + 7));
    value &= 0xffffffffffff;
  }
  return [
    for (var i = 0; i < 16; i += 4) chars.sublist(i, i + 4).join(),
  ].join('-');
}

/// Fills a [MockServer] with channels, people and history.
class _Builder {
  _Builder(this.server, this.now, this.ids, {required this.channelBase});

  final MockServer server;
  final DateTime now;
  final MockIds ids;

  /// Channel ids start here, so they stay the same from run to run.
  final int channelBase;
  int _channelId = 0;

  DateTime get todayStart => DateTime(now.year, now.month, now.day);

  DateTime daysAgo(int days, int hour, int minute) =>
      DateTime(now.year, now.month, now.day - days, hour, minute);

  /// A moment earlier today, [fraction] of the way from the start of the
  /// window to just before now.
  DateTime today(double fraction) {
    final start = now.subtract(const Duration(hours: 6)).isAfter(todayStart)
        ? now.subtract(const Duration(hours: 6))
        : todayStart;
    final end = now.subtract(const Duration(minutes: 2)).isAfter(start)
        ? now.subtract(const Duration(minutes: 2))
        : now;
    final span = end.difference(start).inMilliseconds;
    return start.add(Duration(milliseconds: (span * fraction).round()));
  }

  void role(
    int id,
    String name,
    int position,
    Permissions permissions, {
    bool hoist = false,
  }) {
    server.roles[id] = Role(
      id: id,
      name: name,
      position: position,
      permissions: permissions,
      hoist: hoist,
      mentionable: hoist,
    );
  }

  void person(
    int id,
    String name, {
    List<int> roles = const [],
    Presence presence = Presence.online,
    String? activity,
    int joinedDaysAgo = 40,
    String? publicKeyHex,
  }) {
    server.members[id] = Member(
      user: User(
        id: id,
        displayName: name,
        fingerprint: id == server.selfId
            ? selfFingerprint
            : _keyFingerprint(id),
        publicKeyHex: publicKeyHex ?? fakeFingerprint('key-$id'),
      ),
      roleIds: roles,
      joinedAt: daysAgo(joinedDaysAgo, 10, 0),
    );
    server.presences[id] = presence;
    if (activity != null) server.activities[id] = activity;
  }

  int category(String name) => channel(name, ChannelKind.category);

  int channel(
    String name,
    ChannelKind kind, {
    int? parent,
    String? topic,
    List<PermissionOverwrite> overwrites = const [],
    int userLimit = 0,
    String icon = '',
  }) {
    final id = channelBase + ++_channelId;
    final position = server.channels.values
        .where(
          (c) =>
              c.parentId == parent &&
              c.isCategory == (kind == ChannelKind.category),
        )
        .length;
    server.channels[id] = Channel(
      id: id,
      kind: kind,
      name: name,
      topic: topic,
      parentId: parent,
      position: position,
      overwrites: overwrites,
      userLimit: userLimit,
      icon: icon,
    );
    // Voice channels hold a chat too (Phase 2 §12).
    if (kind.isTextLike || kind == ChannelKind.voice) server.messages[id] = [];
    if (kind == ChannelKind.voice) server.voice[id] = [];
    return id;
  }

  int pluginChannel(
    String name, {
    required String pluginId,
    required String typeKey,
    required PluginChannelState pluginState,
    int? parent,
    String? topic,
    List<PermissionOverwrite> overwrites = const [],
  }) {
    final id = channelBase + ++_channelId;
    final position = server.channels.values
        .where((c) => c.parentId == parent && !c.isCategory)
        .length;
    server.channels[id] = Channel(
      id: id,
      kind: ChannelKind.plugin,
      name: name,
      topic: topic,
      parentId: parent,
      position: position,
      overwrites: overwrites,
      pluginId: pluginId,
      typeKey: typeKey,
      pluginState: pluginState,
    );
    return id;
  }

  PermissionOverwrite everyoneDeny(Permissions deny) => PermissionOverwrite(
    targetKind: OverwriteTargetKind.role,
    targetId: server.info.everyoneRoleId,
    allow: Permissions.none,
    deny: deny,
  );

  PermissionOverwrite roleAllow(int roleId, Permissions allow) =>
      PermissionOverwrite(
        targetKind: OverwriteTargetKind.role,
        targetId: roleId,
        allow: allow,
        deny: Permissions.none,
      );

  Message say(
    int channelId,
    int authorId,
    DateTime at,
    String content, {
    Message? replyTo,
    Map<String, List<int>> reactions = const {},
    bool pinned = false,
    Duration? editedAfter,
    SystemEvent? system,
    List<Attachment> attachments = const [],
  }) {
    final message = Message(
      id: ids.at(at),
      channelId: channelId,
      authorId: authorId,
      content: content,
      createdAt: at,
      editedAt: editedAfter == null ? null : at.add(editedAfter),
      replyToId: replyTo?.id,
      reactions: [
        for (final MapEntry(:key, :value) in reactions.entries)
          Reaction(
            emoji: key,
            userIds: value,
            me: value.contains(server.selfId),
          ),
      ],
      pinned: pinned,
      systemEvent: system,
      attachments: attachments,
    );
    server.messages[channelId]!.add(message);
    return message;
  }

  /// Marks everything up to and including [message] as read, and counts
  /// what came after it.
  void readUpTo(int channelId, Message? message) {
    final all = server.messages[channelId]!;
    final lastReadId = message?.id ?? 0;
    final after = all.where(
      (m) => m.id > lastReadId && m.authorId != server.selfId,
    );
    server.readStates[channelId] = ReadState(
      lastReadId: lastReadId,
      unread: after.length,
      mentions: after
          .where((m) => m.content.contains('<@${server.selfId}>'))
          .length,
    );
  }

  void readAll(int channelId) {
    final all = server.messages[channelId]!;
    readUpTo(channelId, all.isEmpty ? null : all.last);
  }

  void inVoice(int channelId, List<VoiceParticipant> participants) {
    server.voice[channelId] = List.of(participants);
  }
}

MockServer _opencordDev(DateTime now, MockIds ids) {
  const self = 1000, kai = 1001, mira = 1002, jonas = 1003, lena = 1004;
  const priya = 1005, tomas = 1006, ava = 1007, noah = 1008, sofia = 1009;
  const ethan = 1010, yuki = 1011, omar = 1012;
  const everyone = 1, contributor = 2, maintainer = 3;
  final server = MockServer(
    key: 'opencord.example:7710',
    info: const ServerInfo(
      serverIdHex: '6f70656e636f72642d6465762d303031',
      name: 'Opencord Dev',
      description: 'Building a self-hostable chat, one milestone at a time.',
      ownerId: self,
      everyoneRoleId: everyone,
    ),
    selfId: self,
    fingerprint: fakeFingerprint('opencord.example:7710'),
  );
  final b = _Builder(server, now, ids, channelBase: 10000);
  b.role(everyone, '@everyone', 0, Permissions.defaultEveryone);
  b.role(contributor, 'Contributor', 1, Permissions.createInvite, hoist: true);
  b.role(
    maintainer,
    'Maintainer',
    2,
    Permissions.manageMessages |
        Permissions.manageChannels |
        Permissions.kickMembers |
        Permissions.manageNicknames |
        Permissions.mentionEveryone,
    hoist: true,
  );

  b.person(self, selfName, roles: [maintainer], joinedDaysAgo: 120);
  b.person(
    kai,
    'Kai Nakamura',
    roles: [maintainer],
    activity: 'Editing main.rs',
  );
  b.person(
    mira,
    'Mira Okafor',
    roles: [maintainer],
    activity: 'In voice · General',
  );
  b.person(
    jonas,
    'Jonas Weber',
    roles: [contributor],
    presence: Presence.idle,
    activity: 'In voice · General',
  );
  b.person(
    lena,
    'Lena Fischer',
    roles: [contributor],
    presence: Presence.doNotDisturb,
    activity: 'Focusing',
  );
  b.person(
    priya,
    'Priya Shah',
    roles: [contributor],
    activity: 'In voice · General',
    joinedDaysAgo: 1,
  );
  b.person(tomas, 'Tomás Ruiz', activity: 'In voice · General');
  b.person(ava, 'Ava Lindqvist', presence: Presence.idle);
  b.person(noah, 'Noah Kim', presence: Presence.offline);
  b.person(sofia, 'Sofia Rossi', presence: Presence.offline);
  b.person(ethan, 'Ethan Brooks', activity: 'Listening to lo-fi');
  b.person(
    yuki,
    'Yuki Tanaka',
    roles: [contributor],
    presence: Presence.doNotDisturb,
  );
  b.person(omar, 'Omar Haddad', presence: Presence.offline);

  final information = b.category('Information');
  final announcements = b.channel(
    'announcements',
    ChannelKind.announcement,
    parent: information,
    topic: 'Releases and milestones',
    overwrites: [
      b.everyoneDeny(Permissions.sendMessages),
      b.roleAllow(maintainer, Permissions.sendMessages),
    ],
  );
  final welcome = b.channel(
    'welcome',
    ChannelKind.text,
    parent: information,
    topic: 'Start here',
    overwrites: [b.everyoneDeny(Permissions.sendMessages)],
  );
  final text = b.category('Text channels');
  final general = b.channel(
    'general',
    ChannelKind.text,
    parent: text,
    topic: 'Everything Opencord, one message at a time',
  );
  final devCore = b.channel(
    'dev-core',
    ChannelKind.text,
    parent: text,
    topic: 'Rust core, protocol and server',
  );
  final design = b.channel(
    'design-review',
    ChannelKind.text,
    icon: 'palette',
    parent: text,
    topic: 'Mockups, tokens and the widget gallery',
  );
  final help = b.channel(
    'help',
    ChannelKind.text,
    parent: text,
    topic: 'Ask anything about running a server',
  );
  final offTopic = b.channel(
    'off-topic',
    ChannelKind.text,
    parent: text,
    icon: 'gamepad',
  );
  final maintainers = b.channel(
    'maintainers',
    ChannelKind.text,
    parent: text,
    topic: 'Release planning',
    overwrites: [
      b.everyoneDeny(Permissions.viewChannel),
      b.roleAllow(maintainer, Permissions.viewChannel),
    ],
  );
  final voice = b.category('Voice');
  final generalVoice = b.channel('General', ChannelKind.voice, parent: voice);
  b.channel('Pairing', ChannelKind.voice, parent: voice);
  b.channel('Late night', ChannelKind.voice, parent: voice);

  final plugins = b.category('Plugins');
  server.pluginChannelTypes.add(
    const PluginChannelType(
      pluginId: 'support-tickets',
      typeKey: 'tickets',
      name: 'Tickets',
      description: 'Support and feedback desk',
      icon: '',
      pluginName: 'Support Tickets',
    ),
  );
  server.pluginActivities.add(
    const PluginActivity(
      pluginId: 'paint',
      activityKey: 'paint',
      name: 'Paint together',
      description: 'A shared whiteboard',
      pluginName: 'Paint',
    ),
  );
  b.pluginChannel(
    'tickets',
    pluginId: 'support-tickets',
    typeKey: 'tickets',
    pluginState: PluginChannelState.available,
    parent: plugins,
    topic: 'Support tickets',
  );
  b.pluginChannel(
    'legacy-help',
    pluginId: 'support-tickets',
    typeKey: 'legacy',
    pluginState: PluginChannelState.pluginStopped,
    parent: plugins,
    topic: 'Archived tickets',
  );

  b.inVoice(generalVoice, const [
    VoiceParticipant(userId: mira),
    VoiceParticipant(userId: tomas, screensharing: true),
    VoiceParticipant(userId: priya, camera: true),
    VoiceParticipant(userId: jonas, muted: true),
  ]);

  b.say(
    welcome,
    kai,
    b.daysAgo(30, 10, 0),
    'Welcome to **Opencord Dev**! Read <#$general> for the day-to-day, <#$devCore> for the Rust side and <#$design> for the UI.\n\nBe kind, keep it on topic, and ask in <#$help> when you are stuck.',
  );
  b.readAll(welcome);

  b.say(
    announcements,
    kai,
    b.daysAgo(1, 11, 0),
    '**Opencord 0.1** is tagged: server, client core and the bridge. Thanks everyone 🎉',
    reactions: {
      '🎉': [mira, jonas, priya, self],
    },
  );
  final lastAnnouncementRead = server.messages[announcements]!.last;
  b.say(
    announcements,
    kai,
    b.today(0.1),
    'M5 starts today: the desktop app. Follow along in <#$design>.',
  );
  b.readUpTo(announcements, lastAnnouncementRead);

  // #general: three days ago, yesterday and today.
  b.say(
    general,
    noah,
    b.daysAgo(3, 16, 20),
    'Is there a Docker image yet, or should I build from source?',
  );
  b.say(
    general,
    kai,
    b.daysAgo(3, 16, 32),
    'From source for now. A compose file lands with M7.',
  );
  b.say(
    general,
    priya,
    b.daysAgo(1, 9, 12),
    '',
    system: SystemEvent.memberJoined,
  );
  final handshake = b.say(
    general,
    kai,
    b.daysAgo(1, 9, 30),
    'Morning! I pushed the gateway handshake to `pre`. Reviews welcome.',
  );
  b.say(
    general,
    kai,
    b.daysAgo(1, 9, 31),
    'It binds the Identify signature to the TLS certificate now, so a relayed login fails.',
  );
  final resumeQuestion = b.say(
    general,
    mira,
    b.daysAgo(1, 9, 42),
    'Nice, reading it now. Does resume keep a replay buffer per session?',
    replyTo: handshake,
  );
  b.say(
    general,
    kai,
    b.daysAgo(1, 9, 44),
    'Yes: 1 000 events or 60 seconds, whichever comes first.',
    replyTo: resumeQuestion,
  );
  b.say(
    general,
    jonas,
    b.daysAgo(1, 10, 5),
    "Here's the backoff I'd use for reconnects:\n```rust\nlet delay = base * 2u32.pow(attempt.min(5));\nlet jitter = delay.mul_f32(rng.gen_range(0.75..1.25));\nsleep(jitter.min(Duration::from_secs(30))).await;\n```",
    reactions: {
      '👍': [kai, mira],
    },
  );
  b.say(
    general,
    mira,
    b.daysAgo(1, 10, 7),
    '**Design review** at 15:00: the new rail and the two-line channel rows.',
  );
  b.say(
    general,
    lena,
    b.daysAgo(1, 15, 2),
    'Mockups are up. Rows have two lines now, with the last message under the name.',
  );
  b.say(
    general,
    lena,
    b.daysAgo(1, 15, 3),
    'And everything stays monochrome: presence is a shape, not a color.',
  );
  final labels = b.say(
    general,
    self,
    b.daysAgo(1, 15, 20),
    'Love it. Can we keep the server names under the rail icons?',
  );
  b.say(
    general,
    lena,
    b.daysAgo(1, 15, 21),
    'Yes, 11 px and one line.',
    replyTo: labels,
  );
  b.say(
    general,
    ethan,
    b.daysAgo(1, 18, 40),
    '_Quick reminder:_ the Berlin meetup is on Thursday.',
    pinned: true,
  );
  b.say(
    general,
    tomas,
    b.daysAgo(1, 21, 15),
    '~~Monday~~ Tuesday works better for the voice prototype.',
  );
  b.say(
    general,
    kai,
    b.today(0.05),
    'Release checklist for M5:\n1. Tokens and theme\n2. Widget gallery\n3. Mock data\n4. Shell and shortcuts',
    pinned: true,
  );
  b.say(general, kai, b.today(0.06), '', system: SystemEvent.messagePinned);
  final invitePing = b.say(
    general,
    priya,
    b.today(0.2),
    '<@$self> could you look at the invite dialog copy when you have a minute?',
    reactions: {
      '👀': [mira],
    },
  );
  b.say(
    general,
    self,
    b.today(0.25),
    'On it. The fingerprint note needs to be shorter.',
    replyTo: invitePing,
    reactions: {
      '👍': [kai, priya],
    },
  );
  b.say(
    general,
    mira,
    b.today(0.4),
    'Has anyone tried the quick switcher yet? Ctrl K jumps between servers now.',
    editedAfter: const Duration(minutes: 1),
  );
  final quote = b.say(
    general,
    kai,
    b.today(0.45),
    '> Ctrl K jumps between servers now\nAnd to members too, with prefix matches first.',
  );
  b.say(
    general,
    jonas,
    b.today(0.6),
    'Pushed the reconnect fix. `cargo test` is green.',
    reactions: {
      '🎉': [kai, mira, self],
    },
  );
  b.say(general, yuki, b.today(0.7), 'Could someone look at <#$design> later?');
  b.say(
    general,
    ethan,
    b.today(0.8),
    'Meetup details: https://meetup.example/rust-berlin',
  );
  b.say(general, priya, b.today(0.95), 'Thanks <@$self>! Shorter is better.');
  b.readUpTo(general, quote);

  b.say(
    devCore,
    kai,
    b.daysAgo(1, 13, 0),
    'The core now reconnects with exponential backoff and tries Resume first.',
  );
  final resumeRead = b.say(
    devCore,
    jonas,
    b.daysAgo(1, 13, 4),
    'Kicks close with 4010 and stop retrying, right?',
  );
  b.say(devCore, kai, b.today(0.3), 'Right. Bans close with 4011.');
  b.say(
    devCore,
    omar,
    b.today(0.5),
    'Should a changed certificate stop retries too?',
  );
  b.say(
    devCore,
    kai,
    b.today(0.55),
    'Yes, and it shows the fingerprint mismatch dialog.',
  );
  b.readUpTo(devCore, resumeRead);

  final designRead = b.say(
    design,
    lena,
    b.daysAgo(1, 14, 50),
    'Tokens are final: rail, sidebar, chat, surface, elevated.',
  );
  b.say(
    design,
    lena,
    b.today(0.35),
    '<@$self> the theme cards need a miniature of each theme. Can you take that?',
  );
  b.say(
    design,
    mira,
    b.today(0.4),
    'Here is the screenshot of the theme cards:',
    attachments: [
      Attachment(
        id: ids.at(b.today(0.4)) + 1,
        filename: 'screenshot.png',
        contentType: 'image/png',
        sizeBytes: mockGreyPngBytes.length,
        kind: AttachmentKind.image,
        width: 640,
        height: 360,
        hasThumbnail: true,
        thumbnailWidth: 640,
        thumbnailHeight: 360,
      ),
    ],
  );
  b.say(
    design,
    jonas,
    b.today(0.45),
    'Here is the design review report:',
    attachments: [
      Attachment(
        id: ids.at(b.today(0.45)) + 1,
        filename: 'report.pdf',
        contentType: 'application/pdf',
        sizeBytes: 245760,
        kind: AttachmentKind.file,
      ),
      Attachment(
        id: ids.at(b.today(0.45)) + 2,
        filename: 'review-notes.md',
        contentType: 'text/markdown',
        sizeBytes: mockTextBytes.length,
        kind: AttachmentKind.file,
      ),
    ],
  );
  b.say(
    design,
    kai,
    b.today(0.5),
    '',
    attachments: [
      Attachment(
        id: ids.at(b.today(0.5)) + 1,
        filename: 'voice-message.ogg',
        contentType: 'audio/ogg',
        sizeBytes: 42000,
        kind: AttachmentKind.voiceMessage,
        durationMs: 7000,
        waveform: List.generate(128, (i) => (i * 2) % 256),
      ),
    ],
  );
  b.readUpTo(design, designRead);

  b.say(
    help,
    sofia,
    b.daysAgo(2, 19, 0),
    'My server prints a claim token. What do I do with it?',
  );
  b.say(
    help,
    kai,
    b.daysAgo(2, 19, 5),
    'Paste it under "I\'m the owner" when you add the server. It works once.',
  );
  b.readAll(help);

  b.say(
    offTopic,
    ava,
    b.daysAgo(2, 12, 0),
    'Coffee or tea while reviewing PRs?',
  );
  b.say(offTopic, ethan, b.daysAgo(2, 12, 3), 'Mate, obviously.');
  b.say(offTopic, tomas, b.daysAgo(2, 12, 9), 'Water and regret.');
  b.readAll(offTopic);

  b.say(maintainers, mira, b.daysAgo(1, 17, 0), 'Shall we cut 0.2 after M6?');
  b.say(
    maintainers,
    self,
    b.daysAgo(1, 17, 5),
    'Yes, once the settings pages land.',
  );
  b.readAll(maintainers);

  const welcomeBotUserId = 9001;
  const welcomeBotRoleId = 50;
  const diceRollerUserId = 9002;
  const diceRollerRoleId = 51;

  final welcomeBotRole = Role(
    id: welcomeBotRoleId,
    name: 'Welcome Bot',
    color: 0,
    position: 4,
    permissions: Permissions.none,
    hoist: false,
    mentionable: false,
    pluginId: 'welcome-bot',
  );
  server.roles[welcomeBotRoleId] = welcomeBotRole;

  final welcomeBot = Plugin(
    id: 'welcome-bot',
    name: 'Welcome Bot',
    version: '0.1.0',
    author: 'Opencord Contributors',
    description: 'Greets new members and rolls dice.',
    state: PluginState.running,
    signature: PluginSignature.signed,
    userId: welcomeBotUserId,
    roleId: welcomeBotRoleId,
    installedAt: now.subtract(const Duration(days: 10)),
    updatedAt: now.subtract(const Duration(days: 10)),
    permissions: const [
      PluginPermissionGrant(
        name: 'send_messages',
        granted: true,
        grantable: true,
      ),
      PluginPermissionGrant(
        name: 'read_messages',
        granted: true,
        grantable: true,
      ),
    ],
  );
  server.plugins['welcome-bot'] = welcomeBot;

  final diceRoller = Plugin(
    id: 'dice-roller',
    name: 'Dice Roller',
    version: '0.2.1',
    author: 'Community',
    description: 'Rolls complex RPG dice sets.',
    state: PluginState.crashed,
    statusReason: 'OOM: memory limit exceeded',
    signature: PluginSignature.unsigned,
    userId: diceRollerUserId,
    roleId: diceRollerRoleId,
    installedAt: now.subtract(const Duration(days: 5)),
    updatedAt: now.subtract(const Duration(days: 2)),
  );
  server.plugins['dice-roller'] = diceRoller;

  server.pluginUsers[welcomeBotUserId] = const PluginUser(
    userId: welcomeBotUserId,
    pluginId: 'welcome-bot',
    name: 'Welcome Bot',
    avatarHash: '',
    installed: true,
  );

  b.say(
    offTopic,
    welcomeBotUserId,
    b.daysAgo(2, 12, 10),
    'Electricity and semiconductors.',
  );
  b.readAll(offTopic);

  return server;
}

MockServer _rustBerlin(DateTime now, MockIds ids) {
  const self = 2000, greta = 2001, lukas = 2002, kai = 2003, marta = 2004;
  const felix = 2005, elif = 2006, paul = 2007, hannah = 2008, quinn = 2009;
  const everyone = 20, speaker = 21, organizer = 22;
  final server = MockServer(
    key: 'rust-berlin.example:7710',
    info: const ServerInfo(
      serverIdHex: '727573742d6265726c696e2d30303031',
      name: 'Rust Berlin',
      description: 'Monthly meetups, talks and hack nights.',
      ownerId: greta,
      everyoneRoleId: everyone,
      openJoin: true,
    ),
    selfId: self,
    fingerprint: fakeFingerprint('rust-berlin.example:7710'),
  );
  final b = _Builder(server, now, ids, channelBase: 20000);
  b.role(everyone, '@everyone', 0, Permissions.defaultEveryone);
  b.role(speaker, 'Speaker', 1, Permissions.none, hoist: true);
  b.role(
    organizer,
    'Organizer',
    2,
    Permissions.manageMessages |
        Permissions.manageChannels |
        Permissions.kickMembers |
        Permissions.banMembers |
        Permissions.manageServer,
    hoist: true,
  );
  b.person(self, selfName, joinedDaysAgo: 60);
  b.person(greta, 'Greta Hoffmann', roles: [organizer]);
  b.person(lukas, 'Lukas Braun', roles: [organizer], presence: Presence.idle);
  b.person(
    kai,
    'Kai Nakamura',
    roles: [speaker],
    activity: 'Preparing slides',
    publicKeyHex: fakeFingerprint('key-1001'),
  );
  b.person(marta, 'Marta Nowak', roles: [speaker], presence: Presence.offline);
  b.person(felix, 'Felix Schulz', activity: 'In voice · Lounge');
  b.person(elif, 'Elif Demir', activity: 'In voice · Lounge');
  b.person(paul, 'Paul Becker', presence: Presence.offline);
  b.person(hannah, 'Hannah Vogel', presence: Presence.doNotDisturb);
  b.person(quinn, 'Quiet Quinn', presence: Presence.offline);

  final meetups = b.category('Meetups');
  final announcements = b.channel(
    'announcements',
    ChannelKind.announcement,
    parent: meetups,
    overwrites: [
      b.everyoneDeny(Permissions.sendMessages),
      b.roleAllow(organizer, Permissions.sendMessages),
    ],
  );
  final general = b.channel(
    'general',
    ChannelKind.text,
    parent: meetups,
    topic: 'Say hi, ask anything',
  );
  final jobs = b.channel('jobs', ChannelKind.text, parent: meetups);
  final showAndTell = b.channel(
    'show-and-tell',
    ChannelKind.text,
    parent: meetups,
  );
  // Full: a user limit of two, and two people in it.
  final lounge = b.channel(
    'Lounge',
    ChannelKind.voice,
    parent: meetups,
    userLimit: 2,
  );
  b.inVoice(lounge, const [
    VoiceParticipant(userId: elif),
    VoiceParticipant(userId: felix, muted: true),
  ]);

  final announcementRead = b.say(
    announcements,
    greta,
    b.daysAgo(6, 18, 0),
    'October meetup: talks on async traits and embedded Rust.',
  );
  b.say(
    announcements,
    greta,
    b.today(0.2),
    'Doors open at 18:30 on Thursday. See you there!',
  );
  b.readUpTo(announcements, announcementRead);

  final read = b.say(
    general,
    lukas,
    b.daysAgo(1, 20, 0),
    'Who is bringing the projector cable?',
  );
  b.say(general, felix, b.today(0.1), 'I can, if someone reminds me.');
  b.say(
    general,
    kai,
    b.today(0.3),
    'Slides for the async talk are almost done.',
  );
  b.say(general, elif, b.today(0.5), 'Is there a waitlist this time?');
  b.say(general, greta, b.today(0.6), 'Yes, 20 people so far.');
  b.say(general, hannah, b.today(0.9), 'Count me in for the hack night.');
  b.readUpTo(general, read);

  b.say(
    jobs,
    marta,
    b.daysAgo(4, 9, 0),
    'We are hiring a Rust backend engineer (hybrid, Kreuzberg).',
  );
  b.readAll(jobs);
  b.say(
    showAndTell,
    paul,
    b.daysAgo(5, 21, 0),
    'Wrote a tiny TOTP crate this weekend: no_std and 300 lines.',
  );
  b.readAll(showAndTell);
  return server;
}

MockServer _homelab(DateTime now, MockIds ids) {
  const self = 3000, dan = 3001, ines = 3002, robo = 3003;
  const everyone = 30;
  final server = MockServer(
    key: 'homelab.local:7710',
    info: const ServerInfo(
      serverIdHex: '686f6d656c61622d3030303030303031',
      name: 'Homelab',
      ownerId: dan,
      everyoneRoleId: everyone,
    ),
    selfId: self,
    fingerprint: fakeFingerprint('homelab.local:7710'),
    unreachable: true,
  );
  final b = _Builder(server, now, ids, channelBase: 30000);
  b.role(everyone, '@everyone', 0, Permissions.defaultEveryone);
  b.person(self, selfName, joinedDaysAgo: 200);
  b.person(dan, 'Dan Moreau', presence: Presence.offline);
  b.person(ines, 'Inês Costa', presence: Presence.offline);
  b.person(robo, 'uptime-bot', presence: Presence.offline);
  final general = b.channel('general', ChannelKind.text);
  final monitoring = b.channel('monitoring', ChannelKind.text);
  b.channel('Garage', ChannelKind.voice);
  b.say(
    general,
    dan,
    b.daysAgo(2, 22, 0),
    'Router firmware updated, reboot at midnight.',
  );
  b.readAll(general);
  b.say(
    monitoring,
    robo,
    b.daysAgo(1, 3, 12),
    'nas-01 is down (no reply for 5 minutes)',
  );
  b.say(monitoring, robo, b.daysAgo(1, 3, 40), 'nas-01 is up again');
  b.readAll(monitoring);
  return server;
}

/// A stream's key, as servers make them (Phase 2 plan §3).
String mockStreamKey(int channelId, int userId) => 'stream:$channelId:$userId';
