import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    as frb
    show Int64List;
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/model/channel_kind.dart';
import 'package:opencord/core/model/stream.dart';
import 'package:opencord/core/model/video.dart';
import 'package:opencord/core/model/voice.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/rust/core_mapping.dart';
import 'package:opencord/core/rust/identity_store.dart';
import 'package:opencord/core/rust/read_positions.dart';
import 'package:opencord/core/rust/rust_repository.dart';
import 'package:opencord/core/settings/key_value_store.dart';
import 'package:opencord/src/rust/api/types.dart' as core;

import '../../support/fake_core.dart';

const _server = 'home.example:7710';
const _self = 1, _kai = 2;
const _general = 10;
final _now = DateTime(2026, 10, 7, 12);

core.Message _message(
  int id, {
  int author = _kai,
  String content = 'hi',
  int channel = _general,
}) => core.Message(
  commandState: core.CommandRunState.answered,
  reactions: const [],
  pinned: false,
  isPinNotice: false,
  id: id,
  channelId: channel,
  authorId: author,
  content: content,
  createdAtMs: 1760000000000 + id,
  attachments: const [],
);

core.Channel _text(int id, String name, {int position = 0}) => core.Channel(
  icon: '',
  bitrate: 0,
  userLimit: 0,
  textInVoice: false,
  id: id,
  kind: core.ChannelKind.text,
  name: name,
  position: position,
  overwrites: const [],
);

core.ReadySnapshot _ready({
  List<core.Channel> more = const [],
  List<core.VoiceState> voice = const [],
}) => core.ReadySnapshot(
  privateMessages: true,
  privateSettings: const core.PrivateSettings(
    enabled: true,
    friendsOnly: false,
    allowedByConfig: true,
  ),
  voiceEnabled: true,
  voiceStates: voice,
  streams: const [],
  voiceSettings: coreVoiceSettings,
  soundboardSounds: const [],
  selfUser: const core.User(
    id: _self,
    publicKeyHex: 'abcd',
    fingerprint: 'ABCD-EFGH-IJKL-MNOP',
    displayName: 'Alex',
    avatarHash: null,
  ),
  server: const core.ServerInfo(
    serverIdHex: 'ff',
    name: 'Home',
    description: '',
    ownerId: _self,
    openJoin: false,
    everyoneRoleId: 5,
    iconHash: null,
  ),
  channels: [_text(_general, 'general'), ...more],
  roles: const [],
  members: const [],
  presences: const [],
  serverPermissions: 0x7,
  // View and read history.
  channelPermissions: [
    for (final channel in [_general, ...more.map((c) => c.id)])
      core.ChannelPermissions(channelId: channel, permissions: 0x5),
  ],
  addresses: const core.ServerAddresses(domains: []),
  commands: const core.CommandList(commands: [], resultsPublic: true),
  uploadSettings: coreUploadSettings,
  pluginUsers: const [],
  pluginChannelTypes: const [],
  pluginActivities: const [],
  activitySessions: const [],
);

/// A keychain that can be locked, refusing to save, or out of reach.
class _Keyring extends MemoryIdentityStore {
  var locked = false;
  var unreadable = false;

  @override
  Future<SavedIdentity?> read() async {
    if (unreadable) {
      throw const RepoException(RepoErrorKind.other, 'No Secret Service.');
    }
    return super.read();
  }

  @override
  Future<void> write(SavedIdentity identity) async {
    if (locked) {
      throw const RepoException(RepoErrorKind.other, 'The keyring is locked.');
    }
    await super.write(identity);
  }
}

class _Harness {
  _Harness._(this.core, this.store, this.identities, this.repository);

  static Future<_Harness> start({
    SavedIdentity? saved,
    MemoryIdentityStore? keyring,
    bool video = false,
    bool ownScreenPicker = false,
  }) async {
    final fake = FakeCoreApi()
      ..video = video
      ..ownScreenPicker = ownScreenPicker;
    final store = MemoryKeyValueStore();
    final identities = keyring ?? MemoryIdentityStore(saved);
    final repository = await RustRepository.open(
      core: fake,
      identities: identities,
      store: store,
      clock: () => _now,
    );
    final harness = _Harness._(fake, store, identities, repository);
    repository.events.listen(harness.events.add);
    repository.start();
    return harness;
  }

  final FakeCoreApi core;
  final MemoryKeyValueStore store;
  final MemoryIdentityStore identities;
  final RustRepository repository;
  final events = <RepoEvent>[];

  Future<void> settle() => Future<void>.delayed(Duration.zero);
}

