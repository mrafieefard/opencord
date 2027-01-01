import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';

import 'package:opencord/core/mock/mock_hosting.dart';
import 'package:opencord/core/mock/mock_music.dart';
import 'package:opencord/core/mock/mock_private.dart';
import 'package:opencord/core/mock/mock_world.dart';
import 'package:opencord/core/model/attachment.dart';
import 'package:opencord/core/model/stream.dart';
import 'package:opencord/core/model/channel.dart';
import 'package:opencord/core/model/commands.dart';
import 'package:opencord/core/model/hosting.dart';
import 'package:opencord/core/model/lavalink.dart';
import 'package:opencord/core/model/message.dart';
import 'package:opencord/core/model/misc.dart';
import 'package:opencord/core/model/music.dart';
import 'package:opencord/core/model/music_session.dart';
import 'package:opencord/core/model/network.dart';
import 'package:opencord/core/model/permissions.dart';
import 'package:opencord/core/model/presence.dart';
import 'package:opencord/core/model/server.dart';
import 'package:opencord/core/model/sound.dart';
import 'package:opencord/core/model/storage.dart';
import 'package:opencord/core/model/user.dart';
import 'package:opencord/core/model/video.dart';
import 'package:opencord/core/model/voice.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord_web_area/opencord_web_area.dart' show WebAreaResponse;

export 'package:opencord/core/mock/mock_world.dart' show mockMutedServers;

DateTime _systemClock() => clock.now();

const _replies = [
  'Makes sense to me.',
  'Good point, let me check.',
  'Agreed, ship it.',
  'Can you share a bit more detail?',
  'On it.',
  '👍',
  'Nice! That reads much better.',
  'I had the same thought this morning.',
];

/// A mock plugin view script taking input JSON and returning batch JSON.
typedef MockViewScript = String? Function(String inputJson);
typedef MockViewFactory = MockViewScript Function(String viewId);

/// The repository of plan §11: three servers with realistic content and a
/// little simulated life, plus debug triggers for edge states. Everything
/// lives in memory.
class MockRepository implements OpencordRepository {
  /// False plays a server from before channel icons, which drops them.
  @visibleForTesting
  bool keepsChannelIcons = true;

  MockRepository({
    DateTime Function()? clock,
    Random? random,
    this.simulateLife = true,
    bool withIdentity = true,
    this.capabilities = RepoCapabilities.everything,
    RepoException? identityUnavailable,
  }) : _clock = clock ?? _systemClock,
       _random = random ?? Random(),
       _identity = withIdentity ? _seededIdentity : null {
    _identityUnavailable = identityUnavailable;
    _world = buildMockWorld(_clock());
    _privateWorld = MockPrivateWorld(
      now: _clock(),
      emit: _emit,
      simulateLife: simulateLife,
    );
    _initMockViews();
  }

  static final _seededIdentity = LocalIdentity(
    displayName: selfName,
    fingerprint: selfFingerprint,
    publicKeyHex: fakeFingerprint('public key of $selfName'),
  );

  final DateTime Function() _clock;
  final Random _random;

  /// Typing, replies and voice activity; off in some tests.
  final bool simulateLife;

  late MockWorld _world;
  MockWorld get world => _world;
  late final MockPrivateWorld _privateWorld;

  MockPrivateWorld get privateWorld => _privateWorld;

  RepoException? createChannelError;
  final List<String> closedViews = [];

  void emit(RepoEvent event) => _emit(event);
  RepoException? _privateUnavailable;
  var _privateStartedFresh = false;
  var _privateKeysReset = false;

  void debugSetPrivateKeysReset(bool value) {
    _privateKeysReset = value;
    _emit(const PrivateStateChanged());
  }

  void debugSetPrivateUnavailable(RepoException? error) {
    _privateUnavailable = error;
    _emit(const PrivateStateChanged());
  }

  void debugSetPrivateStartedFresh(bool value) {
    _privateStartedFresh = value;
    _emit(const PrivateStateChanged());
  }

  final _events = StreamController<RepoEvent>.broadcast();
  final _timers = <Timer>{};
  final _retryTimers = <String, Timer>{};
  final _trusted = <String>{};
  Timer? _speaking;
  Timer? _musicTick;
  final _music = <String, MockMusic>{};
  final _nowPlaying = <(String, int), MusicNowPlaying?>{};

  /// This device's calls: each one's voice channel, by server key, in the
  /// order they were joined.
  final _calls = <String, int>{};

  /// What the app last set; null until it sets one, and again after
  /// [joinVoice], as in the core.
  VoiceFocus? _focus;

  /// The call with the microphone: the focus's, or without a focus the
  /// call joined last (the one call, as before tabs).
  ({String server, int channel})? get _voice {
    final focus = _focus;
    final server = focus == null ? _calls.keys.lastOrNull : focus.micServer;
    final channel = _calls[server];
    if (server == null || channel == null) return null;
    return (server: server, channel: channel);
  }

  /// The user's own flags outside voice, and the call with the microphone.
  var _selfVoice = const VoiceParticipant(userId: 0);
  LocalIdentity? _identity;
  RepoException? _identityUnavailable;
  var _disposed = false;
  final _activeSends = <String, bool>{};
  final _activeDownloads = <int, bool>{};
  Uint8List? _clipboardImage;
  int _nextViewId = 0;
  final _viewOutputsController = StreamController<ViewOutput>.broadcast();
  final _activeViews = <String>{};
  final _unclaimedOutputs = <String, List<ViewOutput>>{};
  final _mockViewFactories = <String, MockViewFactory>{};
  final _activeMockViews = <String, MockViewScript>{};

  /// The last seq each open view sent.
  final _viewSeqs = <String, int>{};

  /// The session each open activity view shows, by view id.
  final _activityViews = <String, ({String server, int session})>{};

  void _initMockViews() {
    _mockViewFactories['counter'] = _defaultCounterMockView;
    _mockViewFactories['support-tickets'] = _defaultCounterMockView;
  }

  static MockViewScript _defaultCounterMockView(String viewId) {
    var count = 0;
    var seq = 1;
    return (inputJson) {
      if (inputJson.contains('"kind":"init"') ||
          inputJson.contains('"kind":"context"') ||
          inputJson == '{}') {
        return jsonEncode({
          'view': viewId,
          'seq': seq,
          'ops': [
            {
              'op': 'create',
              'id': 2,
              'block': 'text',
              'props': {'text': 'Count: $count'},
              'events': <String>[],
              'children': <int>[],
            },
            {
              'op': 'create',
              'id': 3,
              'block': 'button',
              'props': {'text': 'Count'},
              'events': ['press'],
              'children': <int>[],
            },
            {
              'op': 'create',
              'id': 1,
              'block': 'column',
              'props': <String, Object?>{},
              'events': <String>[],
              'children': [2, 3],
            },
            {'op': 'roots', 'main': 1, 'modals': <Object?>[]},
          ],
        });
      }
      if (!inputJson.contains('"event":"press"')) {
        return null;
      }
      count++;
      seq++;
      return jsonEncode({
        'view': viewId,
        'seq': seq,
        'ops': [
          {
            'op': 'props',
            'id': 2,
            'set': {'text': 'Count: $count'},
            'unset': <String>[],
          },
        ],
      });
    };
  }

  void registerMockView(String pluginId, MockViewFactory factory) {
    _mockViewFactories[pluginId] = factory;
  }

  /// Everything by default; Phase 1's set to see the app as it will be
  /// on the Rust core.
  @override
  final RepoCapabilities capabilities;

  @override
  Stream<RepoEvent> get events => _events.stream;

  @override
  LocalIdentity? get identity => _identity;

  @override
  RepoException? get identityUnavailable => _identityUnavailable;

  /// The keyring is always back when asked again.
  @override
  Future<void> reloadIdentity() async {
    _identityUnavailable = null;
    _emit(const IdentityChanged());
  }

  @override
  List<ServerSummary> get servers => [
    for (final server in _world.servers) server.summary,
  ];

  void _emit(RepoEvent event) {
    if (!_disposed) _events.add(event);
  }

  void _later(Duration delay, void Function() action) {
    late final Timer timer;
    timer = Timer(delay, () {
      _timers.remove(timer);
      if (!_disposed) action();
    });
    _timers.add(timer);
  }

  Future<void> _latency([int base = 120]) =>
      Future<void>.delayed(Duration(milliseconds: base + _random.nextInt(180)));

  /// A server's state, for tests that change it directly.
  MockServer mockServer(String key) => _server(key);

  MockServer _server(String key) =>
      _world.servers.where((server) => server.key == key).firstOrNull ??
      (throw const RepoException(
        RepoErrorKind.notFound,
        'That server is not in the list.',
      ));

  @override
  void start() {
    for (final (index, server) in _world.servers.indexed) {
      _connect(server, delay: Duration(milliseconds: 150 + index * 120));
    }
  }

  @override
  void dispose() {
    _disposed = true;
    for (final timer in [..._timers, ..._retryTimers.values]) {
      timer.cancel();
    }
    _recordingTimer?.cancel();
    _playbackTimer?.cancel();
    _musicTick?.cancel();
    _speaking?.cancel();
    _levels?.cancel();
    _viewOutputsController.close();
    _activeViews.clear();
    _unclaimedOutputs.clear();
    _activeMockViews.clear();
    _channelViews.clear();
    _viewSeqs.clear();
    _activityViews.clear();
    _events.close();
  }

  void _connect(
    MockServer server, {
    Duration delay = const Duration(milliseconds: 300),
  }) {
    _retryTimers.remove(server.key)?.cancel();
    _emit(ConnectionChanged(server.key, const ConnectionStatus.connecting()));
    _later(delay, () {
      if (!_world.servers.contains(server)) return;
      _emit(Ready(server.key, server.snapshot()));
      if (server.unreachable) {
        _scheduleRetry(server, 1);
      } else {
        _emit(
          ConnectionChanged(server.key, const ConnectionStatus.connected()),
        );
      }
    });
  }

  void _scheduleRetry(MockServer server, int attempt) {
    final wait = Duration(seconds: min(30, 1 << min(attempt + 2, 5)));
    _emit(
      ConnectionChanged(
        server.key,
        ConnectionStatus.reconnecting(
          attempt: attempt,
          retryAt: _clock().add(wait),
        ),
      ),
    );
    _retryTimers.remove(server.key)?.cancel();
    _retryTimers[server.key] = Timer(wait, () => _retry(server, attempt + 1));
  }

  void _retry(MockServer server, int attempt) {
    if (_disposed || !_world.servers.contains(server)) return;
    if (server.unreachable) {
      _scheduleRetry(server, attempt);
    } else {
      _connect(server);
    }
  }

  @override
  Future<void> retryNow(String serverKey) async {
    final server = _server(serverKey);
    _emit(ConnectionChanged(serverKey, const ConnectionStatus.connecting()));
    await _latency(400);
    _retry(server, 1);
  }

  // Debug triggers (plan §11) ------------------------------------------

  /// The network as the server keeps it.
  NetworkInfo debugNetwork(String serverKey) => _server(serverKey).network;

  /// A notice from the server, as the owner would get one.
  /// As if the owner (or the server's environment) changed private messages on
  /// [serverKey] elsewhere.
  void debugSetPrivateSettings(
    String serverKey,
    ServerPrivateSettings settings,
  ) {
    _server(serverKey)
      ..privateSettings = settings
      ..privateMessages = settings.enabled;
    _emit(PrivateSettingsEvent(serverKey, settings));
  }

  void debugNotice(String serverKey, ServerNotice notice) =>
      _emit(ServerNoticeReceived(serverKey, notice));

  void debugDisconnect(String serverKey) {
    final server = _server(serverKey);
    _scheduleRetry(server, 1);
  }

  void debugReconnect(String serverKey) {
    final server = _server(serverKey)..unreachable = false;
    _connect(server);
  }

  void debugFingerprintMismatch(String serverKey) {
    final server = _server(serverKey);
    _retryTimers.remove(serverKey)?.cancel();
    final presented = fakeFingerprint('${server.key}-impostor');
    _emit(
      ConnectionChanged(
        serverKey,
        ConnectionStatus.failed(
          FailureReason.fingerprintChanged,
          "The server's certificate changed: expected ${server.fingerprint}, got $presented",
          expectedFingerprint: server.fingerprint,
          presentedFingerprint: presented,
        ),
      ),
    );
  }

  void debugEmptyServerList() {
    for (final timer in _retryTimers.values) {
      timer.cancel();
    }
    _retryTimers.clear();
    _leaveVoiceNow();
    _world.servers.clear();
    _privateWorld.contacts.clear();
    _privateWorld.messages.clear();
    _emit(const PrivateStateChanged());
    _emit(const ServersChanged());
  }

  void debugLongNames() {
    for (final server in _world.servers) {
      final channels = server.channels.values
          .where((c) => !c.isCategory)
          .take(2)
          .toList();
      for (final channel in channels) {
        final renamed = channel.copyWith(
          name:
              '${channel.name}-with-a-really-long-name-that-keeps-going-and-going-to-test-ellipsis',
        );
        server.channels[channel.id] = renamed;
        _emit(ChannelUpserted(server.key, renamed));
      }
    }
  }

  /// Adds `#scroll-test` with 10 000 messages to [serverKey].
  void debugStressChannel(String serverKey) {
    final server = _server(serverKey);
    final id = _world.ids.at(_clock());
    final channel = Channel(
      id: id,
      kind: ChannelKind.text,
      name: 'scroll-test',
      topic: '10 000 messages for scroll performance',
      position: server.channels.length,
    );
    server.channels[id] = channel;
    final authors = server.members.keys.toList();
    final start = _clock().subtract(const Duration(minutes: 10000));
    server.messages[id] = [
      for (var i = 0; i < 10000; i++)
        Message(
          id: _world.ids.at(start.add(Duration(minutes: i))),
          channelId: id,
          authorId: authors[i % authors.length],
          content: i % 37 == 0
              ? 'Message $i with a block:\n```\nfor i in 0..$i { tick(); }\n```'
              : i % 5 == 0
              ? 'Message $i — a longer line to vary the bubble heights, so that scrolling has to measure real text instead of a single repeated height.'
              : 'Message $i',
          createdAt: start.add(Duration(minutes: i)),
        ),
    ];
    server.readStates[id] = ReadState(lastReadId: server.messages[id]!.last.id);
    _emit(ChannelUpserted(serverKey, channel));
    _emit(
      PermissionsChanged(
        serverKey,
        server.selfPermissions,
        server.selfChannelPermissions,
      ),
    );
  }

  /// A channel's messages as the server holds them, oldest first.
  List<Message> debugMessages(String serverKey, int channelId) =>
      List.unmodifiable(_server(serverKey).messages[channelId] ?? const []);

  /// A message from someone other than the current user.
  void debugPostAs(
    String serverKey,
    int channelId,
    String content, {
    int? authorId,
  }) {
    final server = _server(serverKey);
    final history = _history(server, channelId);
    final author =
        authorId ?? server.members.keys.firstWhere((id) => id != server.selfId);
    final now = _clock();
    final message = Message(
      id: _world.ids.at(now),
      channelId: channelId,
      authorId: author,
      content: content,
      createdAt: now,
    );
    history.add(message);
    _emit(MessageCreated(serverKey, message));
  }

  DateTime? _rateLimitedUntil;

  /// Like the server, which limits every request, edits included.
  void _refuseWhileRateLimited() {
    final limit = _rateLimitedUntil;
    if (limit != null && _clock().isBefore(limit)) {
      throw RepoException(
        RepoErrorKind.rateLimited,
        'You are sending messages too quickly.',
        retryAfter: limit.difference(_clock()),
      );
    }
  }

  /// Sends fail as rate limited for [duration], to see the countdown
  /// (§4.6).
  void debugRateLimit(Duration duration) =>
      _rateLimitedUntil = _clock().add(duration);

  void debugTyping(String serverKey, int channelId, int userId) {
    _emit(TypingStarted(serverKey, channelId, userId));
  }

  /// Puts everything back the way it started.
  void debugReset() {
    for (final timer in [..._timers, ..._retryTimers.values]) {
      timer.cancel();
    }
    _timers.clear();
    _retryTimers.clear();
    _leaveVoiceNow();
    _world = buildMockWorld(_clock());
    _emit(const ServersChanged());
    start();
  }

  // Servers ---------------------------------------------------------------

  /// How an invite link starts, as the core writes it: the port only when
  /// the scheme doesn't imply it (7710 for opencord://, 443 for
  /// opencords://).
  static String _linkStart(String host, int port) {
    final bracketed = host.contains(':') ? '[$host]' : host;
    return switch (port) {
      7710 => 'opencord://$bracketed',
      443 => 'opencords://$bracketed',
      _ => 'opencord://$bracketed:$port',
    };
  }

  /// [_linkStart] for a server key, `host:port` or `[ipv6]:port`.
  static String _linkStartOfKey(String key) {
    final colon = key.lastIndexOf(':');
    final host = key.substring(0, colon).replaceAll(RegExp(r'[\[\]]'), '');
    return _linkStart(host, int.parse(key.substring(colon + 1)));
  }

  static final _invite = RegExp(
    r'^(?:opencord(s)?://)([^/:#\s]+)(?::(\d+))?/invite/([A-Za-z0-9]+)(?:#fp=([0-9a-fA-F]{64}))?$',
    caseSensitive: false,
  );
  static final _ownerLink = RegExp(
    r'^(?:opencord(s)?://)([^/:#?\s]+)(?::(\d+))?/?\?claim=([A-Za-z0-9]+)(?:#fp=([0-9a-fA-F]{64}))?$',
    caseSensitive: false,
  );
  static final _address = RegExp(
    r'^(?:opencord(s)?://)?([A-Za-z0-9.-]+)(?::(\d{1,5}))?/?$',
    caseSensitive: false,
  );

  @override
  Future<AddServerResult> addServer(String linkOrAddress) async {
    await _latency(500);
    final input = linkOrAddress.trim();
    final invite = _invite.firstMatch(input);
    final address = _address.firstMatch(input);
    final ownerLink = _ownerLink.firstMatch(input);
    final match = invite ?? ownerLink ?? address;
    if (match == null) {
      throw const RepoException(
        RepoErrorKind.invalidArgument,
        'Enter an invite link (opencord://…) or a host[:port] address.',
      );
    }
    // Without a port: 7710, or 443 for opencords://.
    final port = match.group(3) ?? (match.group(1) != null ? '443' : '7710');
    final key = '${match.group(2)!.toLowerCase()}:$port';
    final existing = _world.servers.where((s) => s.key == key).firstOrNull;
    if (existing != null) {
      _connect(existing);
      return ServerAdded(existing.summary);
    }
    if (match.group(2)!.startsWith('unreachable')) {
      throw const RepoException(
        RepoErrorKind.connection,
        'Could not connect: connection refused.',
      );
    }
    final linkFingerprint = (invite ?? ownerLink)?.group(5)?.toLowerCase();
    if (linkFingerprint == null && !_trusted.contains(key)) {
      return ServerNeedsTrust(address: key, fingerprint: fakeFingerprint(key));
    }
    final server = _newServer(key, owner: ownerLink != null);
    _world.servers.add(server);
    _emit(const ServersChanged());
    _connect(server);
    return ServerAdded(server.summary);
  }

  MockServer _newServer(String key, {required bool owner}) {
    final host = key.split(':').first.split('.').first;
    final name = host.isEmpty
        ? 'New server'
        : '${host[0].toUpperCase()}${host.substring(1)}';
    final base = _world.ids.at(_clock());
    final selfId = base + 1;
    final server = MockServer(
      key: key,
      info: ServerInfo(
        name: name,
        ownerId: owner ? selfId : null,
        everyoneRoleId: base + 2,
        openJoin: false,
      ),
      selfId: selfId,
      fingerprint: fakeFingerprint(key),
    );
    server.roles[base + 2] = Role(
      id: base + 2,
      name: '@everyone',
      position: 0,
      permissions: Permissions.defaultEveryone,
    );
    server.members[selfId] = Member(
      user: User(
        id: selfId,
        displayName: _identity?.displayName ?? selfName,
        fingerprint: _identity?.fingerprint ?? selfFingerprint,
      ),
      joinedAt: _clock(),
    );
    server.presences[selfId] = Presence.online;
    final general = base + 3;
    server.channels[general] = Channel(
      id: general,
      kind: ChannelKind.text,
      name: 'general',
    );
    server.messages[general] = [];
    server.channels[base + 4] = Channel(
      id: base + 4,
      kind: ChannelKind.voice,
      name: 'General',
      position: 1,
    );
    server.voice[base + 4] = [];
    return server;
  }

  @override
  Future<void> trustFingerprint(String address, String fingerprint) async {
    _trusted.add(address);
  }

  @override
  Future<void> removeServer(String serverKey) async {
    final server = _server(serverKey);
    _retryTimers.remove(serverKey)?.cancel();
    _leaveCallNow(serverKey);
    _world.servers.remove(server);
    _emit(const ServersChanged());
  }

  // Messages ----------------------------------------------------------------

  List<Message> _history(MockServer server, int channelId) {
    if (!server.selfChannelPermissions.containsKey(channelId)) {
      throw const RepoException(
        RepoErrorKind.notFound,
        'That channel does not exist.',
      );
    }
    return server.messages[channelId] ??
        (throw const RepoException(
          RepoErrorKind.invalidArgument,
          'Only text channels have messages.',
        ));
  }

  void _require(MockServer server, Permissions needed, [int? channelId]) {
    final held = channelId == null
        ? server.selfPermissions
        : server.selfChannelPermissions[channelId] ?? Permissions.none;
    if (!held.has(needed)) {
      throw const RepoException(
        RepoErrorKind.forbidden,
        'You do not have permission to do that.',
      );
    }
  }

  /// History fails to load while set, to see a channel that could not
  /// load (§4.13).
  bool debugFailHistory = false;

  /// How long history takes to arrive, to see it loading.
  Duration debugHistoryDelay = Duration.zero;

  @override
  Future<List<Message>> fetchMessages(
    String serverKey,
    int channelId, {
    int? before,
    int limit = 50,
  }) async {
    if (debugHistoryDelay > Duration.zero) {
      await Future<void>.delayed(debugHistoryDelay);
    }
    if (debugFailHistory) {
      throw const RepoException(
        RepoErrorKind.notConnected,
        'Not connected to that server right now.',
      );
    }
    final history = _history(_server(serverKey), channelId);
    var end = history.length;
    if (before != null) {
      end = history.indexWhere((message) => message.id >= before);
      if (end == -1) end = history.length;
    }
    return history.sublist(max(0, end - limit), end);
  }

  @override
  Future<Message> sendMessage(
    String serverKey,
    int channelId,
    String content, {
    required String nonce,
    int? replyToId,
  }) async {
    final server = _server(serverKey);
    final history = _history(server, channelId);
    _require(server, Permissions.sendMessages, channelId);
    final text = content.trim();
    if (text.isEmpty) {
      throw const RepoException(
        RepoErrorKind.invalidArgument,
        'A message cannot be empty.',
      );
    }
    await _latency();
    _refuseWhileRateLimited();
    final now = _clock();
    final message = Message(
      id: _world.ids.at(now),
      channelId: channelId,
      authorId: server.selfId,
      content: text,
      createdAt: now,
      nonce: nonce,
      replyToId: replyToId,
    );
    history.add(message);
    _emit(MessageCreated(serverKey, message));
    _simulateReply(server, channelId);
    return message;
  }

  void _simulateReply(MockServer server, int channelId) {
    if (!simulateLife) return;
    final candidates = [
      for (final MapEntry(:key, :value) in server.presences.entries)
        if (key != server.selfId &&
            (value == Presence.online || value == Presence.idle))
          key,
    ];
    if (candidates.isEmpty) return;
    final responder = candidates[_random.nextInt(candidates.length)];
    final typingAt = Duration(milliseconds: 300 + _random.nextInt(900));
    final replyAt =
        typingAt + Duration(milliseconds: 1000 + _random.nextInt(2000));
    _later(
      typingAt,
      () => _emit(TypingStarted(server.key, channelId, responder)),
    );
    _later(replyAt, () {
      final history = server.messages[channelId];
      if (history == null) return;
      final now = _clock();
      final reply = Message(
        id: _world.ids.at(now),
        channelId: channelId,
        authorId: responder,
        content: _replies[_random.nextInt(_replies.length)],
        createdAt: now,
      );
      history.add(reply);
      _emit(MessageCreated(server.key, reply));
    });
  }

