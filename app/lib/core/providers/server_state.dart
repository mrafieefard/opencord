import 'package:flutter/foundation.dart';

import 'package:opencord/core/model/author.dart';
import 'package:opencord/core/model/plugins.dart';
import 'package:opencord/core/model/private.dart';
import 'package:opencord/core/model/attachment.dart';
import 'package:opencord/core/model/channel.dart';
import 'package:opencord/core/model/commands.dart';
import 'package:opencord/core/model/network.dart';
import 'package:opencord/core/model/permissions.dart';
import 'package:opencord/core/model/server.dart';
import 'package:opencord/core/model/snapshot.dart';
import 'package:opencord/core/model/user.dart';
import 'package:opencord/core/model/voice.dart';
import 'package:opencord/core/repository/events.dart';
import 'package:opencord/core/upload_rules.dart';

/// What the current user knows about one server since its last Ready.
@immutable
class ServerData {
  const ServerData({
    required this.self,
    required this.info,
    required this.channels,
    required this.roles,
    required this.members,
    required this.serverPermissions,
    required this.channelPermissions,
    this.voiceEnabled = true,
    this.voiceSettings = const VoiceSettings(),
    this.addresses = const ServerAddresses(),
    this.commands = const CommandList(),
    this.uploadSettings = UploadSettings.fallback,
    this.privateMessages = false,
    this.privateSettings = const ServerPrivateSettings(),
    this.pluginUsers = const {},
    this.pluginChannelTypes = const [],
    this.pluginActivities = const [],
    this.hostingSettings = false,
  });

  factory ServerData.fromSnapshot(ReadySnapshot snapshot) => ServerData(
    self: snapshot.self,
    info: snapshot.info,
    channels: {for (final channel in snapshot.channels) channel.id: channel},
    roles: {for (final role in snapshot.roles) role.id: role},
    members: {for (final member in snapshot.members) member.id: member},
    serverPermissions: snapshot.serverPermissions,
    channelPermissions: snapshot.channelPermissions,
    voiceEnabled: snapshot.voiceEnabled,
    voiceSettings: snapshot.voiceSettings,
    addresses: snapshot.addresses,
    commands: snapshot.commands,
    uploadSettings: snapshot.uploadSettings,
    privateMessages: snapshot.privateMessages,
    privateSettings: snapshot.privateSettings,
    pluginUsers: {for (final u in snapshot.pluginUsers) u.userId: u},
    pluginChannelTypes: snapshot.pluginChannelTypes,
    pluginActivities: snapshot.pluginActivities,
    hostingSettings: snapshot.hostingSettings,
  );

  final User self;
  final ServerInfo info;
  final Map<int, Channel> channels;
  final Map<int, Role> roles;
  final Map<int, Member> members;
  final Permissions serverPermissions;
  final Map<int, Permissions> channelPermissions;
  final Map<int, PluginUser> pluginUsers;
  final List<PluginChannelType> pluginChannelTypes;

  /// The activities running plugins register (plugins M3).
  final List<PluginActivity> pluginActivities;

  /// Whether the server has settings the app can change.
  final bool hostingSettings;

  /// Whether the server has voice at all.
  final bool voiceEnabled;
  final VoiceSettings voiceSettings;

  /// Where the server is reached: its active domains and IP address.
  final ServerAddresses addresses;

  /// The chat commands members can use (Phase 3 plan §17.1).
  final CommandList commands;

  final UploadSettings uploadSettings;
  final bool privateMessages;
  final ServerPrivateSettings privateSettings;

  bool get isOwner => info.ownerId == self.id;

  bool can(Permissions permissions) => serverPermissions.has(permissions);

  Permissions permissionsIn(int channelId) =>
      channelPermissions[channelId] ?? Permissions.none;

  Member? get selfMember => members[self.id];

  int get myUploadLimit {
    final everyone =
        roles[info.everyoneRoleId]?.maxUploadBytes ??
        uploadSettings.maxFileBytes;
    final self = selfMember;
    final roleLimits = [
      if (self != null)
        for (final id in self.roleIds) roles[id]?.maxUploadBytes,
    ];
    return effectiveUploadLimit(
      isOwner: isOwner,
      everyone: everyone,
      roles: roleLimits,
      ceiling: uploadSettings.maxFileBytes,
    );
  }

