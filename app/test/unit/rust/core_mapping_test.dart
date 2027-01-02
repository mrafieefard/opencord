import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show Int64List;
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/model/channel.dart';
import 'package:opencord/core/model/message.dart';
import 'package:opencord/core/model/permissions.dart';
import 'package:opencord/core/model/presence.dart';
import 'package:opencord/core/model/server.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/rust/core_mapping.dart';
import 'package:opencord/src/rust/api/types.dart' as core;
import 'package:opencord/core/model/voice.dart';

import '../../support/fake_core.dart';

const _user = core.User(
  id: 7,
  publicKeyHex: 'ab12',
  fingerprint: 'ABCD-EFGH-IJKL-MNOP',
  displayName: 'Kai',
  avatarHash: null,
);

void main() {
  test('messages keep ids, times and the nonce', () {
    final message = messageFrom(
      const core.Message(
        commandState: core.CommandRunState.answered,
        reactions: [],
        pinned: false,
        isPinNotice: false,
        id: 10,
        channelId: 2,
        authorId: 7,
        content: 'hi',
        createdAtMs: 1760000000000,
        editedAtMs: 1760000005000,
        nonce: 'n1',
        attachments: [],
      ),
    );

    expect(message.id, 10);
    expect(message.channelId, 2);
    expect(
      message.createdAt,
      DateTime.fromMillisecondsSinceEpoch(1760000000000),
    );
    expect(
      message.editedAt,
      DateTime.fromMillisecondsSinceEpoch(1760000005000),
    );
    expect(message.nonce, 'n1');
  });

  test('replies, reactions and pins are kept, and own reactions told', () {
    final message = messageFrom(
      core.Message(
        commandState: core.CommandRunState.answered,
        id: 10,
        channelId: 2,
        authorId: 7,
        content: 'hi',
        createdAtMs: 1760000000000,
        attachments: const [],
        replyToId: 4,
        reactions: [
          core.Reaction(emoji: '👍', userIds: Int64List.fromList([7, 9])),
          core.Reaction(emoji: '🎉', userIds: Int64List.fromList([9])),
        ],
        pinned: true,
        isPinNotice: false,
      ),
      selfId: 7,
    );

    expect(message.replyToId, 4);
    expect(message.pinned, isTrue);
    expect(message.systemEvent, isNull);
    expect(message.reactions.map((r) => r.emoji), ['👍', '🎉']);
    expect(message.reactions.map((r) => r.userIds), [
      [7, 9],
      [9],
    ]);
    expect(message.reactions.map((r) => r.me), [true, false]);
  });

  test('a pin notice is a system event', () {
    final message = messageFrom(
      const core.Message(
        commandState: core.CommandRunState.answered,
        id: 11,
        channelId: 2,
        authorId: 7,
        content: '',
        createdAtMs: 1760000000000,
        attachments: [],
        replyToId: 10,
        reactions: [],
        pinned: false,
        isPinNotice: true,
      ),
    );

    expect(message.systemEvent, SystemEvent.messagePinned);
    expect(message.isSystem, isTrue);
  });

  test('a time no date can hold is kept to the furthest one', () {
    // A server can send anything; one bad value must not stop its events.
    final message = messageFrom(
      const core.Message(
        commandState: core.CommandRunState.answered,
        reactions: [],
        pinned: false,
        isPinNotice: false,
        id: 10,
        channelId: 2,
        authorId: 7,
        content: 'hi',
        createdAtMs: 9223372036854775807,
        attachments: [],
      ),
    );

    expect(message.createdAt.year, greaterThan(200000));
  });

  test('channels keep their kind, place and overwrites', () {
    final channel = channelFrom(
      const core.Channel(
        icon: '',
        bitrate: 0,
        userLimit: 0,
        textInVoice: false,
        id: 3,
        kind: core.ChannelKind.voice,
        name: 'Lounge',
        parentId: 1,
        position: 2,
        overwrites: [
          core.PermissionOverwrite(
            targetKind: core.OverwriteTargetKind.role,
            targetId: 1,
            allow: 0,
            deny: 1,
          ),
        ],
      ),
    );

    expect(channel.kind, ChannelKind.voice);
    expect(channel.parentId, 1);
    expect(channel.overwrites.single.deny, Permissions.viewChannel);
    expect(channel.overwrites.single.targetKind, OverwriteTargetKind.role);
  });

  test('the administrator bit survives as a negative i64', () {
    final role = roleFrom(
      const core.Role(
        id: 1,
        name: 'Admin',
        color: 0,
        position: 3,
        permissions: -9223372036854775808,
        hoist: true,
        mentionable: false,
      ),
    );

    expect(role.permissions.has(Permissions.administrator), isTrue);
  });

  test('members carry their user, nickname and roles', () {
    final member = memberFrom(
      core.Member(
        user: _user,
        nickname: 'K',
        roleIds: Int64List.fromList([4, 5]),
        joinedAtMs: 1760000000000,
      ),
    );

    expect(member.displayName, 'K');
    expect(member.user.fingerprint, 'ABCD-EFGH-IJKL-MNOP');
    expect(member.roleIds, [4, 5]);
  });

  test('a core voice state maps its pause flags', () {
    const state = core.VoiceState(
      userId: 7,
      channelId: 20,
      thisDevice: false,
      selfMute: false,
      selfDeaf: false,
      serverMute: false,
      serverDeaf: false,
      suppress: false,
      selfVideo: true,
      selfStream: true,
      selfVideoPaused: true,
      selfStreamPaused: false,
    );

    final camera = participantFrom(state);
    final screen = participantFrom(
      const core.VoiceState(
        userId: 7,
        channelId: 20,
        thisDevice: false,
        selfMute: false,
        selfDeaf: false,
        serverMute: false,
        serverDeaf: false,
        suppress: false,
        selfVideo: true,
        selfStream: true,
        selfVideoPaused: false,
        selfStreamPaused: true,
      ),
    );

    expect((camera.cameraPaused, camera.screenPaused), (true, false));
    expect((screen.cameraPaused, screen.screenPaused), (false, true));
  });

  test('presence maps both ways', () {
    expect(presenceFrom(core.PresenceStatus.dnd), Presence.doNotDisturb);
    expect(presenceFrom(core.PresenceStatus.offline), Presence.offline);
    expect(presenceTo(SelfPresence.doNotDisturb), core.PresenceStatus.dnd);
    expect(presenceTo(SelfPresence.idle), core.PresenceStatus.idle);
    expect(presenceTo(SelfPresence.online), core.PresenceStatus.online);
  });

  group('connection states', () {
    final now = DateTime(2026, 10, 7, 12);

    test('reconnecting turns the wait into a time', () {
      final status = connectionFrom(
        const core.ConnectionState.reconnecting(attempt: 2, retryInMs: 8000),
        now: now,
      );

      expect(status.phase, ConnectionPhase.reconnecting);
      expect(status.attempt, 2);
      expect(status.retryAt, now.add(const Duration(seconds: 8)));
    });

    test('a changed certificate keeps both fingerprints', () {
      final status = connectionFrom(
        const core.ConnectionState.failed(
          reason: core.FailureReason.fingerprintChanged,
          message: 'changed',
          expectedFingerprint: 'aa',
          presentedFingerprint: 'bb',
        ),
        now: now,
      );

      expect(status.failure, FailureReason.fingerprintChanged);
      expect(status.expectedFingerprint, 'aa');
      expect(status.presentedFingerprint, 'bb');
    });
  });

  test('a Ready snapshot lists presences by user', () {
    final snapshot = snapshotFrom(
      core.ReadySnapshot(
        privateMessages: true,
        privateSettings: const core.PrivateSettings(
          enabled: true,
          friendsOnly: false,
          allowedByConfig: true,
        ),
        voiceEnabled: true,
        voiceStates: const [],
        streams: const [],
        voiceSettings: coreVoiceSettings,
        soundboardSounds: const [],
        selfUser: _user,
        server: const core.ServerInfo(
          serverIdHex: 'ff',
          name: 'Home',
          description: '',
          ownerId: 7,
          openJoin: false,
          everyoneRoleId: 1,
          iconHash: null,
        ),
        channels: const [],
        roles: const [],
        members: const [],
        presences: const [
          core.Presence(userId: 7, status: core.PresenceStatus.idle),
        ],
        serverPermissions: 3,
        channelPermissions: const [
          core.ChannelPermissions(channelId: 2, permissions: 1),
        ],
        addresses: const core.ServerAddresses(domains: []),
        commands: const core.CommandList(commands: [], resultsPublic: true),
        uploadSettings: coreUploadSettings,
        pluginUsers: const [],
        pluginChannelTypes: const [],
        pluginActivities: const [],
        activitySessions: const [],
      ),
    );

    expect(snapshot.self.id, 7);
    expect(snapshot.info.name, 'Home');
    expect(snapshot.presences, {7: Presence.idle});
    expect(snapshot.channelPermissions, {2: Permissions.viewChannel});
    expect(snapshot.serverPermissions.bits, 3);
  });

  // Every field holds a different value, so a dropped or swapped field
  // fails (plan M3 Task 9).
  group('activities (plugins M3)', () {
    const coreActivity = core.PluginActivity(
      pluginId: 'paint',
      activityKey: 'board',
      name: 'Paint together',
      description: 'A shared whiteboard',
      icon: 'icons/paint.png',
      pluginName: 'Paint',
      tags: ['draw', 'creative'],
    );
    final coreSession = core.ActivitySession(
      id: 901,
      channelId: 20,
      pluginId: 'paint',
      activityKey: 'board',
      name: 'Paint together',
      icon: 'icons/paint.png',
      pluginName: 'Paint',
      starterId: 7,
      startedAtMs: 1760000000123,
      viewerIds: Int64List.fromList([3, 8]),
    );

    test('a registered activity maps field for field', () {
      expect(
        pluginActivityFrom(coreActivity),
        const PluginActivity(
          pluginId: 'paint',
          activityKey: 'board',
          name: 'Paint together',
          description: 'A shared whiteboard',
          icon: 'icons/paint.png',
          pluginName: 'Paint',
          tags: ['draw', 'creative'],
        ),
      );
    });

    test('a session maps field for field', () {
      expect(
        activitySessionFrom(coreSession),
        ActivitySession(
          id: 901,
          channelId: 20,
          pluginId: 'paint',
          activityKey: 'board',
          name: 'Paint together',
          icon: 'icons/paint.png',
          pluginName: 'Paint',
          starterId: 7,
          startedAt: DateTime.fromMillisecondsSinceEpoch(1760000000123),
          viewerIds: const [3, 8],
        ),
      );
    });

    test('end reasons map name for name', () {
      expect(
        [
          for (final reason in core.ActivityEndReason.values)
            activityEndReasonFrom(reason),
        ],
        [
          ActivityEndReason.ended,
          ActivityEndReason.plugin,
          ActivityEndReason.callEmpty,
          ActivityEndReason.pluginStopped,
          ActivityEndReason.unavailable,
        ],
      );
    });

    test('a Ready snapshot holds the activities and the sessions by id', () {
      final snapshot = snapshotFrom(
        core.ReadySnapshot(
          privateMessages: false,
          privateSettings: const core.PrivateSettings(
            enabled: false,
            friendsOnly: false,
            allowedByConfig: true,
          ),
          voiceEnabled: true,
          voiceStates: const [],
          streams: const [],
          voiceSettings: coreVoiceSettings,
          soundboardSounds: const [],
          selfUser: _user,
          server: const core.ServerInfo(
            serverIdHex: 'ff',
            name: 'Home',
            description: '',
            ownerId: 7,
            openJoin: false,
            everyoneRoleId: 1,
            iconHash: null,
          ),
          channels: const [],
          roles: const [],
          members: const [],
          presences: const [],
          serverPermissions: 3,
          channelPermissions: const [],
          addresses: const core.ServerAddresses(domains: []),
          commands: const core.CommandList(commands: [], resultsPublic: true),
          uploadSettings: coreUploadSettings,
          pluginUsers: const [],
          pluginChannelTypes: const [],
          pluginActivities: const [coreActivity],
          activitySessions: [coreSession],
        ),
      );

      expect(snapshot.pluginActivities, [pluginActivityFrom(coreActivity)]);
      expect(snapshot.activitySessions, {
        901: activitySessionFrom(coreSession),
      });
    });
  });

  group('errors', () {
    test('server errors keep their kind and wait', () {
      final error = errorFrom(
        const core.CoreError.server(
          code: core.ErrorCode.rateLimited,
          message: 'slow down',
          retryAfterMs: 1500,
        ),
      );

      expect(error.kind, RepoErrorKind.rateLimited);
      expect(error.message, 'slow down');
      expect(error.retryAfter, const Duration(milliseconds: 1500));
    });

    test('a friends-only refusal keeps its kind', () {
      expect(
        errorFrom(
          const core.CoreError.server(
            code: core.ErrorCode.friendsOnly,
            message: 'friends only',
          ),
        ).kind,
        RepoErrorKind.friendsOnly,
      );
    });

    test('plugin limit and unavailable refusals keep their kinds', () {
      expect(
        errorFrom(
          const core.CoreError.server(
            code: core.ErrorCode.pluginLimit,
            message: 'limit reached',
          ),
        ).kind,
        RepoErrorKind.pluginLimit,
      );
      expect(
        errorFrom(
          const core.CoreError.server(
            code: core.ErrorCode.pluginUnavailable,
            message: 'unavailable',
          ),
        ).kind,
        RepoErrorKind.pluginUnavailable,
      );
    });

    test('private settings map field by field', () {
      expect(
        privateSettingsFrom(
          const core.PrivateSettings(
            enabled: true,
            friendsOnly: true,
            allowedByConfig: false,
          ),
        ),
        const ServerPrivateSettings(
          enabled: true,
          friendsOnly: true,
          allowedByConfig: false,
        ),
      );
    });

    test('local errors read like the app', () {
      expect(
        errorFrom(const core.CoreError.notConnected()).kind,
        RepoErrorKind.notConnected,
      );
      expect(
        errorFrom(
          const core.CoreError.fingerprintMismatch(
            expected: 'aa',
            presented: 'bb',
          ),
        ).kind,
        RepoErrorKind.fingerprintMismatch,
      );
    });

    test('media upload errors map to dedicated kinds', () {
      expect(
        errorFrom(
          const core.CoreError.server(
            code: core.ErrorCode.fileTooLarge,
            message: 'too big',
          ),
        ).kind,
        RepoErrorKind.fileTooLarge,
      );
      expect(
        errorFrom(
          const core.CoreError.server(
            code: core.ErrorCode.fileTypeBlocked,
            message: 'blocked',
          ),
        ).kind,
        RepoErrorKind.fileTypeBlocked,
      );
      expect(
        errorFrom(
          const core.CoreError.server(
            code: core.ErrorCode.voiceMessageInvalid,
            message: 'invalid voice',
          ),
        ).kind,
        RepoErrorKind.voiceMessageInvalid,
      );
      expect(
        errorFrom(
          const core.CoreError.server(
            code: core.ErrorCode.voiceMessageTooLong,
            message: 'too long',
          ),
        ).kind,
        RepoErrorKind.voiceMessageTooLong,
      );
      expect(
        errorFrom(
          const core.CoreError.server(
            code: core.ErrorCode.storageUnavailable,
            message: 'unavailable',
          ),
        ).kind,
        RepoErrorKind.storageUnavailable,
      );
      expect(
        errorFrom(
          const core.CoreError.server(
            code: core.ErrorCode.storageFull,
            message: 'full',
          ),
        ).kind,
        RepoErrorKind.storageFull,
      );
      expect(
        errorFrom(const core.CoreError.cancelled()).kind,
        RepoErrorKind.cancelled,
      );
    });
  });

  test('adding a server either adds it or asks for trust', () {
    final needs = addServerFrom(
      const core.AddServerOutcome.needsTrust(
        address: 'a.example:7710',
        fingerprint: 'cc',
      ),
    );

    expect(needs, isA<ServerNeedsTrust>());
    expect((needs as ServerNeedsTrust).fingerprint, 'cc');
  });

  test('voice channels keep their bitrate, user limit and voice chat', () {
    final channel = channelFrom(
      const core.Channel(
        icon: '',
        id: 3,
        kind: core.ChannelKind.voice,
        name: 'Lounge',
        position: 0,
        overwrites: [],
        bitrate: 96000,
        userLimit: 5,
        textInVoice: false,
      ),
    );

    expect(
      (channel.bitrate, channel.userLimit, channel.textInVoice),
      (96000, 5, false),
    );
  });

  test('voice states group by channel with every flag', () {
    final voice = voiceFrom([
      voiceState(1, 20, selfMute: true),
      voiceState(2, 20, serverMute: true, suppress: true),
      voiceState(3, 21),
      voiceState(4, null),
    ]);

    expect(voice.keys, unorderedEquals([20, 21]));
    expect(voice[20]!.map((p) => p.userId), [1, 2]);
    expect(voice[20]![0].muted, isTrue);
    expect(voice[20]![1].serverMuted, isTrue);
    expect(voice[20]![1].suppressed, isTrue);
    expect(voice[20]![1].silenced, isTrue);
  });

  test('voice settings come in and go out whole', () {
    final settings = voiceSettingsFrom(coreVoiceSettings);
    final changed = settings.copyWith(
      screenShareMaxResolution: ScreenShareResolution.source,
      afkChannelId: () => 20,
      afkTimeout: const Duration(minutes: 15),
    );

    final sent = voiceSettingsTo(changed);

    expect(settings, const VoiceSettings());
    expect(sent.screenShareMaxResolution, core.ScreenShareResolution.source);
    expect(sent.afkChannelId, 20);
    expect(sent.afkTimeoutS, 900);
    expect(voiceSettingsTo(settings).afkChannelId, 0);
  });

  test('plugin mapping converts core types to app types', () {
    final corePlugin = core.Plugin(
      id: 'welcome-bot',
      name: 'Welcome Bot',
      version: '1.0.0',
      author: 'Author',
      description: 'Greets members',
      github: 'owner/repo',
      license: 'MIT',
      signature: core.PluginSignature.signed,
      keyFingerprint: 'abcd',
      githubCheck: core.GithubCheck.verified,
      state: core.PluginState.running,
      statusReason: '',
      permissions: const [
        core.PluginPermissionGrant(
          name: 'send_messages',
          granted: true,
          grantable: true,
        ),
      ],
      domains: const ['api.example.com'],
      configFields: const [
        core.PluginConfigField(
          key: 'channel',
          label: 'Welcome Channel',
          kind: core.PluginConfigKind.channel,
          choices: [],
          required_: true,
        ),
      ],
      config: const [
        core.PluginConfigValue(key: 'channel', value: '100', hasValue: true),
      ],
      userId: 9001,
      roleId: 50,
      installedAtMs: 1700000000000,
      updatedAtMs: 1700000001000,
      cpuPermille: 15,
      memoryBytes: BigInt.from(1048576),
      databaseBytes: BigInt.from(2048),
      filesBytes: BigInt.from(4096),
      hasScreen: true,
    );

    final plugin = pluginFrom(corePlugin);
    expect(plugin.id, 'welcome-bot');
    expect(plugin.name, 'Welcome Bot');
    expect(plugin.signature, PluginSignature.signed);
    expect(plugin.githubCheck, GithubCheck.verified);
    expect(plugin.state, PluginState.running);
    expect(plugin.permissions.length, 1);
    expect(plugin.permissions.first.name, 'send_messages');
    expect(plugin.permissions.first.granted, isTrue);
    expect(plugin.configFields.first.kind, PluginConfigKind.channel);
    expect(plugin.config.first.value, '100');
    expect(plugin.cpuPermille, 15);
    expect(plugin.memoryBytes, 1048576);
    expect(plugin.hasScreen, isTrue);
  });

  test('role plugin_id and snapshot plugin_users are mapped', () {
    const coreRole = core.Role(
      id: 50,
      name: 'Welcome Bot Role',
      color: 0,
      position: 3,
      permissions: 0,
      hoist: false,
      mentionable: false,
      pluginId: 'welcome-bot',
    );
    final role = roleFrom(coreRole);
    expect(role.id, 50);
    expect(role.pluginId, 'welcome-bot');

    const coreUser = core.PluginUser(
      userId: 9001,
      pluginId: 'welcome-bot',
      name: 'Welcome Bot',
      avatarHash: 'hash123',
      installed: true,
    );
    final user = pluginUserFrom(coreUser);
    expect(user.userId, 9001);
    expect(user.pluginId, 'welcome-bot');
    expect(user.name, 'Welcome Bot');
    expect(user.installed, isTrue);
  });
}