  Message _find(List<Message> history, int messageId) =>
      history.where((message) => message.id == messageId).firstOrNull ??
      (throw const RepoException(
        RepoErrorKind.notFound,
        'That message no longer exists.',
      ));

  void _replace(MockServer server, Message updated) {
    final history = server.messages[updated.channelId]!;
    history[history.indexWhere((message) => message.id == updated.id)] =
        updated;
    _emit(MessageUpdated(server.key, updated));
  }

  @override
  Future<Message> editMessage(
    String serverKey,
    int channelId,
    int messageId,
    String content,
  ) async {
    final server = _server(serverKey);
    final message = _find(_history(server, channelId), messageId);
    if (message.authorId != server.selfId) {
      throw const RepoException(
        RepoErrorKind.forbidden,
        'You can only edit your own messages.',
      );
    }
    await _latency();
    _refuseWhileRateLimited();
    final updated = message.copyWith(content: content.trim(), editedAt: _clock);
    _replace(server, updated);
    return updated;
  }

  @override
  Future<void> deleteMessage(
    String serverKey,
    int channelId,
    int messageId,
  ) async {
    final server = _server(serverKey);
    final history = _history(server, channelId);
    final message = _find(history, messageId);
    if (message.authorId != server.selfId) {
      _require(server, Permissions.manageMessages, channelId);
    }
    await _latency();
    history.remove(message);
    _emit(MessageDeleted(serverKey, channelId, messageId));
  }

  @override
  Future<void> startTyping(String serverKey, int channelId) async {
    typingSignals++;
  }

  /// How many typing signals the UI sent, for tests (§6 throttling).
  int typingSignals = 0;

  @override
  Future<void> toggleReaction(
    String serverKey,
    int channelId,
    int messageId,
    String emoji,
  ) async {
    final server = _server(serverKey);
    final message = _find(_history(server, channelId), messageId);
    final reactions = [...message.reactions];
    final index = reactions.indexWhere((reaction) => reaction.emoji == emoji);
    final self = server.selfId;
    if (index == -1) {
      reactions.add(Reaction(emoji: emoji, userIds: [self], me: true));
    } else {
      final current = reactions[index];
      final userIds = current.me
          ? [
              for (final id in current.userIds)
                if (id != self) id,
            ]
          : [...current.userIds, self];
      if (userIds.isEmpty) {
        reactions.removeAt(index);
      } else {
        reactions[index] = Reaction(
          emoji: emoji,
          userIds: userIds,
          me: !current.me,
        );
      }
    }
    _replace(server, message.copyWith(reactions: reactions));
  }

  @override
  Future<void> setPinned(
    String serverKey,
    int channelId,
    int messageId, {
    required bool pinned,
  }) async {
    final server = _server(serverKey);
    final history = _history(server, channelId);
    _require(server, Permissions.manageMessages, channelId);
    final message = _find(history, messageId);
    await _latency();
    _replace(server, message.copyWith(pinned: pinned));
    if (pinned) {
      final now = _clock();
      final notice = Message(
        id: _world.ids.at(now),
        channelId: channelId,
        authorId: server.selfId,
        content: '',
        createdAt: now,
        systemEvent: SystemEvent.messagePinned,
      );
      history.add(notice);
      _emit(MessageCreated(serverKey, notice));
    }
  }

  @override
  Future<List<Message>> fetchPins(String serverKey, int channelId) async => [
    for (final message in _history(_server(serverKey), channelId))
      if (message.pinned) message,
  ];

  // Channels ----------------------------------------------------------------

  /// Re-sends what the current user can see after a permission change, the
  /// way the server does.
  void _refreshSelf(
    MockServer server,
    Map<int, Permissions> before,
    Permissions beforeServer,
  ) {
    final after = server.selfChannelPermissions;
    for (final id in before.keys) {
      if (!after.containsKey(id)) _emit(ChannelDeleted(server.key, id));
    }
    for (final id in after.keys) {
      if (!before.containsKey(id)) {
        _emit(ChannelUpserted(server.key, server.channels[id]!));
      }
    }
    final changed =
        server.selfPermissions != beforeServer ||
        after.length != before.length ||
        after.entries.any((entry) => before[entry.key] != entry.value);
    if (changed) {
      _emit(PermissionsChanged(server.key, server.selfPermissions, after));
    }
  }