  /// Highest first; @everyone last.
  List<Role> get rolesDescending =>
      roles.values.toList()..sort((a, b) => b.position.compareTo(a.position));

  Role? highestRole(Member member) => _highest(member, hoistedOnly: false);

  Role? highestHoistedRole(Member member) =>
      _highest(member, hoistedOnly: true);

  Role? _highest(Member member, {required bool hoistedOnly}) {
    Role? best;
    for (final id in member.roleIds) {
      final role = roles[id];
      if (role == null || (hoistedOnly && !role.hoist)) continue;
      if (best == null || role.position > best.position) best = role;
    }
    return best;
  }

  /// The server-side permission rules, applied to [member].
  PermissionContext contextFor(Member member) => PermissionContext(
    userId: member.id,
    isOwner: info.ownerId == member.id,
    everyoneRoleId: info.everyoneRoleId,
    everyone:
        roles[info.everyoneRoleId]?.permissions ?? Permissions.defaultEveryone,
    roles: [
      for (final id in member.roleIds)
        if (roles[id] case final role?)
          RoleGrant(
            id: role.id,
            position: role.position,
            permissions: role.permissions,
          ),
    ],
  );

  /// One resolver for an author or player: a member, else a plugin user
  /// (with its Plugin badge), else "Someone".
  Author authorOf(int userId) {
    if (members[userId] case final member?) {
      final highest = highestRole(member);
      final roleName = highest == null || highest.id == info.everyoneRoleId
          ? null
          : highest.name;
      return Author(
        name: member.displayName,
        avatarHash: member.user.avatarHash,
        role: roleName,
        isPlugin: false,
      );
    }
    if (userId == self.id) {
      return Author(
        name: self.displayName,
        avatarHash: self.avatarHash,
        role: null,
        isPlugin: false,
      );
    }
    if (pluginUsers[userId] case final pluginUser?) {
      return Author(
        name: pluginUser.name,
        avatarHash: pluginUser.avatarHash.isEmpty
            ? null
            : pluginUser.avatarHash,
        role: null,
        isPlugin: true,
      );
    }
    return const Author(name: 'Someone');
  }

  ServerData copyWith({
    ServerInfo? info,
    Map<int, Channel>? channels,
    Map<int, Role>? roles,
    Map<int, Member>? members,
    Permissions? serverPermissions,
    Map<int, Permissions>? channelPermissions,
    VoiceSettings? voiceSettings,
    ServerAddresses? addresses,
    CommandList? commands,
    UploadSettings? uploadSettings,
    bool? privateMessages,
    ServerPrivateSettings? privateSettings,
    Map<int, PluginUser>? pluginUsers,
    List<PluginChannelType>? pluginChannelTypes,
    List<PluginActivity>? pluginActivities,
  }) => ServerData(
    self: self,
    info: info ?? this.info,
    channels: channels ?? this.channels,
    roles: roles ?? this.roles,
    members: members ?? this.members,
    serverPermissions: serverPermissions ?? this.serverPermissions,
    channelPermissions: channelPermissions ?? this.channelPermissions,
    voiceEnabled: voiceEnabled,
    voiceSettings: voiceSettings ?? this.voiceSettings,
    addresses: addresses ?? this.addresses,
    commands: commands ?? this.commands,
    uploadSettings: uploadSettings ?? this.uploadSettings,
    privateMessages: privateMessages ?? this.privateMessages,
    privateSettings: privateSettings ?? this.privateSettings,
    pluginUsers: pluginUsers ?? this.pluginUsers,
    pluginChannelTypes: pluginChannelTypes ?? this.pluginChannelTypes,
    pluginActivities: pluginActivities ?? this.pluginActivities,
    hostingSettings: hostingSettings,
  );
}

@immutable
class ServerState {
  const ServerState({
    required this.key,
    this.connection = const ConnectionStatus.connecting(),
    this.data,
    this.epoch = 0,
  });