void main() {
  group('identity (Phase 1 §9.1)', () {
    test('with none saved, the app needs onboarding', () async {
      final harness = await _Harness.start();

      expect(harness.repository.identity, isNull);
      expect(harness.core.calls, isNot(contains(startsWith('identityLoad'))));
    });

    // Fails if the desktop doesn't ask for plugin channels or activities,
    // or asks only after loading the identity, which connects: the first
    // session would come without them.
    test('the desktop asks for activities before it connects', () async {
      final harness = await _Harness.start(
        saved: SavedIdentity(
          secret: Uint8List.fromList([9]),
          displayName: 'Alex',
        ),
      );

      expect(harness.core.featuresAtLoad, [
        'plugin_users',
        'plugin_channels',
        'activities',
      ]);
      expect(harness.repository.capabilities.activities, isTrue);
    });

    test('a saved identity is loaded at once', () async {
      final harness = await _Harness.start(
        saved: SavedIdentity(
          secret: Uint8List.fromList([9]),
          displayName: 'Alex',
        ),
      );

      expect(harness.core.calls, contains('identityLoad:Alex'));
      expect(harness.repository.identity?.fingerprint, 'ABCD-EFGH-IJKL-MNOP');
    });

    test('a generated identity is saved once adopted', () async {
      final harness = await _Harness.start();
      final draft = await harness.repository.generateIdentity();

      await harness.repository.adoptIdentity(
        draft.backup,
        displayName: ' Alex ',
      );
      await harness.settle();

      expect(draft.fingerprint, 'ABCD-EFGH-IJKL-MNOP');
      expect(harness.identities.saved?.displayName, 'Alex');
      expect(harness.identities.saved?.secret, [1, 2, 3]);
      expect(harness.repository.identity?.displayName, 'Alex');
      expect(harness.events.whereType<IdentityChanged>(), isNotEmpty);
    });

    test('an identity the keyring could not save is not used', () async {
      final harness = await _Harness.start(keyring: _Keyring()..locked = true);
      final draft = await harness.repository.generateIdentity();

      await expectLater(
        harness.repository.adoptIdentity(draft.backup, displayName: 'Alex'),
        throwsA(isA<RepoException>()),
      );
      await harness.settle();

      expect(harness.repository.identity, isNull);
      expect(harness.events.whereType<IdentityChanged>(), isEmpty);
      expect(harness.core.calls, isNot(contains(startsWith('identityLoad'))));
    });

    test('a new name the keyring could not save is not used', () async {
      final keyring = _Keyring();
      final harness = await _Harness.start(keyring: keyring);
      final draft = await harness.repository.generateIdentity();
      await harness.repository.adoptIdentity(draft.backup, displayName: 'Alex');
      keyring.locked = true;

      await expectLater(
        harness.repository.updateDisplayName('Sam'),
        throwsA(isA<RepoException>()),
      );

      expect(harness.repository.identity?.displayName, 'Alex');
      expect(harness.core.calls, isNot(contains('identityLoad:Sam')));
    });

    test('a keyring that cannot be read is reported until it can', () async {
      final keyring = _Keyring()
        ..saved = SavedIdentity(
          secret: Uint8List.fromList([9]),
          displayName: 'Alex',
        )
        ..unreadable = true;
      final harness = await _Harness.start(keyring: keyring);

      expect(harness.repository.identityUnavailable?.message, contains('No'));
      expect(harness.repository.identity, isNull);

      keyring.unreadable = false;
      await harness.repository.reloadIdentity();
      await harness.settle();

      expect(harness.repository.identityUnavailable, isNull);
      expect(harness.repository.identity?.displayName, 'Alex');
      expect(harness.events.whereType<IdentityChanged>(), isNotEmpty);
    });

    test('a bad backup or name is refused and nothing is saved', () async {
      final harness = await _Harness.start();

      await expectLater(
        harness.repository.adoptIdentity('nope', displayName: 'Alex'),
        throwsA(
          isA<RepoException>().having(
            (e) => e.kind,
            'kind',
            RepoErrorKind.invalidArgument,
          ),
        ),
      );
      await expectLater(
        harness.repository.adoptIdentity('backup:1', displayName: ''),
        throwsA(isA<RepoException>()),
      );
      expect(harness.identities.saved, isNull);
    });
  });

  test(
    'saved servers are listed as soon as it opens, before any connects',
    () async {
      final fake = FakeCoreApi()
        ..servers = const [
          core.Server(
            key: _server,
            name: 'Home',
            host: 'home.example',
            port: 7710,
            addresses: [],
          ),
        ];

      final repository = await RustRepository.open(
        core: fake,
        identities: MemoryIdentityStore(),
        store: MemoryKeyValueStore(),
      );

      // The tray and the server list read it before start (offline too).
      expect(repository.servers.map((s) => s.key), [_server]);
    },
  );

  test('connection states come through with the retry time', () async {
    final harness = await _Harness.start();

    harness.core.emit(
      _server,
      const core.CoreEventPayload.connectionState(
        core.ConnectionState.reconnecting(attempt: 1, retryInMs: 8000),
      ),
    );
    await harness.settle();

    final change = harness.events.whereType<ConnectionChanged>().single;
    expect(change.status.retryAt, _now.add(const Duration(seconds: 8)));
  });

  group('Ready rebuilds what the server does not keep (§6)', () {
    test('unread counts and mentions since the remembered position', () async {
      final harness = await _Harness.start();
      ReadPositions(harness.store).save(_server, _general, 100);
      harness.core.history[_general] = [
        _message(103, content: 'look <@$_self>'),
        _message(102),
        _message(101, author: _self),
        _message(100),
      ];

      harness.core.emit(_server, core.CoreEventPayload.ready(_ready()));
      await harness.settle();
      await harness.settle();

      final ready = harness.events.whereType<Ready>().single.snapshot;
      expect(ready.lastMessages[_general]?.id, 103);
      expect(ready.readStates[_general]?.lastReadId, 100);
      expect(ready.readStates[_general]?.unread, 2);
      expect(ready.readStates[_general]?.mentions, 1);
    });

    test('a channel never read before starts out read', () async {
      final harness = await _Harness.start();
      harness.core.history[_general] = [_message(102), _message(101)];

      harness.core.emit(_server, core.CoreEventPayload.ready(_ready()));
      await harness.settle();
      await harness.settle();

      final ready = harness.events.whereType<Ready>().single.snapshot;
      expect(ready.readStates[_general]?.unread, 0);
      expect(ReadPositions(harness.store).of(_server, _general), 102);
    });

    test('a channel empty when first seen counts what arrives later', () async {
      final harness = await _Harness.start();
      harness.core.emit(_server, core.CoreEventPayload.ready(_ready()));
      await harness.settle();
      await harness.settle();

      // Next session: two messages came while away.
      harness.core.history[_general] = [_message(102), _message(101)];
      harness.core.emit(_server, core.CoreEventPayload.ready(_ready()));
      await harness.settle();
      await harness.settle();

      final ready = harness.events.whereType<Ready>().last.snapshot;
      expect(ready.readStates[_general]?.unread, 2);
    });

    test('a channel made during a session counts what arrives later', () async {
      final harness = await _Harness.start();
      harness.core.emit(_server, core.CoreEventPayload.ready(_ready()));
      await harness.settle();
      await harness.settle();
      const release = 11;
      final channel = _text(release, 'release', position: 1);
      harness.core.emit(_server, core.CoreEventPayload.channelCreate(channel));
      await harness.settle();

      harness.core.history[release] = [_message(201, channel: release)];
      harness.core.emit(
        _server,
        core.CoreEventPayload.ready(_ready(more: [channel])),
      );
      await harness.settle();
      await harness.settle();

      final ready = harness.events.whereType<Ready>().last.snapshot;
      expect(ready.readStates[release]?.unread, 1);
    });

    test('a rebuild that fails still lets the server go on', () async {
      final harness = await _Harness.start();
      harness.core.fetchFailure = const FormatException('unexpected');

      harness.core.emit(_server, core.CoreEventPayload.ready(_ready()));
      harness.core.emit(
        _server,
        core.CoreEventPayload.messageCreate(_message(104)),
      );
      await harness.settle();
      await harness.settle();

      expect(harness.events.whereType<Ready>(), hasLength(1));
      expect(harness.events.whereType<MessageCreated>(), hasLength(1));
    });

    test('events meanwhile wait until Ready is out', () async {
      final harness = await _Harness.start();
      harness.core.fetchGate = Completer();

      harness.core.emit(_server, core.CoreEventPayload.ready(_ready()));
      harness.core.emit(
        _server,
        core.CoreEventPayload.messageCreate(_message(104)),
      );
      await harness.settle();
      expect(harness.events.whereType<MessageCreated>(), isEmpty);

      harness.core.fetchGate!.complete();
      await harness.settle();
      await harness.settle();

      final order = [
        for (final event in harness.events)
          if (event is Ready || event is MessageCreated) event.runtimeType,
      ];
      expect(order, [Ready, MessageCreated]);
    });
  });

  group('reactions, replies and pins', () {
    test('a reaction event carries the list and who is me', () async {
      final harness = await _Harness.start();
      harness.core.emit(_server, core.CoreEventPayload.ready(_ready()));
      await harness.settle();
      await harness.settle();

      harness.core.emit(
        _server,
        core.CoreEventPayload.messageReactions(
          channelId: _general,
          messageId: 104,
          reactions: [
            core.Reaction(
              emoji: '👍',
              userIds: frb.Int64List.fromList([_kai, _self]),
            ),
            core.Reaction(emoji: '🎉', userIds: frb.Int64List.fromList([_kai])),
          ],
        ),
      );
      await harness.settle();

      final event = harness.events.whereType<MessageReactionsChanged>().single;
      expect(
        (event.serverKey, event.channelId, event.messageId),
        (_server, _general, 104),
      );
      expect(event.reactions.map((r) => r.emoji), ['👍', '🎉']);
      expect(event.reactions.map((r) => r.userIds), [
        [_kai, _self],
        [_kai],
      ]);
      expect(event.reactions.map((r) => r.me), [true, false]);
    });

    test('a pin event becomes a pin change', () async {
      final harness = await _Harness.start();

      harness.core.emit(
        _server,
        const core.CoreEventPayload.messagePin(
          channelId: _general,
          messageId: 104,
          pinned: true,
        ),
      );
      await harness.settle();

      final event = harness.events.whereType<MessagePinChanged>().single;
      expect(
        (event.channelId, event.messageId, event.pinned),
        (_general, 104, true),
      );
    });

    test('toggling, pinning and reading pins go to the core', () async {
      final harness = await _Harness.start();
      harness.core.pins = [_message(104)];

      await harness.repository.toggleReaction(_server, _general, 104, '👍');
      await harness.repository.setPinned(_server, _general, 104, pinned: true);
      final pins = await harness.repository.fetchPins(_server, _general);

      expect(
        harness.core.calls,
        containsAllInOrder(['react:104:👍', 'pin:104:true', 'pins:$_general']),
      );
      expect(pins.map((m) => m.id), [104]);
    });

    test('a reply sends the message it answers', () async {
      final harness = await _Harness.start();

      final sent = await harness.repository.sendMessage(
        _server,
        _general,
        'yes',
        nonce: 'n1',
        replyToId: 104,
      );

      expect(sent.replyToId, 104);
    });

    test('the real repository offers all three', () async {
      final harness = await _Harness.start();

      final capabilities = harness.repository.capabilities;

      expect(
        (capabilities.reactions, capabilities.pins, capabilities.replies),
        (true, true, true),
      );
    });
  });

  test('history comes oldest first', () async {
    final harness = await _Harness.start();
    harness.core.history[_general] = [_message(3), _message(2), _message(1)];

    final messages = await harness.repository.fetchMessages(_server, _general);

    expect(messages.map((m) => m.id), [1, 2, 3]);
  });

  test(
    'a private channel is shown to its maker, then hidden from everyone',
    () async {
      final harness = await _Harness.start();
      harness.core.emit(_server, core.CoreEventPayload.ready(_ready()));
      await harness.settle();
      await harness.settle();

      await harness.repository.createChannel(
        _server,
        kind: ChannelKind.text,
        name: 'secret',
        private: true,
      );

      expect(
        harness.core.calls.where(
          (call) =>
              call.startsWith('createChannel') || call.startsWith('overwrite'),
        ),
        [
          'createChannel:secret',
          'overwrite:77:member:$_self:allow=1:deny=0',
          'overwrite:77:role:5:allow=0:deny=1',
        ],
      );
    },
  );

  test('a profile picture a server missed reaches it at its next session, '
      'and one it has is not sent again', () async {
    final harness = await _Harness.start(
      saved: SavedIdentity(
        secret: Uint8List.fromList([9]),
        displayName: 'Alex',
      ),
    );
    // Ready's self has no picture; this device has one.
    harness.core.avatarHash = 'a' * 64;
    harness.core.emit(_server, core.CoreEventPayload.ready(_ready()));
    await harness.settle();
    await harness.settle();
    expect(harness.core.calls, contains('avatar:$_server:${'a' * 64}'));

    harness.core
      ..calls.clear()
      ..avatarHash = null;
    harness.core.emit(_server, core.CoreEventPayload.ready(_ready()));
    await harness.settle();
    await harness.settle();
    expect(
      harness.core.calls.where((call) => call.startsWith('avatar:')),
      isEmpty,
    );
  });

  group('a new display name (Phase 1 §9.1)', () {
    const home = core.Server(
      key: _server,
      name: 'Home',
      host: 'home.example',
      port: 7710,
      addresses: [],
    );
    final saved = SavedIdentity(
      secret: Uint8List.fromList([9]),
      displayName: 'Alex',
    );

    test(
      'reaches a server that was not connected, at its next session',
      () async {
        final harness = await _Harness.start(saved: saved);
        harness.core
          ..servers = const [home]
          ..profileErrors[_server] = const core.CoreError.notConnected();

        await harness.repository.updateDisplayName('Sam');
        harness.core.profileErrors.clear();
        // The server still knows the old name (Alex, in Ready's self).
        harness.core.emit(_server, core.CoreEventPayload.ready(_ready()));
        await harness.settle();
        await harness.settle();

        expect(
          harness.core.calls.where((call) => call == 'profile:$_server:Sam'),
          hasLength(2),
        );
      },
    );

    test('still reaches the other servers when one refuses it', () async {
      final harness = await _Harness.start(saved: saved);
      harness.core
        ..servers = const [
          core.Server(key: 'a:1', name: 'A', host: 'a', port: 1, addresses: []),
          core.Server(key: 'b:1', name: 'B', host: 'b', port: 1, addresses: []),
        ]
        ..profileErrors['a:1'] = const core.CoreError.server(
          code: core.ErrorCode.forbidden,
          message: 'Not here.',
        );

      await expectLater(
        harness.repository.updateDisplayName('Sam'),
        throwsA(isA<RepoException>()),
      );
      expect(harness.core.calls, contains('profile:b:1:Sam'));
    });
  });

  group('a private channel', () {
    test('that cannot be made private is not left public', () async {
      final harness = await _Harness.start();
      harness.core.emit(_server, core.CoreEventPayload.ready(_ready()));
      await harness.settle();
      await harness.settle();
      harness.core.overwriteError = const core.CoreError.notConnected();

      await expectLater(
        harness.repository.createChannel(
          _server,
          kind: ChannelKind.text,
          name: 'secret',
          private: true,
        ),
        throwsA(isA<RepoException>()),
      );
      expect(harness.core.calls, contains('deleteChannel:77'));
    });

    test('left public after all says so', () async {
      final harness = await _Harness.start();
      harness.core.emit(_server, core.CoreEventPayload.ready(_ready()));
      await harness.settle();
      await harness.settle();
      harness.core
        ..overwriteError = const core.CoreError.notConnected()
        ..deleteError = const core.CoreError.notConnected();

      await expectLater(
        harness.repository.createChannel(
          _server,
          kind: ChannelKind.text,
          name: 'secret',
          private: true,
        ),
        throwsA(
          isA<RepoException>().having(
            (e) => e.message,
            'message',
            contains('could not be made private'),
          ),
        ),
      );
    });

    test('is not made before the server is known', () async {
      final harness = await _Harness.start();

      await expectLater(
        harness.repository.createChannel(
          _server,
          kind: ChannelKind.text,
          name: 'secret',
          private: true,
        ),
        throwsA(isA<RepoException>()),
      );
      expect(harness.core.calls, isNot(contains(startsWith('createChannel'))));
    });
  });

  group('activities (plugins M3)', () {
    core.ActivitySession session({List<int> viewers = const []}) =>
        core.ActivitySession(
          id: 901,
          channelId: 20,
          pluginId: 'paint',
          activityKey: 'board',
          name: 'Paint together',
          icon: 'icons/paint.png',
          pluginName: 'Paint',
          starterId: _kai,
          startedAtMs: 1760000000123,
          viewerIds: frb.Int64List.fromList(viewers),
        );

    test('each of the four core events becomes its repo event', () async {
      final harness = await _Harness.start();
      const activity = core.PluginActivity(
        pluginId: 'paint',
        activityKey: 'board',
        name: 'Paint together',
        description: 'A shared whiteboard',
        icon: '',
        pluginName: 'Paint',
        tags: [],
      );

      for (final payload in [
        const core.CoreEventPayload.pluginActivitiesUpdate([activity]),
        core.CoreEventPayload.activitySessionCreate(session()),
        core.CoreEventPayload.activitySessionUpdate(session(viewers: [_self])),
        const core.CoreEventPayload.activitySessionDelete(
          sessionId: 901,
          channelId: 20,
          reason: core.ActivityEndReason.callEmpty,
        ),
      ]) {
        harness.core.events.add(
          core.CoreEvent(serverKey: _server, payload: payload),
        );
      }
      await harness.settle();

      final updated = harness.events
          .whereType<PluginActivitiesUpdated>()
          .single;
      expect(updated.serverKey, _server);
      expect(updated.activities, [pluginActivityFrom(activity)]);
      final started = harness.events.whereType<ActivitySessionStarted>().single;
      expect(started.serverKey, _server);
      expect(started.session, activitySessionFrom(session()));
      final changed = harness.events.whereType<ActivitySessionChanged>().single;
      expect(changed.session.viewerIds, [_self]);
      final ended = harness.events.whereType<ActivitySessionEnded>().single;
      expect(
        (ended.serverKey, ended.sessionId, ended.channelId, ended.reason),
        (_server, 901, 20, ActivityEndReason.callEmpty),
      );
    });

    test('start, end and open go to the core with their own values', () async {
      final harness = await _Harness.start();
      harness.core.startedSession = session();

      final started = await harness.repository.startActivity(
        _server,
        20,
        'paint',
        'board',
      );
      await harness.repository.endActivity(_server, 902);
      await harness.repository.openActivityView(_server, started);

      expect(started, activitySessionFrom(session()));
      expect(
        harness.core.calls.where(
          (call) =>
              call.startsWith('startActivity:') ||
              call.startsWith('endActivity:') ||
              call.startsWith('viewOpenActivity:'),
        ),
        [
          'startActivity:$_server:20:paint:board',
          'endActivity:$_server:902',
          'viewOpenActivity:$_server:901:20:board',
        ],
      );
    });

    test('a refused start is a repository error', () async {
      final harness = await _Harness.start();
      harness.core.activityError = const core.CoreError.server(
        code: core.ErrorCode.forbidden,
        message: 'missing permission: START_ACTIVITIES',
      );

      await expectLater(
        harness.repository.startActivity(_server, 20, 'paint', 'board'),
        throwsA(
          isA<RepoException>().having(
            (error) => error.kind,
            'kind',
            RepoErrorKind.forbidden,
          ),
        ),
      );
    });

    test('an activity view gets what came before its id', () async {
      final harness = await _Harness.start();
      final outputs = <ViewOutput>[];
      harness.repository.viewOutputs.listen(outputs.add);
      harness.core.emitViewOutput(
        const core.ViewOutput(viewId: 'activity_view_901', json: '{"seq":1}'),
      );
      await harness.settle();
      expect(outputs, isEmpty);

      final opened = await harness.repository.openActivityView(
        _server,
        activitySessionFrom(session()),
      );
      await harness.settle();

      expect((opened as ViewOpenNoScreen).viewId, 'activity_view_901');
      expect(outputs.map((o) => o.json), ['{"seq":1}']);
    });
  });

  group('plugin web apps', () {
    const info = core.WebAppInfo(
      pluginId: 'tickets',
      name: 'Tickets',
      author: 'Opencord',
      iconHash: 'ab12',
      verified: true,
    );

    test('a channel opens its web app and gets the early batches', () async {
      final harness = await _Harness.start();
      final outputs = <ViewOutput>[];
      harness.repository.viewOutputs.listen(outputs.add);
      harness.core.emitViewOutput(
        const core.ViewOutput(viewId: 'v1', json: '{"t":"state"}'),
      );
      await harness.settle();
      harness.core.viewOpened = const core.ViewOpen.web(
        viewId: 'v1',
        storageId: 'tickets--0a1b',
        origin: 'opencord-plugin://tickets--0a1b',
        entryUrl: 'opencord-plugin://tickets--0a1b/index.html',
        showErrors: true,
        dev: true,
      );

      final opened = await harness.repository.openView(_server, 20);
      await harness.settle();

      final web = opened as ViewOpenWeb;
      expect(
        (web.viewId, web.storageId, web.origin, web.entryUrl),
        (
          'v1',
          'tickets--0a1b',
          'opencord-plugin://tickets--0a1b',
          'opencord-plugin://tickets--0a1b/index.html',
        ),
      );
      expect((web.showErrors, web.dev), (true, true));
      expect(outputs.map((o) => o.json), ['{"t":"state"}']);
    });

    test('the other answers to opening keep their values', () async {
      final harness = await _Harness.start();

      harness.core.viewOpened = const core.ViewOpen.needsAgreement(info: info);
      final needs =
          await harness.repository.openView(_server, 20)
              as ViewOpenNeedsAgreement;
      expect(
        (needs.info.pluginId, needs.info.name, needs.info.author),
        ('tickets', 'Tickets', 'Opencord'),
      );
      expect((needs.info.iconHash, needs.info.verified), ('ab12', true));

      harness.core.viewOpened = const core.ViewOpen.tooOld(viewId: 'old');
      expect(
        (await harness.repository.openView(_server, 20) as ViewOpenTooOld)
            .viewId,
        'old',
      );
      harness.core.viewOpened = const core.ViewOpen.needsUpdate(viewId: 'up');
      expect(
        (await harness.repository.openView(_server, 20) as ViewOpenNeedsUpdate)
            .viewId,
        'up',
      );
    });

    test('agreements and settings go to the core and back', () async {
      final harness = await _Harness.start();
      harness.core.agreement = const core.AgreementState.needsAgreement(
        info: info,
      );
      final needed =
          await harness.repository.websiteAgreement(_server, 'tickets')
              as AgreementNeeded;
      expect(needed.info.name, 'Tickets');
      harness.core.agreement = const core.AgreementState.covered();
      expect(
        await harness.repository.websiteAgreement(_server, 'tickets'),
        isA<AgreementCovered>(),
      );

      await harness.repository.agreeToWebsites(_server, 'tickets');
      await harness.repository.forgetWebsites(_server, 'tickets');
      await harness.repository.setDialogsAllowed(_server, 'tickets', false);
      harness.core.settings = const [
        core.PluginSetting(
          serverKey: _server,
          serverName: 'Home',
          pluginId: 'tickets',
          pluginName: 'Tickets',
          agreed: true,
          dialogsAllowed: false,
        ),
      ];
      final setting = (await harness.repository.pluginSettings()).single;
      expect(
        (setting.server, setting.serverName, setting.pluginName),
        (_server, 'Home', 'Tickets'),
      );
      expect(
        (setting.pluginId, setting.agreed, setting.dialogsAllowed),
        ('tickets', true, false),
      );
      harness.core.storages = const [
        core.WebStorage(
          storageId: 's1',
          serverKey: _server,
          serverName: 'Home',
          pluginId: 'tickets',
          pluginName: 'Tickets',
        ),
      ];
      final storage = (await harness.repository.webStorages()).single;
      expect(
        (storage.storageId, storage.server, storage.pluginName),
        ('s1', _server, 'Tickets'),
      );
      await harness.repository.forgetWebStorage('s1');

      expect(
        harness.core.calls.where((c) => c.startsWith('webApp')),
        containsAllInOrder([
          'webAppAgree:$_server:tickets',
          'webAppForget:$_server:tickets',
          'webAppSetDialogsAllowed:$_server:tickets:false',
          'webAppForgetStorage:s1',
        ]),
      );
    });

    test("a page's files, pick and upload keep their values", () async {
      final harness = await _Harness.start();
      harness.core.fetched = core.WebAppResponse(
        status: 206,
        headers: const [
          ('Content-Type', 'image/png'),
          ('Content-Range', 'bytes 0-1/9'),
        ],
        body: core.WebAppBody.bytes(Uint8List.fromList([1, 2])),
      );
      final bytes = await harness.repository.fetchForView('v1', 'u');
      expect(bytes.status, 206);
      expect(bytes.headers, {
        'Content-Type': 'image/png',
        'Content-Range': 'bytes 0-1/9',
      });
      expect(bytes.body, [1, 2]);
      expect(bytes.filePath, isNull);

      harness.core.fetched = const core.WebAppResponse(
        status: 200,
        headers: [],
        body: core.WebAppBody.file('/cache/app.js'),
      );
      final file = await harness.repository.fetchForView('v1', 'u');
      expect((file.filePath, file.body), ('/cache/app.js', null));

      expect(
        await harness.repository.webAppInitScript('v1', '{}'),
        'script for v1 {}',
      );
      final picked = await harness.repository.webAppPick('v1', '/a/cat.png');
      expect(
        (picked.token, picked.name, picked.type, picked.size),
        ('t0', 'cat.png', 'image/png', 12),
      );
      final uploaded = await harness.repository.viewUpload('v1', '/a/cat.png');
      expect((uploaded.name, uploaded.size), ('cat.png', 0));
    });

    test('an unknown view is a repository error', () async {
      final harness = await _Harness.start();
      harness.core.unknownView = true;
      for (final call in <Future<Object?> Function()>[
        () => harness.repository.webAppInitScript('gone', '{}'),
        () => harness.repository.fetchForView('gone', 'u'),
      ]) {
        await expectLater(call(), throwsA(isA<RepoException>()));
      }
    });
  });

  test('presence goes to every server', () async {
    final harness = await _Harness.start();
    harness.core.servers = const [
      core.Server(key: 'a:1', name: 'A', host: 'a', port: 1, addresses: []),
      core.Server(key: 'b:1', name: 'B', host: 'b', port: 1, addresses: []),
    ];

    await harness.repository.updatePresence(SelfPresence.idle);

    expect(
      harness.core.calls,
      containsAll(['presence:a:1:idle', 'presence:b:1:idle']),
    );
  });

  test('core errors arrive as repository errors', () async {
    final harness = await _Harness.start();
    harness.core.sendError = const core.CoreError.server(
      code: core.ErrorCode.rateLimited,
      message: 'Slow down.',
      retryAfterMs: 2000,
    );

    await expectLater(
      harness.repository.sendMessage(_server, _general, 'hi', nonce: 'n'),
      throwsA(
        isA<RepoException>()
            .having((e) => e.kind, 'kind', RepoErrorKind.rateLimited)
            .having(
              (e) => e.retryAfter,
              'retryAfter',
              const Duration(seconds: 2),
            ),
      ),
    );
  });

  test('Retry now asks the core', () async {
    final harness = await _Harness.start();

    await harness.repository.retryNow(_server);

    expect(harness.core.calls, contains('retry:$_server'));
  });

  test('adding a server lists it and says the list changed', () async {
    final harness = await _Harness.start();
    harness.core.addOutcome = const core.AddServerOutcome.added(
      core.Server(
        key: _server,
        name: 'Home',
        host: 'home.example',
        port: 7710,
        addresses: [],
      ),
    );

    final result = await harness.repository.addServer(
      'opencord://$_server/invite/x',
    );
    await harness.settle();

    expect(result, isA<ServerAdded>());
    expect(harness.repository.servers.map((s) => s.key), [_server]);
    expect(harness.events.whereType<ServersChanged>(), isNotEmpty);
  });

  test('reading a channel is remembered on this device', () async {
    final harness = await _Harness.start();

    harness.repository.markRead(_server, _general, 120);

    expect(ReadPositions(harness.store).of(_server, _general), 120);
  });

  group('voice (Phase 2 V0)', () {
    const lounge = 20, studio = 21;

    Future<_Harness> ready({List<core.VoiceState> voice = const []}) async {
      final harness = await _Harness.start();
      harness.core.emit(
        _server,
        core.CoreEventPayload.ready(_ready(voice: voice)),
      );
      await harness.settle();
      await harness.settle();
      return harness;
    }

    void update(_Harness harness, core.VoiceState state) => harness.core.emit(
      _server,
      core.CoreEventPayload.voiceStateUpdate(state),
    );

    test('Ready lists who is in each voice channel', () async {
      final harness = await ready(
        voice: [voiceState(_kai, lounge, thisDevice: false, selfMute: true)],
      );

      final snapshot = harness.events.whereType<Ready>().single.snapshot;
      expect(snapshot.voiceEnabled, isTrue);
      expect(snapshot.voice[lounge]?.single.userId, _kai);
      expect(snapshot.voice[lounge]?.single.muted, isTrue);
      expect(snapshot.voiceSettings.maxVoiceBitrate, 96000);
    });

    test('a move announces both channels', () async {
      final harness = await ready(
        voice: [voiceState(_kai, lounge, thisDevice: false)],
      );

      update(
        harness,
        voiceState(_kai, studio, thisDevice: false, serverMute: true),
      );
      await harness.settle();

      final changes = {
        for (final change in harness.events.whereType<VoiceChanged>())
          change.channelId: change.participants,
      };
      expect(changes[lounge], isEmpty);
      expect(changes[studio]?.single.serverMuted, isTrue);
      expect(harness.events.whereType<OwnVoiceChanged>(), isEmpty);
    });

    test('a moderator moving or disconnecting this device is told', () async {
      final harness = await ready();
      await harness.repository.joinVoice(_server, lounge);

      update(harness, voiceState(_self, lounge));
      update(harness, voiceState(_self, studio));
      update(harness, voiceState(_self, null));
      await harness.settle();

      expect(
        harness.events.whereType<OwnVoiceChanged>().map((e) => e.channelId),
        [studio, null],
      );
      expect(
        harness.events.whereType<OwnVoiceChanged>().map((e) => e.elsewhere),
        [false, false],
      );
    });

    test('another device taking the call over ends it here', () async {
      final harness = await ready();
      await harness.repository.joinVoice(_server, lounge);

      update(harness, voiceState(_self, lounge, thisDevice: false));
      await harness.settle();

      final ended = harness.events.whereType<OwnVoiceChanged>().single;
      expect(ended.channelId, isNull);
      expect(ended.elsewhere, isTrue);
    });

    test('a refused rejoin is told, with the reason', () async {
      final harness = await ready();
      await harness.repository.joinVoice(_server, lounge);

      harness.core.emit(
        _server,
        const core.CoreEventPayload.voiceRejoinFailed(
          channelId: lounge,
          message: 'missing permission: connect',
        ),
      );
      await harness.settle();

      final refused = harness.events.whereType<VoiceRejoinFailed>().single;
      expect(refused.serverKey, _server);
      expect(refused.channelId, lounge);
      expect(refused.message, 'missing permission: connect');
    });

    test('joining, leaving, mute and deafen go to the core', () async {
      final harness = await ready();
      harness.core.calls.clear();

      await harness.repository.joinVoice(_server, lounge);
      await harness.repository.setVoiceSelf(muted: true, deafened: false);
      await harness.repository.leaveVoice();

      expect(harness.core.calls, [
        'voiceJoin:$_server:$lounge',
        'selfMute:true',
        'selfDeaf:false',
        'voiceLeave',
      ]);
      expect(harness.repository.capabilities.voice, isTrue);
      expect(harness.repository.capabilities.camera, isFalse);
      expect(harness.repository.capabilities.screenShare, isFalse);
    });

    // Voice tabs: several calls, one per server (Task 15).
    const other = 'work.example:7710';

    test('single calls and the focus go to the core', () async {
      final harness = await ready();
      harness.core.calls.clear();

      await harness.repository.joinCall(
        _server,
        lounge,
        muted: true,
        deafened: false,
      );
      await harness.repository.joinCall(
        other,
        studio,
        muted: false,
        deafened: true,
      );
      harness.repository.setVoiceFocus(
        const VoiceFocus(
          calls: [
            VoiceFocusCall(
              serverKey: _server,
              selfMute: true,
              selfDeaf: true,
              audible: false,
            ),
            VoiceFocusCall(
              serverKey: other,
              selfMute: false,
              selfDeaf: false,
              audible: true,
            ),
          ],
          micServer: other,
        ),
      );
      await harness.repository.leaveCall(_server);

      expect(harness.core.calls, [
        'voiceJoinCall:$_server:$lounge:true:false',
        'voiceJoinCall:$other:$studio:false:true',
        'voiceSetFocus:$other',
        'voiceLeaveCall:$_server',
      ]);
      final sent = harness.core.focuses.single;
      expect(
        [
          for (final call in sent.calls)
            (call.serverKey, call.selfMute, call.selfDeaf, call.audible),
        ],
        [(_server, true, true, false), (other, false, false, true)],
      );
    });

    test('a call ending on one server keeps the other one', () async {
      final harness = await ready();
      harness.core.emit(other, core.CoreEventPayload.ready(_ready()));
      await harness.settle();
      await harness.repository.joinCall(
        _server,
        lounge,
        muted: false,
        deafened: false,
      );
      await harness.repository.joinCall(
        other,
        studio,
        muted: false,
        deafened: false,
      );

      // A moderator disconnects this device on the first server.
      update(harness, voiceState(_self, null));
      harness.core.emit(
        other,
        core.CoreEventPayload.voiceStateUpdate(voiceState(_self, lounge)),
      );
      await harness.settle();

      expect(
        [
          for (final own in harness.events.whereType<OwnVoiceChanged>())
            (own.serverKey, own.channelId),
        ],
        [(_server, null), (other, lounge)],
      );
    });

    test('TalkKeyNeedsRelease maps with its server key and channel', () async {
      final harness = await ready();

      harness.core.emit(
        other,
        const core.CoreEventPayload.talkKeyNeedsRelease(channelId: studio),
      );
      await harness.settle();

      final release = harness.events.whereType<TalkKeyNeedsRelease>().single;
      expect((release.serverKey, release.channelId), (other, studio));
    });

    test('own camera and screen events keep their server key', () async {
      final harness = await ready();
      for (final (server, channel) in [(_server, lounge), (other, studio)]) {
        await harness.repository.joinCall(
          server,
          channel,
          muted: false,
          deafened: false,
        );
      }
      // The camera and the screen share start in the microphone's call,
      // the first one, though the second was joined last.
      harness.repository.setVoiceFocus(const VoiceFocus(micServer: _server));
      await harness.repository.setVoiceSelf(camera: true);
      await harness.repository.startScreenShare(
        const ScreenShareQuality(ScreenShareResolution.p720, 30),
      );

      harness.core.media
        ..add(
          const core.MediaEvent.cameraStopped(
            serverKey: _server,
            message: 'the camera stopped',
          ),
        )
        ..add(
          const core.MediaEvent.screenShareStopped(
            serverKey: _server,
            message: 'The shared window was closed',
          ),
        );
      await harness.settle();

      expect(
        {
          for (final event in harness.events)
            if (event is OwnCameraChanged ||
                event is CameraStopped ||
                event is OwnScreenShareChanged)
              event.serverKey,
        },
        {_server},
      );
      expect(harness.events.whereType<OwnCameraChanged>().last.feed, isNull);
      expect(
        harness.events.whereType<OwnScreenShareChanged>().last.share,
        isNull,
      );
    });

    // Each call keeps its own camera and screen share: the core pauses
    // them in every call but the microphone's.
    const quality = ScreenShareQuality(ScreenShareResolution.p720, 30);

    /// In a call on both servers, with the microphone in the first.
    Future<_Harness> inTwoCalls() async {
      final harness = await ready();
      for (final (server, channel) in [(_server, lounge), (other, studio)]) {
        await harness.repository.joinCall(
          server,
          channel,
          muted: false,
          deafened: false,
        );
      }
      harness.repository.setVoiceFocus(const VoiceFocus(micServer: _server));
      return harness;
    }

    /// What the app heard of its own camera: (server, on).
    List<(String, bool)> ownCamera(_Harness harness) => [
      for (final event in harness.events.whereType<OwnCameraChanged>())
        (event.serverKey, event.feed != null),
    ];

    /// What the app heard of its own screen share: (server, live).
    List<(String, bool)> ownShare(_Harness harness) => [
      for (final event in harness.events.whereType<OwnScreenShareChanged>())
        (event.serverKey, event.share != null),
    ];

    test('each call keeps its own camera', () async {
      final harness = await inTwoCalls();
      await harness.repository.setVoiceSelf(camera: true);
      harness.repository.setVoiceFocus(const VoiceFocus(micServer: other));

      await harness.repository.setVoiceSelf(camera: true);
      await harness.settle();

      expect(ownCamera(harness), [(_server, true), (other, true)]);

      // Back in the first call, it is on already; off turns off only it.
      harness.repository.setVoiceFocus(const VoiceFocus(micServer: _server));
      harness.core.calls.clear();
      await harness.repository.setVoiceSelf(camera: true);
      expect(harness.core.calls.where((c) => c.startsWith('camera')), isEmpty);
      await harness.repository.setVoiceSelf(camera: false);
      await harness.settle();
      expect(harness.core.calls, contains('cameraStop'));
      expect(ownCamera(harness).last, (_server, false));

      // The other call's is still on.
      harness.repository.setVoiceFocus(const VoiceFocus(micServer: other));
      harness.core.calls.clear();
      await harness.repository.setVoiceSelf(camera: false);
      await harness.settle();
      expect(harness.core.calls, contains('cameraStop'));
      expect(ownCamera(harness).last, (other, false));
    });

    test("a camera that stops turns off only its call's", () async {
      final harness = await inTwoCalls();
      await harness.repository.setVoiceSelf(camera: true);
      harness.repository.setVoiceFocus(const VoiceFocus(micServer: other));
      await harness.repository.setVoiceSelf(camera: true);

      harness.core.media.add(
        const core.MediaEvent.cameraStopped(
          serverKey: _server,
          message: 'the camera stopped',
        ),
      );
      await harness.settle();

      expect(ownCamera(harness), [
        (_server, true),
        (other, true),
        (_server, false),
      ]);
    });

    test(
      'a camera that cannot start in another call stays in the first',
      () async {
        final harness = await inTwoCalls();
        await harness.repository.setVoiceSelf(camera: true);
        harness.repository.setVoiceFocus(const VoiceFocus(micServer: other));
        harness.core.cameraError = const core.CoreError.camera(
          problem: core.CameraProblem.failed,
          message: 'the camera is busy',
        );

        await expectLater(
          harness.repository.setVoiceSelf(camera: true),
          throwsA(isA<RepoException>()),
        );
        await harness.settle();

        expect(harness.core.calls, isNot(contains('cameraStop')));
        expect(ownCamera(harness), [(_server, true)]);
        // It is still on there, so off turns it off.
        harness.repository.setVoiceFocus(const VoiceFocus(micServer: _server));
        harness.core.calls.clear();
        await harness.repository.setVoiceSelf(camera: false);
        await harness.settle();
        expect(harness.core.calls, ['cameraStop']);
        expect(ownCamera(harness).last, (_server, false));
      },
    );

    // The owner's rule: a camera picked while it is paused in another call
    // is only saved; it resumes on it (the core's tests show that).
    test('a camera picked while it is paused in another call is only '
        'saved', () async {
      final harness = await inTwoCalls();
      await harness.repository.setVoiceSelf(camera: true);
      harness.repository.setVoiceFocus(const VoiceFocus(micServer: other));
      harness.core.calls.clear();

      await harness.repository.chooseCamera('pipewire:usb-camera');
      await harness.settle();

      expect(harness.core.calls, ['cameraChoose:pipewire:usb-camera']);
      expect(ownCamera(harness), [(_server, true)]);
      // Turned on later in this call, it starts on the camera picked.
      await harness.repository.setVoiceSelf(camera: true);
      expect(harness.core.calls.last, 'cameraStart:pipewire:usb-camera');
    });

    test("the camera's background reaches the core", () async {
      final harness = await ready();
      final kept = await harness.repository.keepCameraBackground('/a.png');
      for (final (background, picture) in [
        (CameraBackground.none, kept),
        (CameraBackground.blur, kept),
        (CameraBackground.picture, kept),
        // Without its picture the room is still hidden.
        (CameraBackground.picture, null),
      ]) {
        await harness.repository.setCameraBackground(
          background,
          picture: picture,
        );
      }

      expect(harness.core.cameraBackgrounds, const [
        core.CameraBackground.none(),
        core.CameraBackground.blur(),
        core.CameraBackground.picture(path: '/a.png.kept'),
        core.CameraBackground.blur(),
      ]);
    });

    test('a camera picked while it is live starts again on it', () async {
      final harness = await inTwoCalls();
      await harness.repository.setVoiceSelf(camera: true);
      harness.core.calls.clear();

      await harness.repository.chooseCamera('pipewire:usb-camera');
      await harness.settle();

      expect(harness.core.calls, [
        'cameraChoose:pipewire:usb-camera',
        'cameraStart:pipewire:usb-camera',
      ]);
      expect(ownCamera(harness), [(_server, true), (_server, true)]);
    });

    test('a camera chosen in its own call that cannot start is off', () async {
      final harness = await inTwoCalls();
      await harness.repository.setVoiceSelf(camera: true);
      harness.core.cameraError = const core.CoreError.camera(
        problem: core.CameraProblem.failed,
        message: 'the camera is busy',
      );

      await expectLater(
        harness.repository.chooseCamera('pipewire:usb-camera'),
        throwsA(isA<RepoException>()),
      );
      await harness.settle();

      // The old one closed before the new one could open.
      expect(harness.core.calls.last, 'cameraStop');
      expect(ownCamera(harness), [(_server, true), (_server, false)]);
    });

    test('each call keeps its own screen share', () async {
      final harness = await inTwoCalls();
      await harness.repository.startScreenShare(quality);
      harness.repository.setVoiceFocus(const VoiceFocus(micServer: other));

      await harness.repository.startScreenShare(quality);
      await harness.settle();

      expect(ownShare(harness), [(_server, true), (other, true)]);

      harness.repository.setVoiceFocus(const VoiceFocus(micServer: _server));
      await harness.repository.stopScreenShare();
      await harness.settle();

      expect(ownShare(harness).last, (_server, false));

      harness.repository.setVoiceFocus(const VoiceFocus(micServer: other));
      await harness.repository.updateScreenShare(quality, audio: false);
      await harness.settle();

      final kept = harness.events.whereType<OwnScreenShareChanged>().last;
      expect((kept.serverKey, kept.share?.audio), (other, false));
    });

    test('a screen share that cannot start in another call stays in the '
        'first', () async {
      final harness = await inTwoCalls();
      await harness.repository.startScreenShare(quality);
      harness.repository.setVoiceFocus(const VoiceFocus(micServer: other));
      harness.core.screenError = const core.CoreError.screen(
        problem: core.ScreenProblem.cancelled,
        message: 'the picker was closed',
      );

      await expectLater(
        harness.repository.startScreenShare(quality),
        throwsA(isA<RepoException>()),
      );
      await harness.settle();

      expect(ownShare(harness), [(_server, true)]);
    });

    for (final (how, ended) in [
      ('the server ends', voiceState(_self, null)),
      (
        'another device takes over',
        voiceState(_self, lounge, thisDevice: false),
      ),
    ]) {
      test('a call $how takes its camera and screen share with it', () async {
        final harness = await inTwoCalls();
        await harness.repository.setVoiceSelf(camera: true);
        await harness.repository.startScreenShare(quality);

        update(harness, ended);
        await harness.settle();

        expect(ownCamera(harness), [(_server, true), (_server, false)]);
        expect(ownShare(harness), [(_server, true), (_server, false)]);
      });
    }

    test('a full channel is its own kind of refusal', () async {
      final harness = await ready();
      harness.core.joinError = const core.CoreError.server(
        code: core.ErrorCode.voiceChannelFull,
        message: 'that voice channel is full',
      );

      await expectLater(
        harness.repository.joinVoice(_server, lounge),
        throwsA(
          isA<RepoException>().having(
            (e) => e.kind,
            'kind',
            RepoErrorKind.voiceChannelFull,
          ),
        ),
      );
    });

    test('voice settings arrive, and saving sends every one', () async {
      final harness = await ready();

      harness.core.emit(
        _server,
        const core.CoreEventPayload.voiceSettingsUpdate(coreVoiceSettings),
      );
      await harness.settle();
      await harness.repository.updateVoiceSettings(
        _server,
        harness.events.whereType<VoiceSettingsChanged>().single.settings,
      );

      final sent = harness.core.voiceChanges!;
      expect(sent.afkChannelId, 0, reason: 'no AFK channel goes as 0');
      expect(sent.maxVoiceBitrate, 96000);
      expect(sent.afkTimeoutS, 300);
      expect(sent.screenShareMaxResolution, core.ScreenShareResolution.p720);
    });
  });

  group('voice media (Phase 2 V2)', () {
    const lounge = 20;

    test('connection states reach the app', () async {
      final harness = await _Harness.start();

      harness.core.media.add(
        const core.MediaEvent.connectionState(
          serverKey: _server,
          channelId: lounge,
          state: core.VoiceConnectionState.rtcConnecting(),
        ),
      );
      harness.core.media.add(
        const core.MediaEvent.connectionState(
          serverKey: _server,
          channelId: lounge,
          state: core.VoiceConnectionState.disconnected(reason: 'refused'),
        ),
      );
      await harness.settle();

      final changes = harness.events.whereType<VoiceConnectionChanged>();
      expect(changes.map((c) => (c.serverKey, c.channelId, c.status)), [
        (
          _server,
          lounge,
          const VoiceConnectionStatus(VoiceConnectionPhase.rtcConnecting),
        ),
        (
          _server,
          lounge,
          const VoiceConnectionStatus(
            VoiceConnectionPhase.disconnected,
            reason: 'refused',
          ),
        ),
      ]);
    });

    test(
      'devices, and devices standing in for missing ones, reach the app',
      () async {
        final harness = await _Harness.start();
        const mic = core.AudioDevice(id: 'pipewire:mic', name: 'Mic');

        harness.core.media.add(
          const core.MediaEvent.devicesChanged(
            core.AudioDevices(
              inputs: [mic],
              outputs: [],
              defaultInput: 'pipewire:mic',
            ),
          ),
        );
        harness.core.media.add(
          const core.MediaEvent.deviceFellBack(output: false, device: 'Mic'),
        );
        await harness.settle();

        final devices = harness.events.whereType<AudioDevicesChanged>().single;
        expect(devices.devices.inputs, [
          const AudioDevice(id: 'pipewire:mic', name: 'Mic'),
        ]);
        expect(devices.devices.defaultInput, 'pipewire:mic');
        final fellBack = harness.events.whereType<AudioDeviceFellBack>().single;
        expect((fellBack.output, fellBack.device), (false, 'Mic'));
      },
    );

    test('audio choices go to the core as fractions of full volume', () async {
      final harness = await _Harness.start();

      harness.repository.applyAudio(
        const AudioConfig(
          inputDevice: 'pipewire:mic',
          pushToTalk: true,
          inputVolume: 150,
          outputVolume: 50,
        ),
      );
      harness.repository.setPushToTalk(true);
      harness.repository.setUserVolume(_server, _kai, 200);
      harness.repository.setUserLocalMute(_server, _kai, true);

      final sent = harness.core.audioSettings!;
      expect(sent.inputDevice, 'pipewire:mic');
      expect(sent.outputDevice, isNull);
      expect(sent.pushToTalk, isTrue);
      expect(sent.inputVolume, 1.5);
      expect(sent.outputVolume, 0.5);
      expect(sent.pushToTalkReleaseMs, 200);
      expect(sent.automaticSensitivity, isTrue);
      expect(sent.sensitivityDbfs, -45);
      expect(sent.echoCancellation, isTrue);
      expect(sent.noiseSuppression, core.NoiseSuppressionMode.standard);
      expect(sent.automaticGain, isTrue);
      expect(
        harness.core.calls,
        containsAllInOrder([
          'pushToTalk:true',
          'userVolume:$_server:$_kai:2.0',
          'localMute:$_server:$_kai:true',
        ]),
      );
    });

    test('the device list comes from the core', () async {
      final harness = await _Harness.start();
      harness.core.devices = const core.AudioDevices(
        inputs: [core.AudioDevice(id: 'alsa:hw:0', name: 'Built-in')],
        outputs: [core.AudioDevice(id: 'alsa:hw:1', name: 'Speakers')],
        defaultOutput: 'alsa:hw:1',
      );

      final devices = await harness.repository.audioDevices();

      expect(devices.inputs.single.name, 'Built-in');
      expect(devices.outputs.single.id, 'alsa:hw:1');
      expect(devices.defaultOutput, 'alsa:hw:1');
      expect(devices.defaultInput, isNull);
    });
  });

  group('video (Phase 2 V5)', () {
    const lounge = 20;

    test(
      "others' cameras reach the app with their textures and shapes",
      () async {
        final harness = await _Harness.start();

        harness.core.media.add(
          const core.MediaEvent.videoTrackAdded(
            serverKey: _server,
            channelId: lounge,
            userId: _kai,
            trackId: 'camera-kai',
            kind: core.VideoTrackKind.camera,
            textureId: 42,
            width: 1280,
            height: 720,
          ),
        );
        harness.core.media.add(
          const core.MediaEvent.videoTrackRemoved(
            serverKey: _server,
            channelId: lounge,
            userId: _kai,
            trackId: 'camera-kai',
          ),
        );
        await harness.settle();

        final added = harness.events.whereType<VideoTrackAdded>().single;
        expect(
          (added.serverKey, added.channelId, added.userId),
          (_server, lounge, _kai),
        );
        expect(
          added.feed,
          const VideoFeed(
            trackId: 'camera-kai',
            textureId: 42,
            width: 1280,
            height: 720,
          ),
        );
        final removed = harness.events.whereType<VideoTrackRemoved>().single;
        expect((removed.userId, removed.trackId), (_kai, 'camera-kai'));
      },
    );

    test('turning the camera on gives the app its mirrored preview', () async {
      final harness = await _Harness.start();
      harness.core.camera = const core.CameraStarted(
        trackId: 'camera-me',
        textureId: 7,
        width: 1280,
        height: 720,
      );

      await harness.repository.setVoiceSelf(camera: true);
      await harness.repository.setVoiceSelf(camera: true);
      await harness.repository.setVoiceSelf(camera: false);
      await harness.settle();

      expect(harness.core.calls.where((call) => call.startsWith('camera')), [
        'cameraStart:null',
        'cameraStop',
      ]);
      final own = harness.events.whereType<OwnCameraChanged>().toList();
      expect(own.map((event) => event.feed), [
        const VideoFeed(
          trackId: 'camera-me',
          textureId: 7,
          width: 1280,
          height: 720,
          mirrored: true,
        ),
        null,
      ]);
    });

    test('a camera that cannot start says why', () async {
      final harness = await _Harness.start();
      harness.core.cameraError = const core.CoreError.camera(
        problem: core.CameraProblem.denied,
        message: 'camera access was denied',
      );

      await expectLater(
        harness.repository.setVoiceSelf(camera: true),
        throwsA(
          isA<RepoException>().having(
            (error) => error.kind,
            'kind',
            RepoErrorKind.cameraDenied,
          ),
        ),
      );
      harness.core.cameraError = null;
      await harness.repository.setVoiceSelf(camera: true);
      expect(harness.core.calls.where((call) => call.startsWith('camera')), [
        'cameraStart:null',
        'cameraStart:null',
      ]);
    });

    test('the camera chosen is the one turned on', () async {
      final harness = await _Harness.start();

      harness.repository.chooseCamera('pipewire:usb-camera');
      await harness.repository.setVoiceSelf(camera: true);
      await harness.repository.setVoiceSelf(camera: false);
      harness.repository.chooseCamera(null);
      await harness.repository.setVoiceSelf(camera: true);

      expect(
        harness.core.calls.where((call) => call.startsWith('cameraStart')),
        ['cameraStart:pipewire:usb-camera', 'cameraStart:null'],
      );
    });

    test('a camera that stops by itself is reported', () async {
      final harness = await _Harness.start();
      await harness.repository.joinVoice(_server, 20);
      await harness.repository.setVoiceSelf(camera: true);

      harness.core.media.add(
        const core.MediaEvent.cameraStopped(
          serverKey: _server,
          message: 'the camera stopped',
        ),
      );
      await harness.settle();

      expect(
        harness.events.whereType<CameraStopped>().single.message,
        'the camera stopped',
      );
      expect(harness.events.whereType<OwnCameraChanged>().last.feed, isNull);
      // On again starts it again.
      await harness.repository.setVoiceSelf(camera: true);
      expect(
        harness.core.calls.where((call) => call == 'cameraStart:null'),
        hasLength(2),
      );
    });

    test("others' screens come as screen tracks", () async {
      final harness = await _Harness.start();

      harness.core.media.add(
        const core.MediaEvent.videoTrackAdded(
          serverKey: _server,
          channelId: lounge,
          userId: _kai,
          trackId: 'screen-kai',
          kind: core.VideoTrackKind.screen,
          textureId: 43,
          width: 1920,
          height: 1080,
        ),
      );
      await harness.settle();

      final added = harness.events.whereType<VideoTrackAdded>().single;
      expect(added.screen, isTrue);
      expect(added.feed.trackId, 'screen-kai');
    });

    test('going live gives the app its share and preview', () async {
      final harness = await _Harness.start();

      await harness.repository.startScreenShare(
        const ScreenShareQuality(ScreenShareResolution.p1080, 60),
        audio: false,
      );
      await harness.repository.updateScreenShare(
        const ScreenShareQuality(ScreenShareResolution.p720, 30),
        audio: false,
      );
      await harness.repository.stopScreenShare();
      await harness.settle();

      expect(harness.core.calls.where((call) => call.startsWith('screen')), [
        'screenShareStart:p1080:60:false',
        'screenShareUpdate:p720:30',
        'screenShareStop',
      ]);
      final shares = harness.events
          .whereType<OwnScreenShareChanged>()
          .map((event) => event.share)
          .toList();
      expect(shares.length, 3);
      expect(shares[0]?.key, 'stream:5:1');
      expect(shares[0]?.source, StreamSource.window);
      expect(
        shares[0]?.preview,
        const VideoFeed(
          trackId: 'screen-1',
          textureId: 9,
          width: 1920,
          height: 1080,
        ),
      );
      expect(
        shares[1]?.quality,
        const ScreenShareQuality(ScreenShareResolution.p720, 30),
      );
      expect(shares[2], isNull);
    });

    test('where Opencord picks, the chosen source goes to the core and a '
        "window's app comes back as its sound", () async {
      final harness = await _Harness.start(video: true, ownScreenPicker: true);
      harness.core
        ..screenSourceList = const [
          core.ScreenSource(
            id: 'window:42',
            kind: core.StreamSourceKind.window,
            title: 'Notes',
            app: 'Notes',
            thumbnail: null,
          ),
        ]
        ..screen = const core.ScreenShareStarted(
          streamKey: 'stream:5:1',
          trackId: 'screen-1',
          textureId: null,
          width: 1280,
          height: 720,
          sourceKind: core.StreamSourceKind.window,
          audioApp: 'Notes',
        );

      expect(harness.repository.capabilities.screenShare, isTrue);
      expect(harness.repository.capabilities.ownScreenPicker, isTrue);
      final sources = await harness.repository.screenSources();
      expect(sources.single.id, 'window:42');
      expect(sources.single.kind, StreamSource.window);
      await harness.repository.startScreenShare(
        const ScreenShareQuality(ScreenShareResolution.p720, 30),
        sourceId: sources.single.id,
      );
      await harness.settle();

      expect(
        harness.core.calls,
        contains('screenShareStart:p720:30:true:window:42'),
      );
      final share = harness.events
          .whereType<OwnScreenShareChanged>()
          .single
          .share;
      expect(share?.audioFrom, 'Notes');
    });

    test('without video, the controls are left out', () async {
      final harness = await _Harness.start();

      expect(harness.repository.capabilities.camera, isFalse);
      expect(harness.repository.capabilities.screenShare, isFalse);
      expect(harness.repository.capabilities.ownScreenPicker, isFalse);
    });

    test('a closed picker says so and nothing goes live', () async {
      final harness = await _Harness.start();
      harness.core.screenError = const core.CoreError.screen(
        problem: core.ScreenProblem.cancelled,
        message: 'no screen or window was chosen',
      );

      await expectLater(
        harness.repository.startScreenShare(
          const ScreenShareQuality(ScreenShareResolution.p720, 30),
        ),
        throwsA(
          isA<RepoException>().having(
            (error) => error.kind,
            'kind',
            RepoErrorKind.screenCancelled,
          ),
        ),
      );
      expect(harness.events.whereType<OwnScreenShareChanged>(), isEmpty);
    });

    test('a share that ends by itself is reported and over', () async {
      final harness = await _Harness.start();
      await harness.repository.joinVoice(_server, 20);
      await harness.repository.startScreenShare(
        const ScreenShareQuality(ScreenShareResolution.p720, 30),
      );

      harness.core.media.add(
        const core.MediaEvent.screenShareStopped(
          serverKey: _server,
          message: 'The shared window was closed',
        ),
      );
      await harness.settle();

      expect(
        harness.events.whereType<ScreenShareStopped>().single.message,
        'The shared window was closed',
      );
      expect(
        harness.events.whereType<OwnScreenShareChanged>().last.share,
        null,
      );
    });

    test('streams and their viewers reach the app', () async {
      final harness = await _Harness.start();
      const stream = core.ScreenStream(
        streamKey: 'stream:20:7',
        channelId: lounge,
        userId: _kai,
        sourceKind: core.StreamSourceKind.screen,
        resolution: core.ScreenShareResolution.p1080,
        fps: 30,
        hasAudio: false,
        viewerCount: 1,
      );

      for (final payload in [
        const core.CoreEventPayload.streamCreate(stream),
        core.CoreEventPayload.streamViewersUpdate(
          streamKey: 'stream:20:7',
          viewerIds: frb.Int64List.fromList([3, 4]),
        ),
        const core.CoreEventPayload.streamDelete(
          streamKey: 'stream:20:7',
          channelId: lounge,
        ),
      ]) {
        harness.core.events.add(
          core.CoreEvent(serverKey: _server, payload: payload),
        );
      }
      await harness.settle();

      final started = harness.events.whereType<StreamStarted>().single.stream;
      expect(
        (started.key, started.userId, started.resolution, started.viewerCount),
        ('stream:20:7', _kai, ScreenShareResolution.p1080, 1),
      );
      expect(
        harness.events.whereType<StreamViewersChanged>().single.viewerIds,
        [3, 4],
      );
      expect(harness.events.whereType<StreamEnded>().single.key, 'stream:20:7');
    });

    test('watching asks the core, and a full stream says so', () async {
      final harness = await _Harness.start();

      await harness.repository.watchStream('stream:20:7');
      await harness.repository.unwatchStream('stream:20:7');
      harness.core.watchError = const core.CoreError.server(
        code: core.ErrorCode.streamViewerLimit,
        message: 'This stream is full (50 viewers)',
      );

      await expectLater(
        harness.repository.watchStream('stream:20:8'),
        throwsA(
          isA<RepoException>().having(
            (error) => error.kind,
            'kind',
            RepoErrorKind.streamFull,
          ),
        ),
      );
      expect(harness.core.calls.where((call) => call.startsWith('stream')), [
        'streamWatch:stream:20:7',
        'streamUnwatch:stream:20:7',
        'streamWatch:stream:20:8',
      ]);
    });

    test('tiles showing video go to the core as wants', () async {
      final harness = await _Harness.start();

      harness.repository.setVideoWants(const [
        VideoWant(trackId: 'camera-kai', width: 640, height: 360),
      ]);

      expect(harness.core.videoWants, [
        const core.VideoWant(trackId: 'camera-kai', width: 640, height: 360),
      ]);
    });

    test('the camera is offered where the core has video', () async {
      final without = await _Harness.start();
      expect(without.repository.capabilities.camera, isFalse);

      final fake = FakeCoreApi()..video = true;
      final repository = await RustRepository.open(
        core: fake,
        identities: MemoryIdentityStore(null),
        store: MemoryKeyValueStore(),
        clock: () => _now,
      );
      expect(repository.capabilities.camera, isTrue);
    });
  });

  group('voice processing (Phase 2 V3)', () {
    const lounge = 20;

    core.MediaEvent speaking(int channelId, List<(int, bool)> changes) =>
        core.MediaEvent.speaking(
          serverKey: _server,
          channelId: channelId,
          changes: [
            for (final (userId, speaking) in changes)
              core.SpeakingChange(userId: userId, speaking: speaking),
          ],
        );

    test('who is speaking reaches the app as a set', () async {
      final harness = await _Harness.start();

      harness.core.media.add(speaking(lounge, [(7, true)]));
      harness.core.media.add(speaking(lounge, [(8, true)]));
      harness.core.media.add(speaking(lounge, [(7, false)]));
      await harness.settle();

      final sets = harness.events.whereType<SpeakingChanged>();
      expect(sets.map((event) => event.serverKey).toSet(), {_server});
      expect(sets.map((event) => event.speaking.toList()..sort()), [
        [7],
        [7, 8],
        [8],
      ]);
    });

    test('another channel starts with nobody speaking', () async {
      final harness = await _Harness.start();

      harness.core.media.add(speaking(lounge, [(7, true)]));
      harness.core.media.add(speaking(lounge + 1, [(9, true)]));
      await harness.settle();

      expect(harness.events.whereType<SpeakingChanged>().last.speaking, {9});
    });

    test('leaving voice clears who is speaking', () async {
      final harness = await _Harness.start();
      harness.core.media.add(speaking(lounge, [(7, true)]));
      await harness.settle();

      await harness.repository.leaveVoice();
      await harness.settle();

      expect(
        harness.events.whereType<SpeakingChanged>().last.speaking,
        isEmpty,
      );
    });

    test(
      'the level, the muted reminder and the High fallback reach the app',
      () async {
        final harness = await _Harness.start();

        harness.core.media.add(const core.MediaEvent.inputLevel(dbfs: -31.5));
        harness.core.media.add(const core.MediaEvent.speakingWhileMuted());
        harness.core.media.add(
          const core.MediaEvent.noiseSuppressionFellBack(),
        );
        await harness.settle();

        expect(
          harness.events.whereType<InputLevelChanged>().single.dbfs,
          -31.5,
        );
        expect(harness.events.whereType<SpokeWhileMuted>(), hasLength(1));
        expect(
          harness.events.whereType<NoiseSuppressionFellBack>(),
          hasLength(1),
        );
      },
    );

    test(
      'the meter, the mic test and the priority key go to the core',
      () async {
        final harness = await _Harness.start();
        harness.core.recommended = core.NoiseSuppressionMode.high;

        harness.repository.setLevelMeter(true);
        await harness.repository.setMicTest(true);
        harness.repository.setPrioritySpeaker(true);
        final recommended = await harness.repository
            .recommendedNoiseSuppression();

        expect(
          harness.core.calls,
          containsAllInOrder([
            'levelMeter:true',
            'micTest:true',
            'priority:true',
          ]),
        );
        expect(recommended, NoiseSuppression.high);
      },
    );
  });

  group('hotkeys (Phase 2 V3)', () {
    test('hotkeys go to the core, and its answer comes back', () async {
      final harness = await _Harness.start();
      harness.core.hotkeySupport = const core.HotkeySupport.focusedOnly(
        reason: 'no portal',
      );

      final support = await harness.repository.setHotkeys([
        (action: HotkeyAction.pushToTalk, keys: 'grave'),
        (action: HotkeyAction.toggleDeafen, keys: 'CTRL+SHIFT+F12'),
        (action: HotkeyAction.pushToTalk, keys: 'Control_R'),
        (action: HotkeyAction.toggleInputMode, keys: 'F13'),
      ]);

      expect(support, const HotkeySupport.focusedOnly('no portal'));
      expect(harness.core.hotkeys!.map((b) => (b.action, b.accelerator)), [
        (core.HotkeyAction.pushToTalk, 'grave'),
        (core.HotkeyAction.toggleDeafen, 'CTRL+SHIFT+F12'),
        (core.HotkeyAction.pushToTalk, 'Control_R'),
        (core.HotkeyAction.toggleInputMode, 'F13'),
      ]);
    });

    test('a toggle pressed anywhere reaches the app', () async {
      final harness = await _Harness.start();

      harness.core.media.add(
        const core.MediaEvent.hotkeyPressed(
          action: core.HotkeyAction.toggleMute,
        ),
      );
      await harness.settle();

      expect(
        harness.events.whereType<HotkeyPressed>().single.action,
        HotkeyAction.toggleMute,
      );
    });
  });

  group('screen share sound (Phase 2 V7)', () {
    test('support, apps and choices go to and from the core', () async {
      final harness = await _Harness.start();
      final repository = harness.repository;

      final supported = await repository.screenAudioSupport();
      final apps = await repository.screenAudioApps();
      repository.setScreenShareAudioFrom('Firefox');
      repository.setScreenShareAudioFrom(null);
      repository.setStreamVolume('a.example:7710', 7, 150);
      repository.setStreamMute('a.example:7710', 7, true);
      harness.core.screenAudio = null;
      final failed = await repository.screenAudioSupport();

      expect(supported, (supported: true, reason: null));
      expect(apps, [(name: 'Firefox', icon: 'firefox')]);
      expect(
        harness.core.calls,
        containsAllInOrder([
          'soundFrom:Firefox',
          'soundFrom:null',
          'streamVolume:a.example:7710:7:1.5',
          'streamMute:a.example:7710:7:true',
        ]),
      );
      expect(failed.supported, isFalse);
      expect(failed.reason, contains('no PipeWire'));
    });
  });

  group('soundboard (Phase 2 V8)', () {
    const lounge = 20;
    const sound = core.SoundboardSound(
      id: 7,
      name: 'Bruh',
      emoji: '💀',
      volume: 80,
      sha256: 'ab',
      sizeBytes: 1000,
      durationMs: 1200,
      createdAtMs: 0,
    );

    test('sounds and sounds played reach the app', () async {
      final harness = await _Harness.start();

      for (final payload in [
        const core.CoreEventPayload.soundboardSoundCreate(sound),
        const core.CoreEventPayload.soundboardSoundDelete(soundId: 7),
        const core.CoreEventPayload.voiceChannelEffect(
          core.SoundEffect(
            channelId: lounge,
            userId: _kai,
            soundRef: 'server:ab',
            name: 'Bruh',
            emoji: '💀',
            volume: 80,
            startedAtMs: 1000,
            durationMs: 1200,
          ),
        ),
      ]) {
        harness.core.events.add(
          core.CoreEvent(serverKey: _server, payload: payload),
        );
      }
      await harness.settle();

      final added = harness.events.whereType<SoundUpserted>().single.sound;
      expect(
        (added.name, added.ref, added.duration),
        ('Bruh', 'server:ab', const Duration(milliseconds: 1200)),
      );
      expect(harness.events.whereType<SoundDeleted>().single.soundId, 7);
      final played = harness.events.whereType<SoundPlayed>().single.play;
      expect(
        (played.userId, played.soundRef, played.duration),
        (_kai, 'server:ab', const Duration(milliseconds: 1200)),
      );
    });

    test(
      'playing names another server for its sounds; cooldowns say so',
      () async {
        final harness = await _Harness.start();

        await harness.repository.playSound(
          _server,
          lounge,
          'external:ab',
          from: (serverKey: 'other:7710', sound: soundFrom(sound)),
        );
        harness.core.playError = const core.CoreError.server(
          code: core.ErrorCode.soundCooldown,
          message: 'Wait for the cooldown to play another sound',
          retryAfterMs: 1200,
        );

        await expectLater(
          harness.repository.playSound(_server, lounge, 'default:boing'),
          throwsA(
            isA<RepoException>().having(
              (error) => error.kind,
              'kind',
              RepoErrorKind.soundCooldown,
            ),
          ),
        );
        expect(
          harness.core.calls.where((call) => call.startsWith('soundboardPlay')),
          [
            'soundboardPlay:$_server:$lounge:external:ab:other:7710:Bruh',
            'soundboardPlay:$_server:$lounge:default:boing:-:-',
          ],
        );
        expect(harness.repository.defaultSounds.single.ref, 'default:boing');
      },
    );
  });
}

/// What the web app calls throw until the native track (web apps plan
/// Task 3).