  @override
  Future<Channel> createChannel(
    String serverKey, {
    required ChannelKind kind,
    required String name,
    int? parentId,
    String? topic,
    bool private = false,
  }) async {
    final server = _server(serverKey);
    if (createChannelError != null) throw createChannelError!;
    _require(server, Permissions.manageChannels);
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw const RepoException(
        RepoErrorKind.invalidArgument,
        'Give the channel a name.',
      );
    }
    await _latency();
    final before = server.selfChannelPermissions;
    final beforeServer = server.selfPermissions;
    final id = _world.ids.at(_clock());
    final channel = Channel(
      id: id,
      kind: kind,
      name: kind.isTextLike ? _kebab(trimmed) : trimmed,
      topic: topic,
      parentId: kind == ChannelKind.category ? null : parentId,
      position: server.channels.values
          .where((c) => c.parentId == parentId)
          .length,
      overwrites: [
        if (kind == ChannelKind.announcement)
          PermissionOverwrite(
            targetKind: OverwriteTargetKind.role,
            targetId: server.info.everyoneRoleId,
            allow: Permissions.none,
            deny: Permissions.sendMessages,
          ),
        if (private)
          PermissionOverwrite(
            targetKind: OverwriteTargetKind.role,
            targetId: server.info.everyoneRoleId,
            allow: Permissions.none,
            deny: Permissions.viewChannel,
          ),
        if (private)
          PermissionOverwrite(
            targetKind: OverwriteTargetKind.member,
            targetId: server.selfId,
            allow: Permissions.viewChannel,
            deny: Permissions.none,
          ),
      ],
    );
    server.channels[id] = channel;
    if (kind.isTextLike || kind == ChannelKind.voice) {
      server.messages[id] = [];
      server.readStates[id] = ReadState.empty;
    }
    if (kind == ChannelKind.voice) server.voice[id] = [];
    _emit(ChannelUpserted(serverKey, channel));
    _refreshSelf(server, before, beforeServer);
    return channel;
  }

  static String _kebab(String name) => name
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9À-￿]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');

  @override
  Future<Channel> updateChannel(
    String serverKey,
    int channelId, {
    String? name,
    String? topic,
    int? parentId,
    int? bitrate,
    int? userLimit,
    bool? textInVoice,
    String? icon,
  }) async {
    final server = _server(serverKey);
    _require(server, Permissions.manageChannels);
    final channel =
        server.channels[channelId] ??
        (throw const RepoException(
          RepoErrorKind.notFound,
          'That channel does not exist.',
        ));
    final maxBitrate = server.voiceSettings.maxVoiceBitrate;
    if (bitrate != null &&
        (bitrate < Channel.minBitrate || bitrate > maxBitrate)) {
      throw RepoException(
        RepoErrorKind.invalidArgument,
        'The bitrate must be from ${Channel.minBitrate ~/ 1000} to '
        '${maxBitrate ~/ 1000} kbps.',
      );
    }
    await _latency();
    final updated = channel.copyWith(
      name: name == null
          ? null
          : (channel.kind.isTextLike ? _kebab(name) : name.trim()),
      topic: topic == null ? null : () => topic.isEmpty ? null : topic,
      parentId: parentId == null ? null : () => parentId == 0 ? null : parentId,
      bitrate: bitrate,
      userLimit: userLimit,
      textInVoice: textInVoice,
      icon: keepsChannelIcons ? icon : null,
    );
    server.channels[channelId] = updated;
    _emit(ChannelUpserted(serverKey, updated));
    return updated;
  }

  @override
  Future<void> deleteChannel(String serverKey, int channelId) async {
    final server = _server(serverKey);
    _require(server, Permissions.manageChannels);
    await _latency();
    final channel = server.channels.remove(channelId);
    if (channel == null) return;
    server.messages.remove(channelId);
    server.voice.remove(channelId);
    server.readStates.remove(channelId);
    _emit(ChannelDeleted(serverKey, channelId));
    if (channel.isCategory) {
      for (final child
          in server.channels.values
              .where((c) => c.parentId == channelId)
              .toList()) {
        final moved = child.copyWith(parentId: () => null);
        server.channels[child.id] = moved;
        _emit(ChannelUpserted(serverKey, moved));
      }
    }
  }

  @override
  Future<void> reorderChannels(
    String serverKey,
    Map<int, int> positions,
  ) async {
    final server = _server(serverKey);
    _require(server, Permissions.manageChannels);
    await _latency();
    for (final MapEntry(key: id, value: position) in positions.entries) {
      final channel = server.channels[id];
      if (channel == null || channel.position == position) continue;
      final moved = channel.copyWith(position: position);
      server.channels[id] = moved;
      _emit(ChannelUpserted(serverKey, moved));
    }
  }

  Future<void> _editOverwrites(
    String serverKey,
    int channelId,
    List<PermissionOverwrite> Function(List<PermissionOverwrite>) change,
  ) async {
    final server = _server(serverKey);
    _require(server, Permissions.manageRoles, channelId);
    final channel =
        server.channels[channelId] ??
        (throw const RepoException(
          RepoErrorKind.notFound,
          'That channel does not exist.',
        ));
    await _latency();
    final before = server.selfChannelPermissions;
    final beforeServer = server.selfPermissions;
    final updated = channel.copyWith(overwrites: change(channel.overwrites));
    server.channels[channelId] = updated;
    if (before.containsKey(channelId)) {
      _emit(ChannelUpserted(serverKey, updated));
    }
    _refreshSelf(server, before, beforeServer);
  }

  @override
  Future<void> setOverwrite(
    String serverKey,
    int channelId,
    PermissionOverwrite overwrite,
  ) => _editOverwrites(
    serverKey,
    channelId,
    (overwrites) => [
      for (final existing in overwrites)
        if (!existing.targets(overwrite.targetKind, overwrite.targetId))
          existing,
      overwrite,
    ],
  );

  @override
  Future<void> deleteOverwrite(
    String serverKey,
    int channelId,
    OverwriteTargetKind kind,
    int targetId,
  ) => _editOverwrites(
    serverKey,
    channelId,
    (overwrites) => [
      for (final existing in overwrites)
        if (!existing.targets(kind, targetId)) existing,
    ],
  );

  // Roles and members --------------------------------------------------------

  Future<T> _changeRoles<T>(
    MockServer server,
    Future<T> Function() change,
  ) async {
    final before = server.selfChannelPermissions;
    final beforeServer = server.selfPermissions;
    final result = await change();
    _refreshSelf(server, before, beforeServer);
    return result;
  }

  @override
  Future<Role> createRole(
    String serverKey, {
    required String name,
    Permissions permissions = Permissions.none,
    bool hoist = false,
    bool mentionable = false,
    int? maxUploadBytes,
  }) async {
    final server = _server(serverKey);
    _require(server, Permissions.manageRoles);
    if (!canGrant(server.selfPermissions, permissions)) {
      throw const RepoException(
        RepoErrorKind.forbidden,
        'You can only grant permissions you have.',
      );
    }
    await _latency();
    for (final role
        in server.roles.values.where((r) => r.position >= 1).toList()) {
      final moved = role.copyWith(position: role.position + 1);
      server.roles[role.id] = moved;
      _emit(RoleUpserted(serverKey, moved));
    }
    final role = Role(
      id: _world.ids.at(_clock()),
      name: name.trim(),
      position: 1,
      permissions: permissions,
      hoist: hoist,
      mentionable: mentionable,
      maxUploadBytes: maxUploadBytes == 0 ? null : maxUploadBytes,
    );
    server.roles[role.id] = role;
    _emit(RoleUpserted(serverKey, role));
    return role;
  }

  @override
  Future<Role> updateRole(
    String serverKey,
    int roleId, {
    String? name,
    Permissions? permissions,
    bool? hoist,
    bool? mentionable,
    int? maxUploadBytes,
  }) {
    final server = _server(serverKey);
    _require(server, Permissions.manageRoles);
    return _changeRoles(server, () async {
      final role =
          server.roles[roleId] ??
          (throw const RepoException(
            RepoErrorKind.notFound,
            'That role does not exist.',
          ));
      await _latency();
      final updated = role.copyWith(
        name: name,
        permissions: permissions,
        hoist: hoist,
        mentionable: mentionable,
        maxUploadBytes: maxUploadBytes == null
            ? null
            : () => (maxUploadBytes == 0 ? null : maxUploadBytes),
      );
      server.roles[roleId] = updated;
      _emit(RoleUpserted(serverKey, updated));
      return updated;
    });
  }

  @override
  Future<void> deleteRole(String serverKey, int roleId) {
    final server = _server(serverKey);
    _require(server, Permissions.manageRoles);
    if (roleId == server.info.everyoneRoleId) {
      throw const RepoException(
        RepoErrorKind.invalidArgument,
        '@everyone cannot be deleted.',
      );
    }
    return _changeRoles(server, () async {
      await _latency();
      server.roles.remove(roleId);
      for (final member
          in server.members.values
              .where((m) => m.roleIds.contains(roleId))
              .toList()) {
        server.members[member.id] = member.copyWith(
          roleIds: [
            for (final id in member.roleIds)
              if (id != roleId) id,
          ],
        );
      }
      _emit(RoleDeleted(serverKey, roleId));
    });
  }

  @override
  Future<void> reorderRoles(String serverKey, List<int> roleIds) {
    final server = _server(serverKey);
    _require(server, Permissions.manageRoles);
    return _changeRoles(server, () async {
      await _latency();
      final positions = [for (final id in roleIds) server.roles[id]!.position]
        ..sort();
      for (final (index, id) in roleIds.indexed) {
        final role = server.roles[id]!;
        if (role.position == positions[index]) continue;
        final moved = role.copyWith(position: positions[index]);
        server.roles[id] = moved;
        _emit(RoleUpserted(serverKey, moved));
      }
    });
  }

  Future<void> _changeMemberRoles(
    String serverKey,
    int userId,
    List<int> Function(List<int>) change,
  ) {
    final server = _server(serverKey);
    _require(server, Permissions.manageRoles);
    return _changeRoles(server, () async {
      final member =
          server.members[userId] ??
          (throw const RepoException(
            RepoErrorKind.notFound,
            'That member left.',
          ));
      await _latency();
      final updated = member.copyWith(roleIds: change(member.roleIds));
      server.members[userId] = updated;
      _emit(MemberUpserted(serverKey, updated));
    });
  }

  @override
  Future<void> addMemberRole(String serverKey, int userId, int roleId) =>
      _changeMemberRoles(
        serverKey,
        userId,
        (roles) => roles.contains(roleId) ? roles : [...roles, roleId],
      );

  @override
  Future<void> removeMemberRole(String serverKey, int userId, int roleId) =>
      _changeMemberRoles(
        serverKey,
        userId,
        (roles) => [
          for (final id in roles)
            if (id != roleId) id,
        ],
      );

  Future<void> _removeMember(MockServer server, int userId) async {
    await _latency();
    if (server.members.remove(userId) == null) return;
    server.presences.remove(userId);
    server.activities.remove(userId);
    _emit(MemberLeft(server.key, userId));
  }

  @override
  Future<void> kickMember(String serverKey, int userId, {String? reason}) {
    final server = _server(serverKey);
    _require(server, Permissions.kickMembers);
    return _removeMember(server, userId);
  }

  @override
  Future<void> banMember(String serverKey, int userId, {String? reason}) {
    final server = _server(serverKey);
    _require(server, Permissions.banMembers);
    final member = server.members[userId];
    if (member != null) {
      server.bans.add(
        Ban(
          user: member.user,
          reason: reason,
          bannedBy: server.selfId,
          createdAt: _clock(),
        ),
      );
    }
    return _removeMember(server, userId);
  }

  @override
  Future<void> unbanMember(String serverKey, int userId) async {
    final server = _server(serverKey);
    _require(server, Permissions.banMembers);
    await _latency();
    server.bans.removeWhere((ban) => ban.user.id == userId);
  }

  @override
  Future<List<Ban>> fetchBans(String serverKey) async {
    final server = _server(serverKey);
    _require(server, Permissions.banMembers);
    await _latency();
    return List.of(server.bans);
  }

  @override
  Future<void> updateNickname(
    String serverKey,
    int userId,
    String? nickname,
  ) async {
    final server = _server(serverKey);
    _require(
      server,
      userId == server.selfId
          ? Permissions.changeNickname
          : Permissions.manageNicknames,
    );
    final member =
        server.members[userId] ??
        (throw const RepoException(
          RepoErrorKind.notFound,
          'That member left.',
        ));
    await _latency();
    final trimmed = nickname?.trim();
    final updated = member.copyWith(
      nickname: () => trimmed == null || trimmed.isEmpty ? null : trimmed,
    );
    server.members[userId] = updated;
    _emit(MemberUpserted(serverKey, updated));
  }

  static const _backupPrefix = 'opencord-identity-v1:';

  @override
  Future<String> exportIdentityBackup() async {
    await _latency();
    return '$_backupPrefix${fakeFingerprint('secret of ${_identity?.fingerprint}')}';
  }

  /// The identity in a backup, or an error when it is not one.
  LocalIdentity _fromBackup(String backup, String displayName) {
    final text = backup.trim();
    if (!text.startsWith(_backupPrefix) ||
        !RegExp(
          r'^[0-9a-f]{64}$',
        ).hasMatch(text.substring(_backupPrefix.length))) {
      throw const RepoException(
        RepoErrorKind.invalidArgument,
        'That is not an Opencord identity backup.',
      );
    }
    final secret = text.substring(_backupPrefix.length);
    final code = secret.substring(0, 16).toUpperCase();
    return LocalIdentity(
      displayName: displayName,
      fingerprint: [
        for (var i = 0; i < 16; i += 4) code.substring(i, i + 4),
      ].join('-'),
      publicKeyHex: fakeFingerprint('public key of $secret'),
    );
  }

  @override
  Future<void> importIdentityBackup(String backup) async {
    await _latency();
    _identity = _fromBackup(backup, _identity?.displayName ?? selfName);
    _emit(const IdentityChanged());
  }

  @override
  Future<NewIdentity> generateIdentity() async {
    final secret = fakeFingerprint('new identity ${_random.nextInt(1 << 30)}');
    final backup = '$_backupPrefix$secret';
    final identity = _fromBackup(backup, '');
    return NewIdentity(
      fingerprint: identity.fingerprint,
      publicKeyHex: identity.publicKeyHex,
      backup: backup,
    );
  }

  @override
  Future<void> adoptIdentity(
    String backup, {
    required String displayName,
  }) async {
    final name = displayName.trim();
    if (name.isEmpty) {
      throw const RepoException(
        RepoErrorKind.invalidArgument,
        'Choose a display name.',
      );
    }
    await _latency();
    _identity = _fromBackup(backup, name);
    _emit(const IdentityChanged());
  }

  @override
  void markRead(String serverKey, int channelId, int messageId) {
    final server = _world.servers
        .where((server) => server.key == serverKey)
        .firstOrNull;
    if (server == null) return;
    final known = server.readStates[channelId]?.lastReadId ?? 0;
    if (messageId > known) {
      server.readStates[channelId] = ReadState(lastReadId: messageId);
    }
  }

  @override
  Future<void> updateDisplayName(String displayName) async {
    await _latency();
    _identity = LocalIdentity(
      displayName: displayName.trim(),
      fingerprint: _identity?.fingerprint ?? selfFingerprint,
      publicKeyHex: _identity?.publicKeyHex ?? '',
    );
    _emit(const IdentityChanged());
    for (final server in _world.servers) {
      final updated = server.self.copyWith(
        user: server.self.user.copyWith(displayName: displayName.trim()),
      );
      server.members[server.selfId] = updated;
      _emit(MemberUpserted(server.key, updated));
    }
  }

  /// This person's picture, as a made-up hash of the file chosen.
  String? _avatarHash;

  @override
  String? ownAvatarHash() => _avatarHash;

  /// No file here: initials show.
  @override
  String? ownAvatarFile() => null;

  @override
  Future<void> setAvatar(String? path) async {
    await _latency();
    _avatarHash = path?.hashCode.toRadixString(16).padLeft(64, '0');
    for (final server in _world.servers) {
      final updated = server.self.copyWith(
        user: server.self.user.copyWith(avatarHash: () => _avatarHash),
      );
      server.members[server.selfId] = updated;
      _emit(MemberUpserted(server.key, updated));
    }
  }

  @override
  Future<void> setServerIcon(String serverKey, String? path) async {
    final server = _server(serverKey);
    _require(server, Permissions.manageServer);
    await _latency();
    server.info = server.info.copyWith(
      iconHash: () => path?.hashCode.toRadixString(16).padLeft(64, '0'),
    );
    _emit(ServerInfoChanged(serverKey, server.info));
  }

  /// Pictures are not fetched here: a path to nothing shows initials.
  @override
  Future<String> avatarPath(String serverKey, String hash) async =>
      'mock-avatars/$hash.png';

  SelfPresence lastPresence = SelfPresence.online;

  @override
  Future<void> updatePresence(SelfPresence presence) async {
    lastPresence = presence;
    for (final server in _world.servers) {
      server.presences[server.selfId] = presence.shown;
      _emit(
        PresenceChanged(
          server.key,
          server.selfId,
          presence.shown,
          activity: server.activities[server.selfId],
        ),
      );
    }
  }

  // Invites and server ----------------------------------------------------------

  @override
  Future<Invite> createInvite(
    String serverKey, {
    Duration? expiresIn,
    int? maxUses,
    int? domainId,
  }) async {
    final server = _server(serverKey);
    _require(server, Permissions.createInvite);
    await _latency();
    final domain = domainId == null
        ? server.addresses.primary
        : server.addresses.domains
              .where((address) => address.domainId == domainId)
              .firstOrNull;
    if (domainId != null && domain == null) {
      throw const RepoException(
        RepoErrorKind.conflict,
        'That domain is not active.',
      );
    }
    const alphabet = 'abcdefghjkmnpqrstuvwxyz23456789';
    final code = List.generate(
      8,
      (_) => alphabet[_random.nextInt(alphabet.length)],
    ).join();
    final now = _clock();
    final invite = Invite(
      code: code,
      link: switch (domain) {
        final domain? when domain.trustedCertificate =>
          '${_linkStart(domain.host, domain.port)}/invite/$code',
        final domain? =>
          '${_linkStart(domain.host, domain.port)}/invite/$code'
              '#fp=${server.fingerprint}',
        null =>
          '${_linkStartOfKey(server.key)}/invite/$code'
              '#fp=${server.fingerprint}',
      },
      webLink: switch (domain) {
        final domain? when domain.port == 443 =>
          'https://${domain.host}/invite/$code',
        final domain? => 'https://${domain.display}/invite/$code',
        null => null,
      },
      domainId: domain?.domainId,
      createdBy: server.selfId,
      createdAt: now,
      maxUses: maxUses,
      expiresAt: expiresIn == null ? null : now.add(expiresIn),
    );
    server.invites.add(invite);
    return invite;
  }

  @override
  Future<List<Invite>> fetchInvites(String serverKey) async {
    final server = _server(serverKey);
    _require(server, Permissions.manageServer);
    await _latency();
    return List.of(server.invites);
  }

  @override
  Future<void> revokeInvite(String serverKey, String code) async {
    final server = _server(serverKey);
    await _latency();
    server.invites.removeWhere((invite) => invite.code == code);
  }

  @override
  Future<void> updateServer(
    String serverKey, {
    String? name,
    String? description,
    bool? openJoin,
  }) async {
    final server = _server(serverKey);
    _require(server, Permissions.manageServer);
    await _latency();
    server.info = server.info.copyWith(
      name: name?.trim(),
      description: description,
      openJoin: openJoin,
    );
    _emit(ServerInfoChanged(serverKey, server.info));
    _emit(const ServersChanged());
  }

  @override
  Future<void> updateVoiceSettings(
    String serverKey,
    VoiceSettings settings,
  ) async {
    final server = _server(serverKey);
    _require(server, Permissions.manageServer);
    await _latency();
    server.voiceSettings = settings;
    _emit(VoiceSettingsChanged(serverKey, settings));
    // As the server: the AFK channel's people can only listen.
    for (final MapEntry(key: channelId, value: participants)
        in server.voice.entries) {
      var changed = false;
      for (final (index, participant) in participants.indexed) {
        final next = _settled(server, channelId, participant);
        if (next == participant) continue;
        participants[index] = next;
        changed = true;
      }
      if (changed) {
        _emit(VoiceChanged(serverKey, channelId, List.of(participants)));
      }
    }
  }

  // Lavalink nodes ----------------------------------------------------------------

  LavalinkNodes _lavalink(MockServer server, LavalinkNodes nodes) {
    server.lavalink = nodes;
    return nodes;
  }

  /// Tells whoever watches, and keeps it.
  void _lavalinkNode(MockServer server, LavalinkNode node) {
    _lavalink(server, server.lavalink.withNode(node));
    _emit(
      LavalinkNodeChanged(
        server.key,
        nodeId: node.id,
        node: node,
        channelsPlaying: server.lavalink.channelsPlaying,
      ),
    );
  }

  void _lavalinkEvent(MockServer server, LavalinkEventKind kind, String text) {
    final nodeEvent = LavalinkNodeEvent(
      nodeId: 0,
      kind: kind,
      text: text,
      at: _clock(),
    );
    _lavalink(server, server.lavalink.withEvent(nodeEvent));
    _emit(LavalinkNodeEventReceived(server.key, nodeEvent));
  }

  /// Why a mock node cannot be reached: "unreachable" in the host, or the
  /// password "wrong".
  String? _lavalinkProblem(LavalinkNodeSettings settings, String password) {
    if (settings.host.contains('unreachable')) {
      return 'Nothing is listening on ${settings.address}: check the port, '
          'and that Lavalink is running';
    }
    if (password == 'wrong') return 'Lavalink refused the password';
    return null;
  }

  /// Connects a mock node a moment later.
  void _connectLavalink(MockServer server, int id) {
    _later(const Duration(milliseconds: 600), () {
      final node = server.lavalink.node(id);
      if (node == null || !node.settings.enabled) return;
      final problem = _lavalinkProblem(
        node.settings,
        server.lavalinkPasswords[id] ?? '',
      );
      final name = node.settings.name;
      if (problem != null) {
        _lavalinkNode(
          server,
          LavalinkNode(
            id: id,
            settings: node.settings,
            draining: node.draining,
            health: LavalinkHealth.unavailable,
            reason: problem,
            lastError: problem,
          ),
        );
        _lavalinkEvent(
          server,
          LavalinkEventKind.disconnected,
          '$name is unavailable: $problem',
        );
        return;
      }
      _lavalinkNode(
        server,
        LavalinkNode(
          id: id,
          settings: node.settings,
          draining: node.draining,
          health: node.draining
              ? LavalinkHealth.draining
              : LavalinkHealth.healthy,
          version: '4.2.2',
          sources: const ['youtube', 'soundcloud', 'bandcamp'],
          plugins: const ['youtube-plugin 1.13.3'],
          cpuPercent: 6 + _random.nextInt(10),
          pingMs: 18 + _random.nextInt(30),
          connectedSince: _clock(),
        ),
      );
      _lavalinkEvent(
        server,
        LavalinkEventKind.connected,
        '$name connected (Lavalink 4.2.2)',
      );
    });
  }

  @override
  Future<LavalinkNodes> lavalinkNodes(
    String serverKey, {
    required bool watch,
  }) async {
    final server = _server(serverKey);
    _require(server, Permissions.manageServer);
    if (watch) await _latency(60);
    return server.lavalink;
  }

  @override
  Future<LavalinkNodes> createLavalinkNode(
    String serverKey,
    LavalinkNodeSettings settings,
    String password,
  ) async {
    final server = _server(serverKey);
    _require(server, Permissions.manageServer);
    await _latency();
    _checkLavalink(settings);
    if (password.isEmpty) {
      throw const RepoException(
        RepoErrorKind.invalidArgument,
        "the password is Lavalink's server.password, up to 512 characters",
      );
    }
    if (server.lavalink.nodes.length >= maxLavalinkNodes) {
      throw const RepoException(
        RepoErrorKind.invalidArgument,
        'a server has at most 20 Lavalink nodes',
      );
    }
    final id = _world.ids.at(_clock());
    server.lavalinkPasswords[id] = password;
    final node = LavalinkNode(
      id: id,
      settings: settings,
      health: settings.enabled
          ? LavalinkHealth.connecting
          : LavalinkHealth.disabled,
    );
    _lavalinkNode(server, node);
    if (settings.enabled) _connectLavalink(server, id);
    return server.lavalink;
  }

  void _checkLavalink(LavalinkNodeSettings settings) {
    final host = settings.host;
    if (settings.name.trim().isEmpty) {
      throw const RepoException(
        RepoErrorKind.invalidArgument,
        'a node needs a name of up to 64 characters',
      );
    }
    if (host.isEmpty || host.contains('/') || host.contains(' ')) {
      throw const RepoException(
        RepoErrorKind.invalidArgument,
        'the host is a name like lavalink.example.com or an IP address, '
        'without http:// or a path',
      );
    }
    if (settings.port < 1 || settings.port > 65535) {
      throw const RepoException(
        RepoErrorKind.invalidArgument,
        'the port is a number from 1 to 65535',
      );
    }
  }

  @override
  Future<LavalinkNodes> updateLavalinkNode(
    String serverKey,
    int nodeId,
    LavalinkNodeChanges changes,
  ) async {
    final server = _server(serverKey);
    _require(server, Permissions.manageServer);
    await _latency();
    final old = server.lavalink.node(nodeId);
    if (old == null) {
      throw const RepoException(RepoErrorKind.notFound, 'Unknown node.');
    }
    final settings = changes.settings ?? old.settings;
    _checkLavalink(settings);
    if (changes.password case final password?) {
      server.lavalinkPasswords[nodeId] = password;
    }
    final draining = changes.draining ?? old.draining;
    final reconnect =
        changes.password != null ||
        settings.host != old.settings.host ||
        settings.port != old.settings.port ||
        settings.secure != old.settings.secure ||
        (settings.enabled && !old.settings.enabled);
    final health = switch ((settings.enabled, draining, reconnect)) {
      (false, _, _) => LavalinkHealth.disabled,
      (true, _, true) => LavalinkHealth.connecting,
      (true, true, false) when old.health.isUp => LavalinkHealth.draining,
      (true, false, false) when old.health == LavalinkHealth.draining =>
        LavalinkHealth.healthy,
      _ => old.health,
    };
    _lavalinkNode(
      server,
      LavalinkNode(
        id: nodeId,
        settings: settings,
        draining: draining,
        health: health,
        reason: reconnect ? '' : old.reason,
        version: old.version,
        sources: old.sources,
        plugins: old.plugins,
        channels: old.channels,
        cpuPercent: old.cpuPercent,
        pingMs: old.pingMs,
        lastError: old.lastError,
        connectedSince: health.isUp ? old.connectedSince : null,
      ),
    );
    if (reconnect && settings.enabled) _connectLavalink(server, nodeId);
    return server.lavalink;
  }

  @override
  Future<LavalinkNodes> deleteLavalinkNode(String serverKey, int nodeId) async {
    final server = _server(serverKey);
    _require(server, Permissions.manageServer);
    await _latency();
    server.lavalinkPasswords.remove(nodeId);
    _lavalink(server, server.lavalink.without(nodeId));
    _emit(
      LavalinkNodeChanged(
        server.key,
        nodeId: nodeId,
        node: null,
        channelsPlaying: server.lavalink.channelsPlaying,
      ),
    );
    return server.lavalink;
  }

  @override
  Future<void> testLavalinkNode(String serverKey, int nodeId) async {
    final server = _server(serverKey);
    _require(server, Permissions.manageServer);
    final node = server.lavalink.node(nodeId);
    if (node == null) {
      throw const RepoException(RepoErrorKind.notFound, 'Unknown node.');
    }
    await _latency(40);
    final problem = _lavalinkProblem(
      node.settings,
      server.lavalinkPasswords[nodeId] ?? '',
    );
    final bridge = server.lavalink.bridge;
    final outcomes = <(LavalinkTestStepState, String)>[
      if (problem != null)
        (LavalinkTestStepState.failed, problem)
      else ...[
        (
          LavalinkTestStepState.passed,
          'Lavalink 4.2.2 · sources: youtube, soundcloud, bandcamp',
        ),
        (LavalinkTestStepState.passed, 'Lavalink is ready for players'),
        (
          LavalinkTestStepState.passed,
          'Lavalink signed in at ${bridge.url} and reached the audio port '
              'from ${node.settings.host}',
        ),
      ],
    ];
    var steps = LavalinkTestProgress.started(nodeId).steps;
    void send({bool done = false}) => _emit(
      LavalinkTestProgressed(
        server.key,
        LavalinkTestProgress(nodeId: nodeId, steps: steps, done: done),
      ),
    );
    for (final (index, (state, detail)) in outcomes.indexed) {
      _later(Duration(milliseconds: 300 + 500 * index), () {
        steps = [
          for (final (at, step) in steps.indexed)
            at == index
                ? LavalinkTestStep(
                    kind: step.kind,
                    state: state,
                    detail: detail,
                  )
                : at > index && state == LavalinkTestStepState.failed
                ? LavalinkTestStep(
                    kind: step.kind,
                    state: LavalinkTestStepState.skipped,
                  )
                : at == index + 1
                ? LavalinkTestStep(
                    kind: step.kind,
                    state: LavalinkTestStepState.running,
                  )
                : step,
        ];
        send(done: index == outcomes.length - 1);
      });
    }
  }

  @override
  Future<LavalinkNodes> moveLavalinkPlayers(
    String serverKey,
    int fromNodeId, {
    int? toNodeId,
  }) async {
    final server = _server(serverKey);
    _require(server, Permissions.manageServer);
    await _latency();
    final from = server.lavalink.node(fromNodeId);
    if (from == null) {
      throw const RepoException(RepoErrorKind.notFound, 'Unknown node.');
    }
    final targets = server.lavalink.nodes
        .where(
          (node) =>
              node.id != fromNodeId &&
              node.health == LavalinkHealth.healthy &&
              (toNodeId == null || node.id == toNodeId),
        )
        .toList();
    if (from.channels == 0 || targets.isEmpty) return server.lavalink;
    final to = targets.first;
    final count = from.channels;
    _lavalinkNode(server, from.copyWithChannels(0));
    _lavalinkNode(server, to.copyWithChannels(to.channels + count));
    _lavalinkEvent(
      server,
      LavalinkEventKind.moved,
      'Moved ${count == 1 ? '1 channel' : '$count channels'} from '
      '${from.settings.name} to ${to.settings.name}',
    );
    return server.lavalink;
  }

  /// Has a mock node play for [channels] channels, as if members played
  /// music there.
  @visibleForTesting
  void debugSetLavalinkChannels(String serverKey, int nodeId, int channels) {
    final server = _server(serverKey);
    final node = server.lavalink.node(nodeId);
    if (node != null) _lavalinkNode(server, node.copyWithChannels(channels));
  }

  // Music --------------------------------------------------------------------------

  /// Fills a channel's queue with [count] tracks at once, for load checks.
  @visibleForTesting
  void debugFillQueue(String serverKey, int channelId, int count) {
    final server = _server(serverKey);
    final music = _musicOf(server);
    _musicChanged(
      server,
      music.enqueue(channelId, server.selfId, music.debugResults(count)),
    );
  }

  /// As if the server's music were set up or not (a node added).
  @visibleForTesting
  void debugSetMusicConfigured(String serverKey, {required bool configured}) {
    final server = _server(serverKey);
    server.music = server.music.copyWith(configured: configured);
    _emit(MusicSettingsChanged(server.key, server.music));
    _emit(CommandsChanged(server.key, server.availableCommands));
  }

  @override
  Future<MusicSettings> musicSettings(String serverKey) async {
    final server = _server(serverKey);
    await _latency(40);
    return server.music;
  }

  @override
  Future<MusicSettings> updateMusicSettings(
    String serverKey,
    MusicSettings before,
    MusicSettings after,
  ) async {
    final server = _server(serverKey);
    _require(server, Permissions.musicManage);
    await _latency();
    if (!after.allows(after.defaultSource)) {
      throw const RepoException(
        RepoErrorKind.invalidArgument,
        'the default source must be one of the enabled sources',
      );
    }
    server.music = after;
    _emit(MusicSettingsChanged(server.key, after));
    return after;
  }

  List<MusicBlock> _blocks(MockServer server) =>
      server.musicBlocks.values.toList()..sort((a, b) => a.at.compareTo(b.at));

  MockMusic _musicOf(MockServer server) =>
      _music.putIfAbsent(server.key, () => MockMusic(_clock));

  /// As the server checks a member acting on a channel's music.
  void _musicAct(MockServer server, int channelId, Permissions needed) {
    if (!server.music.configured || !server.music.enabled) {
      throw const RepoException(
        RepoErrorKind.musicUnavailable,
        "Music isn't set up on this server",
      );
    }
    if (server.musicBlocks.containsKey(server.selfId)) {
      throw const RepoException(
        RepoErrorKind.forbidden,
        "You're blocked from music on this server",
      );
    }
    final held = server.selfChannelPermissions[channelId] ?? Permissions.none;
    final connected = _calls[server.key] == channelId;
    if (!connected && !held.has(Permissions.musicManage)) {
      throw const RepoException(
        RepoErrorKind.forbidden,
        'Join the voice channel to control its music',
      );
    }
    _require(server, needed, channelId);
  }

  /// Tells the channel's listeners, and everyone the now-playing card.
  MusicSession _musicChanged(
    MockServer server,
    MusicSession session, {
    String? notice,
  }) {
    _emit(MusicSessionChanged(server.key, session));
    final now = session.nowPlaying;
    final card = now == null
        ? null
        : MusicNowPlaying(
            channelId: session.channelId,
            title: now.track.title,
            artist: now.track.artist,
            artworkId: now.track.artworkId,
            playing: session.playing,
            sourceName: now.track.sourceName,
          );
    if (_nowPlaying[(server.key, session.channelId)] != card) {
      _nowPlaying[(server.key, session.channelId)] = card;
      _emit(
        MusicNowPlayingChanged(
          server.key,
          channelId: session.channelId,
          nowPlaying: card,
        ),
      );
    }
    if (notice != null) {
      _emit(
        MusicNoticeReceived(
          server.key,
          MusicNotice(channelId: session.channelId, text: notice, at: _clock()),
        ),
      );
    }
    _musicTicking();
    return session;
  }

  /// Plays on to the next track when one ends, while something plays.
  void _musicTicking() {
    if (!simulateLife || _musicTick != null) return;
    _musicTick = Timer.periodic(const Duration(seconds: 1), (_) {
      for (final MapEntry(key: serverKey, value: music) in _music.entries) {
        final server = _world.servers.where((s) => s.key == serverKey);
        for (final session in music.finishEnded()) {
          if (server.isNotEmpty) _musicChanged(server.first, session);
        }
      }
    });
  }

  String _selfName(MockServer server) =>
      server.members[server.selfId]?.displayName ?? 'You';

  @override
  Future<MusicSearchResults> musicSearch(
    String serverKey,
    int channelId,
    String query, {
    String source = '',
  }) async {
    final server = _server(serverKey);
    _musicAct(server, channelId, Permissions.musicAdd);
    await _latency(200);
    if (query.trim().isEmpty || query.length > 200) {
      throw const RepoException(
        RepoErrorKind.invalidArgument,
        'a search is 1 to 200 characters',
      );
    }
    final music = _musicOf(server);
    final local = music.searchSongs(query);
    if (!server.music.hasNodes) return MusicSearchResults(results: local);
    final found = music.search(
      query,
      source.isEmpty ? server.music.defaultSource : source,
    );
    if (found.playlist != null) return found;
    return MusicSearchResults(results: [...found.results, ...local]);
  }

  /// Song uploads cancelled, by upload id.
  final _cancelledSongs = <String>{};

  @override
  Future<void> musicUploadSong(
    String serverKey,
    int channelId, {
    required String uploadId,
    required String path,
    bool playNow = false,
  }) async {
    final server = _server(serverKey);
    _musicAct(server, channelId, Permissions.musicAdd);
    final music = _musicOf(server);
    final filename = path.split(RegExp(r'[/\\]')).last;
    const size = 4 * 1024 * 1024;
    void progress(UploadPhase phase, int sent, {String? error}) => _emit(
      MusicUploadEvent(
        serverKey,
        channelId: channelId,
        uploadId: uploadId,
        filename: filename,
        sentBytes: sent,
        totalBytes: size,
        phase: phase,
        error: error,
      ),
    );
    Never fail(RepoException error) {
      progress(UploadPhase.failed, 0, error: error.message);
      throw error;
    }

    void stopIfCancelled() {
      if (!_cancelledSongs.remove(uploadId)) return;
      progress(UploadPhase.cancelled, 0);
      throw const RepoException(RepoErrorKind.cancelled, 'Cancelled');
    }

    progress(UploadPhase.preparing, 0);
    await _latency(40);
    stopIfCancelled();
    var song = music.songAt(path);
    if (song == null) {
      if (!isSongFile(path)) {
        fail(
          const RepoException(
            RepoErrorKind.invalidArgument,
            'The music player takes MP3, FLAC, M4A, AAC, Ogg and WAV files',
          ),
        );
      }
      try {
        _require(server, Permissions.attachFiles, channelId);
      } on RepoException catch (error) {
        fail(error);
      }
      for (final part in [1, 2]) {
        await _latency(60);
        stopIfCancelled();
        progress(UploadPhase.uploading, size * part ~/ 2);
      }
      progress(UploadPhase.processing, size);
      await _latency(40);
      song = music.addSong(path, server.selfId, _clock());
    }
    await musicEnqueue(
      serverKey,
      channelId,
      [music.localResult(song).id],
      placement: playNow ? MusicPlacement.now : MusicPlacement.end,
    );
    progress(UploadPhase.done, size);
  }

  @override
  void musicCancelSong(String serverKey, String uploadId) =>
      _cancelledSongs.add(uploadId);

  @override
  Future<void> removeLocalSong(String serverKey, int songId) async {
    final server = _server(serverKey);
    await _latency(40);
    _musicOf(server).removeSong(songId);
  }

  @override
  Future<List<LocalSong>> fetchLocalSongs(
    String serverKey, {
    String query = '',
    int? beforeId,
  }) async {
    final server = _server(serverKey);
    _require(server, Permissions.administrator);
    await _latency(40);
    final words = query.toLowerCase().split(' ').where((w) => w.isNotEmpty);
    return [
      for (final song in _musicOf(server).songs.values.toList().reversed)
        if ((beforeId == null || song.id < beforeId) &&
            words.every(
              (word) => '${song.title} ${song.artist} ${song.filename}'
                  .toLowerCase()
                  .contains(word),
            ))
          song,
    ];
  }

  @override
  Future<MusicSession> musicSubscribe(String serverKey, int channelId) async {
    final server = _server(serverKey);
    await _latency(40);
    return _musicOf(server).session(channelId);
  }

  @override
  Future<void> musicUnsubscribe(String serverKey, int channelId) async {}

  @override
  Future<MusicSession> musicEnqueue(
    String serverKey,
    int channelId,
    List<String> resultIds, {
    List<String> historyItemIds = const [],
    String? beforeItemId,
    MusicPlacement placement = MusicPlacement.end,
  }) async {
    final server = _server(serverKey);
    _musicAct(server, channelId, Permissions.musicAdd);
    if (placement != MusicPlacement.end || beforeItemId != null) {
      _require(server, Permissions.musicManageQueue, channelId);
    }
    await _latency();
    final session = _musicOf(server).enqueue(
      channelId,
      server.selfId,
      resultIds,
      historyItemIds: historyItemIds,
      beforeItemId: beforeItemId,
      placement: placement,
    );
    final count = resultIds.length + historyItemIds.length;
    return _musicChanged(
      server,
      session,
      notice: count == 1
          ? '${_selfName(server)} added '
                "'${session.queue.lastOrNull?.track.title ?? session.nowPlaying?.track.title}'"
          : '${_selfName(server)} added $count tracks',
    );
  }

  Future<MusicSession> _musicControl(
    String serverKey,
    int channelId,
    Permissions needed,
    void Function(MockPlayer player) change,
  ) async {
    final server = _server(serverKey);
    _musicAct(server, channelId, needed);
    await _latency(60);
    return _musicChanged(server, _musicOf(server).update(channelId, change));
  }

  @override
  Future<MusicSession> musicPause(
    String serverKey,
    int channelId, {
    required bool paused,
  }) => _musicControl(
    serverKey,
    channelId,
    Permissions.musicControl,
    (player) => player.setPaused(paused),
  );

  @override
  Future<MusicSession> musicSkip(
    String serverKey,
    int channelId, {
    required bool forward,
    String? expectedItemId,
  }) => _musicControl(serverKey, channelId, Permissions.musicControl, (player) {
    player.expect(expectedItemId);
    forward ? player.next() : player.previous();
  });

  @override
  Future<MusicSession> musicVoteSkip(
    String serverKey,
    int channelId, {
    required String expectedItemId,
  }) => _musicControl(serverKey, channelId, Permissions.none, (player) {
    player.voteSkip(_server(serverKey).selfId, expectedItemId);
  });

  @override
  Future<MusicSession> musicSeek(
    String serverKey,
    int channelId,
    Duration position, {
    String? expectedItemId,
  }) => _musicControl(serverKey, channelId, Permissions.musicControl, (player) {
    player.expect(expectedItemId);
    player.seek(position);
  });

  @override
  Future<MusicSession> musicStop(String serverKey, int channelId) =>
      _musicControl(
        serverKey,
        channelId,
        Permissions.musicManage,
        (player) => player.stop(),
      );

  @override
  Future<MusicSession> musicSetMode(
    String serverKey,
    int channelId, {
    MusicRepeat? repeat,
    bool? shuffle,
  }) => _musicControl(
    serverKey,
    channelId,
    Permissions.musicControl,
    (player) => player.setMode(repeat: repeat, shuffle: shuffle),
  );

  @override
  Future<MusicSession> musicMove(
    String serverKey,
    int channelId,
    String itemId, {
    String? beforeItemId,
  }) => _musicControl(
    serverKey,
    channelId,
    Permissions.musicManageQueue,
    (player) => player.move(itemId, beforeItemId),
  );

  @override
  Future<MusicSession> musicRemove(
    String serverKey,
    int channelId,
    List<String> itemIds,
  ) => _musicControl(
    serverKey,
    channelId,
    Permissions.musicAdd,
    (player) => player.remove(itemIds),
  );

  @override
  Future<MusicSession> musicClear(String serverKey, int channelId) =>
      _musicControl(
        serverKey,
        channelId,
        Permissions.musicManageQueue,
        (player) => player.clear(),
      );

  // Commands -------------------------------------------------------------------

  /// Commands the mock ran, by name, for tests.
  final List<String> commandsRun = [];

  /// Each run's source and each autocomplete's, for tests.
  final List<String> commandSources = [];
  final List<String> autocompleteSources = [];

  @override
  Future<CommandOutcome> executeCommand(
    String serverKey,
    int channelId,
    String name,
    Map<String, String> options, {
    required String nonce,
    String source = '',
  }) async {
    final server = _server(serverKey);
    _require(server, Permissions.sendMessages, channelId);
    final available = server.availableCommands;
    final spec = available.find(name, source: source);
    if (spec == null) {
      final twoPlugins =
          source.isEmpty &&
          available.commands.where((each) => each.matches(name)).length > 1;
      throw RepoException(
        RepoErrorKind.notFound,
        twoPlugins
            ? 'Two commands are called /$name. Pick one from the list.'
            : '/$name isn\'t a command here',
      );
    }
    if (!spec.allowedIn(channelId)) {
      throw RepoException(
        RepoErrorKind.forbidden,
        '/${spec.name} can\'t be used in this channel',
      );
    }
    commandsRun.add(spec.name);
    commandSources.add(source);
    if (spec.pluginId != null) {
      _emit(
        EphemeralMessageReceived(
          serverKey,
          EphemeralNote(
            channelId: channelId,
            nonce: nonce,
            content: 'Done',
            at: _clock(),
          ),
        ),
      );
      return (messageId: null, ephemeral: true);
    }
    final voice = _calls[serverKey];
    final reply = voice == null
        ? (false, 'Join a voice channel to use music commands')
        : await _runMusicCommand(server, voice, spec.name, options);
    final (public, text) = reply;
    if (public && server.commands.resultsPublic) {
      final now = _clock();
      final message = Message(
        id: _world.ids.at(now),
        channelId: channelId,
        authorId: server.selfId,
        content: text,
        createdAt: now,
        command: spec.name,
      );
      _history(server, channelId).add(message);
      _emit(MessageCreated(serverKey, message));
      return (messageId: message.id, ephemeral: false);
    }
    _emit(
      EphemeralMessageReceived(
        serverKey,
        EphemeralNote(
          channelId: channelId,
          nonce: nonce,
          content: text,
          at: _clock(),
        ),
      ),
    );
    return (messageId: null, ephemeral: true);
  }

  /// (public, what it says).
  Future<(bool, String)> _runMusicCommand(
    MockServer server,
    int channelId,
    String name,
    Map<String, String> options,
  ) async {
    final where = server.channels[channelId]?.name ?? 'the channel';
    final key = server.key;
    String line(MusicQueueItem item) =>
        '*${item.track.title}* — ${item.track.artist}';
    switch (name) {
      case 'play':
        final query = options['query'] ?? '';
        final found = await musicSearch(key, channelId, query);
        if (found.results.isEmpty) return (false, 'Nothing found for “$query”');
        final next = options['next'] == 'yes';
        final session = await musicEnqueue(key, channelId, [
          found.results.first.id,
        ], placement: next ? MusicPlacement.next : MusicPlacement.end);
        final added = [?session.nowPlaying, ...session.queue].lastWhere(
          (item) => item.track.title == found.results.first.track.title,
        );
        return (true, 'Added ${line(added)} to the queue in $where');
      case 'pause' || 'resume':
        await musicPause(key, channelId, paused: name == 'pause');
        return (
          true,
          '${name == 'pause' ? 'Paused' : 'Resumed'} the music in $where',
        );
      case 'skip':
        await musicSkip(key, channelId, forward: true);
        return (true, 'Skipped in $where');
      case 'stop':
        await musicStop(key, channelId);
        return (true, 'Stopped the music in $where');
      case 'clear':
        await musicClear(key, channelId);
        return (true, 'Cleared the queue in $where');
      case 'nowplaying' || 'queue':
        final session = _musicOf(server).session(channelId);
        final now = session.nowPlaying;
        return (
          false,
          now == null
              ? 'Nothing is playing in $where'
              : 'Now playing in $where: ${line(now)}',
        );
      default:
        return (false, '/$name did nothing here');
    }
  }

  @override
  Future<List<CommandChoice>> autocompleteCommand(
    String serverKey,
    int channelId,
    String name,
    String option,
    String value, {
    String source = '',
  }) async {
    autocompleteSources.add(source);
    if (source.isNotEmpty) {
      return [CommandChoice(name: 'From plugin', value: value)];
    }
    final server = _server(serverKey);
    if (name != 'play' ||
        option != 'query' ||
        value.trim().length < 2 ||
        !_calls.containsKey(serverKey)) {
      return const [];
    }
    final found = _musicOf(server).search(value, server.music.defaultSource);
    await _latency(60);
    return [
      for (final result in found.results)
        CommandChoice(
          name:
              '${result.track.title} — ${result.track.artist} · '
              '${formatTrackTime(result.track.duration)}',
          value: result.id,
          artworkId: result.track.artworkId,
        ),
    ];
  }

  @override
  Future<CommandList> commandSettings(String serverKey) async {
    final server = _server(serverKey);
    _require(server, Permissions.manageServer);
    await _latency(40);
    return server.commands;
  }

  @override
  Future<CommandList> updateCommandSettings(
    String serverKey, {
    String name = '',
    String source = '',
    bool? enabled,
    List<int>? channelIds,
    bool? resultsPublic,
  }) async {
    final server = _server(serverKey);
    _require(server, Permissions.manageServer);
    await _latency();
    server.commands = CommandList(
      commands: [
        for (final spec in server.commands.commands)
          spec.name == name && spec.source == source
              ? spec.copyWith(enabled: enabled, channelIds: channelIds)
              : spec,
      ],
      resultsPublic: resultsPublic ?? server.commands.resultsPublic,
    );
    _emit(CommandsChanged(serverKey, server.availableCommands));
    return server.commands;
  }

  /// What the app last set, for tests.
  MusicListening musicListening = const MusicListening();

  @override
  void setMusicListening(MusicListening listening) =>
      musicListening = listening;

  @override
  Future<String?> musicArtwork(
    String serverKey,
    String artworkId,
    int size,
  ) async => null;

  @override
  Future<List<MusicBlock>> musicBlocks(String serverKey) async {
    final server = _server(serverKey);
    _require(server, Permissions.musicManage);
    await _latency(40);
    return _blocks(server);
  }

  @override
  Future<List<MusicBlock>> blockFromMusic(
    String serverKey,
    int userId, {
    required bool blocked,
    String reason = '',
  }) async {
    final server = _server(serverKey);
    _require(server, Permissions.musicManage);
    await _latency();
    if (!server.members.containsKey(userId)) {
      throw const RepoException(RepoErrorKind.notFound, 'Unknown member.');
    }
    if (blocked) {
      server.musicBlocks[userId] = MusicBlock(
        userId: userId,
        reason: reason.trim(),
        blockedBy: server.selfId,
        at: _clock(),
      );
    } else {
      server.musicBlocks.remove(userId);
    }
    return _blocks(server);
  }

  // Domains & network -------------------------------------------------------------

  void _requireOwner(MockServer server) {
    if (server.info.ownerId != server.selfId) {
      throw const RepoException(
        RepoErrorKind.forbidden,
        "Only the server's owner manages its domains and network.",
      );
    }
  }

  /// Saves the network and tells whoever watches it.
  NetworkInfo _network(MockServer server, NetworkInfo network) {
    server.network = network;
    _emit(NetworkStatusChanged(server.key, network));
    return network;
  }

  @override
  Future<NetworkInfo> watchNetwork(
    String serverKey, {
    required bool watch,
  }) async {
    final server = _server(serverKey);
    _requireOwner(server);
    // Stopping is fire and forget: nobody waits on it.
    if (watch) await _latency(60);
    return server.network;
  }

  @override
  Future<NetworkInfo> setPublicAddress(
    String serverKey, {
    required bool autoDetect,
    String overrideIpv4 = '',
    String overrideIpv6 = '',
  }) async {
    final server = _server(serverKey);
    _requireOwner(server);
    await _latency();
    final old = server.network;
    final address = old.publicAddress;
    return _network(
      server,
      NetworkInfo(
        publicAddress: PublicAddress(
          ipv4: overrideIpv4.isNotEmpty ? overrideIpv4 : address.detectedIpv4,
          ipv6: overrideIpv6.isNotEmpty ? overrideIpv6 : address.detectedIpv6,
          detectedIpv4: address.detectedIpv4,
          detectedIpv6: address.detectedIpv6,
          overrideIpv4: overrideIpv4,
          overrideIpv6: overrideIpv6,
          autoDetect: autoDetect,
          detectedAt: address.detectedAt,
          hasIpv6: address.hasIpv6,
        ),
        ports: old.ports,
        settings: old.settings,
        listeningPort: old.listeningPort,
        nextMainPort: old.nextMainPort,
        domains: old.domains,
        dnsProviders: old.dnsProviders,
        acme: old.acme,
        tunnel: old.tunnel,
      ),
    );
  }

  @override
  Future<NetworkInfo> detectPublicAddress(String serverKey) async {
    final server = _server(serverKey);
    _requireOwner(server);
    await _latency(600);
    final old = server.network;
    final address = old.publicAddress;
    return _network(
      server,
      NetworkInfo(
        publicAddress: PublicAddress(
          ipv4: address.overrideIpv4.isNotEmpty
              ? address.overrideIpv4
              : address.detectedIpv4,
          ipv6: address.ipv6,
          detectedIpv4: address.detectedIpv4,
          detectedIpv6: address.detectedIpv6,
          overrideIpv4: address.overrideIpv4,
          overrideIpv6: address.overrideIpv6,
          autoDetect: address.autoDetect,
          detectedAt: clock.now(),
          hasIpv6: address.hasIpv6,
        ),
        ports: old.ports,
        settings: old.settings,
        listeningPort: old.listeningPort,
        nextMainPort: old.nextMainPort,
        domains: old.domains,
        dnsProviders: old.dnsProviders,
        acme: old.acme,
        tunnel: old.tunnel,
      ),
    );
  }

  /// Replaces the domains, keeps the addresses in step, and tells whom it
  /// concerns.
  NetworkInfo _domains(MockServer server, List<Domain> domains) {
    final old = server.network;
    final active = [
      for (final domain in domains)
        if (domain.primary && domain.active) domain,
      for (final domain in domains)
        if (domain.active && !domain.primary) domain,
    ];
    ConnectAddress address(Domain domain) => ConnectAddress(
      host: domain.hostname,
      port: domain.publicPort,
      trustedCertificate: domain.trustedCertificate,
      domainId: domain.id,
    );
    final addresses = ServerAddresses(
      primary: active.isNotEmpty && active.first.primary
          ? address(active.first)
          : null,
      domains: [for (final domain in active) address(domain)],
      ip: old.publicAddress.ipv4.isEmpty
          ? null
          : ConnectAddress(
              host: old.publicAddress.ipv4,
              port: old.listeningPort,
            ),
    );
    if (addresses != server.addresses) {
      server.addresses = addresses;
      _emit(ServerAddressesChanged(server.key, addresses));
    }
    return _network(
      server,
      NetworkInfo(
        publicAddress: old.publicAddress,
        ports: old.ports,
        settings: old.settings,
        listeningPort: old.listeningPort,
        nextMainPort: old.nextMainPort,
        upnpGateway: old.upnpGateway,
        upnpExternalIp: old.upnpExternalIp,
        upnpError: old.upnpError,
        domains: domains,
        dnsProviders: old.dnsProviders,
        acme: old.acme,
        tunnel: old.tunnel,
      ),
    );
  }

  Domain _domain(MockServer server, int id) =>
      server.network.domains.where((domain) => domain.id == id).firstOrNull ??
      (throw const RepoException(RepoErrorKind.notFound, 'No such domain.'));

  @override
  Future<NetworkInfo> addDomain(
    String serverKey, {
    required String hostname,
    required DomainKind kind,
    int? publicPort,
  }) async {
    final server = _server(serverKey);
    _requireOwner(server);
    await _latency();
    final name = hostname.trim().toLowerCase();
    if (!RegExp(r'^([a-z0-9-]+\.)+[a-z]{2,}$').hasMatch(name)) {
      throw RepoException(
        RepoErrorKind.invalidArgument,
        '${hostname.trim()} is not a domain name on the internet.',
      );
    }
    final domains = server.network.domains;
    if (domains.any((domain) => domain.hostname == name)) {
      throw RepoException(RepoErrorKind.conflict, '$name is already added.');
    }
    if (domains.length >= 20) {
      throw const RepoException(
        RepoErrorKind.conflict,
        'A server has at most 20 domains.',
      );
    }
    final domain = Domain(
      id: _random.nextInt(1 << 30) + 1,
      hostname: name,
      kind: kind,
      publicPort:
          publicPort ?? (kind.behindProxy ? 443 : server.network.listeningPort),
      trustedCertificate: kind.behindProxy,
    );
    return _domains(server, [...domains, domain]);
  }

  @override
  Future<NetworkInfo> updateDomain(
    String serverKey,
    int domainId,
    DomainUpdate update,
  ) async {
    final server = _server(serverKey);
    _requireOwner(server);
    await _latency();
    var domain = _domain(server, domainId);
    var domains = server.network.domains;
    if (update.confirm) {
      domain = _with(
        domain,
        status: DomainStatus.verified,
        lastCheck: DomainCheck(
          result: CheckResult.confirmedByOwner,
          message: 'Confirmed by the owner.',
          checkedAt: _clock(),
        ),
      );
    }
    final primary = update.primary ?? false;
    if ((update.active ?? false) || primary) {
      if (!domain.wasVerified) {
        throw const RepoException(
          RepoErrorKind.conflict,
          'Check the domain first: only verified domains can be used.',
        );
      }
      domain = _with(domain, active: true);
    }
    if (update.active == false) {
      if (domain.primary && domains.where((d) => d.active).length > 1) {
        throw const RepoException(
          RepoErrorKind.conflict,
          'Make another domain the primary before turning this one off.',
        );
      }
      domain = _with(
        domain,
        active: false,
        primary: false,
        deactivatedAt: _clock(),
      );
    }
    if (update.publicPort case final port?) {
      domain = _with(domain, publicPort: port);
    }
    domains = [
      for (final other in domains)
        if (other.id == domain.id)
          primary ? _with(domain, primary: true) : domain
        else if (primary)
          _with(other, primary: false)
        else
          other,
    ];
    return _domains(server, _withPrimary(domains));
  }

  /// One active domain is the primary, while any is active.
  List<Domain> _withPrimary(List<Domain> domains) {
    if (domains.any((d) => d.active && d.primary)) return domains;
    final first = domains.where((d) => d.active).firstOrNull;
    return [
      for (final domain in domains)
        domain == first ? _with(domain, primary: true) : domain,
    ];
  }

  @override
  Future<NetworkInfo> deleteDomain(String serverKey, int domainId) async {
    final server = _server(serverKey);
    _requireOwner(server);
    await _latency();
    final domain = _domain(server, domainId);
    final domains = server.network.domains;
    if (domain.primary && domains.where((d) => d.active).length > 1) {
      throw const RepoException(
        RepoErrorKind.conflict,
        'Make another domain the primary before deleting this one.',
      );
    }
    server.domainChecks.remove(domainId);
    return _domains(
      server,
      _withPrimary([
        for (final other in domains)
          if (other.id != domainId) other,
      ]),
    );
  }

  /// Names starting with "wrong" point elsewhere; the rest pass.
  @override
  Future<NetworkInfo> checkDomain(String serverKey, int domainId) async {
    final server = _server(serverKey);
    _requireOwner(server);
    await _latency(60);
    final domain = _domain(server, domainId);
    final info = _domains(server, [
      for (final other in server.network.domains)
        other.id == domainId ? _with(other, checking: true) : other,
    ]);
    _later(const Duration(milliseconds: 900), () {
      final passed = !domain.hostname.startsWith('wrong');
      final check = DomainCheck(
        result: passed ? CheckResult.verified : CheckResult.pointsElsewhere,
        message: passed
            ? 'It points to this server.'
            : 'It points to 198.51.100.1, not this server '
                  '(${server.network.publicAddress.ipv4}).',
        found: [passed ? server.network.publicAddress.ipv4 : '198.51.100.1'],
        checkedAt: _clock(),
      );
      server.domainChecks[domainId] = [
        check,
        ...?server.domainChecks[domainId],
      ].take(10).toList();
      final first = passed && !server.network.domains.any((d) => d.active);
      final current = _domain(server, domainId);
      _domains(server, [
        for (final other in server.network.domains)
          if (other.id == domainId)
            _with(
              current,
              checking: false,
              lastCheck: check,
              status: passed
                  ? DomainStatus.verified
                  : current.wasVerified
                  ? DomainStatus.dnsProblem
                  : DomainStatus.pending,
              active: first ? true : null,
              primary: first ? true : null,
            )
          else
            other,
      ]);
    });
    return info;
  }

  /// Steps through a request; names starting with "nocert" fail at
  /// validation, as when port 80 is closed.
  @override
  Future<NetworkInfo> requestCertificate(
    String serverKey,
    int domainId, {
    String? email,
    bool agreeTerms = false,
  }) async {
    final server = _server(serverKey);
    _requireOwner(server);
    await _latency(60);
    final domain = _domain(server, domainId);
    if (domain.kind.behindProxy) {
      throw const RepoException(
        RepoErrorKind.invalidArgument,
        "The tunnel or proxy provides this domain's certificate.",
      );
    }
    if (domain.status != DomainStatus.verified) {
      throw const RepoException(
        RepoErrorKind.conflict,
        'The domain must point to this server first: check it.',
      );
    }
    if (!server.network.acme.exists && !agreeTerms) {
      throw const RepoException(
        RepoErrorKind.invalidArgument,
        "Agree to Let's Encrypt's subscriber agreement first.",
      );
    }
    final old = domain.certificate;
    void at(CertificateStatus certificate) => _domains(server, [
      for (final other in server.network.domains)
        other.id == domainId ? _with(other, certificate: certificate) : other,
    ]);
    CertificateStatus stepping(CertificateStep step) => CertificateStatus(
      state: CertificateState.requesting,
      issuer: old.issuer,
      notAfter: old.notAfter,
      test: old.test,
      step: step,
    );
    at(stepping(CertificateStep.account));
    final steps = CertificateStep.values.skip(1).toList();
    for (final (index, step) in steps.indexed) {
      _later(
        Duration(milliseconds: 600 * (index + 1)),
        () => at(stepping(step)),
      );
    }
    _later(Duration(milliseconds: 600 * (steps.length + 1)), () {
      final staging = server.network.settings.acmeStaging;
      final info = server.network;
      _network(
        server,
        NetworkInfo(
          publicAddress: info.publicAddress,
          ports: info.ports,
          settings: info.settings,
          listeningPort: info.listeningPort,
          nextMainPort: info.nextMainPort,
          upnpGateway: info.upnpGateway,
          upnpExternalIp: info.upnpExternalIp,
          upnpError: info.upnpError,
          domains: info.domains,
          dnsProviders: info.dnsProviders,
          acme: AcmeAccount(
            exists: true,
            email: email ?? info.acme.email,
            termsUrl: info.acme.termsUrl,
          ),
          tunnel: info.tunnel,
        ),
      );
      at(
        domain.hostname.startsWith('nocert')
            ? CertificateStatus(
                state: old.held
                    ? CertificateState.renewalFailed
                    : CertificateState.failed,
                issuer: old.issuer,
                notAfter: old.notAfter,
                error:
                    "Port 80 isn't reachable from the internet. Open or "
                    'forward it, or connect your DNS provider to use the DNS '
                    'challenge.',
              )
            : CertificateStatus(
                state: CertificateState.valid,
                issuer: staging ? '(STAGING) Ersatz Edamame E1' : 'E6',
                notAfter: _clock().add(const Duration(days: 90)),
                test: staging,
              ),
      );
    });
    return server.network;
  }

  @override
  Future<NetworkInfo> uploadCertificate(
    String serverKey,
    int domainId, {
    required String chainPem,
    required String keyPem,
  }) async {
    final server = _server(serverKey);
    _requireOwner(server);
    await _latency();
    _domain(server, domainId);
    if (!chainPem.contains('-----BEGIN CERTIFICATE-----')) {
      throw const RepoException(
        RepoErrorKind.invalidArgument,
        'The certificate is not in PEM form.',
      );
    }
    if (!keyPem.contains('PRIVATE KEY-----')) {
      throw const RepoException(
        RepoErrorKind.invalidArgument,
        'The private key is not in PEM form.',
      );
    }
    return _domains(server, [
      for (final other in server.network.domains)
        other.id == domainId
            ? _with(
                other,
                certificate: CertificateStatus(
                  state: CertificateState.valid,
                  issuer: 'Example CA',
                  notAfter: _clock().add(const Duration(days: 365)),
                  uploaded: true,
                ),
              )
            : other,
    ]);
  }

  /// The network with the tunnel, providers or account replaced.
  NetworkInfo _replaced(
    MockServer server, {
    TunnelStatus? tunnel,
    List<DnsProvider>? dnsProviders,
  }) {
    final old = server.network;
    return _network(
      server,
      NetworkInfo(
        publicAddress: old.publicAddress,
        ports: old.ports,
        settings: old.settings,
        listeningPort: old.listeningPort,
        nextMainPort: old.nextMainPort,
        upnpGateway: old.upnpGateway,
        upnpExternalIp: old.upnpExternalIp,
        upnpError: old.upnpError,
        domains: old.domains,
        dnsProviders: dnsProviders ?? old.dnsProviders,
        acme: old.acme,
        tunnel: tunnel ?? old.tunnel,
      ),
    );
  }

  TunnelStatus _tunnel(
    TunnelStatus old, {
    TunnelState? state,
    TunnelKind? kind,
    String? hostname,
    int? domainId,
    String? error,
    int? restarts,
    String? cloudflaredVersion,
    bool? installing,
  }) => TunnelStatus(
    state: state ?? old.state,
    kind: kind ?? old.kind,
    hostname: hostname ?? old.hostname,
    domainId: domainId ?? old.domainId,
    error: error ?? old.error,
    restarts: restarts ?? old.restarts,
    cloudflaredVersion: cloudflaredVersion ?? old.cloudflaredVersion,
    installing: installing ?? old.installing,
  );

  /// Names starting with "taken" are someone else's at the provider.
  @override
  Future<NetworkInfo> addFreeSubdomain(
    String serverKey, {
    required DnsProviderKind provider,
    required String name,
    String token = '',
    String? email,
    bool agreeTerms = false,
  }) async {
    final server = _server(serverKey);
    _requireOwner(server);
    await _latency();
    final suffix = switch (provider) {
      DnsProviderKind.duckdns => '.duckdns.org',
      DnsProviderKind.desec => '.dedyn.io',
      DnsProviderKind.cloudflare => throw const RepoException(
        RepoErrorKind.invalidArgument,
        'Free subdomains come from DuckDNS or deSEC.',
      ),
    };
    final label = name.trim().toLowerCase().replaceAll(suffix, '');
    if (!RegExp(r'^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$').hasMatch(label)) {
      throw RepoException(
        RepoErrorKind.invalidArgument,
        '$label is not a ${provider.label} name: letters, digits and hyphens.',
      );
    }
    final connected = server.network.provider(provider) != null;
    if (token.trim().isEmpty && !connected) {
      throw RepoException(
        RepoErrorKind.invalidArgument,
        'Paste your ${provider.label} token.',
      );
    }
    if (!server.network.acme.exists && !agreeTerms) {
      throw const RepoException(
        RepoErrorKind.invalidArgument,
        "Agree to Let's Encrypt's subscriber agreement first: the domain gets "
        'its certificate by itself.',
      );
    }
    if (label.startsWith('taken')) {
      throw RepoException(
        RepoErrorKind.invalidArgument,
        '${provider.label}: $label$suffix is not one of your names.',
      );
    }
    if (token.trim().isNotEmpty) {
      await setDnsProvider(serverKey, provider, token);
    }
    final hostname = '$label$suffix';
    await addDomain(
      serverKey,
      hostname: hostname,
      kind: DomainKind.freeSubdomain,
    );
    final id = server.network.domains.last.id;
    await checkDomain(serverKey, id);
    _later(const Duration(milliseconds: 1000), () {
      if (_domain(server, id).status == DomainStatus.verified) {
        unawaited(
          requestCertificate(
            serverKey,
            id,
            email: email,
            agreeTerms: true,
          ).catchError((Object _) => server.network),
        );
      }
    });
    return server.network;
  }

  @override
  Future<NetworkInfo> startTunnel(
    String serverKey,
    TunnelKind kind, {
    String token = '',
    String hostname = '',
  }) async {
    final server = _server(serverKey);
    _requireOwner(server);
    await _latency();
    final old = server.network.tunnel;
    if (!old.hasCloudflared) {
      throw const RepoException(
        RepoErrorKind.invalidArgument,
        'cloudflared is not installed: install it, or let Opencord download '
        'it.',
      );
    }
    var host = hostname.trim().toLowerCase();
    if (kind == TunnelKind.named) {
      final saved = old.kind == TunnelKind.named;
      if (token.trim().isEmpty && !saved) {
        throw const RepoException(
          RepoErrorKind.invalidArgument,
          'Paste the tunnel token.',
        );
      }
      if (token.trim().isNotEmpty && token.trim().length < 32) {
        throw const RepoException(
          RepoErrorKind.invalidArgument,
          "That is not a tunnel token: copy the long one from the tunnel's "
          "install command in Cloudflare's dashboard.",
        );
      }
      if (!host.contains('.')) {
        throw const RepoException(
          RepoErrorKind.invalidArgument,
          'Enter the public hostname you set up for the tunnel.',
        );
      }
    } else {
      host = 'mock-words-${_random.nextInt(900) + 100}.trycloudflare.com';
    }
    for (final domain in server.network.domains) {
      if (domain.kind == DomainKind.tunnel &&
          domain.hostname.endsWith('.trycloudflare.com')) {
        _domains(server, [
          for (final other in server.network.domains)
            if (other.id != domain.id) other,
        ]);
      }
    }
    _replaced(
      server,
      tunnel: TunnelStatus(
        state: TunnelState.starting,
        kind: kind,
        hostname: kind == TunnelKind.named ? host : '',
        cloudflaredVersion: old.cloudflaredVersion,
      ),
    );
    _later(const Duration(milliseconds: 600), () async {
      if (server.network.tunnel.state != TunnelState.starting) return;
      var id = server.network.domains
          .where((domain) => domain.hostname == host)
          .firstOrNull
          ?.id;
      if (id == null) {
        await addDomain(serverKey, hostname: host, kind: DomainKind.tunnel);
        id = server.network.domains.last.id;
      }
      _replaced(
        server,
        tunnel: _tunnel(
          server.network.tunnel,
          state: TunnelState.running,
          hostname: host,
          domainId: id,
        ),
      );
      await checkDomain(serverKey, id);
    });
    return server.network;
  }

  @override
  Future<NetworkInfo> stopTunnel(String serverKey) async {
    final server = _server(serverKey);
    _requireOwner(server);
    await _latency();
    final old = server.network.tunnel;
    if (old.kind == TunnelKind.quick && old.domainId != 0) {
      final remaining = [
        for (final domain in server.network.domains)
          if (domain.id != old.domainId) domain,
      ];
      final hasPrimary = remaining.any((d) => d.active && d.primary);
      _domains(server, [
        for (final (index, domain) in remaining.indexed)
          !hasPrimary &&
                  domain.active &&
                  index == remaining.indexWhere((d) => d.active)
              ? _with(domain, primary: true)
              : domain,
      ]);
    }
    return _replaced(
      server,
      tunnel: TunnelStatus(cloudflaredVersion: old.cloudflaredVersion),
    );
  }

  @override
  Future<List<String>> tunnelLog(String serverKey) async {
    final server = _server(serverKey);
    _requireOwner(server);
    await _latency(60);
    final tunnel = server.network.tunnel;
    if (!tunnel.on) return const [];
    return [
      'INF Starting tunnel tunnelID=mock',
      'INF Version ${tunnel.cloudflaredVersion}',
      if (tunnel.kind == TunnelKind.quick)
        'INF |  https://${tunnel.hostname}  |',
      if (tunnel.state == TunnelState.running)
        'INF Registered tunnel connection connIndex=0 location=ams01',
    ];
  }

  @override
  Future<NetworkInfo> installCloudflared(String serverKey) async {
    final server = _server(serverKey);
    _requireOwner(server);
    await _latency();
    _later(const Duration(milliseconds: 1200), () {
      _replaced(
        server,
        tunnel: _tunnel(
          server.network.tunnel,
          installing: false,
          cloudflaredVersion: '2026.10.0',
        ),
      );
    });
    return _replaced(
      server,
      tunnel: _tunnel(server.network.tunnel, installing: true, error: ''),
    );
  }

  @override
  Future<NetworkInfo> setDnsProvider(
    String serverKey,
    DnsProviderKind kind,
    String token,
  ) async {
    final server = _server(serverKey);
    _requireOwner(server);
    await _latency();
    final trimmed = token.trim();
    if (trimmed.isNotEmpty && trimmed.length < 8) {
      throw RepoException(
        RepoErrorKind.invalidArgument,
        '${kind.label} refused the token.',
      );
    }
    final old = server.network;
    return _network(
      server,
      NetworkInfo(
        publicAddress: old.publicAddress,
        ports: old.ports,
        settings: old.settings,
        listeningPort: old.listeningPort,
        nextMainPort: old.nextMainPort,
        upnpGateway: old.upnpGateway,
        upnpExternalIp: old.upnpExternalIp,
        upnpError: old.upnpError,
        domains: old.domains,
        dnsProviders: [
          for (final provider in old.dnsProviders)
            if (provider.kind != kind) provider,
          if (trimmed.isNotEmpty)
            DnsProvider(
              kind: kind,
              masked: '••••${trimmed.substring(trimmed.length - 4)}',
            ),
        ]..sort((a, b) => a.kind.index.compareTo(b.kind.index)),
        acme: old.acme,
        tunnel: old.tunnel,
      ),
    );
  }

  @override
  Future<List<DomainCheck>> domainChecks(String serverKey, int domainId) async {
    final server = _server(serverKey);
    _requireOwner(server);
    _domain(server, domainId);
    await _latency(60);
    return server.domainChecks[domainId] ?? const [];
  }

  @override
  Future<NetworkInfo> updateNetworkSettings(
    String serverKey,
    NetworkSettingsChanges changes,
  ) async {
    final server = _server(serverKey);
    _requireOwner(server);
    await _latency();
    final old = server.network;
    final settings = old.settings;
    final next = NetworkSettings(
      mainPort: changes.mainPort ?? settings.mainPort,
      upnpEnabled: changes.upnpEnabled ?? settings.upnpEnabled,
      trustedProxies: changes.trustedProxies ?? settings.trustedProxies,
      dnsResolvers: changes.dnsResolvers ?? settings.dnsResolvers,
      acmeStaging: changes.acmeStaging ?? settings.acmeStaging,
    );
    return _network(
      server,
      NetworkInfo(
        publicAddress: old.publicAddress,
        ports: [
          for (final port in old.ports)
            next.upnpEnabled && port.purpose != PortPurpose.acmeHttp
                ? PortStatus(
                    purpose: port.purpose,
                    protocol: port.protocol,
                    port: port.port,
                    state: port.state,
                    mapping: port.state == PortState.listening
                        ? MappingState.mapped
                        : MappingState.notUsed,
                  )
                : PortStatus(
                    purpose: port.purpose,
                    protocol: port.protocol,
                    port: port.port,
                    state: port.state,
                  ),
        ],
        settings: next,
        listeningPort: old.listeningPort,
        nextMainPort: next.mainPort == 0 || next.mainPort == old.listeningPort
            ? PortState.unknown
            : PortState.free,
        upnpGateway: next.upnpEnabled ? '192.168.1.1' : '',
        upnpExternalIp: next.upnpEnabled ? old.publicAddress.ipv4 : '',
        domains: old.domains,
        dnsProviders: old.dnsProviders,
        acme: old.acme,
        tunnel: old.tunnel,
      ),
    );
  }

  // Voice -------------------------------------------------------------------------

  /// The voice channel [channelId] on [server], if this user may join it
  /// now: connect permission and room.
  List<VoiceParticipant> _joinable(MockServer server, int channelId) {
    final participants =
        server.voice[channelId] ??
        (throw const RepoException(
          RepoErrorKind.invalidArgument,
          'That is not a voice channel.',
        ));
    final held = server.selfChannelPermissions[channelId] ?? Permissions.none;
    if (!held.has(Permissions.connect)) {
      throw const RepoException(
        RepoErrorKind.forbidden,
        'missing permission: CONNECT',
      );
    }
    final limit = server.channels[channelId]?.userLimit ?? 0;
    final others = participants.where((p) => p.userId != server.selfId);
    if (limit > 0 &&
        others.length >= limit &&
        !held.has(Permissions.moveMembers)) {
      throw const RepoException(
        RepoErrorKind.voiceChannelFull,
        'that voice channel is full',
      );
    }
    return participants;
  }

  @override
  Future<void> joinVoice(String serverKey, int channelId) async {
    final server = _server(serverKey);
    final participants = _joinable(server, channelId);
    _leaveVoiceNow();
    // As the core: joining this way returns to the one call's own focus.
    _focus = null;
    _selfVoice = VoiceParticipant(
      userId: server.selfId,
      muted: _selfVoice.muted,
      deafened: _selfVoice.deafened,
    );
    _addSelf(server, channelId, participants, _selfVoice);
  }

  @override
  Future<void> joinCall(
    String serverKey,
    int channelId, {
    required bool muted,
    required bool deafened,
  }) async {
    final server = _server(serverKey);
    final participants = _joinable(server, channelId);
    final from = _calls[serverKey];
    final joining = VoiceParticipant(
      userId: server.selfId,
      muted: muted,
      deafened: deafened,
    );
    if (from == null) {
      return _addSelf(server, channelId, participants, joining);
    }
    if (from == channelId) {
      return _updateSelf((
        server: serverKey,
        channel: channelId,
      ), (self) => self.copyWith(muted: muted, deafened: deafened));
    }
    // The server holds one call per person: this one moves, keeping its
    // camera; a move ends the stream.
    _endScreenShare(serverKey);
    final old = server.voice[from]!;
    final index = old.indexWhere((p) => p.userId == server.selfId);
    final before = index == -1 ? joining : old.removeAt(index);
    participants.add(
      _settled(
        server,
        channelId,
        before.copyWith(
          muted: muted,
          deafened: deafened,
          screensharing: false,
          screenPaused: false,
        ),
      ),
    );
    _calls[serverKey] = channelId;
    _emit(VoiceChanged(serverKey, from, List.of(old)));
    _emit(VoiceChanged(serverKey, channelId, List.of(participants)));
    _emit(VoiceConnectionChanged(serverKey, channelId, _connected));
    _leftCall(server, from, server.selfId);
  }

  /// [participant] as [channelId] allows: suppressed in the AFK channel,
  /// with the camera and screen share off.
  VoiceParticipant _settled(
    MockServer server,
    int channelId,
    VoiceParticipant participant,
  ) {
    final afk = server.voiceSettings.afkChannelId == channelId;
    if (!afk) return participant.copyWith(suppressed: false);
    final own = participant.userId == server.selfId;
    if (own && participant.screensharing) _endScreenShare(server.key);
    if (own && participant.camera) {
      _selfVoice = _selfVoice.copyWith(camera: false);
      _emit(OwnCameraChanged(server.key, null));
    }
    return participant.copyWith(
      suppressed: true,
      camera: false,
      cameraPaused: false,
      screensharing: false,
      screenPaused: false,
    );
  }

  void _addSelf(
    MockServer server,
    int channelId,
    List<VoiceParticipant> participants,
    VoiceParticipant self,
  ) {
    participants.add(_settled(server, channelId, self));
    // Last in the map: the call joined last.
    _calls
      ..remove(server.key)
      ..[server.key] = channelId;
    _emit(VoiceChanged(server.key, channelId, List.of(participants)));
    _emit(VoiceConnectionChanged(server.key, channelId, _connected));
    _startSpeaking();
  }

  /// Others in the call with the microphone speak now and then, and so
  /// does the user, unless muted there. Calls without it stay quiet.
  void _startSpeaking() {
    if (!simulateLife || _speaking != null) return;
    _speaking = Timer.periodic(const Duration(milliseconds: 650), (_) {
      final call = _voice;
      if (call == null) return;
      final server = _world.servers
          .where((s) => s.key == call.server)
          .firstOrNull;
      final participants = server?.voice[call.channel];
      if (server == null || participants == null) return;
      final self = participants
          .where((p) => p.userId == server.selfId)
          .firstOrNull;
      final speakers = <int>{
        for (final participant in participants)
          if (!participant.muted &&
              !participant.suppressed &&
              server.voiceSettings.afkChannelId != call.channel &&
              !participant.deafened &&
              participant.userId != server.selfId &&
              _random.nextDouble() < 0.45)
            participant.userId,
        if (self != null &&
            !self.suppressed &&
            !self.muted &&
            !self.deafened &&
            _random.nextDouble() < 0.25)
          server.selfId,
      };
      _emit(SpeakingChanged(call.server, speakers));
    });
  }

  /// The user's own entry in [call], changed by [change], announced.
  void _updateSelf(
    ({String server, int channel}) call,
    VoiceParticipant Function(VoiceParticipant) change,
  ) {
    final server = _server(call.server);
    final participants = server.voice[call.channel]!;
    final index = participants.indexWhere((p) => p.userId == server.selfId);
    if (index != -1) participants[index] = change(participants[index]);
    _emit(VoiceChanged(call.server, call.channel, List.of(participants)));
  }

  /// The user's own entry in the call on [serverKey], if there is one.
  VoiceParticipant? _selfOn(String serverKey) {
    final channel = _calls[serverKey];
    final server = _world.servers.where((s) => s.key == serverKey).firstOrNull;
    if (channel == null || server == null) return null;
    return server.voice[channel]
        ?.where((p) => p.userId == server.selfId)
        .firstOrNull;
  }

  void _endScreenShare(String serverKey) {
    final live = _screens.remove(serverKey);
    if (live == null) return;
    _emit(OwnScreenShareChanged(serverKey, null));
    _emit(StreamEnded(serverKey, live.share.key, live.call.channel));
  }

  /// Leaves the call on [serverKey], if there is one.
  void _leaveCallNow(String serverKey) {
    _endScreenShare(serverKey);
    final channel = _calls.remove(serverKey);
    if (_calls.isEmpty) {
      _speaking?.cancel();
      _speaking = null;
    }
    if (channel == null) return;
    watched.removeWhere((key) => key.startsWith('stream:$channel:'));
    final server = _world.servers.where((s) => s.key == serverKey).firstOrNull;
    final participants = server?.voice[channel];
    if (server == null || participants == null) return;
    participants.removeWhere(
      (participant) => participant.userId == server.selfId,
    );
    _emit(VoiceChanged(serverKey, channel, List.of(participants)));
    _emit(SpeakingChanged(serverKey, const {}));
    _leftCall(server, channel, server.selfId);
  }

  void _leaveVoiceNow() {
    watched.clear();
    for (final serverKey in _calls.keys.toList()) {
      _leaveCallNow(serverKey);
    }
  }

  @override
  Future<void> leaveVoice() async => _leaveVoiceNow();

  @override
  Future<void> leaveCall(String serverKey) async => _leaveCallNow(serverKey);

  @override
  void setVoiceFocus(VoiceFocus focus) {
    final before = _voice;
    _focus = focus;
    for (final call in focus.calls) {
      final channel = _calls[call.serverKey];
      final self = _selfOn(call.serverKey);
      if (channel == null || self == null) continue;
      final mic = call.serverKey == focus.micServer;
      // Camera and screen share pause in every call but the mic's, and
      // carry on there.
      final next = self.copyWith(
        muted: call.selfMute,
        deafened: call.selfDeaf,
        cameraPaused: self.camera && !mic,
        screenPaused: self.screensharing && !mic,
      );
      if (mic) {
        _selfVoice = _selfVoice.copyWith(
          muted: call.selfMute,
          deafened: call.selfDeaf,
        );
      }
      if (next == self) continue;
      _updateSelf((server: call.serverKey, channel: channel), (_) => next);
    }
    if (before != null && before.server != focus.micServer) {
      _emit(SpeakingChanged(before.server, const {}));
    }
  }

  /// As the core would when the camera stops by itself (unplugged,
  /// failed): it goes off in its call.
  void debugCameraStopped(String message) {
    final serverKey = _calls.keys
        .where((key) => _selfOn(key)?.camera ?? false)
        .firstOrNull;
    final channel = _calls[serverKey];
    if (serverKey == null || channel == null) return;
    _updateSelf((
      server: serverKey,
      channel: channel,
    ), (self) => self.copyWith(camera: false, cameraPaused: false));
    if (_voice?.server == serverKey) {
      _selfVoice = _selfVoice.copyWith(camera: false);
    }
    _emit(OwnCameraChanged(serverKey, null));
    _emit(CameraStopped(serverKey, message));
  }

  /// As the core would when the microphone moved while the push-to-talk
  /// key was held: the call with the microphone waits for a fresh press.
  void debugTalkKeyNeedsRelease() {
    final call = _voice;
    if (call == null) return;
    _emit(TalkKeyNeedsRelease(call.server, call.channel));
  }

  /// The voice channel [userId] is in and their place in it.
  (int, List<VoiceParticipant>, int) _inVoice(MockServer server, int userId) {
    for (final MapEntry(key: channel, value: participants)
        in server.voice.entries) {
      final index = participants.indexWhere((p) => p.userId == userId);
      if (index != -1) return (channel, participants, index);
    }
    throw const RepoException(
      RepoErrorKind.notFound,
      'They are not in a voice channel.',
    );
  }

  void _moderate(
    String serverKey,
    int userId,
    Permissions needed,
    VoiceParticipant Function(VoiceParticipant) change,
  ) {
    final server = _server(serverKey);
    final (channel, participants, index) = _inVoice(server, userId);
    _require(server, needed, channel);
    participants[index] = change(participants[index]);
    if (userId == server.selfId && _voice?.server == serverKey) {
      _selfVoice = participants[index];
    }
    _emit(VoiceChanged(serverKey, channel, List.of(participants)));
  }

  @override
  Future<void> serverMuteMember(
    String serverKey,
    int userId,
    bool muted,
  ) async => _moderate(
    serverKey,
    userId,
    Permissions.muteMembers,
    (p) => p.copyWith(serverMuted: muted),
  );

  @override
  Future<void> serverDeafenMember(
    String serverKey,
    int userId,
    bool deafened,
  ) async => _moderate(
    serverKey,
    userId,
    Permissions.deafenMembers,
    (p) => p.copyWith(serverDeafened: deafened),
  );

  @override
  Future<void> moveMember(String serverKey, int userId, int channelId) async {
    final server = _server(serverKey);
    final (from, participants, index) = _inVoice(server, userId);
    _require(server, Permissions.moveMembers, from);
    final destination =
        server.voice[channelId] ??
        (throw const RepoException(
          RepoErrorKind.invalidArgument,
          'That is not a voice channel.',
        ));
    _require(server, Permissions.moveMembers, channelId);
    if (from == channelId) return;
    destination.add(participants.removeAt(index));
    if (userId == server.selfId) {
      _calls[serverKey] = channelId;
      _emit(VoiceConnectionChanged(serverKey, channelId, _connected));
    }
    _emit(VoiceChanged(serverKey, from, List.of(participants)));
    _emit(VoiceChanged(serverKey, channelId, List.of(destination)));
    _leftCall(server, from, userId);
  }

  @override
  Future<void> disconnectMember(String serverKey, int userId) async {
    final server = _server(serverKey);
    final (channel, participants, index) = _inVoice(server, userId);
    _require(server, Permissions.moveMembers, channel);
    if (userId == server.selfId) return _leaveCallNow(serverKey);
    participants.removeAt(index);
    _emit(VoiceChanged(serverKey, channel, List.of(participants)));
    _leftCall(server, channel, userId);
  }

  /// What the system's picker chooses, for tests.
  StreamSource debugShareSource = StreamSource.screen;

  /// The app a shared window belongs to, where the system says (Windows),
  /// for tests; `null`: the app asks ("Sound from").
  String? debugShareSound;

  /// Whether sharing sound works here, and the apps playing, for tests.
  ScreenAudioSupport screenAudio = (supported: true, reason: null);
  List<ScreenAudioApp> appsPlaying = [
    (name: 'Firefox', icon: 'firefox'),
    (name: 'Spotify', icon: 'spotify'),
  ];

  /// Each stream's volume and mute here, by server and user, for tests.
  final streamListening = <(String, int), (int, bool)>{};

  @override
  Future<ScreenAudioSupport> screenAudioSupport() async => screenAudio;

  @override
  Future<List<ScreenAudioApp>> screenAudioApps() async => appsPlaying;

  @override
  void setScreenShareAudioFrom(String? app) {
    final live = _screens[_voice?.server];
    if (live != null) {
      final next = live.share.copyWith(audioFrom: () => app);
      _screens[live.call.server] = (call: live.call, share: next);
      _emit(OwnScreenShareChanged(live.call.server, next));
    }
  }

  @override
  void setStreamVolume(String serverKey, int userId, int volume) {
    final (_, muted) = streamListening[(serverKey, userId)] ?? (100, false);
    streamListening[(serverKey, userId)] = (volume, muted);
  }

  @override
  void setStreamMute(String serverKey, int userId, bool muted) {
    final (volume, _) = streamListening[(serverKey, userId)] ?? (100, false);
    streamListening[(serverKey, userId)] = (volume, muted);
  }

  /// The mock paints its cameras; what the tiles asked for is only kept,
  /// for tests.
  @override
  void setVideoWants(List<VideoWant> wants) => videoWants = wants;

  List<VideoWant> videoWants = const [];

  /// The mock paints its own camera; the one chosen is only kept, for
  /// tests.
  @override
  Future<void> chooseCamera(String? deviceId) async => cameraDevice = deviceId;

  String? cameraDevice;

  @override
  Future<List<(String, String)>> cameras() async => const [
    ('mock-camera', 'Mock camera'),
  ];

  /// Thrown when the camera is turned on, for tests.
  RepoException? cameraError;

  /// Thrown when going live or watching, for tests.
  RepoException? screenError;
  RepoException? watchError;

  /// The streams this device watches, for tests.
  final watched = <String>{};

  /// This device's screen share in each call that has one, by server.
  final _screens =
      <String, ({({String server, int channel}) call, OwnScreenShare share})>{};

  /// The sources the share dialog lists where Opencord picks, for tests;
  /// the id last asked to share.
  List<ScreenSource> debugScreenSources = [
    (
      id: 'screen:1',
      kind: StreamSource.screen,
      title: 'Screen 1 · 2560×1440',
      app: null,
      thumbnail: null,
    ),
    (
      id: 'window:42',
      kind: StreamSource.window,
      title: 'Notes — Opencord plan',
      app: 'Notes',
      thumbnail: null,
    ),
  ];
  String? lastScreenSourceId;

  @override
  Future<List<ScreenSource>> screenSources() async => debugScreenSources;

  @override
  Future<void> startScreenShare(
    ScreenShareQuality quality, {
    bool audio = true,
    String? sourceId,
  }) async {
    if (screenError case final error?) throw error;
    lastScreenSourceId = sourceId;
    final session = _voice;
    if (session == null) {
      throw const RepoException(
        RepoErrorKind.notConnected,
        'Join a voice channel first.',
      );
    }
    await setVoiceSelf(screensharing: true);
    final key = mockStreamKey(session.channel, _selfVoice.userId);
    final stream = LiveStream(
      key: key,
      channelId: session.channel,
      userId: _selfVoice.userId,
      resolution: quality.resolution,
      fps: quality.fps,
      hasAudio: audio,
    );
    _emit(
      _screens.containsKey(session.server)
          ? StreamChanged(session.server, stream)
          : StreamStarted(session.server, stream),
    );
    final share = OwnScreenShare(
      key: key,
      source: debugShareSource,
      quality: quality,
      audio: audio && screenAudio.supported,
      audioFrom: debugShareSource == StreamSource.window
          ? debugShareSound
          : null,
      preview: VideoFeed(
        trackId: 'mock-screen-${session.channel}',
        textureId: null,
        width: 1920,
        height: 1080,
      ),
    );
    _screens[session.server] = (call: session, share: share);
    _emit(OwnScreenShareChanged(session.server, share));
  }

  @override
  Future<void> updateScreenShare(
    ScreenShareQuality quality, {
    bool audio = true,
  }) async {
    final live = _screens[_voice?.server];
    if (live == null) return;
    final (:call, :share) = live;
    final next = share.copyWith(quality: quality, audio: audio);
    _screens[call.server] = (call: call, share: next);
    _emit(
      StreamChanged(
        call.server,
        LiveStream(
          key: share.key,
          channelId: call.channel,
          userId: _selfVoice.userId,
          resolution: quality.resolution,
          fps: quality.fps,
          hasAudio: audio,
        ),
      ),
    );
    _emit(OwnScreenShareChanged(call.server, next));
  }

  @override
  Future<void> stopScreenShare() async {
    final session = _voice;
    if (session == null || !_screens.containsKey(session.server)) return;
    _endScreenShare(session.server);
    _selfVoice = _selfVoice.copyWith(screensharing: false);
    _updateSelf(
      session,
      (self) => self.copyWith(screensharing: false, screenPaused: false),
    );
  }

  /// The mock paints its screens; watching is only kept, for tests.
  @override
  Future<void> watchStream(String key) async {
    if (watchError case final error?) throw error;
    watched.add(key);
  }

  @override
  Future<void> unwatchStream(String key) async => watched.remove(key);

  /// As a moderator would: moves the current user to [channelId] on the
  /// server they are in voice on, or disconnects them (null).
  void debugMoveSelf(int? channelId) {
    final session = _voice;
    if (session == null) return;
    if (channelId == null) {
      _leaveCallNow(session.server);
      _emit(OwnVoiceChanged(session.server, null));
      return;
    }
    final server = _server(session.server);
    final from = server.voice[session.channel]!;
    final index = from.indexWhere((p) => p.userId == server.selfId);
    final self = index == -1 ? _selfVoice : from.removeAt(index);
    final to = server.voice[channelId]!..add(self);
    _calls[session.server] = channelId;
    _emit(VoiceChanged(session.server, session.channel, List.of(from)));
    _emit(VoiceChanged(session.server, channelId, List.of(to)));
    _emit(OwnVoiceChanged(session.server, channelId));
    _emit(VoiceConnectionChanged(session.server, channelId, _connected));
    _leftCall(server, session.channel, server.selfId);
  }

  /// The call on [serverKey], or with none named the mic's.
  ({String server, int channel})? _callOn(String? serverKey) {
    if (serverKey == null) return _voice;
    final channel = _calls[serverKey];
    return channel == null ? null : (server: serverKey, channel: channel);
  }

  /// As another of the user's devices would: takes the call over.
  void debugVoiceElsewhere() {
    final session = _voice;
    if (session == null) return;
    _leaveCallNow(session.server);
    _emit(OwnVoiceChanged(session.server, null, elsewhere: true));
  }

  /// As the core would when getting back into the call (or the call on
  /// [serverKey]) after a fresh session is refused, for [message].
  void debugRejoinRefused(String message, {String? serverKey}) {
    final session = _callOn(serverKey);
    if (session == null) return;
    _leaveCallNow(session.server);
    _emit(VoiceRejoinFailed(session.server, session.channel, message));
    _emit(OwnVoiceChanged(session.server, null));
  }

  static const _connected = VoiceConnectionStatus(
    VoiceConnectionPhase.connected,
  );

  /// As voice media would report: the connection of the current voice
  /// session (or the call on [serverKey]) is now [status].
  void debugVoiceConnection(VoiceConnectionStatus status, {String? serverKey}) {
    final session = _callOn(serverKey);
    if (session == null) return;
    _emit(VoiceConnectionChanged(session.server, session.channel, status));
  }

  /// As voice media would report: the chosen device is missing.
  void debugDeviceFellBack({required bool output, required String device}) =>
      _emit(AudioDeviceFellBack(output: output, device: device));

  /// Stand-ins for the system's microphones and speakers.
  static const devices = AudioDeviceList(
    inputs: [
      AudioDevice(id: 'mock:microphone', name: 'Built-in microphone'),
      AudioDevice(id: 'mock:usb-microphone', name: 'USB headset microphone'),
    ],
    outputs: [
      AudioDevice(id: 'mock:speakers', name: 'Built-in speakers'),
      AudioDevice(id: 'mock:usb-headset', name: 'USB headset'),
    ],
    defaultInput: 'mock:microphone',
    defaultOutput: 'mock:speakers',
  );

  /// What [applyAudio] was last given.
  AudioConfig? audio;
  var pushToTalkHeld = false;

  /// Per server and user: volume in percent, and local mute.
  final listening = <(String, int), (int, bool)>{};

  @override
  Future<AudioDeviceList> audioDevices() async => deviceList;

  /// What [audioDevices] answers; [devices] unless a test says otherwise.
  AudioDeviceList deviceList = devices;

  @override
  void applyAudio(AudioConfig config) => audio = config;

  @override
  void setPushToTalk(bool held) => pushToTalkHeld = held;

  var prioritySpeakerHeld = false;
  var micTest = false;

  /// While a meter shows the microphone: a made-up level now and then.
  Timer? _levels;

  @override
  void setPrioritySpeaker(bool held) => prioritySpeakerHeld = held;

  /// Whether a meter is showing the microphone.
  var levelMeterOn = false;

  @override
  void setLevelMeter(bool on) {
    levelMeterOn = on;
    _levels?.cancel();
    _levels = on && simulateLife
        ? Timer.periodic(const Duration(milliseconds: 120), (_) {
            _emit(InputLevelChanged(-50 + _random.nextDouble() * 30));
          })
        : null;
  }

  /// As voice media would report: the microphone's level.
  void debugInputLevel(double dbfs) => _emit(InputLevelChanged(dbfs));

  /// Connection statistics for the channel this device is in.
  void debugVoiceStats(String serverKey, int channelId, VoiceStats stats) =>
      _emit(VoiceStatsChanged(serverKey, channelId, stats));

  /// Someone else plays a sound in the call (Phase 2 V8).
  void debugSoundPlayed(String serverKey, SoundPlay play) =>
      _emit(SoundPlayed(serverKey, play));

  /// As voice media would report: someone spoke while muted.
  void debugSpokeWhileMuted() => _emit(const SpokeWhileMuted());

  /// As voice media would report: High gave way to Standard.
  void debugNoiseSuppressionFellBack() =>
      _emit(const NoiseSuppressionFellBack());

  /// Set to make the next microphone tests fail to start, as when the
  /// microphone can't open.
  RepoException? micTestError;

  @override
  Future<void> setMicTest(bool on) async {
    if (micTestError case final error? when on) throw error;
    micTest = on;
  }

  /// The mock is a fast computer.
  @override
  Future<NoiseSuppression> recommendedNoiseSuppression() async =>
      NoiseSuppression.high;

  /// What [setHotkeys] answers: the mock binds nothing system-wide.
  HotkeySupport hotkeySupport = const HotkeySupport.focusedOnly(
    'the mock has no system hotkeys',
  );

  /// How many times [setHotkeys] was called.
  var hotkeyBinds = 0;

  /// What [setHotkeys] was last given.
  List<HotkeyBinding> hotkeys = const [];

  @override
  Future<HotkeySupport> setHotkeys(List<HotkeyBinding> bindings) async {
    hotkeys = bindings;
    hotkeyBinds++;
    return hotkeySupport;
  }

  /// As the system would report: a toggle's hotkey, pressed elsewhere.
  void debugHotkeyPressed(HotkeyAction action) => _emit(HotkeyPressed(action));

  @override
  void setUserVolume(String serverKey, int userId, int volume) {
    final (_, muted) = listening[(serverKey, userId)] ?? (100, false);
    listening[(serverKey, userId)] = (volume, muted);
  }

  @override
  List<DefaultSound> get defaultSounds => mockDefaultSounds;

  /// Sound references played and previewed, for tests.
  final soundsPlayed = <String>[];
  final soundsPreviewed = <String>[];

  /// The soundboard volume and mute, and whose soundboards are muted.
  ({int volume, bool muted}) soundboardListening = (volume: 100, muted: false);
  final mutedSoundboards = <(String, int)>{};

  /// When this user last played a sound, per server: the cooldown.
  final _lastSound = <String, DateTime>{};
  final _drafts = <int, SoundDraft>{};
  var _nextDraft = 0;

  @override
  Future<void> playSound(
    String serverKey,
    int channelId,
    String soundRef, {
    ({String serverKey, Sound sound})? from,
  }) async {
    final server = _server(serverKey);
    if (_calls[serverKey] != channelId) {
      throw const RepoException(
        RepoErrorKind.conflict,
        'you are not in a voice channel',
      );
    }
    final settings = server.voiceSettings;
    if (!settings.soundboardEnabled) {
      throw const RepoException(
        RepoErrorKind.forbidden,
        'the soundboard is turned off on this server',
      );
    }
    if (_selfOn(serverKey)?.deafened ?? false) {
      throw const RepoException(
        RepoErrorKind.forbidden,
        "sounds can't be played while deafened",
      );
    }
    final now = _clock();
    if (_lastSound[serverKey] case final last?) {
      final ready = last.add(settings.soundCooldown);
      if (now.isBefore(ready)) {
        throw RepoException(
          RepoErrorKind.soundCooldown,
          'Wait for the cooldown to play another sound',
          retryAfter: ready.difference(now),
        );
      }
    }
    final (name, emoji, volume, duration) = switch (soundRef.split(':')) {
      ['server', final sha] => switch (server.sounds.values
          .where((sound) => sound.sha256 == sha)
          .firstOrNull) {
        final sound? => (sound.name, sound.emoji, sound.volume, sound.duration),
        null => throw const RepoException(
          RepoErrorKind.notFound,
          'sound not found',
        ),
      },
      ['external', _] when from != null => (
        from.sound.name,
        from.sound.emoji,
        from.sound.volume,
        from.sound.duration,
      ),
      ['default', final id] => switch (defaultSounds
          .where((sound) => sound.id == id)
          .firstOrNull) {
        final sound? => (sound.name, sound.emoji, 100, sound.duration),
        null => throw const RepoException(
          RepoErrorKind.notFound,
          'sound not found',
        ),
      },
      _ => throw const RepoException(
        RepoErrorKind.invalidArgument,
        'that is not a sound',
      ),
    };
    _lastSound[serverKey] = now;
    soundsPlayed.add(soundRef);
    _emit(
      SoundPlayed(
        serverKey,
        SoundPlay(
          channelId: channelId,
          userId: server.selfId,
          soundRef: soundRef,
          name: name,
          emoji: emoji,
          volume: volume,
          duration: duration,
          startedAt: now,
        ),
      ),
    );
  }

  @override
  Future<void> previewSound(String serverKey, String soundRef) async =>
      soundsPreviewed.add(soundRef);

  @override
  void setSoundboardListening({required int volume, required bool muted}) =>
      soundboardListening = (volume: volume, muted: muted);

  /// Every voice cue played, oldest first.
  final cuesPlayed = <VoiceCue>[];

  @override
  void playCue(VoiceCue cue) => cuesPlayed.add(cue);

  @override
  void setUserSoundboardMute(String serverKey, int userId, bool muted) {
    if (muted) {
      mutedSoundboards.add((serverKey, userId));
    } else {
      mutedSoundboards.remove((serverKey, userId));
    }
  }

  @override
  Future<Sound> updateSound(
    String serverKey,
    int soundId, {
    String? name,
    String? emoji,
    int? volume,
  }) async {
    final server = _server(serverKey);
    final sound =
        server.sounds[soundId] ??
        (throw const RepoException(RepoErrorKind.notFound, 'sound not found'));
    final updated = sound.copyWith(
      name: name,
      emoji: emoji == null || emoji.isEmpty ? null : emoji,
      clearEmoji: emoji != null && emoji.isEmpty,
      volume: volume,
    );
    server.sounds[soundId] = updated;
    _emit(SoundUpserted(serverKey, updated));
    return updated;
  }

  @override
  Future<void> deleteSound(String serverKey, int soundId) async {
    final server = _server(serverKey);
    if (server.sounds.remove(soundId) != null) {
      _emit(SoundDeleted(serverKey, soundId));
    }
  }

  /// Any file opens as eight seconds of a made-up waveform.
  @override
  Future<SoundDraft> openSoundDraft(String path) async {
    final id = ++_nextDraft;
    final draft = SoundDraft(
      id: id,
      duration: const Duration(seconds: 48),
      waveform: [
        for (var i = 0; i < 4800; i++)
          (0.2 + 0.8 * ((i * 37) % 100) / 100) *
              (i % 310 < 240 ? 1 : 0.08) *
              (0.45 + 0.55 * sin(i / 90).abs()),
      ],
    );
    _drafts[id] = draft;
    return draft;
  }

  @override
  Future<void> previewSoundDraft(SoundWindow window) async =>
      soundsPreviewed.add('draft:${window.draftId}');

  @override
  Future<Sound> uploadSound(
    String serverKey,
    SoundWindow window, {
    required String name,
    String? emoji,
  }) async {
    final server = _server(serverKey);
    if (!_drafts.containsKey(window.draftId)) {
      throw const RepoException(
        RepoErrorKind.invalidArgument,
        'that file is no longer open',
      );
    }
    final max = server.voiceSettings.maxSounds;
    if (server.sounds.length >= max) {
      throw RepoException(
        RepoErrorKind.soundboardFull,
        "this server's soundboard is full ($max sounds)",
      );
    }
    final id = _world.ids.at(_clock());
    final sound = Sound(
      id: id,
      name: name.trim(),
      emoji: emoji,
      volume: window.volume,
      sha256: fakeFingerprint('upload $id'),
      duration: window.length,
      uploaderId: server.selfId,
      createdAt: _clock(),
    );
    server.sounds[id] = sound;
    _drafts.remove(window.draftId);
    _emit(SoundUpserted(serverKey, sound));
    return sound;
  }

  @override
  void stopSoundPreview() => soundsPreviewed.add('stop');

  @override
  void closeSoundDraft(int draftId) => _drafts.remove(draftId);

  @override
  void setUserLocalMute(String serverKey, int userId, bool muted) {
    final (volume, _) = listening[(serverKey, userId)] ?? (100, false);
    listening[(serverKey, userId)] = (volume, muted);
  }

  @override
  Future<void> setVoiceSelf({
    bool? muted,
    bool? deafened,
    bool? camera,
    bool? screensharing,
  }) async {
    if (cameraError case final error? when camera == true) throw error;
    _selfVoice = _selfVoice.copyWith(
      muted: muted,
      deafened: deafened,
      camera: camera,
      screensharing: screensharing,
    );
    final session = _voice;
    if (session == null) return;
    _updateSelf(
      session,
      (self) => self.copyWith(
        muted: muted,
        deafened: deafened,
        camera: camera,
        screensharing: screensharing,
        cameraPaused: camera == false ? false : null,
        screenPaused: screensharing == false ? false : null,
      ),
    );
  }

  @override
  Future<Message> sendMessageWithFiles(
    String serverKey,
    int channelId,
    String content, {
    required String nonce,
    required List<StagedFile> files,
    int? replyToId,
  }) async {
    final server = _server(serverKey);
    _require(server, Permissions.sendMessages, channelId);
    _require(server, Permissions.attachFiles, channelId);

    _activeSends[nonce] = false;
    try {
      for (var i = 0; i < files.length; i++) {
        if (_activeSends[nonce] == true) {
          throw const RepoException(
            RepoErrorKind.cancelled,
            'Upload cancelled',
          );
        }
        final file = files[i];
        // Like the core: a finished staged upload is taken over.
        if (_stagedReady.remove(file.id)) {
          _emit(
            UploadProgressEvent(
              serverKey,
              channelId: channelId,
              nonce: nonce,
              fileIndex: i,
              sentBytes: file.size,
              totalBytes: file.size,
              phase: UploadPhase.done,
            ),
          );
          continue;
        }
        uploadsStarted++;
        _emit(
          UploadProgressEvent(
            serverKey,
            channelId: channelId,
            nonce: nonce,
            fileIndex: i,
            sentBytes: file.size ~/ 2,
            totalBytes: file.size,
            phase: UploadPhase.uploading,
          ),
        );
        await _latency(40);
        if (_activeSends[nonce] == true) {
          throw const RepoException(
            RepoErrorKind.cancelled,
            'Upload cancelled',
          );
        }
        _emit(
          UploadProgressEvent(
            serverKey,
            channelId: channelId,
            nonce: nonce,
            fileIndex: i,
            sentBytes: file.size,
            totalBytes: file.size,
            phase: UploadPhase.done,
          ),
        );
      }

      final now = _clock();
      final messageId = _world.ids.at(now);
      final attachments = [
        for (var i = 0; i < files.length; i++)
          Attachment(
            id: messageId + i + 1,
            filename: files[i].name,
            contentType: 'application/octet-stream',
            sizeBytes: files[i].size,
            kind:
                files[i].name.endsWith('.png') || files[i].name.endsWith('.jpg')
                ? AttachmentKind.image
                : (files[i].name.endsWith('.ogg')
                      ? AttachmentKind.voiceMessage
                      : AttachmentKind.file),
            hasThumbnail:
                files[i].name.endsWith('.png') ||
                files[i].name.endsWith('.jpg'),
          ),
      ];

      final message = Message(
        id: messageId,
        channelId: channelId,
        authorId: server.selfId,
        content: content,
        createdAt: now,
        attachments: attachments,
        replyToId: replyToId,
      );
      for (final (i, attachment) in attachments.indexed) {
        _uploaded[(serverKey, attachment.id)] = files[i];
      }
      server.messages[channelId]!.add(message);
      _emit(MessageCreated(serverKey, message));
      return message;
    } finally {
      _activeSends.remove(nonce);
    }
  }

  /// Uploads begun, staged or at send: a test can tell a staged file sent
  /// without uploading it again.
  int uploadsStarted = 0;

  /// Staged files whose upload finished, not yet sent or removed.
  final _stagedReady = <String>{};

  /// Staged files removed, for tests.
  final discardedStaged = <String>[];

  /// What each attachment sent in this run was made from, to hand back.
  final _uploaded = <(String, int), StagedFile>{};

  @override
  Future<void> stageUpload(
    String serverKey,
    int channelId,
    StagedFile file,
  ) async {
    final server = _server(serverKey);
    _require(server, Permissions.attachFiles, channelId);
    uploadsStarted++;
    void progress(UploadPhase phase, int sent) => _emit(
      StagedUploadEvent(
        serverKey,
        channelId: channelId,
        stagedId: file.id,
        sentBytes: sent,
        totalBytes: file.size,
        phase: phase,
      ),
    );
    progress(UploadPhase.preparing, 0);
    await _latency(40);
    if (discardedStaged.contains(file.id)) return;
    progress(UploadPhase.uploading, file.size ~/ 2);
    await _latency(40);
    if (discardedStaged.contains(file.id)) return;
    _stagedReady.add(file.id);
    progress(UploadPhase.done, file.size);
  }

  @override
  Future<void> discardStagedUpload(String serverKey, String stagedId) async {
    discardedStaged.add(stagedId);
    _stagedReady.remove(stagedId);
  }

  @override
  void cancelSend(String serverKey, String nonce) {
    if (_activeSends.containsKey(nonce)) {
      _activeSends[nonce] = true;
    }
  }

  @override
  Future<Uint8List> attachmentBytes(
    String serverKey,
    int attachmentId, {
    bool thumbnail = false,
  }) async {
    await _latency(40);
    final uploaded = _uploaded[(serverKey, attachmentId)];
    if (uploaded?.bytes case final bytes?) return bytes;
    if (uploaded?.path case final path?) return File(path).readAsBytes();
    // The mock's own messages hold no files: stand-ins by their type.
    final text = _world.servers
        .where((server) => server.key == serverKey)
        .expand((server) => server.messages.values)
        .expand((messages) => messages)
        .expand((message) => message.attachments)
        .any(
          (attachment) =>
              attachment.id == attachmentId &&
              attachment.contentType.startsWith('text/'),
        );
    return text ? mockTextBytes : mockGreyPngBytes;
  }

  @override
  Future<void> downloadAttachment(
    String serverKey,
    int attachmentId,
    String path,
  ) async {
    _activeDownloads[attachmentId] = false;
    try {
      _emit(
        DownloadProgressEvent(
          serverKey,
          attachmentId: attachmentId,
          receivedBytes: 500,
          totalBytes: 1000,
          done: false,
        ),
      );
      await _latency(40);
      if (_activeDownloads[attachmentId] == true) {
        // Like the core: a download always ends with a last event.
        _emit(
          DownloadProgressEvent(
            serverKey,
            attachmentId: attachmentId,
            receivedBytes: 500,
            totalBytes: 1000,
            done: false,
            error: 'Cancelled.',
          ),
        );
        throw const RepoException(RepoErrorKind.cancelled, 'Cancelled.');
      }
      _emit(
        DownloadProgressEvent(
          serverKey,
          attachmentId: attachmentId,
          receivedBytes: 1000,
          totalBytes: 1000,
          done: true,
        ),
      );
    } finally {
      _activeDownloads.remove(attachmentId);
    }
  }

  @override
  void cancelDownload(String serverKey, int attachmentId) {
    if (_activeDownloads.containsKey(attachmentId)) {
      _activeDownloads[attachmentId] = true;
    }
  }

  @override
  Future<Uint8List?> clipboardImage() async {
    return _clipboardImage;
  }

  @override
  Future<void> copyImage(Uint8List bytes) async {
    _clipboardImage = bytes;
  }

  @override
  Future<ServerPrivateSettings> updatePrivateSettings(
    String serverKey, {
    bool? enabled,
    bool? friendsOnly,
  }) async {
    final server = _server(serverKey);
    _require(server, Permissions.manageServer);
    await _latency();
    final current = server.privateSettings;
    if (enabled == true && !current.allowedByConfig) {
      throw const RepoException(
        RepoErrorKind.invalidArgument,
        "Private messages are turned off in this server's config file.",
      );
    }
    final updated = ServerPrivateSettings(
      enabled: enabled ?? current.enabled,
      friendsOnly: friendsOnly ?? current.friendsOnly,
      allowedByConfig: current.allowedByConfig,
    );
    server
      ..privateSettings = updated
      ..privateMessages = updated.enabled;
    _emit(PrivateSettingsEvent(serverKey, updated));
    return updated;
  }

  @override
  Future<UploadSettings> updateUploadSettings(
    String serverKey, {
    List<String>? blockedExtensions,
  }) async {
    final server = _server(serverKey);
    _require(server, Permissions.manageServer);
    await _latency();
    final updated = UploadSettings(
      blockedExtensions:
          blockedExtensions ?? server.uploadSettings.blockedExtensions,
      voiceMessageMaxSeconds: server.uploadSettings.voiceMessageMaxSeconds,
      maxFileBytes: server.uploadSettings.maxFileBytes,
      maxAttachments: server.uploadSettings.maxAttachments,
    );
    server.uploadSettings = updated;
    _emit(UploadSettingsEvent(serverKey, updated));
    return updated;
  }

  @override
  Future<StorageInfo> storage(String serverKey) async {
    final server = _server(serverKey);
    if (server.info.ownerId != server.selfId) {
      throw const RepoException(
        RepoErrorKind.forbidden,
        'Only the owner manages storage.',
      );
    }
    await _latency();
    return server.storage;
  }

  @override
  Future<StorageInfo> addStorage(
    String serverKey,
    String name,
    S3Config s3,
  ) async {
    final server = _server(serverKey);
    if (server.info.ownerId != server.selfId) {
      throw const RepoException(
        RepoErrorKind.forbidden,
        'Only the owner manages storage.',
      );
    }
    _checkKeys(s3);
    await _latency();
    final id = server.storage.backends.length + 1;
    final backend = StorageBackend(
      id: id,
      kind: StorageKind.s3,
      name: name,
      active: false,
      s3: _answered(s3),
      hasSecret: s3.secretAccessKey.isNotEmpty,
    );
    final updated = StorageInfo(
      backends: [...server.storage.backends, backend],
      moveStatus: server.storage.moveStatus,
      tempFreeBytes: server.storage.tempFreeBytes,
    );
    server.storage = updated;
    _emit(StorageEvent(serverKey, updated));
    return updated;
  }

  @override
  Future<StorageInfo> updateStorage(
    String serverKey,
    int storageId, {
    String? name,
    S3Config? s3,
  }) async {
    final server = _server(serverKey);
    if (server.info.ownerId != server.selfId) {
      throw const RepoException(
        RepoErrorKind.forbidden,
        'Only the owner manages storage.',
      );
    }
    final saved = server.storage.backends
        .where((b) => b.id == storageId)
        .firstOrNull;
    if (s3 != null) _checkKeys(s3, saved: saved);
    await _latency();
    final backends = server.storage.backends.map((b) {
      if (b.id != storageId) return b;
      return StorageBackend(
        id: b.id,
        kind: b.kind,
        name: name ?? b.name,
        active: b.active,
        s3: s3 == null ? b.s3 : _answered(s3, saved: b.s3),
        hasSecret: (s3?.secretAccessKey.isNotEmpty ?? false) || b.hasSecret,
        fileCount: b.fileCount,
        bytes: b.bytes,
      );
    }).toList();
    final updated = StorageInfo(
      backends: backends,
      moveStatus: server.storage.moveStatus,
      tempFreeBytes: server.storage.tempFreeBytes,
    );
    server.storage = updated;
    _emit(StorageEvent(serverKey, updated));
    return updated;
  }

  /// As the server answers: the access key masked, no secret.
  /// [s3] as answers carry it: the access key masked (the [saved] one's
  /// when [s3] keeps it), no secret.
  S3Config _answered(S3Config s3, {S3Config? saved}) {
    if (s3.accessKeyId.isEmpty && saved != null) {
      return S3Config(
        endpoint: s3.endpoint,
        region: s3.region,
        bucket: s3.bucket,
        keyPrefix: s3.keyPrefix,
        pathStyle: s3.pathStyle,
        allowHttp: s3.allowHttp,
        accessKeyId: saved.accessKeyId,
        secretAccessKey: '',
      );
    }
    final key = s3.accessKeyId;
    return S3Config(
      endpoint: s3.endpoint,
      region: s3.region,
      bucket: s3.bucket,
      keyPrefix: s3.keyPrefix,
      pathStyle: s3.pathStyle,
      allowHttp: s3.allowHttp,
      accessKeyId: '••••${key.length > 4 ? key.substring(key.length - 4) : ''}',
      secretAccessKey: '',
    );
  }

  /// The server tests a bucket before saving it, and a masked or missing
  /// key fails that test. Like the server, an edit keeps the keys it
  /// leaves empty, and a new access key needs its secret.
  void _checkKeys(S3Config s3, {StorageBackend? saved}) {
    if (s3.accessKeyId.startsWith('•')) {
      throw const RepoException(
        RepoErrorKind.invalidArgument,
        'The bucket refused the access key.',
      );
    }
    final kept = saved?.s3 != null;
    if (s3.accessKeyId.isEmpty && !kept) {
      throw const RepoException(
        RepoErrorKind.invalidArgument,
        'the access key is 1 to 200 characters',
      );
    }
    if (s3.secretAccessKey.isEmpty && (!kept || s3.accessKeyId.isNotEmpty)) {
      throw RepoException(
        RepoErrorKind.invalidArgument,
        kept
            ? 'a new access key needs its secret key'
            : 'the secret key is 1 to 200 characters',
      );
    }
  }

  /// The storage a test last took its saved keys from, for tests.
  int? lastStorageTestKeysFrom;

  @override
  Future<StorageTestResult> testStorage(
    String serverKey, {
    int? storageId,
    S3Config? s3,
    int? keysFrom,
  }) async {
    final server = _server(serverKey);
    if (server.info.ownerId != server.selfId) {
      throw const RepoException(
        RepoErrorKind.forbidden,
        'Only the owner manages storage.',
      );
    }
    if (s3 != null) {
      _checkKeys(
        s3,
        saved: server.storage.backends
            .where((b) => b.id == keysFrom)
            .firstOrNull,
      );
    }
    lastStorageTestKeysFrom = keysFrom;
    await _latency();
    return const StorageTestResult(
      steps: [
        StorageTestStep(name: 'List objects', ok: true, detail: 'OK'),
        StorageTestStep(name: 'Put object', ok: true, detail: 'OK'),
        StorageTestStep(name: 'Get object', ok: true, detail: 'OK'),
        StorageTestStep(name: 'Delete object', ok: true, detail: 'OK'),
      ],
      ok: true,
    );
  }

  @override
  Future<StorageInfo> activateStorage(String serverKey, int storageId) async {
    final server = _server(serverKey);
    if (server.info.ownerId != server.selfId) {
      throw const RepoException(
        RepoErrorKind.forbidden,
        'Only the owner manages storage.',
      );
    }
    await _latency();
    final backends = server.storage.backends.map((b) {
      return StorageBackend(
        id: b.id,
        kind: b.kind,
        name: b.name,
        active: b.id == storageId,
        s3: b.s3,
        hasSecret: b.hasSecret,
        fileCount: b.fileCount,
        bytes: b.bytes,
      );
    }).toList();
    final updated = StorageInfo(
      backends: backends,
      moveStatus: server.storage.moveStatus,
      tempFreeBytes: server.storage.tempFreeBytes,
    );
    server.storage = updated;
    _emit(StorageEvent(serverKey, updated));
    return updated;
  }

  @override
  Future<StorageInfo> removeStorage(String serverKey, int storageId) async {
    final server = _server(serverKey);
    if (server.info.ownerId != server.selfId) {
      throw const RepoException(
        RepoErrorKind.forbidden,
        'Only the owner manages storage.',
      );
    }
    await _latency();
    final backends = server.storage.backends
        .where((b) => b.id != storageId)
        .toList();
    final updated = StorageInfo(
      backends: backends,
      moveStatus: server.storage.moveStatus,
      tempFreeBytes: server.storage.tempFreeBytes,
    );
    server.storage = updated;
    _emit(StorageEvent(serverKey, updated));
    return updated;
  }

  @override
  Future<StorageInfo> startStorageMove(String serverKey) async {
    final server = _server(serverKey);
    if (server.info.ownerId != server.selfId) {
      throw const RepoException(
        RepoErrorKind.forbidden,
        'Only the owner manages storage.',
      );
    }
    await _latency();
    final activeId = server.storage.backends.firstWhere((b) => b.active).id;
    final updated = StorageInfo(
      backends: server.storage.backends,
      moveStatus: StorageMove(
        toStorageId: activeId,
        running: true,
        filesDone: 0,
        filesTotal: 10,
        bytesDone: 0,
        bytesTotal: 1024 * 1024,
        failed: 0,
      ),
      tempFreeBytes: server.storage.tempFreeBytes,
    );
    server.storage = updated;
    _emit(StorageEvent(serverKey, updated));
    return updated;
  }

  @override
  Future<StorageInfo> stopStorageMove(String serverKey) async {
    final server = _server(serverKey);
    if (server.info.ownerId != server.selfId) {
      throw const RepoException(
        RepoErrorKind.forbidden,
        'Only the owner manages storage.',
      );
    }
    await _latency();
    final updated = StorageInfo(
      backends: server.storage.backends,
      moveStatus: null,
      tempFreeBytes: server.storage.tempFreeBytes,
    );
    server.storage = updated;
    _emit(StorageEvent(serverKey, updated));
    return updated;
  }

  int _mediaCacheSize = 12 * 1024 * 1024;

  @override
  Future<int> mediaCacheSize() async {
    return _mediaCacheSize;
  }

  @override
  Future<void> clearMediaCache() async {
    _mediaCacheSize = 0;
  }

  // Voice messages: answers as the core does, refusing what it refuses.

  int _nextDraftId = 1;
  final _voiceDrafts = <int, VoiceDraft>{};
  Timer? _recordingTimer;
  bool _recording = false;

  void emitVoiceRecordLevel(double level) => _emit(VoiceRecordLevel(level));

  void emitVoiceRecordStopped(VoiceStopReason reason) {
    _recordingTimer?.cancel();
    _emit(VoiceRecordStopped(reason));
  }

  @override
  void voiceRecordStart(int maxSeconds) {
    if (_recording) {
      throw const RepoException(
        RepoErrorKind.invalidArgument,
        'already recording',
      );
    }
    _recording = true;
    _recordingTimer = Timer.periodic(
      const Duration(milliseconds: 100),
      (_) => _emit(const VoiceRecordLevel(0.5)),
    );
  }

  @override
  Future<VoiceDraft> voiceRecordStop() async {
    if (!_recording) {
      throw const RepoException(
        RepoErrorKind.invalidArgument,
        'Nothing was recorded.',
      );
    }
    _recording = false;
    _recordingTimer?.cancel();
    final draft = VoiceDraft(
      id: _nextDraftId++,
      durationMs: 3000,
      waveform: List.filled(128, 120),
    );
    _voiceDrafts[draft.id] = draft;
    return draft;
  }

  @override
  void voiceRecordCancel() {
    _recording = false;
    _recordingTimer?.cancel();
  }

  @override
  void voiceDraftDiscard(int draftId) => _voiceDrafts.remove(draftId);

  @override
  Future<Message> sendVoiceMessage(
    String serverKey,
    int channelId,
    String nonce,
    int draftId,
  ) async {
    final server = _server(serverKey);
    _require(server, Permissions.sendVoiceMessages, channelId);
    final draft = _voiceDrafts[draftId];
    if (draft == null) {
      throw RepoException(
        RepoErrorKind.invalidArgument,
        'voice draft $draftId not found',
      );
    }
    final history = _history(server, channelId);
    final now = _clock();
    final messageId = _world.ids.at(now);
    final message = Message(
      id: messageId,
      channelId: channelId,
      authorId: server.selfId,
      content: '',
      createdAt: now,
      nonce: nonce,
      attachments: [
        Attachment(
          id: messageId + 1,
          filename: 'voice-message.ogg',
          contentType: 'audio/ogg',
          sizeBytes: 12000,
          kind: AttachmentKind.voiceMessage,
          durationMs: draft.durationMs,
          waveform: draft.waveform,
        ),
      ],
    );
    history.add(message);
    _voiceDrafts.remove(draftId);
    _emit(MessageCreated(serverKey, message));
    return message;
  }

  PlaybackItem? _playingItem;
  int _playbackPositionMs = 0;
  int _playbackDurationMs = 0;
  bool _playbackPlaying = false;
  double _playbackSpeed = 1.0;
  Timer? _playbackTimer;

  /// The speed last asked of the player, for tests.
  double get lastVoiceSpeed => _playbackSpeed;

  void _emitPlayback() {
    if (_playingItem case final item?) {
      _emit(
        PlaybackUpdate(
          item: item,
          positionMs: _playbackPositionMs,
          durationMs: _playbackDurationMs,
          playing: _playbackPlaying,
          buffering: false,
        ),
      );
    }
  }

  int _durationOf(PlaybackItem item) => switch (item) {
    DraftPlayback(:final draftId) => _voiceDrafts[draftId]?.durationMs ?? 0,
    // The attachment's length when this mock holds its message, else 3 s.
    AttachmentPlayback(:final serverKey, :final attachmentId) =>
      _world.servers
              .where((server) => server.key == serverKey)
              .expand((server) => server.messages.values)
              .expand((messages) => messages)
              .expand((message) => message.attachments)
              .where((attachment) => attachment.id == attachmentId)
              .firstOrNull
              ?.durationMs ??
          3000,
  };

  @override
  Future<void> voicePlay(
    PlaybackItem item,
    int positionMs,
    double speed,
  ) async {
    if (item case DraftPlayback(
      :final draftId,
    ) when !_voiceDrafts.containsKey(draftId)) {
      throw RepoException(
        RepoErrorKind.invalidArgument,
        'voice draft $draftId not found',
      );
    }
    _playbackTimer?.cancel();
    // Like the core: a voice message pauses the open media, which keeps
    // its place.
    if (_playingItem == _media && _media != null) {
      _mediaPositionMs = _playbackPositionMs;
    }
    _playingItem = item;
    _playbackDurationMs = _durationOf(item);
    _playbackPositionMs = positionMs;
    _playbackSpeed = speed;
    _playbackPlaying = true;
    _runPlayback(item);
    _emitPlayback();
  }

  /// Advances the position every 100 ms while playing.
  void _runPlayback(PlaybackItem item) {
    _playbackTimer?.cancel();
    _playbackTimer = Timer.periodic(const Duration(milliseconds: 100), (timer) {
      _playbackPositionMs += (100 * _playbackSpeed).toInt();
      if (_playbackPositionMs >= _playbackDurationMs) {
        timer.cancel();
        _playbackPlaying = false;
        // Like the core: a voice message's player ends with it, so a
        // resume after the end finds nothing; the media stays open.
        if (item != _media) _playingItem = null;
        _emit(PlaybackEnded(item));
      } else {
        _emitPlayback();
      }
    });
  }

  @override
  void voicePause() {
    _playbackTimer?.cancel();
    _playbackPlaying = false;
    _emitPlayback();
  }

  @override
  void voiceResume() {
    if (_playingItem case final item?) {
      _playbackPlaying = true;
      _runPlayback(item);
      _emitPlayback();
    }
  }

  @override
  void voiceSeek(int positionMs) {
    _playbackPositionMs = positionMs;
    _emitPlayback();
  }

  @override
  void voiceSetSpeed(double speed) {
    _playbackSpeed = speed;
    _emitPlayback();
  }

  @override
  void voiceStop() {
    _playbackTimer?.cancel();
    _playbackPlaying = false;
    _playingItem = null;
  }

  bool mockMediaSupported = true;

  /// The media open, its length, and its place while a voice message
  /// plays.
  AttachmentPlayback? _media;

  /// The media open in this mock's player, for tests.
  AttachmentPlayback? get openMediaForTest => _media;
  int _mediaDurationMs = 0;
  int _mediaPositionMs = 0;

  @override
  bool mediaSupported() => mockMediaSupported;

  @override
  Future<MediaHandle> mediaOpen(String serverKey, int attachmentId) async {
    if (!mediaSupported()) {
      throw const RepoException(
        RepoErrorKind.invalidArgument,
        "This computer can't play media yet",
      );
    }
    final att = _world.servers
        .where((server) => server.key == serverKey)
        .expand((server) => server.messages.values)
        .expand((messages) => messages)
        .expand((message) => message.attachments)
        .where((attachment) => attachment.id == attachmentId)
        .firstOrNull;
    final hasVideo = att == null || att.kind == AttachmentKind.video;
    final handle = MediaHandle(
      textureId: hasVideo ? (attachmentId > 0 ? attachmentId : 42) : null,
      durationMs: att?.durationMs ?? 10000,
      width: att?.width ?? 320,
      height: att?.height ?? 240,
      hasVideo: hasVideo,
    );
    mediaClose();
    _media = AttachmentPlayback(serverKey, attachmentId);
    _mediaDurationMs = handle.durationMs;
    _mediaPositionMs = 0;
    return handle;
  }

  @override
  void mediaPlay() {
    final media = _media;
    if (media == null) return;
    if (_playingItem != media) {
      _playbackTimer?.cancel();
      _playingItem = media;
      _playbackDurationMs = _mediaDurationMs;
      _playbackPositionMs = _mediaPositionMs;
      _playbackSpeed = 1.0;
    }
    // After the end it starts again, as the core's player does.
    if (_playbackPositionMs >= _playbackDurationMs) _playbackPositionMs = 0;
    _playbackPlaying = true;
    _runPlayback(media);
    _emitPlayback();
  }

  @override
  void mediaPause() {
    if (_playingItem != _media) return;
    _playbackTimer?.cancel();
    _playbackPlaying = false;
    _emitPlayback();
  }

  @override
  void mediaSeek(int positionMs) {
    if (_media == null) return;
    if (_playingItem != _media) {
      _mediaPositionMs = positionMs;
      return;
    }
    _playbackPositionMs = positionMs;
    _emitPlayback();
  }

  /// The last volume asked for, as `(volume, muted)`.
  (double, bool)? lastMediaVolume;

  @override
  void mediaSetVolume(double volume, bool muted) {
    if (_media != null) lastMediaVolume = (volume, muted);
  }

  /// Every speed asked for, in order.
  final mediaSpeeds = <double>[];

  @override
  void mediaSetSpeed(double speed) {
    if (_media != null) mediaSpeeds.add(speed);
  }

  @override
  void mediaClose() {
    if (_media == null) return;
    if (_playingItem == _media) {
      _playbackTimer?.cancel();
      _playbackPlaying = false;
      _playingItem = null;
    }
    _media = null;
  }

  // Private messages (Milestone E4, Task 17) --------------------------------

  @override
  RepoException? get privateUnavailable => _privateUnavailable;

  @override
  bool get privateStartedFresh => _privateStartedFresh;

  @override
  void acknowledgePrivateStartedFresh() {
    _privateStartedFresh = false;
  }

  @override
  bool get privateKeysReset => _privateKeysReset;

  @override
  void acknowledgePrivateKeysReset() {
    _privateKeysReset = false;
  }

  @override
  Future<List<PrivateContact>> privateContacts() =>
      _privateWorld.privateContacts();

  @override
  Future<List<PrivateMessage>> privateMessages(
    String peer, {
    String? before,
    int limit = 50,
  }) async {
    if (debugHistoryDelay > Duration.zero) {
      await Future<void>.delayed(debugHistoryDelay);
    }
    return _privateWorld.privateMessages(peer, before: before, limit: limit);
  }

  @override
  Future<PrivateMessage> sendPrivateMessage(String peer, String content) =>
      _privateWorld.sendPrivateMessage(peer, content, now: _clock());

  @override
  Future<void> editPrivateMessage(
    String peer,
    String messageId,
    String content,
  ) =>
      _privateWorld.editPrivateMessage(peer, messageId, content, now: _clock());

  @override
  Future<void> deletePrivateMessage(String peer, String messageId) =>
      _privateWorld.deletePrivateMessage(peer, messageId);

  @override
  Future<void> retryPrivateMessage(String messageId) =>
      _privateWorld.retryPrivateMessage(messageId);

  @override
  Future<void> sendFriendRequest(String serverKey, int userId) {
    final member = _world.servers
        .where((s) => s.key == serverKey)
        .firstOrNull
        ?.members[userId];
    if (member?.displayName == 'Quiet Quinn' || userId == 2009) {
      throw const RepoException(
        RepoErrorKind.friendRequestsClosed,
        "This user isn't accepting friend requests.",
      );
    }
    return _privateWorld.sendFriendRequest(serverKey, userId, now: _clock());
  }

  set answerFriendRequestFailure(RepoException? err) =>
      _privateWorld.answerFriendRequestFailure = err;

  set savePrivacySettingsFailure(RepoException? err) =>
      _privateWorld.savePrivacySettingsFailure = err;

  @override
  Future<void> answerFriendRequest(String peer, {required bool accept}) =>
      _privateWorld.answerFriendRequest(peer, accept: accept);

  @override
  Future<void> cancelFriendRequest(String peer) =>
      _privateWorld.cancelFriendRequest(peer);

  @override
  Future<void> removeFriend(String peer) => _privateWorld.removeFriend(peer);

  @override
  Future<void> acceptMessageRequest(String peer) =>
      _privateWorld.acceptMessageRequest(peer);

  @override
  Future<void> ignoreMessageRequest(String peer) =>
      _privateWorld.ignoreMessageRequest(peer);

  @override
  Future<void> blockUser(String peer) => _privateWorld.blockUser(peer);

  @override
  Future<void> unblockUser(String peer) => _privateWorld.unblockUser(peer);

  @override
  Future<PrivacySettings> privacySettings() => _privateWorld.privacySettings();

  @override
  Future<void> savePrivacySettings(PrivacySettings settings) =>
      _privateWorld.savePrivacySettings(settings);

  @override
  Future<PrivateContact> openConversation(String serverKey, int userId) =>
      _privateWorld.openConversation(serverKey, userId, now: _clock());

  @override
  Future<void> moveConversation(String peer, String serverKey) =>
      _privateWorld.moveConversation(
        peer,
        serverKey,
        serverName:
            _world.servers
                .where((s) => s.key == serverKey)
                .firstOrNull
                ?.info
                .name ??
            serverKey,
        now: _clock(),
      );

  @override
  Future<void> moveConversationToo(String peer, String messageId) =>
      _privateWorld.moveConversationToo(peer, messageId, now: _clock());

  @override
  Future<void> sendPrivateTyping(String peer) =>
      _privateWorld.sendPrivateTyping(peer);

  @override
  Future<void> markPrivateRead(String peer) =>
      _privateWorld.markPrivateRead(peer);

  @override
  Future<void> setPrivateMuted(String peer, {required bool muted}) =>
      _privateWorld.setPrivateMuted(peer, muted: muted);

  @override
  Future<void> hideConversation(String peer) =>
      _privateWorld.hideConversation(peer);

  @override
  Future<KeyWords> privateWords(String peer, {bool newKeys = false}) =>
      _privateWorld.privateWords(peer, newKeys: newKeys);

  @override
  Future<void> verifyPrivate(
    String peer, {
    required bool matched,
    required String keys,
    bool newKeys = false,
  }) => _privateWorld.verifyPrivate(
    peer,
    matched: matched,
    keys: keys,
    newKeys: newKeys,
  );

  @override
  Future<void> acceptNewPrivateKeys(String peer) =>
      _privateWorld.acceptNewPrivateKeys(peer);

  @override
  Future<({List<OwnDevice> devices, bool hasChats})> ownDevices() =>
      _privateWorld.listOwnDevices();

  @override
  Future<KeyWords> pairingWords(String deviceId) =>
      _privateWorld.pairingWords(deviceId);

  @override
  Future<void> approveOwnDevice(String deviceId, {required String keys}) =>
      _privateWorld.approveOwnDevice(deviceId, keys: keys);

  @override
  Future<void> acceptKeysFrom(
    String deviceId, {
    required bool matched,
    required String keys,
  }) => _privateWorld.acceptKeysFrom(deviceId, matched: matched, keys: keys);

  @override
  Future<void> rejectOwnDevice(String deviceId) =>
      _privateWorld.rejectOwnDevice(deviceId);

  @override
  Future<PluginReview> uploadPluginPackage(
    String serverKey,
    Uint8List bytes,
  ) async {
    final server = _server(serverKey);
    final id = 'plugin-${server.plugins.length + 1}';
    final plugin = Plugin(
      id: id,
      name: 'Uploaded Plugin',
      version: '0.1.0',
      author: 'Author',
      description: 'Uploaded plugin package',
      userId: 9900 + server.plugins.length,
      roleId: 90 + server.plugins.length,
      installedAt: _clock(),
      updatedAt: _clock(),
      signature: PluginSignature.unsigned,
    );
    final review = PluginReview(
      reviewId: 'rev-${server.pluginReviews.length + 1}',
      plugin: plugin,
      expiresAt: _clock().add(const Duration(hours: 1)),
    );
    server.pluginReviews[review.reviewId] = review;
    _emit(PluginReviewUpdated(serverKey, review));
    return review;
  }

  @override
  Future<List<Plugin>> fetchPlugins(String serverKey) async {
    final server = _server(serverKey);
    return server.plugins.values.toList();
  }

  @override
  Future<List<PluginReview>> fetchPluginReviews(String serverKey) async {
    final server = _server(serverKey);
    return server.pluginReviews.values.toList();
  }

  @override
  Future<Plugin> confirmPluginReview(
    String serverKey,
    String reviewId,
    List<String> granted,
    List<PluginConfigValue> config,
    bool acceptLicense,
  ) async {
    final server = _server(serverKey);
    final review = server.pluginReviews.remove(reviewId);
    if (review == null) {
      throw RepoException(RepoErrorKind.notFound, 'not found: $reviewId');
    }
    final plugin = review.plugin.copyWith(
      state: PluginState.running,
      config: config,
    );
    server.plugins[plugin.id] = plugin;
    server.pluginUsers[plugin.userId] = PluginUser(
      userId: plugin.userId,
      pluginId: plugin.id,
      name: plugin.name,
    );
    _emit(PluginReviewRemoved(serverKey, reviewId));
    _emit(PluginUpdated(serverKey, plugin));
    _emit(PluginUsersUpdated(serverKey, server.pluginUsers.values.toList()));
    return plugin;
  }

  @override
  Future<void> discardPluginReview(String serverKey, String reviewId) async {
    final server = _server(serverKey);
    if (server.pluginReviews.remove(reviewId) != null) {
      _emit(PluginReviewRemoved(serverKey, reviewId));
    }
  }

  @override
  Future<Plugin> setPluginPermissions(
    String serverKey,
    String pluginId,
    List<String> granted,
  ) async {
    final server = _server(serverKey);
    final plugin = server.plugins[pluginId];
    if (plugin == null) {
      throw RepoException(
        RepoErrorKind.notFound,
        'plugin not found: $pluginId',
      );
    }
    final updated = plugin.copyWith(
      permissions: [
        for (final p in plugin.permissions)
          PluginPermissionGrant(
            name: p.name,
            granted: granted.contains(p.name),
            grantable: p.grantable,
          ),
      ],
    );
    server.plugins[pluginId] = updated;
    _emit(PluginUpdated(serverKey, updated));
    return updated;
  }

  @override
  Future<Plugin> setPluginConfig(
    String serverKey,
    String pluginId,
    List<PluginConfigValue> config,
  ) async {
    final server = _server(serverKey);
    final plugin = server.plugins[pluginId];
    if (plugin == null) {
      throw RepoException(
        RepoErrorKind.notFound,
        'plugin not found: $pluginId',
      );
    }
    final updated = plugin.copyWith(config: config);
    server.plugins[pluginId] = updated;
    _emit(PluginUpdated(serverKey, updated));
    return updated;
  }

  @override
  Future<Plugin> setPluginRunning(
    String serverKey,
    String pluginId,
    bool running,
  ) async {
    final server = _server(serverKey);
    final plugin = server.plugins[pluginId];
    if (plugin == null) {
      throw RepoException(
        RepoErrorKind.notFound,
        'plugin not found: $pluginId',
      );
    }
    final updated = plugin.copyWith(
      state: running ? PluginState.running : PluginState.stopped,
    );
    server.plugins[pluginId] = updated;
    _emit(PluginUpdated(serverKey, updated));
    return updated;
  }

  @override
  Future<Plugin> restartPlugin(String serverKey, String pluginId) async {
    final server = _server(serverKey);
    final plugin = server.plugins[pluginId];
    if (plugin == null) {
      throw RepoException(
        RepoErrorKind.notFound,
        'plugin not found: $pluginId',
      );
    }
    final updated = plugin.copyWith(state: PluginState.running);
    server.plugins[pluginId] = updated;
    _emit(PluginUpdated(serverKey, updated));
    return updated;
  }

  @override
  Future<void> uninstallPlugin(
    String serverKey,
    String pluginId, {
    required bool deleteData,
  }) async {
    final server = _server(serverKey);
    final removed = server.plugins.remove(pluginId);
    if (removed != null) {
      server.pluginUsers.remove(removed.userId);
      _emit(PluginRemoved(serverKey, pluginId));
      _emit(PluginUsersUpdated(serverKey, server.pluginUsers.values.toList()));
    }
  }

  @override
  Future<List<PluginLogLine>> fetchPluginLog(
    String serverKey,
    String pluginId, {
    int? before,
    int limit = 200,
  }) async {
    final server = _server(serverKey);
    final logs = server.pluginLogs[pluginId] ?? const [];
    return logs.take(limit).toList();
  }

  @override
  Future<void> watchPluginLog(
    String serverKey,
    String pluginId, {
    required bool watch,
  }) async {}

  @override
  Future<CreatedPluginDevToken> createPluginDevToken(
    String serverKey,
    String pluginId, {
    int days = 7,
  }) async {
    final server = _server(serverKey);
    final token = PluginDevToken(
      id: server.pluginDevTokens.length + 1,
      pluginId: pluginId,
      createdBy: server.selfId,
      createdAt: _clock(),
      expiresAt: _clock().add(Duration(days: days)),
    );
    server.pluginDevTokens.add(token);
    return CreatedPluginDevToken(
      token: token,
      secret: 'ocdev_mocksecret1234567890',
      serverFingerprint: server.fingerprint,
    );
  }

  @override
  Future<void> revokePluginDevToken(String serverKey, int tokenId) async {
    final server = _server(serverKey);
    server.pluginDevTokens.removeWhere((t) => t.id == tokenId);
  }

  @override
  Future<List<PluginDevToken>> fetchPluginDevTokens(String serverKey) async {
    final server = _server(serverKey);
    return server.pluginDevTokens.toList();
  }

  // Plugin views and custom channels -----------------------------------------

  @override
  Stream<ViewOutput> get viewOutputs => _viewOutputsController.stream;

  @override
  Future<ViewOpen> openView(String serverKey, int channelId) async {
    viewOpens++;
    final server = _server(serverKey);
    final pluginId = server.channels[channelId]?.pluginId ?? 'counter';
    if (_needsAgreement(serverKey, pluginId) case final needs?) return needs;
    final viewId = _openMockView(pluginId);
    _channelViews[viewId] = (pluginId: pluginId, channelId: channelId);
    return openAs?.call(pluginId, viewId) ?? _webOpen(pluginId, viewId);
  }

  /// How many times a view was asked to open, channel or activity.
  int viewOpens = 0;

  /// The urls [fetchForView] was asked for, in order.
  final viewFetches = <String>[];

  /// When set, [viewUpload] answers only once it completes, for a test of
  /// what happens while an upload is on its way to the server.
  Completer<void>? uploadGate;

  /// What opening a view gives instead of the plugin's web app, for tests
  /// of the other answers; null opens the web app.
  ViewOpen? Function(String pluginId, String viewId)? openAs;

  /// Sends [json] to [viewId]'s page, as the core passes on what the server
  /// sends a view.
  void sendToView(String viewId, String json) {
    if (_viewOutputsController.isClosed) return;
    _viewOutputsController.add(ViewOutput(viewId: viewId, json: json));
  }

  /// A mock web app view: its storage and origin are named after the
  /// plugin, as the core names them after the server and plugin.
  ViewOpenWeb _webOpen(String pluginId, String viewId) => ViewOpenWeb(
    viewId: viewId,
    storageId: 'mock-$pluginId',
    origin: 'opencord-plugin://mock-$pluginId',
    entryUrl: 'opencord-plugin://mock-$pluginId/web/index.html',
    showErrors: true,
  );

  /// The plugin screens this device agreed to, per server and plugin.
  final agreedScreens = <(String, String)>{};

  /// Plugins whose page dialogs this device turned off.
  final dialogsOff = <(String, String)>{};

  /// Web app data on this device; tests add to it.
  final storedWebApps = <WebStorage>[];

  /// What [readClipboardText] gives.
  String? clipboardText;

  ViewOpenNeedsAgreement? _needsAgreement(String serverKey, String pluginId) =>
      switch (_agreement(serverKey, pluginId)) {
        AgreementNeeded(:final info) => ViewOpenNeedsAgreement(info),
        AgreementCovered() => null,
      };

  /// A plugin with a screen needs this device to agree before it first
  /// opens.
  AgreementState _agreement(String serverKey, String pluginId) {
    final plugin = _server(serverKey).plugins[pluginId];
    if (plugin == null ||
        !plugin.hasScreen ||
        agreedScreens.contains((serverKey, pluginId))) {
      return const AgreementCovered();
    }
    return AgreementNeeded(
      WebAppInfo(
        pluginId: pluginId,
        name: plugin.name,
        author: plugin.author,
        verified: plugin.githubCheck == GithubCheck.verified,
      ),
    );
  }

  @override
  Future<AgreementState> websiteAgreement(
    String serverKey,
    String pluginId,
  ) async => _agreement(serverKey, pluginId);

  @override
  Future<void> agreeToWebsites(String serverKey, String pluginId) async {
    agreedScreens.add((serverKey, pluginId));
  }

  @override
  Future<List<PluginSetting>> pluginSettings() async => [
    for (final key in {...agreedScreens, ...dialogsOff})
      PluginSetting(
        server: key.$1,
        serverName: _server(key.$1).info.name,
        pluginId: key.$2,
        pluginName: _server(key.$1).plugins[key.$2]?.name ?? key.$2,
        agreed: agreedScreens.contains(key),
        dialogsAllowed: !dialogsOff.contains(key),
      ),
  ];

  @override
  Future<void> forgetWebsites(String serverKey, String pluginId) async {
    agreedScreens.remove((serverKey, pluginId));
  }

  @override
  Future<void> setDialogsAllowed(
    String serverKey,
    String pluginId,
    bool allowed,
  ) async {
    allowed
        ? dialogsOff.remove((serverKey, pluginId))
        : dialogsOff.add((serverKey, pluginId));
  }

  /// Called before the init script is made; a test closes the view here, as
  /// the server can between opening it and this call.
  void Function(String viewId)? onInitScript;

  @override
  Future<String> webAppInitScript(String viewId, String startJson) async {
    onInitScript?.call(viewId);
    if (jsonDecode(startJson) case {'session': final Object? session}) {
      _checkSession(session);
    }
    return 'window.__opencordStart = $startJson;';
  }

  /// Refuses a page's noted session as the core does: not a JSON text of
  /// `[key, value]` texts within 1 MiB, or one with half a surrogate pair
  /// (serde_json refuses those, where Dart's JSON reads them).
  static void _checkSession(Object? session) {
    if (session == null) return;
    const refused = RepoException(
      RepoErrorKind.invalidArgument,
      'the session is a list of [key, value] texts',
    );
    if (session is! String) throw refused;
    if (utf8.encode(session).length > 1048576) throw refused;
    final Object? pairs;
    try {
      pairs = jsonDecode(session);
    } on FormatException {
      throw refused;
    }
    if (pairs is! List) throw refused;
    for (final pair in pairs) {
      if (pair case [final String key, final String value]) {
        if (_halfSurrogate(key) || _halfSurrogate(value)) throw refused;
      } else {
        throw refused;
      }
    }
  }

  static bool _halfSurrogate(String text) {
    for (var i = 0; i < text.length; i++) {
      final unit = text.codeUnitAt(i);
      if (unit >= 0xD800 && unit <= 0xDBFF) {
        final next = i + 1 < text.length ? text.codeUnitAt(i + 1) : 0;
        if (next < 0xDC00 || next > 0xDFFF) return true;
        i++;
      } else if (unit >= 0xDC00 && unit <= 0xDFFF) {
        return true;
      }
    }
    return false;
  }

  @override
  Future<String?> readClipboardText() async {
    clipboardReads++;
    return clipboardText;
  }

  /// How often [readClipboardText] read the clipboard.
  int clipboardReads = 0;

  @override
  Future<PickedFile> webAppPick(String viewId, String path) async {
    final name = path.split(RegExp(r'[/\\]')).last;
    return PickedFile(
      token: 'mock-pick-${++_nextPick}',
      name: name,
      type: 'application/octet-stream',
      size: 0,
    );
  }

  int _nextPick = 0;

  @override
  Future<List<WebStorage>> webStorages() async => List.of(storedWebApps);

  @override
  Future<void> forgetWebStorage(String storageId) async {
    storedWebApps.removeWhere((storage) => storage.storageId == storageId);
    _webNotes.removeWhere((key, _) => key.$1 == storageId);
  }

  /// Stands for each plugin's web files hash (1 when unset): a test raises
  /// it as an update would change the files.
  final mockWebFilesVersion = <String, int>{};

  /// The plugin and channel of each open channel view.
  final _channelViews = <String, ({String pluginId, int channelId})>{};

  /// Pages' notes by storage and place, as the core keeps them on disk.
  final _webNotes =
      <(String, String), ({String note, int files, DateTime saved})>{};

  static const _noteMaxBytes = 3 * 1024 * 1024;
  static const _noteMaxAge = Duration(days: 30);

  /// The storage and files version a note of [viewId]'s page is kept with:
  /// the view must be open, and [place] its channel.
  ({String storageId, int files}) _noted(String viewId, String place) {
    final view = _channelViews[viewId];
    if (view == null) {
      throw const RepoException(
        RepoErrorKind.invalidArgument,
        "that view isn't open",
      );
    }
    if (place != 'channel:${view.channelId}') {
      throw const RepoException(
        RepoErrorKind.invalidArgument,
        "a note's place is its view's channel",
      );
    }
    return (
      storageId: 'mock-${view.pluginId}',
      files: mockWebFilesVersion[view.pluginId] ?? 1,
    );
  }

  /// Called before a note is kept; a test closes the view here, or fails
  /// the call, as the core can while a note is on its way.
  void Function(String viewId)? onSaveNote;

  @override
  Future<void> saveWebNote(String viewId, String place, String note) async {
    onSaveNote?.call(viewId);
    final noted = _noted(viewId, place);
    if (utf8.encode(note).length > _noteMaxBytes) {
      throw const RepoException(
        RepoErrorKind.invalidArgument,
        'the note is too big',
      );
    }
    _webNotes[(noted.storageId, place)] = (
      note: note,
      files: noted.files,
      saved: _clock(),
    );
  }

  @override
  Future<String?> loadWebNote(String viewId, String place) async {
    final noted = _noted(viewId, place);
    final key = (noted.storageId, place);
    final kept = _webNotes[key];
    if (kept == null) return null;
    final fresh = _clock().difference(kept.saved) < _noteMaxAge;
    if (kept.files == noted.files && fresh) return kept.note;
    _webNotes.remove(key);
    return null;
  }

  /// The note kept for [place] of [storageId], read as it is on disk.
  String? webNoteOf(String storageId, String place) =>
      _webNotes[(storageId, place)]?.note;

  @override
  Future<void> dropWebNote(String storageId, String place) async {
    _webNotes.remove((storageId, place));
  }

  /// What [fetchForView] answers; by default every url is a 404.
  Future<WebAreaResponse> Function(String viewId, String url)? onFetchForView;

  @override
  Future<WebAreaResponse> fetchForView(String viewId, String url) async {
    viewFetches.add(url);
    return await onFetchForView?.call(viewId, url) ??
        WebAreaResponse.bytes(
          status: 404,
          headers: const {},
          bytes: Uint8List(0),
        );
  }

  /// Starts [pluginId]'s mock script for a new view. Its first batch goes
  /// out in a microtask, once the caller holds the id and could listen.
  String _openMockView(String pluginId) {
    final viewId = 'mock_view_${++_nextViewId}';
    final factory = _mockViewFactories[pluginId] ?? _defaultCounterMockView;
    final script = factory(viewId);
    _activeMockViews[viewId] = script;

    final initialBatch = script('{"kind":"init"}');
    if (initialBatch != null) {
      _noteSeq(viewId, initialBatch);
      _unclaimedOutputs
          .putIfAbsent(viewId, () => [])
          .add(ViewOutput(viewId: viewId, json: initialBatch));
    }

    _activeViews.add(viewId);
    final unconsumed = _unclaimedOutputs.remove(viewId);
    if (unconsumed != null && unconsumed.isNotEmpty) {
      scheduleMicrotask(() {
        if (_activeViews.contains(viewId) && !_viewOutputsController.isClosed) {
          for (final output in unconsumed) {
            _viewOutputsController.add(output);
          }
        }
      });
    }
    return viewId;
  }

  /// Every view input, as (view id, json).
  final viewInputs = <(String, String)>[];

  @override
  void viewInput(String viewId, String json) {
    viewInputs.add((viewId, json));
    final script = _activeMockViews[viewId];
    if (script != null) {
      final batch = script(json);
      if (batch != null && !_viewOutputsController.isClosed) {
        _noteSeq(viewId, batch);
        _viewOutputsController.add(ViewOutput(viewId: viewId, json: batch));
      }
    }
  }

  @override
  Future<void> closeView(String viewId) async {
    closedViews.add(viewId);
    _channelViews.remove(viewId);
    _activeViews.remove(viewId);
    _unclaimedOutputs.remove(viewId);
    _activeMockViews.remove(viewId);
    _viewSeqs.remove(viewId);
    if (_activityViews.remove(viewId) case final place?) {
      final server = _world.servers
          .where((server) => server.key == place.server)
          .firstOrNull;
      if (server != null) {
        _setViewer(server, place.session, viewing: false);
      }
    }
  }

  /// Remembers the seq of a batch [viewId] sent, so a `closed` batch can
  /// come after it.
  void _noteSeq(String viewId, String batch) {
    try {
      if (jsonDecode(batch) case {'seq': final int seq}) {
        _viewSeqs[viewId] = seq;
      }
    } on FormatException {
      // A script that sends a broken batch on purpose, for the renderer's
      // error state: the renderer refuses it, so no seq to come after.
    }
  }

  /// As the core does when the server closes a view: a `closed` state for
  /// the page, then nothing more from its script. The app still
  /// calls [closeView] when it lets the view go.
  void _closeViewWith(String viewId, String reason) {
    _activityViews.remove(viewId);
    if (_activeMockViews.remove(viewId) == null) return;
    _viewSeqs.remove(viewId);
    sendToView(
      viewId,
      jsonEncode({'t': 'state', 'state': 'closed', 'reason': reason}),
    );
  }

  // Activities (plugins M3) --------------------------------------------------

  @override
  Future<ActivitySession> startActivity(
    String serverKey,
    int channelId,
    String pluginId,
    String activityKey,
  ) async {
    final server = _server(serverKey);
    if (_calls[serverKey] != channelId) {
      throw const RepoException(
        RepoErrorKind.invalidArgument,
        'join the call to start an activity',
      );
    }
    _require(server, Permissions.startActivities, channelId);
    final registered =
        server.pluginActivities
            .where(
              (known) =>
                  known.pluginId == pluginId &&
                  known.activityKey == activityKey,
            )
            .firstOrNull ??
        (throw const RepoException(
          RepoErrorKind.pluginUnavailable,
          'this activity is unavailable',
        ));
    final inThisCall = [
      for (final other in server.activitySessions.values)
        if (other.channelId == channelId) other,
    ];
    final running = inThisCall
        .where(
          (other) =>
              other.pluginId == pluginId && other.activityKey == activityKey,
        )
        .firstOrNull;
    if (running != null) return running;
    if (inThisCall.length >= activitySessionsPerCall) {
      throw const RepoException(
        RepoErrorKind.pluginLimit,
        'this call already has $activitySessionsPerCall activities',
      );
    }
    final started = ActivitySession(
      id: _world.ids.at(_clock()),
      channelId: channelId,
      pluginId: pluginId,
      activityKey: activityKey,
      name: registered.name,
      icon: registered.icon,
      pluginName: registered.pluginName,
      starterId: server.selfId,
      startedAt: _clock(),
    );
    server.activitySessions[started.id] = started;
    _emit(ActivitySessionStarted(serverKey, started));
    return started;
  }

  @override
  Future<void> endActivity(String serverKey, int sessionId) async {
    final server = _server(serverKey);
    final session = server.activitySessions[sessionId];
    if (session == null ||
        !server.selfChannelPermissions.containsKey(session.channelId)) {
      throw const RepoException(
        RepoErrorKind.notFound,
        'activity session not found',
      );
    }
    final manages = server.selfChannelPermissions[session.channelId]!.has(
      Permissions.manageChannels,
    );
    // Its last viewer may end it too: no one else has it open.
    final lastViewer =
        session.viewerIds.length == 1 &&
        session.viewerIds.single == server.selfId;
    if (session.starterId != server.selfId && !manages && !lastViewer) {
      throw const RepoException(
        RepoErrorKind.forbidden,
        'only its starter, someone who manages the channel or the last one '
        'with it open ends an activity',
      );
    }
    _endActivitySession(server, sessionId, ActivityEndReason.ended);
  }

  @override
  Future<ViewOpen> openActivityView(
    String serverKey,
    ActivitySession session,
  ) async {
    viewOpens++;
    final server = _server(serverKey);
    final running =
        server.activitySessions[session.id] ??
        (throw const RepoException(
          RepoErrorKind.notFound,
          'activity session not found',
        ));
    if (_calls[serverKey] != running.channelId) {
      throw const RepoException(
        RepoErrorKind.forbidden,
        'join the call to open this activity',
      );
    }
    if (_needsAgreement(serverKey, running.pluginId) case final needs?) {
      return needs;
    }
    final viewId = _openMockView(running.pluginId);
    _activityViews[viewId] = (server: serverKey, session: running.id);
    _setViewer(server, running.id, viewing: true);
    return openAs?.call(running.pluginId, viewId) ??
        _webOpen(running.pluginId, viewId);
  }

  /// Adds the current user to a session's viewers, or takes them off, and
  /// tells everyone when that changed it.
  void _setViewer(MockServer server, int sessionId, {required bool viewing}) {
    final session = server.activitySessions[sessionId];
    if (session == null) return;
    final viewers = {...session.viewerIds};
    final changed = viewing
        ? viewers.add(server.selfId)
        : viewers.remove(server.selfId);
    if (!changed) return;
    final updated = session.copyWith(
      viewerIds: List.unmodifiable(viewers.toList()..sort()),
    );
    server.activitySessions[sessionId] = updated;
    _emit(ActivitySessionChanged(server.key, updated));
  }

  /// Ends a session: its views here close with `activity_ended`, and
  /// everyone hears why it ended.
  void _endActivitySession(
    MockServer server,
    int sessionId,
    ActivityEndReason reason,
  ) {
    final session = server.activitySessions.remove(sessionId);
    if (session == null) return;
    for (final MapEntry(key: viewId, value: place) in [
      ..._activityViews.entries,
    ]) {
      if (place.server == server.key && place.session == sessionId) {
        _closeViewWith(viewId, 'activity_ended');
      }
    }
    _emit(
      ActivitySessionEnded(server.key, sessionId, session.channelId, reason),
    );
  }

  /// Someone left [channelId]'s call: the current user's activity views
  /// there close with `left_call`, and a call left empty ends its
  /// sessions, as the server does.
  void _leftCall(MockServer server, int channelId, int userId) {
    if (userId == server.selfId) {
      for (final MapEntry(key: viewId, value: place) in [
        ..._activityViews.entries,
      ]) {
        if (place.server == server.key &&
            server.activitySessions[place.session]?.channelId == channelId) {
          _closeViewWith(viewId, 'left_call');
          _setViewer(server, place.session, viewing: false);
        }
      }
    }
    if (server.voice[channelId]?.isEmpty ?? true) {
      for (final sessionId in [
        for (final session in server.activitySessions.values)
          if (session.channelId == channelId) session.id,
      ]) {
        _endActivitySession(server, sessionId, ActivityEndReason.callEmpty);
      }
    }
  }

  String Function(String serverKey, String pluginId, String path)?
  onPluginAssetFile;
  final List<(String, String)> uploadedViews = [];

  /// What each uploaded file held when [viewUpload] read it.
  final uploadedBytes = <List<int>>[];

  @override
  Future<String> pluginAssetFile(
    String serverKey,
    String pluginId,
    String path,
    String sha256,
  ) async =>
      onPluginAssetFile?.call(serverKey, pluginId, path) ?? 'assets/$path';

  @override
  Future<UploadedFile> viewUpload(String viewId, String path) async {
    uploadedViews.add((viewId, path));
    final file = File(path);
    if (file.existsSync()) uploadedBytes.add(file.readAsBytesSync());
    await uploadGate?.future;
    return UploadedFile(name: path.split(RegExp(r'[/\\]')).last, size: 0);
  }

  @override
  Future<Channel> createPluginChannel(
    String serverKey, {
    required String pluginId,
    required String typeKey,
    required String name,
    String? topic,
    int? parentId,
  }) async {
    final server = _server(serverKey);
    if (createChannelError != null) throw createChannelError!;
    final id = _world.ids.at(_clock());
    final position = server.channels.values
        .where((c) => c.parentId == parentId && !c.isCategory)
        .length;
    final channel = Channel(
      id: id,
      kind: ChannelKind.plugin,
      name: name,
      topic: topic,
      parentId: parentId,
      position: position,
      pluginId: pluginId,
      typeKey: typeKey,
      pluginState: PluginChannelState.available,
    );
    server.channels[id] = channel;
    _emit(ChannelUpserted(serverKey, channel));
    return channel;
  }

  /// A server's settings, as its owner sees them; tests change what the
  /// environment holds, why local voice didn't start and the other nodes.
  MockHosting hostingOf(String serverKey) {
    final server = _server(serverKey);
    return _hosting.putIfAbsent(
      serverKey,
      () => MockHosting(isOwner: server.info.ownerId == server.selfId),
    );
  }

  final Map<String, MockHosting> _hosting = {};

  @override
  Future<HostingSettings> fetchHostingSettings(String serverKey) async {
    final hosting = hostingOf(serverKey);
    await _latency(60);
    return hosting.read();
  }

  @override
  Future<HostingSettings> updateHostingSettings(
    String serverKey,
    Map<String, String?> changes,
  ) async {
    final hosting = hostingOf(serverKey);
    await _latency();
    return hosting.update(changes);
  }
}

/// [domain] with some fields changed.
Domain _with(
  Domain domain, {
  DomainStatus? status,
  bool? active,
  bool? primary,
  bool? checking,
  int? publicPort,
  DomainCheck? lastCheck,
  DateTime? deactivatedAt,
  CertificateStatus? certificate,
}) => Domain(
  id: domain.id,
  hostname: domain.hostname,
  kind: domain.kind,
  publicPort: publicPort ?? domain.publicPort,
  status: status ?? domain.status,
  active: active ?? domain.active,
  primary: primary ?? domain.primary,
  problemSince: domain.problemSince,
  lastCheck: lastCheck ?? domain.lastCheck,
  checking: checking ?? domain.checking,
  users24h: domain.users24h,
  deactivatedAt: active == true ? null : deactivatedAt ?? domain.deactivatedAt,
  trustedCertificate: switch (certificate) {
    final certificate? =>
      certificate.state == CertificateState.valid && !certificate.test,
    null => domain.trustedCertificate,
  },
  certificate: certificate ?? domain.certificate,
);