  final String key;
  final ConnectionStatus connection;

  /// Counts fresh sessions (Ready events). Loaded histories reload when it
  /// changes, since messages may have been missed in between.
  final int epoch;

  /// Null until the first Ready; kept (and shown greyed out) while
  /// reconnecting.
  final ServerData? data;
}

Map<int, T> _put<T>(Map<int, T> map, int id, T value) => {...map, id: value};

Map<int, T> _drop<T>(Map<int, T> map, int id) =>
    map.containsKey(id) ? ({...map}..remove(id)) : map;

/// Applies one event to a server's state. Returns the same object when the
/// event does not concern it, so watchers do not rebuild.
ServerState reduceServer(ServerState state, RepoEvent event) {
  if (event is ConnectionChanged) {
    return ServerState(
      key: state.key,
      connection: event.status,
      data: state.data,
      epoch: state.epoch,
    );
  }
  if (event is Ready) {
    return ServerState(
      key: state.key,
      connection: const ConnectionStatus.connected(),
      data: ServerData.fromSnapshot(event.snapshot),
      epoch: state.epoch + 1,
    );
  }
  final data = state.data;
  if (data == null) return state;
  final changed = switch (event) {
    ChannelUpserted(:final channel) => data.copyWith(
      channels: _put(data.channels, channel.id, channel),
    ),
    ChannelDeleted(:final channelId) => data.copyWith(
      channels: _drop(data.channels, channelId),
      channelPermissions: _drop(data.channelPermissions, channelId),
    ),
    RoleUpserted(:final role) => data.copyWith(
      roles: _put(data.roles, role.id, role),
    ),
    RoleDeleted(:final roleId) => data.copyWith(
      roles: _drop(data.roles, roleId),
      members: {
        for (final MapEntry(:key, :value) in data.members.entries)
          key: value.roleIds.contains(roleId)
              ? value.copyWith(
                  roleIds: [
                    for (final id in value.roleIds)
                      if (id != roleId) id,
                  ],
                )
              : value,
      },
    ),
    MemberUpserted(:final member) => data.copyWith(
      members: _put(data.members, member.id, member),
    ),
    MemberLeft(:final userId) => data.copyWith(
      members: _drop(data.members, userId),
    ),
    ServerInfoChanged(:final info) => data.copyWith(info: info),
    VoiceSettingsChanged(:final settings) => data.copyWith(
      voiceSettings: settings,
    ),
    ServerAddressesChanged(:final addresses) => data.copyWith(
      addresses: addresses,
    ),
    CommandsChanged(:final commands) => data.copyWith(commands: commands),
    PermissionsChanged(:final server, :final channels) => data.copyWith(
      serverPermissions: server,
      channelPermissions: channels,
    ),
    UploadSettingsEvent(:final settings) => data.copyWith(
      uploadSettings: settings,
    ),
    PrivateSettingsEvent(:final settings) => data.copyWith(
      privateMessages: settings.enabled,
      privateSettings: settings,
    ),
    PluginUsersUpdated(:final users) => data.copyWith(
      pluginUsers: {for (final u in users) u.userId: u},
    ),
    PluginChannelTypesUpdated(:final channelTypes) => data.copyWith(
      pluginChannelTypes: channelTypes,
    ),
    PluginActivitiesUpdated(:final activities) => data.copyWith(
      pluginActivities: activities,
    ),
    PluginRemoved(:final pluginId) => data.copyWith(
      pluginUsers: {
        for (final entry in data.pluginUsers.entries)
          entry.key: entry.value.pluginId == pluginId
              ? PluginUser(
                  userId: entry.value.userId,
                  pluginId: entry.value.pluginId,
                  name: entry.value.name,
                  avatarHash: entry.value.avatarHash,
                  installed: false,
                )
              : entry.value,
      },
    ),
    _ => null,
  };
  if (changed == null) return state;
  return ServerState(
    key: state.key,
    connection: state.connection,
    data: changed,
    epoch: state.epoch,
  );
}
