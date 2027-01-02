import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/hotkeys.dart';

import 'package:opencord/core/logs/app_log.dart';
import 'package:opencord/core/model/attachment.dart';
import 'package:opencord/core/model/message.dart';
import 'package:opencord/core/model/misc.dart';
import 'package:opencord/core/model/server.dart';
import 'package:opencord/core/model/video.dart';
import 'package:opencord/core/model/voice.dart';
import 'package:opencord/core/providers/activity_sessions.dart';
import 'package:opencord/core/providers/activity_state.dart';
import 'package:opencord/core/providers/mention_rules.dart';
import 'package:opencord/core/providers/channel_audience.dart';
import 'package:opencord/core/providers/lavalink_state.dart';
import 'package:opencord/core/providers/messages_state.dart';
import 'package:opencord/core/providers/commands_state.dart';
import 'package:opencord/core/providers/music_session_state.dart';
import 'package:opencord/core/providers/music_state.dart';
import 'package:opencord/core/providers/network_state.dart';
import 'package:opencord/core/providers/pins_state.dart';
import 'package:opencord/core/providers/playback_state.dart';
import 'package:opencord/core/providers/plugins_state.dart';
import 'package:opencord/core/providers/presence_state.dart';
import 'package:opencord/core/providers/private_state.dart';
import 'package:opencord/core/providers/server_state.dart';
import 'package:opencord/core/providers/sound_state.dart';
import 'package:opencord/core/providers/stream_state.dart';
import 'package:opencord/core/providers/typing_state.dart';
import 'package:opencord/core/providers/user_audio.dart';
import 'package:opencord/core/providers/voice_calls.dart';
import 'package:opencord/core/providers/voice_reconnect.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/settings/camera_background.dart';
import 'package:opencord/core/settings/local_prefs.dart';
import 'package:opencord/core/settings/key_value_store.dart';

export 'package:opencord/core/providers/activity_sessions.dart';
export 'package:opencord/core/providers/activity_state.dart';
export 'package:opencord/core/providers/channel_audience.dart';
export 'package:opencord/core/providers/lavalink_state.dart';
export 'package:opencord/core/providers/messages_state.dart';
export 'package:opencord/core/providers/commands_state.dart';
export 'package:opencord/core/providers/music_session_state.dart';
export 'package:opencord/core/providers/music_state.dart';
export 'package:opencord/core/providers/network_state.dart';
export 'package:opencord/core/providers/pins_state.dart';
export 'package:opencord/core/providers/playback_state.dart';
export 'package:opencord/core/providers/plugin_views.dart';
export 'package:opencord/core/providers/plugins_state.dart';
export 'package:opencord/core/providers/presence_state.dart';
export 'package:opencord/core/providers/private_state.dart';
export 'package:opencord/core/providers/server_state.dart';
export 'package:opencord/core/providers/sound_state.dart';
export 'package:opencord/core/providers/stream_state.dart';
export 'package:opencord/core/providers/typing_state.dart';
export 'package:opencord/core/providers/user_audio.dart';
export 'package:opencord/core/providers/voice_calls.dart';
export 'package:opencord/core/providers/voice_focus_sync.dart';

/// A channel on a server: the key of per-channel providers.
typedef ChannelRef = ({String server, int channel});

/// The current time; overridden in tests.
final clockProvider = Provider<DateTime Function()>((ref) => clock.now);

/// Routes every repository event to the providers it concerns, and the
/// audio choices to voice media. Read once at startup.
final eventPumpProvider = Provider<void>((ref) {
  final repository = ref.watch(repositoryProvider);
  final subscription = repository.events.listen((event) => _route(ref, event));
  ref.onDispose(subscription.cancel);
  ref.read(privateContactsProvider);
  ref.listen(
    audioSettingsProvider,
    (_, audio) => repository.applyAudio(audio.config),
    fireImmediately: true,
  );
  _chooseNoiseSuppression(ref, repository);
  _followCameraBackground(ref, repository);
  ref.listen(
    soundboardPrefsProvider,
    (_, prefs) => repository.setSoundboardListening(
      volume: prefs.volume,
      muted: prefs.muted,
    ),
    fireImmediately: true,
  );
  applyUserAudio(ref, repository);
  ref.listen(
    musicListeningProvider,
    (_, listening) => repository.setMusicListening(listening),
    fireImmediately: true,
  );
  ref.listen(keybindsProvider.select((keybinds) => keybinds.bound), (
    before,
    bound,
  ) {
    // A row without keys yet binds nothing new; binding again could make
    // the desktop ask again.
    if (before == null || !listEquals(before, bound)) {
      _applyHotkeys(ref, repository, bound);
    }
  }, fireImmediately: true);
  final inApp = _InAppHotkeys(ref);
  HardwareKeyboard.instance.addHandler(inApp.handle);
  GestureBinding.instance.pointerRouter.addGlobalRoute(inApp.handlePointer);
  ref.onDispose(() {
    HardwareKeyboard.instance.removeHandler(inApp.handle);
    GestureBinding.instance.pointerRouter.removeGlobalRoute(
      inApp.handlePointer,
    );
  });
});

/// Binds the hotkeys again as they are: after the user allowed global
/// hotkeys in the system's settings ([HotkeysFocusedOnly.settingsUrl]).
void rebindHotkeys(Ref ref) => _applyHotkeys(
  ref,
  ref.read(repositoryProvider),
  ref.read(keybindsProvider).bound,
);

/// Binds the hotkeys system-wide where the system allows (Phase 2 plan
/// §7.13); otherwise they act only while Opencord is focused.
void _applyHotkeys(
  Ref ref,
  OpencordRepository repository,
  List<HotkeyBinding> bindings,
) {
  void answered(HotkeySupport support) {
    if (ref.mounted) ref.read(hotkeySupportProvider.notifier).set(support);
  }

  unawaited(
    repository
        .setHotkeys(bindings)
        .then(
          answered,
          onError: (Object error) =>
              answered(HotkeySupport.focusedOnly(error.toString())),
        ),
  );
}

/// The hotkeys, while Opencord is focused and the system does not bind
/// them itself. Keys still reach everything else. An action with several
/// keys is down while any of them is.
class _InAppHotkeys {
  _InAppHotkeys(this.ref);

  final Ref ref;

  /// The bindings down, by action.
  final _down = <HotkeyAction, Set<HotkeyBinding>>{};

  /// The last buttons mask seen for each active pointer.
  final _pointerButtons = <int, int>{};

  bool handle(KeyEvent event) {
    if (ref.read(hotkeySupportProvider) is! HotkeysFocusedOnly ||
        ref.read(recordingKeybindProvider)) {
      return false;
    }
    for (final binding in ref.read(keybindsProvider).bound) {
      final accelerator = Accelerator.parse(binding.keys);
      if (accelerator == null || event.logicalKey != accelerator.key) continue;
      final down = _down.putIfAbsent(binding.action, () => {});
      switch (event) {
        case KeyDownEvent()
            when accelerator.modifiersHeld(HardwareKeyboard.instance):
          final first = down.isEmpty;
          if (down.add(binding) && first) _act(binding.action, pressed: true);
        case KeyUpEvent() when down.remove(binding) && down.isEmpty:
          _act(binding.action, pressed: false);
        default:
          break;
      }
    }
    return false;
  }

  void handlePointer(PointerEvent event) {
    if (ref.read(recordingKeybindProvider)) return;

    final support = ref.read(hotkeySupportProvider);
    final handleMouse = switch (support) {
      HotkeysFocusedOnly() => true,
      HotkeysGlobal(:final mouse) => !mouse,
      _ => false,
    };
    if (!handleMouse) {
      _pointerButtons.clear();
      return;
    }

    if (event is PointerCancelEvent) {
      _pointerButtons.remove(event.pointer);
      _releaseMouseBindings();
      return;
    }

    final last = _pointerButtons[event.pointer] ?? 0;
    final current = event.buttons;
    _pointerButtons[event.pointer] = current;

    if (event is PointerUpEvent || current == 0) {
      _pointerButtons.remove(event.pointer);
    }

    final changed = current ^ last;
    if (changed == 0) return;

    final downMask = changed & current;
    final upMask = changed & last;

    for (final button in MouseButton.values) {
      if (downMask & button.mask != 0) {
        _onButtonDown(button);
      }
      if (upMask & button.mask != 0) {
        _onButtonUp(button);
      }
    }
  }

  void _onButtonDown(MouseButton button) {
    for (final binding in ref.read(keybindsProvider).bound) {
      final accelerator = Accelerator.parse(binding.keys);
      if (accelerator == null || accelerator.button != button) continue;
      if (accelerator.modifiersHeld(HardwareKeyboard.instance)) {
        final down = _down.putIfAbsent(binding.action, () => {});
        final first = down.isEmpty;
        if (down.add(binding) && first) _act(binding.action, pressed: true);
      }
    }
  }

  void _onButtonUp(MouseButton button) {
    for (final binding in ref.read(keybindsProvider).bound) {
      final accelerator = Accelerator.parse(binding.keys);
      if (accelerator == null || accelerator.button != button) continue;
      final down = _down[binding.action];
      if (down != null && down.remove(binding) && down.isEmpty) {
        _act(binding.action, pressed: false);
      }
    }
  }

  void _releaseMouseBindings() {
    for (final entry in _down.entries.toList()) {
      final action = entry.key;
      final set = entry.value;
      final mouseBindings = set
          .where((b) => Accelerator.parse(b.keys)?.button != null)
          .toList();
      for (final binding in mouseBindings) {
        if (set.remove(binding) && set.isEmpty) {
          _act(action, pressed: false);
        }
      }
    }
  }

  void _act(HotkeyAction action, {required bool pressed}) {
    final repository = ref.read(repositoryProvider);
    switch (action) {
      case HotkeyAction.pushToTalk:
        repository.setPushToTalk(pressed);
      case HotkeyAction.prioritySpeaker:
        repository.setPrioritySpeaker(pressed);
      case _ when pressed:
        _toggle(ref, action);
      case _:
        break;
    }
  }
}

/// A toggle's hotkey went down.
void _toggle(Ref ref, HotkeyAction action) {
  final session = ref.read(voiceSessionProvider.notifier);
  switch (action) {
    case HotkeyAction.toggleMute:
      unawaited(session.toggleMute());
    case HotkeyAction.toggleDeafen:
      unawaited(session.toggleDeafen());
    case HotkeyAction.toggleInputMode:
      ref
          .read(audioSettingsProvider.notifier)
          .update(
            (audio) => audio.copyWith(
              inputMode: audio.inputMode == InputMode.pushToTalk
                  ? InputMode.voiceActivity
                  : InputMode.pushToTalk,
            ),
          );
    case HotkeyAction.toggleMusicMute:
      ref
          .read(musicListeningProvider.notifier)
          .update((listening) => listening.copyWith(muted: !listening.muted));
    case HotkeyAction.pushToTalk || HotkeyAction.prioritySpeaker:
      break;
  }
}

/// Keeps the camera's background as chosen, from the start: before a
/// camera can be turned on.
void _followCameraBackground(Ref ref, OpencordRepository repository) {
  Future<void> apply(CameraBackgroundPrefs prefs) async {
    try {
      await repository.setCameraBackground(
        prefs.background,
        picture: prefs.picture,
      );
    } on RepoException catch (error) {
      appLog('The camera background was not set: $error', name: 'voice');
      // Only this says that the file is at fault; the core hides the room
      // either way.
      if (error.kind != RepoErrorKind.invalidArgument) return;
      if (prefs.background != CameraBackground.picture) return;
      // Something else was chosen meanwhile.
      if (!ref.mounted || ref.read(cameraBackgroundProvider) != prefs) return;
      ref.read(cameraBackgroundProvider.notifier).pictureLost();
      ref
          .read(audioNoticeProvider.notifier)
          .show(
            "Your camera's background picture couldn't be opened. "
            'Your room is blurred instead.',
          );
    }
  }

  ref.listen(
    cameraBackgroundProvider,
    (_, prefs) => unawaited(apply(prefs)),
    fireImmediately: true,
  );
}

/// On the first run, High noise suppression when this computer runs it
/// easily, Standard otherwise (Phase 2 plan §7.3). A choice made meanwhile
/// stands.
void _chooseNoiseSuppression(Ref ref, OpencordRepository repository) {
  if (ref.read(audioSettingsProvider).noiseSuppression != null) return;
  unawaited(
    repository.recommendedNoiseSuppression().then(
      (mode) {
        if (!ref.mounted) return;
        ref
            .read(audioSettingsProvider.notifier)
            .update(
              (audio) => audio.noiseSuppression == null
                  ? audio.copyWith(noiseSuppression: mode)
                  : audio,
            );
      },
      // Standard meanwhile; the next start asks again.
      onError: (Object _) {},
    ),
  );
}

/// "You're muted" (Phase 2 plan §12): only while this device muted itself,
/// so Unmute can help; not while deafened, server-muted or unable to speak.
void _remindMuted(Ref ref) {
  final session = ref.read(voiceSessionProvider);
  final server = session.serverKey;
  final channel = session.channelId;
  if (server == null || channel == null) return;
  if (!session.muted || session.deafened) return;
  final self = ref.read(serverProvider(server)).data?.self.id;
  final me = ref
      .read(voiceProvider(server))[channel]
      ?.where((participant) => participant.userId == self)
      .firstOrNull;
  if (me != null && (me.serverMuted || me.suppressed)) return;
  ref
      .read(audioNoticeProvider.notifier)
      .show(
        "You're muted",
        actionLabel: 'Unmute',
        onAction: () => ref.read(voiceSessionProvider.notifier).toggleMute(),
      );
}

void _route(Ref ref, RepoEvent event) {
  switch (event) {
    case ServersChanged():
      ref.read(serverListProvider.notifier).refresh();
      return;
    case AudioDevicesChanged(:final devices):
      ref.read(audioDeviceListProvider.notifier).set(devices);
      return;
    case AudioDeviceFellBack(:final output, :final device):
      ref
          .read(audioNoticeProvider.notifier)
          .fellBack(output: output, device: device);
      return;
    case AudioDeviceFailed(:final output):
      final which = output ? 'speaker' : 'microphone';
      ref.read(audioNoticeProvider.notifier).show('No $which could be opened.');
      return;
    case InputLevelChanged(:final dbfs):
      ref.read(inputLevelProvider.notifier).set(dbfs);
      return;
    case VoiceStatsChanged(:final serverKey, :final channelId, :final stats):
      final session = ref.read(voiceSessionProvider);
      if (session.serverKey == serverKey && session.channelId == channelId) {
        ref.read(voiceStatsProvider.notifier).set(stats);
        ref.read(voiceStatsHistoryProvider.notifier).add(stats);
      }
      return;
    case SpokeWhileMuted():
      _remindMuted(ref);
      return;
    case HotkeyPressed(:final action):
      _toggle(ref, action);
      return;
    case VideoTrackAdded() || VideoTrackRemoved():
      ref.read(videoFeedsProvider.notifier).apply(event);
      return;
    case VideoSizeChanged(:final trackId, :final width, :final height):
      ref.read(videoFeedsProvider.notifier).resized(trackId, width, height);
      return;
    case OwnCameraChanged(:final serverKey, :final feed):
      ref.read(videoFeedsProvider.notifier).setOwn(serverKey, feed);
      ref
          .read(voiceCallsProvider.notifier)
          .cameraChanged(serverKey, on: feed != null);
      return;
    case CameraStopped():
      ref.read(audioNoticeProvider.notifier).show('Your camera stopped.');
      return;
    case OwnScreenShareChanged(:final serverKey, :final share):
      if (share == null) {
        ref.read(ownStreamViewersProvider.notifier).ended(serverKey);
      }
      ref.read(ownScreenShareProvider.notifier).set(serverKey, share);
      ref
          .read(voiceCallsProvider.notifier)
          .screenShareChanged(serverKey, on: share != null);
      return;
    case ScreenShareStopped(:final message):
      ref.read(audioNoticeProvider.notifier).show(message);
      return;
    case StreamViewersChanged():
      ref.read(ownStreamViewersProvider.notifier).apply(event);
      return;
    case NetworkStatusChanged(:final serverKey, :final info):
      final network = networkProvider(serverKey);
      if (ref.exists(network)) ref.read(network.notifier).set(info);
      return;
    case LavalinkNodeChanged(:final serverKey) ||
        LavalinkNodeEventReceived(:final serverKey):
      final nodes = lavalinkProvider(serverKey);
      if (ref.exists(nodes)) ref.read(nodes.notifier).apply(event);
      return;
    case MusicSettingsChanged(:final serverKey, :final settings):
      final music = musicSettingsProvider(serverKey);
      if (ref.exists(music)) ref.read(music.notifier).set(settings);
      return;
    case MusicSessionChanged() ||
        MusicNowPlayingChanged() ||
        MusicNoticeReceived():
      routeMusicEvent(ref, event);
      return;
    case EphemeralMessageReceived():
      routeCommandEvent(ref, event);
      return;
    case LavalinkTestProgressed(:final serverKey, :final progress):
      final tests = lavalinkTestsProvider(serverKey);
      if (ref.exists(tests)) ref.read(tests.notifier).progressed(progress);
      return;
    case ServerNoticeReceived(:final notice):
      ref
          .read(audioNoticeProvider.notifier)
          .show('${notice.title}. ${notice.body}');
      return;
    case StreamEnded(:final key):
      ref.read(watchingProvider.notifier).ended(key);
    case NoiseSuppressionFellBack():
      ref
          .read(audioSettingsProvider.notifier)
          .update(
            (audio) =>
                audio.copyWith(noiseSuppression: NoiseSuppression.standard),
          );
      ref
          .read(audioNoticeProvider.notifier)
          .show('High noise suppression was too slow here. Using Standard.');
      return;
    case PrivateContactChanged(:final contact):
      ref.read(privateContactsProvider.notifier).onContactChanged(contact);
      return;
    case PrivateContactRemoved(:final peer):
      ref.read(privateContactsProvider.notifier).onContactRemoved(peer);
      return;
    case PrivateStateChanged():
      ref.read(privateContactsProvider.notifier).onStateChanged();
      if (ref.exists(ownDevicesProvider)) {
        ref.read(ownDevicesProvider.notifier).reload();
      }
      return;
    case OwnDevicesChanged(:final devices, :final hasChats):
      ref
          .read(ownDevicesProvider.notifier)
          .onChanged(devices, hasChats: hasChats);
      return;
    case PrivateMessageAdded(:final message):
      final conversation = privateConversationProvider(message.peer);
      if (ref.exists(conversation)) {
        ref.read(conversation.notifier).onMessageAdded(message);
      }
      ref.read(privateTypingProvider.notifier).onMessage(message.peer);
      return;
    case PrivateMessageChanged(:final message):
      final conversation = privateConversationProvider(message.peer);
      if (ref.exists(conversation)) {
        ref.read(conversation.notifier).onMessageChanged(message);
      }
      return;
    case PrivateMessageDeleted(:final peer, :final messageId):
      final conversation = privateConversationProvider(peer);
      if (ref.exists(conversation)) {
        ref.read(conversation.notifier).onMessageDeleted(messageId);
      }
      return;
    case PrivateTypingStarted(:final peer):
      ref.read(privateTypingProvider.notifier).onTyping(peer);
      return;
    case FriendRequestArrived():
      return;
    case TalkKeyNeedsRelease(:final serverKey, :final channelId):
      final name = ref
          .read(serverProvider(serverKey))
          .data
          ?.channels[channelId]
          ?.name;
      ref
          .read(audioNoticeProvider.notifier)
          .show('Let go and press again to talk in ${name ?? 'this call'}.');
      return;
    default:
      break;
  }
  final key = event.serverKey;
  ref.read(serverProvider(key).notifier).apply(event);
  ref.read(presenceProvider(key).notifier).apply(event);
  ref.read(activityProvider(key).notifier).apply(event);
  ref.read(typingProvider(key).notifier).apply(event);
  ref.read(voiceProvider(key).notifier).apply(event);
  ref.read(streamsProvider(key).notifier).apply(event);
  ref.read(activitySessionsProvider(key).notifier).apply(event);
  ref.read(soundsProvider(key).notifier).apply(event);
  ref.read(pluginsProvider(key).notifier).apply(event);
  ref.read(pluginReviewsProvider(key).notifier).apply(event);
  switch (event) {
    case SoundPlayed(:final play):
      ref.read(soundPlaysProvider(key).notifier).played(play);
    case SpeakingChanged(:final speaking):
      ref.read(speakingProvider(key).notifier).set(speaking);
    case MessageCreated(:final message) || MessageUpdated(:final message):
      _toChannel(ref, key, message.channelId, event);
    case MessageDeleted(:final channelId) ||
        MessageReactionsChanged(:final channelId) ||
        MessagePinChanged(:final channelId):
      _toChannel(ref, key, channelId, event);
    case UploadProgressEvent(:final channelId):
      _toChannel(ref, key, channelId, event);
    case OwnVoiceChanged():
      ref.read(voiceReconnectProvider.notifier).ownVoiceChanged(event);
      ref.read(voiceCallsProvider.notifier).apply(event);
    case VoiceRejoinFailed():
      ref.read(voiceReconnectProvider.notifier).rejoinFailed(event);
    case VoiceConnectionChanged():
      ref.read(voiceConnectionProvider.notifier).apply(event);
    case PlaybackUpdate() || PlaybackEnded() || PlaybackFailed():
      ref.read(playbackProvider.notifier).apply(event);
    default:
      break;
  }
}

void _toChannel(Ref ref, String key, int channelId, RepoEvent event) {
  final channel = (server: key, channel: channelId);
  final messages = channelMessagesProvider(channel);
  if (ref.exists(messages)) ref.read(messages.notifier).apply(event);
  final pins = pinsProvider(channel);
  if (ref.exists(pins)) ref.read(pins.notifier).apply(event);
}

// Servers -------------------------------------------------------------------

const serverOrderKey = 'ui.serverOrder';

/// The saved servers in the user's rail order (§4.1, drag to reorder).
class ServerListNotifier extends Notifier<List<ServerSummary>> {
  @override
  List<ServerSummary> build() =>
      _ordered(ref.watch(repositoryProvider).servers);

  List<String> _savedOrder() {
    final saved = ref.read(keyValueStoreProvider).read(serverOrderKey);
    if (saved == null) return const [];
    try {
      final decoded = jsonDecode(saved);
      return decoded is List ? decoded.whereType<String>().toList() : const [];
    } on FormatException {
      return const [];
    }
  }

  List<ServerSummary> _ordered(List<ServerSummary> servers) {
    final order = _savedOrder();
    final rank = {for (final (index, key) in order.indexed) key: index};
    final indexed = servers.indexed.toList()
      ..sort((a, b) {
        final left = rank[a.$2.key] ?? order.length + a.$1;
        final right = rank[b.$2.key] ?? order.length + b.$1;
        return left.compareTo(right);
      });
    return [for (final (_, server) in indexed) server];
  }

  void refresh() => state = _ordered(ref.read(repositoryProvider).servers);

  void move(String key, int toIndex) {
    final servers = [...state];
    final from = servers.indexWhere((server) => server.key == key);
    if (from == -1) return;
    final moved = servers.removeAt(from);
    servers.insert(toIndex.clamp(0, servers.length), moved);
    state = servers;
    ref
        .read(keyValueStoreProvider)
        .write(serverOrderKey, jsonEncode([for (final s in servers) s.key]));
  }
}

final serverListProvider =
    NotifierProvider<ServerListNotifier, List<ServerSummary>>(
      ServerListNotifier.new,
    );

class ServerNotifier extends Notifier<ServerState> {
  ServerNotifier(this.serverKey);

  final String serverKey;

  @override
  ServerState build() => ServerState(key: serverKey);

  void apply(RepoEvent event) {
    final next = reduceServer(state, event);
    if (!identical(next, state)) state = next;
  }
}

final serverProvider =
    NotifierProvider.family<ServerNotifier, ServerState, String>(
      ServerNotifier.new,
    );

class PresenceNotifier extends Notifier<PresenceState> {
  PresenceNotifier(this.serverKey);

  final String serverKey;

  @override
  PresenceState build() => PresenceState.empty;

  void apply(RepoEvent event) {
    final next = reducePresence(state, event);
    if (!identical(next, state)) state = next;
  }
}

final presenceProvider =
    NotifierProvider.family<PresenceNotifier, PresenceState, String>(
      PresenceNotifier.new,
    );

class ActivityNotifier extends Notifier<ActivityState> {
  ActivityNotifier(this.serverKey);

  final String serverKey;

  @override
  ActivityState build() {
    // Servers without read states of their own remember them through the
    // repository (§6).
    listenSelf((previous, next) {
      if (previous == null || identical(previous, next)) return;
      if (!ref.exists(repositoryProvider)) return;
      final repository = ref.read(repositoryProvider);
      for (final MapEntry(key: id, value: channel) in next.channels.entries) {
        final read = channel.read.lastReadId;
        if (read > (previous.channels[id]?.read.lastReadId ?? 0)) {
          repository.markRead(serverKey, id, read);
        }
      }
    });
    return ActivityState.empty;
  }

  void apply(RepoEvent event) {
    final next = reduceActivity(
      state,
      event,
      mentions: (message) {
        final data = ref.read(serverProvider(serverKey)).data;
        return data == null
            ? mentionsUser(message.content, state.selfId)
            : mentionsMe(message, data);
      },
    );
    if (!identical(next, state)) state = next;
  }

  void markRead(int channelId) => state = markChannelRead(state, channelId);

  /// The channel being read right now, or null. Focusing marks it read.
  void focus(int? channelId) {
    state = focusChannel(state, channelId);
    if (channelId != null) markRead(channelId);
  }

  /// Stops reading [channelId], if it is the one being read. Safe to call
  /// while the app shuts down.
  void unfocus(int channelId) {
    if (!ref.mounted || state.focused != channelId) return;
    state = focusChannel(state, null);
  }

  void markAllRead() {
    var next = state;
    for (final id in state.channels.keys) {
      next = markChannelRead(next, id);
    }
    state = next;
  }
}

final activityProvider =
    NotifierProvider.family<ActivityNotifier, ActivityState, String>(
      ActivityNotifier.new,
    );

class TypingNotifier extends Notifier<TypingState> {
  TypingNotifier(this.serverKey);

  final String serverKey;
  Timer? _prune;

  @override
  TypingState build() {
    ref.onDispose(() => _prune?.cancel());
    return TypingState.empty;
  }

  void apply(RepoEvent event) {
    final now = ref.read(clockProvider)();
    final selfId = ref.read(serverProvider(serverKey)).data?.self.id ?? 0;
    final next = reduceTyping(state, event, now: now, selfId: selfId);
    if (identical(next, state)) return;
    state = next;
    _schedulePrune(now);
  }

  void _schedulePrune(DateTime now) {
    _prune?.cancel();
    final expiry = state.nextExpiry;
    if (expiry == null) return;
    _prune = Timer(
      expiry.difference(now) + const Duration(milliseconds: 1),
      () {
        if (!ref.mounted) return;
        final later = ref.read(clockProvider)();
        state = pruneTyping(state, later);
        _schedulePrune(later);
      },
    );
  }
}

final typingProvider =
    NotifierProvider.family<TypingNotifier, TypingState, String>(
      TypingNotifier.new,
    );

// Identity ------------------------------------------------------------------

/// The current user's identity, null until onboarding (Phase 1 §9.1).
class LocalIdentityNotifier extends Notifier<LocalIdentity?> {
  @override
  LocalIdentity? build() {
    final repository = ref.watch(repositoryProvider);
    final changes = repository.events
        .where((event) => event is IdentityChanged)
        .listen((_) => state = repository.identity);
    ref.onDispose(changes.cancel);
    return repository.identity;
  }
}

final localIdentityProvider =
    NotifierProvider<LocalIdentityNotifier, LocalIdentity?>(
      LocalIdentityNotifier.new,
    );

/// Why the saved identity could not be read (the system keyring), or null.
class IdentityUnavailableNotifier extends Notifier<RepoException?> {
  @override
  RepoException? build() {
    final repository = ref.watch(repositoryProvider);
    final changes = repository.events
        .where((event) => event is IdentityChanged)
        .listen((_) => state = repository.identityUnavailable);
    ref.onDispose(changes.cancel);
    return repository.identityUnavailable;
  }
}

final identityUnavailableProvider =
    NotifierProvider<IdentityUnavailableNotifier, RepoException?>(
      IdentityUnavailableNotifier.new,
    );

// Voice (mock only in Phase 1) ---------------------------------------------

class VoiceNotifier extends Notifier<Map<int, List<VoiceParticipant>>> {
  VoiceNotifier(this.serverKey);

  final String serverKey;

  @override
  Map<int, List<VoiceParticipant>> build() => const {};

  void apply(RepoEvent event) {
    switch (event) {
      case Ready(:final snapshot):
        state = snapshot.voice;
      case VoiceChanged(:final channelId, :final participants):
        state = {...state, channelId: participants};
      case ChannelDeleted(:final channelId) when state.containsKey(channelId):
        state = {...state}..remove(channelId);
      default:
        break;
    }
  }
}

final voiceProvider =
    NotifierProvider.family<
      VoiceNotifier,
      Map<int, List<VoiceParticipant>>,
      String
    >(VoiceNotifier.new);

class SpeakingNotifier extends Notifier<Set<int>> {
  SpeakingNotifier(this.serverKey);

  final String serverKey;

  @override
  Set<int> build() => const {};

  void set(Set<int> speaking) {
    if (!setEquals(speaking, state)) state = speaking;
  }
}

/// Who is speaking right now; changes many times a second, so it is kept
/// apart from everything else.
final speakingProvider =
    NotifierProvider.family<SpeakingNotifier, Set<int>, String>(
      SpeakingNotifier.new,
    );

/// The current user's own voice state (§17.1). Mute and deafen hold even
/// outside a voice channel.
@immutable
class VoiceSession {
  const VoiceSession({
    this.serverKey,
    this.channelId,
    this.muted = false,
    this.deafened = false,
    this.camera = false,
    this.screensharing = false,
    this.mutedBeforeDeafen = false,
  });

  final String? serverKey;
  final int? channelId;
  final bool muted;
  final bool deafened;
  final bool camera;
  final bool screensharing;

  /// Restored when undeafening (§17.1).
  final bool mutedBeforeDeafen;

  bool get connected => channelId != null;

  @override
  bool operator ==(Object other) =>
      other is VoiceSession &&
      other.serverKey == serverKey &&
      other.channelId == channelId &&
      other.muted == muted &&
      other.deafened == deafened &&
      other.camera == camera &&
      other.screensharing == screensharing &&
      other.mutedBeforeDeafen == mutedBeforeDeafen;

  @override
  int get hashCode => Object.hash(
    serverKey,
    channelId,
    muted,
    deafened,
    camera,
    screensharing,
    mutedBeforeDeafen,
  );

  VoiceSession copyWith({
    String? Function()? serverKey,
    int? Function()? channelId,
    bool? muted,
    bool? deafened,
    bool? camera,
    bool? screensharing,
    bool? mutedBeforeDeafen,
  }) => VoiceSession(
    serverKey: serverKey == null ? this.serverKey : serverKey(),
    channelId: channelId == null ? this.channelId : channelId(),
    muted: muted ?? this.muted,
    deafened: deafened ?? this.deafened,
    camera: camera ?? this.camera,
    screensharing: screensharing ?? this.screensharing,
    mutedBeforeDeafen: mutedBeforeDeafen ?? this.mutedBeforeDeafen,
  );
}

/// The live call (voice tabs spec §3.5) as the one voice session the app
/// talks in; outside voice's flags when there is none.
class VoiceSessionNotifier extends Notifier<VoiceSession> {
  @override
  VoiceSession build() {
    // Followed at once, not on a rebuild: listeners (the mic test) tell
    // their own changes apart by when they hear them.
    ref.listen(voiceCallsProvider, (_, calls) {
      final next = _project(calls);
      if (next != state) state = next;
    });
    return _project(ref.read(voiceCallsProvider));
  }

  static VoiceSession _project(VoiceCallsState calls) {
    final live = calls.live;
    if (live == null) {
      return VoiceSession(
        muted: calls.muted,
        deafened: calls.deafened,
        mutedBeforeDeafen: calls.mutedBeforeDeafen,
      );
    }
    return VoiceSession(
      serverKey: live.serverKey,
      channelId: live.channelId,
      muted: live.muted,
      deafened: live.deafened,
      camera: live.camera,
      screensharing: live.screensharing,
      mutedBeforeDeafen: live.mutedBeforeDeafen,
    );
  }

  OpencordRepository get _repository => ref.read(repositoryProvider);

  VoiceCallsNotifier get _calls => ref.read(voiceCallsProvider.notifier);

  /// Joins [channelId] from the front tab; already in it on this device,
  /// nothing changes, so the call, camera and screen share carry on.
  /// Returns whether a call moved here from another tab.
  Future<bool> join(String serverKey, int channelId) =>
      _calls.join(ref.read(voiceCallsProvider).frontTab, serverKey, channelId);

  /// Leaves the live call.
  Future<void> leave() async {
    final live = ref.read(voiceCallsProvider).live;
    if (live == null) return;
    await _calls.leave(live.tabId);
  }

  /// Mute and deafen as an update restart left them, before rejoining: the
  /// core keeps them for the next join, which then starts with them.
  /// [muted] is the user's own mute, under a deafen when [deafened].
  Future<void> restoreSelf({required bool muted, required bool deafened}) =>
      _calls.restoreSelf(muted: muted, deafened: deafened);

  /// As [inAfkChannelProvider], which watches this and so can't be read
  /// from here.
  bool get _afk {
    final (server, channel) = (state.serverKey, state.channelId);
    return server != null &&
        channel != null &&
        ref.read(serverProvider(server)).data?.voiceSettings.afkChannelId ==
            channel;
  }

  /// Nothing in the AFK channel, where the microphone is off.
  Future<void> toggleMute() => _afk ? Future.value() : _calls.toggleMute();

  Future<void> toggleDeafen() => _calls.toggleDeafen();

  /// Turns the live call's camera on or off; if it cannot start, it stays
  /// off and the [RepoException] says why.
  Future<void> toggleCamera() async {
    if (ref.read(voiceCallsProvider).live == null) return;
    final on = !state.camera;
    if (on && _afk) return;
    _calls.setLiveVideo(camera: on);
    try {
      await _repository.setVoiceSelf(camera: on);
    } on RepoException {
      _calls.setLiveVideo(camera: !on);
      rethrow;
    }
  }
}

final voiceSessionProvider =
    NotifierProvider<VoiceSessionNotifier, VoiceSession>(
      VoiceSessionNotifier.new,
    );

/// What the voice buttons that send something say in the AFK channel.
const afkHint = 'You can only listen in the AFK channel';

/// Whether the live call is in its server's AFK channel, where you can only
/// listen (D107): deafen and music work, nothing that sends.
final inAfkChannelProvider = Provider<bool>((ref) {
  final (server, channel) = ref.watch(
    voiceSessionProvider.select((voice) => (voice.serverKey, voice.channelId)),
  );
  if (server == null || channel == null) return false;
  return ref.watch(
    serverProvider(
      server,
    ).select((state) => state.data?.voiceSettings.afkChannelId == channel),
  );
});

/// Video in the live call's channel (Phase 2 V5, V6): others' cameras and
/// screens by user, and this device's own camera.
@immutable
class VideoFeeds {
  const VideoFeeds({
    this.cameras = const {},
    this.screens = const {},
    this.own,
  });

  final Map<int, VideoFeed> cameras;
  final Map<int, VideoFeed> screens;
  final VideoFeed? own;

  /// What a tile for [userId] shows; [self] is this device's user.
  VideoFeed? of(int userId, {required int? self}) =>
      userId == self ? own : cameras[userId];
}

class VideoFeedsNotifier extends Notifier<VideoFeeds> {
  /// Others' video in every call, the live one or not: a track is announced
  /// once, when it appears, so it is kept through a tab switch.
  final _others =
      <
        (String, int),
        ({Map<int, VideoFeed> cameras, Map<int, VideoFeed> screens})
      >{};

  /// This device's camera preview, by the server of the call it is in.
  final _own = <String, VideoFeed>{};

  var _calls = <(String, int)>{};
  (String?, int?) _live = (null, null);

  @override
  VideoFeeds build() {
    final calls = {
      for (final call in ref.watch(voiceCallsProvider).byTab.values)
        (call.serverKey, call.channelId),
    };
    // A call left, or moved to another channel, takes its video with it.
    _calls.difference(calls).forEach(_others.remove);
    _calls = calls;
    _live = ref.watch(
      voiceSessionProvider.select(
        (voice) => (voice.serverKey, voice.channelId),
      ),
    );
    return _view();
  }

  /// The live call's video, with this device's camera if it is on that
  /// call's server.
  VideoFeeds _view() {
    final (server, channel) = _live;
    if (server == null || channel == null) return const VideoFeeds();
    final others = _others[(server, channel)];
    return VideoFeeds(
      cameras: others?.cameras ?? const {},
      screens: others?.screens ?? const {},
      own: _own[server],
    );
  }

  void apply(RepoEvent event) {
    switch (event) {
      case VideoTrackAdded(:final serverKey, :final channelId, :final userId):
        final before = _others[(serverKey, channelId)];
        _others[(serverKey, channelId)] = (
          cameras: {...?before?.cameras, if (!event.screen) userId: event.feed},
          screens: {...?before?.screens, if (event.screen) userId: event.feed},
        );
      case VideoTrackRemoved(:final userId, :final trackId):
        Map<int, VideoFeed> without(Map<int, VideoFeed> feeds) => {
          for (final MapEntry(:key, :value) in feeds.entries)
            if (key != userId || value.trackId != trackId) key: value,
        };
        _others.updateAll(
          (_, call) =>
              (cameras: without(call.cameras), screens: without(call.screens)),
        );
      default:
        return;
    }
    state = _view();
  }

  /// What a track draws has changed shape: the tile keeps the video's
  /// shape, not the one the track was added with (§7.11).
  void resized(String trackId, int width, int height) {
    if (width <= 0 || height <= 0) return;
    var changed = false;
    VideoFeed sized(VideoFeed feed) {
      if (feed.trackId != trackId) return feed;
      if (feed.width == width && feed.height == height) return feed;
      changed = true;
      return VideoFeed(
        trackId: feed.trackId,
        textureId: feed.textureId,
        width: width,
        height: height,
        mirrored: feed.mirrored,
      );
    }

    Map<int, VideoFeed> all(Map<int, VideoFeed> feeds) => {
      for (final MapEntry(:key, :value) in feeds.entries) key: sized(value),
    };
    _others.updateAll(
      (_, call) => (cameras: all(call.cameras), screens: all(call.screens)),
    );
    _own.updateAll((_, feed) => sized(feed));
    if (changed) state = _view();
  }

  /// This device's camera preview in [serverKey]'s call; null once the
  /// camera is off there.
  void setOwn(String serverKey, VideoFeed? feed) {
    if (feed == null) {
      _own.remove(serverKey);
    } else {
      _own[serverKey] = feed;
    }
    state = _view();
  }
}

final videoFeedsProvider = NotifierProvider<VideoFeedsNotifier, VideoFeeds>(
  VideoFeedsNotifier.new,
);

/// The tiles showing video and their sizes; the repository hears each
/// change, so only what is visible is received and decoded (plan §7.11).
class VideoWantsNotifier extends Notifier<List<VideoWant>> {
  /// What each view on screen asks for, the newest view last: it counts.
  /// A tab switch brings the new view before the old one is gone, so the
  /// old one leaving must not take the new one's video with it.
  final _views = <Object, List<VideoWant>>{};

  /// What each window of its own asks for. All of them count, whichever
  /// view is newest: a member popped out of the call goes on playing while
  /// the main window shows something else.
  final _windows = <Object, List<VideoWant>>{};

  @override
  List<VideoWant> build() => const [];

  /// [view] shows these tiles now.
  void set(Object view, List<VideoWant> wants) {
    _views[view] = wants;
    _apply();
  }

  /// [view] is gone.
  void remove(Object view) {
    _views.remove(view);
    _apply();
  }

  /// The window [window] shows these tiles now, besides the main window's.
  void setWindow(Object window, List<VideoWant> wants) {
    _windows[window] = wants;
    _apply();
  }

  /// The window [window] is gone.
  void removeWindow(Object window) {
    _windows.remove(window);
    _apply();
  }

  void _apply() {
    // A track shown twice is received once, at the larger size.
    final merged = <String, VideoWant>{};
    for (final want in [
      ...?_views.values.lastOrNull,
      for (final wants in _windows.values) ...wants,
    ]) {
      final other = merged[want.trackId];
      merged[want.trackId] = other == null
          ? want
          : VideoWant(
              trackId: want.trackId,
              width: max(want.width, other.width),
              height: max(want.height, other.height),
            );
    }
    final wants = merged.values.toList();
    if (listEquals(wants, state)) return;
    state = List.unmodifiable(wants);
    ref.read(repositoryProvider).setVideoWants(state);
  }
}

final videoWantsProvider =
    NotifierProvider<VideoWantsNotifier, List<VideoWant>>(
      VideoWantsNotifier.new,
    );

/// How this device's voice connection is doing (Phase 2 plan §7.14); null
/// outside voice. News can come before the join is done, so the latest per
/// channel is kept.
class VoiceConnectionNotifier extends Notifier<VoiceConnectionStatus?> {
  final _latest = <(String, int), VoiceConnectionStatus>{};

  @override
  VoiceConnectionStatus? build() {
    final (server, channel) = ref.watch(
      voiceSessionProvider.select((s) => (s.serverKey, s.channelId)),
    );
    if (server == null || channel == null) {
      _latest.clear();
      return null;
    }
    return _latest[(server, channel)] ??
        const VoiceConnectionStatus(VoiceConnectionPhase.awaitingEndpoint);
  }

  void apply(VoiceConnectionChanged event) {
    _latest[(event.serverKey, event.channelId)] = event.status;
    // Every call's tab shows its own reconnecting; only the live call's
    // shows here, in the reconnect bar and the connection info.
    ref
        .read(voiceCallsProvider.notifier)
        .connectionChanged(
          event.serverKey,
          event.status.phase != VoiceConnectionPhase.connected,
        );
    final session = ref.read(voiceSessionProvider);
    if (session.serverKey == event.serverKey &&
        session.channelId == event.channelId) {
      state = event.status;
    }
  }
}

final voiceConnectionProvider =
    NotifierProvider<VoiceConnectionNotifier, VoiceConnectionStatus?>(
      VoiceConnectionNotifier.new,
    );

/// The system's microphones and speakers (Phase 2 plan §7.6). Voice media
/// reports changes while in voice; pickers ask again when they open.
class AudioDeviceListNotifier extends Notifier<AudioDeviceList> {
  @override
  AudioDeviceList build() {
    unawaited(refresh());
    return const AudioDeviceList();
  }

  void set(AudioDeviceList devices) => state = devices;

  Future<void> refresh() async {
    try {
      state = await ref.read(repositoryProvider).audioDevices();
    } on RepoException {
      // Listing failed; the list stays as it was.
    }
  }
}

final audioDeviceListProvider =
    NotifierProvider<AudioDeviceListNotifier, AudioDeviceList>(
      AudioDeviceListNotifier.new,
    );

/// Something about voice audio worth a toast, perhaps with an action. A new
/// notice replaces the last, even with the same words.
@immutable
class AudioNotice {
  const AudioNotice(this.message, {this.actionLabel, this.onAction});

  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;
}

class AudioNoticeNotifier extends Notifier<AudioNotice?> {
  /// A headset's microphone and speaker go at once, a moment apart.
  static const _together = Duration(seconds: 2);

  ({bool output, String device, DateTime at})? _fellBack;

  @override
  AudioNotice? build() => null;

  /// A device went away and [device] stands in. When the other half of a
  /// headset went just before, one notice tells of both, since a second
  /// would hide the first.
  void fellBack({required bool output, required String device}) {
    final now = clock.now();
    final last = _fellBack;
    _fellBack = (output: output, device: device, at: now);
    if (last == null ||
        last.output == output ||
        now.difference(last.at) > _together) {
      show('${output ? 'Speaker' : 'Microphone'} unavailable. Using $device.');
      return;
    }
    _fellBack = null;
    final microphone = output ? last.device : device;
    final speaker = output ? device : last.device;
    show(
      microphone == speaker
          ? 'Microphone and speaker unavailable. Using $speaker.'
          : 'Microphone unavailable. Using $microphone. '
                'Speaker unavailable. Using $speaker.',
    );
  }

  AudioNotice? _taken;

  /// Whether [notice] is still to be shown: once for each. One may come
  /// before there is a window to show it in.
  bool take(AudioNotice notice) {
    if (identical(_taken, notice)) return false;
    _taken = notice;
    return true;
  }

  void show(String message, {String? actionLabel, VoidCallback? onAction}) =>
      state = AudioNotice(
        message,
        actionLabel: actionLabel,
        onAction: onAction,
      );
}

/// Whether hotkeys work while Opencord is in the background; null until
/// the system answered.
class HotkeySupportNotifier extends Notifier<HotkeySupport?> {
  @override
  HotkeySupport? build() => null;

  void set(HotkeySupport support) => state = support;
}

final hotkeySupportProvider =
    NotifierProvider<HotkeySupportNotifier, HotkeySupport?>(
      HotkeySupportNotifier.new,
    );

/// The microphone's latest level in dBFS, while a meter shows it.
class InputLevelNotifier extends Notifier<double?> {
  @override
  double? build() => null;

  void set(double dbfs) => state = dbfs;
}

final inputLevelProvider = NotifierProvider<InputLevelNotifier, double?>(
  InputLevelNotifier.new,
);

/// This device's voice connection over the last second (Phase 2 §12);
/// null until the first report, and again after leaving.
class VoiceStatsNotifier extends Notifier<VoiceStats?> {
  @override
  VoiceStats? build() {
    ref.listen(
      voiceSessionProvider.select(
        (session) => (session.serverKey, session.channelId),
      ),
      (_, _) => state = null,
    );
    return null;
  }

  void set(VoiceStats stats) => state = stats;
}

final voiceStatsProvider = NotifierProvider<VoiceStatsNotifier, VoiceStats?>(
  VoiceStatsNotifier.new,
);

/// The voice connection's last five minutes, a report a second, oldest
/// first, each with when it came (Phase 2 §12, the connection graph);
/// empty again after leaving. Fed every report, the same as the last
/// included.
class VoiceStatsHistoryNotifier
    extends Notifier<List<({DateTime at, VoiceStats stats})>> {
  static const span = Duration(minutes: 5);
  static final length = span.inSeconds;

  @override
  List<({DateTime at, VoiceStats stats})> build() {
    ref.listen(
      voiceSessionProvider.select(
        (session) => (session.serverKey, session.channelId),
      ),
      (_, _) => state = const [],
    );
    return const [];
  }

  void add(VoiceStats stats) => state = [
    ...state.skip(max(0, state.length + 1 - length)),
    (at: clock.now(), stats: stats),
  ];
}

final voiceStatsHistoryProvider =
    NotifierProvider<
      VoiceStatsHistoryNotifier,
      List<({DateTime at, VoiceStats stats})>
    >(VoiceStatsHistoryNotifier.new);

final audioNoticeProvider = NotifierProvider<AudioNoticeNotifier, AudioNotice?>(
  AudioNoticeNotifier.new,
);

// Messages ------------------------------------------------------------------

final _nonces = Random();

/// One channel's history: the newest page loads when first watched, older
/// pages on demand, and sends show at once (§6).
class ChannelMessagesNotifier extends Notifier<ChannelMessages> {
  ChannelMessagesNotifier(this.channel);

  final ChannelRef channel;
  static const pageSize = 50;

  OpencordRepository get _repository => ref.read(repositoryProvider);

  /// Bumped by each reload: pages asked for before it are dropped.
  var _generation = 0;

  /// The session (server epoch) the newest page was asked for in.
  int? _epoch;
  Timer? _retry;

  /// How many message lists show the channel. One out of sight catches up
  /// when shown again, rather than every channel visited reloading at once
  /// after each new session (the server limits requests).
  var _shown = 0;

  /// The files of each message sent with files, kept for Retry. An entry
  /// leaves when its message is sent, discarded or cancelled.
  final _stagedByNonce = <String, List<StagedFile>>{};

  /// The draft of each voice message being sent, kept for Retry. An entry
  /// leaves when its message is sent or discarded; the core frees the
  /// draft then too.
  final _draftsByNonce = <String, int>{};

  @override
  ChannelMessages build() {
    final server = serverProvider(channel.server);
    _epoch = ref.read(server).epoch;
    ref
      ..listen(server.select((s) => s.epoch), (previous, next) {
        if (previous != null && previous != next && _shown > 0) _reload();
      })
      ..listen(server.select((s) => s.connection.isConnected), (
        previous,
        next,
      ) {
        final failed = state.loadError != null;
        if (next && previous == false && failed && _shown > 0) _reload();
      })
      ..onDispose(() => _retry?.cancel());
    Future.microtask(_loadLatest);
    return ChannelMessages.initial;
  }

  /// A message list shows the channel from now on: catches up on a new
  /// session, or a page that failed, while it was out of sight.
  void show() {
    _shown++;
    final epoch = ref.read(serverProvider(channel.server)).epoch;
    if (state.loadError != null || epoch != _epoch) _reload();
  }

  void hide() {
    if (_shown > 0) _shown--;
  }

  /// The newest page: the first, or again after a new session while the
  /// reader keeps what they have. A failure is kept to show, and tried
  /// again when the server is back or says when to.
  Future<void> _loadLatest() async {
    final generation = _generation;
    _epoch = ref.read(serverProvider(channel.server)).epoch;
    try {
      final page = await _repository.fetchMessages(
        channel.server,
        channel.channel,
        limit: pageSize,
      );
      if (!ref.mounted || generation != _generation) return;
      state = state.loaded
          ? withNewestPage(state, page, limit: pageSize)
          : withPage(state, page, limit: pageSize);
    } on RepoException catch (error) {
      if (!ref.mounted || generation != _generation) return;
      state = state.copyWith(loadError: error);
      if (error.retryAfter case final wait?) {
        _retry?.cancel();
        _retry = Timer(wait, _reload);
      }
    }
  }

  void _reload() {
    _retry?.cancel();
    _generation++;
    _loadLatest();
  }

  /// Tries the newest page again, after it failed.
  void reloadLatest() => _reload();

  Future<void> loadOlder() async {
    if (!state.loaded || !state.hasOlder || state.loadingOlder) return;
    final oldest = state.messages.firstOrNull;
    if (oldest == null) return;
    final generation = _generation;
    state = state.copyWith(loadingOlder: true);
    try {
      final page = await _repository.fetchMessages(
        channel.server,
        channel.channel,
        before: oldest.id,
        limit: pageSize,
      );
      if (!ref.mounted || generation != _generation) return;
      state = withPage(state, page, limit: pageSize);
    } on RepoException {
      if (ref.mounted && generation == _generation) {
        state = state.copyWith(loadingOlder: false);
      }
    }
  }

  void apply(RepoEvent event) {
    final next = reduceMessages(state, event);
    if (!identical(next, state)) state = next;
  }

  Future<void> send(String content, {int? replyToId}) async {
    final text = content.trim();
    if (text.isEmpty) return;
    final now = ref.read(clockProvider)();
    final nonce =
        '${now.microsecondsSinceEpoch.toRadixString(36)}'
        '${_nonces.nextInt(1 << 32).toRadixString(36)}';
    final pending = Message(
      id: -now.microsecondsSinceEpoch,
      channelId: channel.channel,
      authorId: ref.read(serverProvider(channel.server)).data?.self.id ?? 0,
      content: text,
      createdAt: now,
      nonce: nonce,
      replyToId: replyToId,
      sendState: SendState.pending,
    );
    state = withPending(state, pending);
    await _deliver(pending);
  }

  Future<void> sendWithFiles(
    String content,
    List<StagedFile> files, {
    int? replyToId,
  }) async {
    final text = content.trim();
    if (text.isEmpty && files.isEmpty) return;
    final now = ref.read(clockProvider)();
    final nonce =
        '${now.microsecondsSinceEpoch.toRadixString(36)}'
        '${_nonces.nextInt(1 << 32).toRadixString(36)}';
    final uploads = [
      for (final file in files)
        PendingUpload(
          name: file.name,
          size: file.size,
          sent: 0,
          phase: UploadPhase.preparing,
          preview: file.preview,
        ),
    ];
    final pending = Message(
      id: -now.microsecondsSinceEpoch,
      channelId: channel.channel,
      authorId: ref.read(serverProvider(channel.server)).data?.self.id ?? 0,
      content: text,
      createdAt: now,
      nonce: nonce,
      replyToId: replyToId,
      sendState: SendState.pending,
      uploads: uploads,
    );
    _stagedByNonce[nonce] = List.of(files);
    state = withPending(state, pending);
    await _deliverWithFiles(pending, files);
  }

  Future<void> _deliverWithFiles(
    Message pending,
    List<StagedFile> files,
  ) async {
    try {
      final sent = await _repository.sendMessageWithFiles(
        channel.server,
        channel.channel,
        pending.content,
        nonce: pending.nonce!,
        files: files,
        replyToId: pending.replyToId,
      );
      _stagedByNonce.remove(pending.nonce);
      if (ref.mounted) state = resolvePending(state, sent);
    } on RepoException catch (error) {
      if (!ref.mounted) return;
      state = failPending(state, pending.nonce!);
      if (error.kind == RepoErrorKind.rateLimited) {
        ref
            .read(sendCooldownProvider(channel).notifier)
            .start(error.retryAfter ?? const Duration(seconds: 5));
      }
    }
  }

  Future<void> _deliver(Message pending) async {
    try {
      final sent = await _repository.sendMessage(
        channel.server,
        channel.channel,
        pending.content,
        nonce: pending.nonce!,
        replyToId: pending.replyToId,
      );
      if (ref.mounted) state = resolvePending(state, sent);
    } on RepoException catch (error) {
      if (!ref.mounted) return;
      state = failPending(state, pending.nonce!);
      if (error.kind == RepoErrorKind.rateLimited) {
        ref
            .read(sendCooldownProvider(channel).notifier)
            .start(error.retryAfter ?? const Duration(seconds: 5));
      }
    }
  }

  Future<void> sendVoice(VoiceDraft draft) async {
    final now = ref.read(clockProvider)();
    final nonce =
        '${now.microsecondsSinceEpoch.toRadixString(36)}'
        '${_nonces.nextInt(1 << 32).toRadixString(36)}';
    final draftId = draft.id;
    final localAttachment = Attachment(
      id: -now.microsecondsSinceEpoch,
      filename: 'voice-message.ogg',
      contentType: 'audio/ogg',
      sizeBytes: 0,
      kind: AttachmentKind.voiceMessage,
      durationMs: draft.durationMs,
      waveform: draft.waveform,
    );
    final pending = Message(
      id: -now.microsecondsSinceEpoch,
      channelId: channel.channel,
      authorId: ref.read(serverProvider(channel.server)).data?.self.id ?? 0,
      content: '',
      createdAt: now,
      nonce: nonce,
      sendState: SendState.pending,
      attachments: [localAttachment],
    );
    _draftsByNonce[nonce] = draftId;
    state = withPending(state, pending);
    await _deliverVoice(pending, draftId);
  }

  Future<void> _deliverVoice(Message pending, int draftId) async {
    try {
      final sent = await _repository.sendVoiceMessage(
        channel.server,
        channel.channel,
        pending.nonce!,
        draftId,
      );
      _draftsByNonce.remove(pending.nonce);
      _repository.voiceDraftDiscard(draftId);
      if (ref.mounted) state = resolvePending(state, sent);
    } on RepoException catch (error) {
      if (!ref.mounted) return;
      state = failPending(state, pending.nonce!);
      if (error.kind == RepoErrorKind.rateLimited) {
        ref
            .read(sendCooldownProvider(channel).notifier)
            .start(error.retryAfter ?? const Duration(seconds: 5));
      }
    }
  }

  /// Sends a failed message again.
  Future<void> retry(String nonce) async {
    final failed = state.pending.where((m) => m.nonce == nonce).firstOrNull;
    if (failed == null) return;
    if (_draftsByNonce[nonce] case final draftId?) {
      final again = failed.copyWith(sendState: SendState.pending);
      state = withPending(state, again);
      await _deliverVoice(again, draftId);
      return;
    }
    if (failed.uploads.isEmpty) {
      final again = failed.copyWith(sendState: SendState.pending);
      state = withPending(state, again);
      await _deliver(again);
      return;
    }
    // Without its files the message would go out as something else.
    final files = _stagedByNonce[nonce];
    if (files == null) return;
    final again = failed.copyWith(
      sendState: SendState.pending,
      uploads: [
        for (final upload in failed.uploads)
          PendingUpload(
            name: upload.name,
            size: upload.size,
            preview: upload.preview,
          ),
      ],
    );
    state = withPending(state, again);
    await _deliverWithFiles(again, files);
  }

  void discard(String nonce) {
    _stagedByNonce.remove(nonce);
    final draftId = _draftsByNonce.remove(nonce);
    if (draftId != null) {
      _repository.voiceDraftDiscard(draftId);
    }
    state = removePending(state, nonce);
  }

  void cancelSend(String nonce) {
    _repository.cancelSend(channel.server, nonce);
    discard(nonce);
  }

  Future<void> edit(int messageId, String content) => _repository.editMessage(
    channel.server,
    channel.channel,
    messageId,
    content,
  );

  Future<void> delete(int messageId) =>
      _repository.deleteMessage(channel.server, channel.channel, messageId);

  Future<void> toggleReaction(int messageId, String emoji) => _repository
      .toggleReaction(channel.server, channel.channel, messageId, emoji);

  Future<void> setPinned(int messageId, {required bool pinned}) => _repository
      .setPinned(channel.server, channel.channel, messageId, pinned: pinned);
}

/// When sending works again in a channel after the server said to slow
/// down (§4.6 countdown); null while it works.
class SendCooldownNotifier extends Notifier<DateTime?> {
  SendCooldownNotifier(this.channel);

  final ChannelRef channel;
  Timer? _clear;

  @override
  DateTime? build() {
    ref.onDispose(() => _clear?.cancel());
    return null;
  }

  void start(Duration wait) {
    final safeWait = wait.isNegative ? Duration.zero : wait;
    state = ref.read(clockProvider)().add(safeWait);
    _clear?.cancel();
    _clear = Timer(safeWait, () {
      if (ref.mounted) state = null;
    });
  }
}

final sendCooldownProvider =
    NotifierProvider.family<SendCooldownNotifier, DateTime?, ChannelRef>(
      SendCooldownNotifier.new,
    );

final channelMessagesProvider =
    NotifierProvider.family<
      ChannelMessagesNotifier,
      ChannelMessages,
      ChannelRef
    >(ChannelMessagesNotifier.new);

/// How many members can see a channel and how many of them are online,
/// for the chat header (§4.3).
final channelAudienceProvider =
    Provider.family<({int members, int online}), ChannelRef>((ref, channel) {
      final data = ref.watch(
        serverProvider(channel.server).select((state) => state.data),
      );
      final target = data?.channels[channel.channel];
      if (data == null || target == null) return (members: 0, online: 0);
      final viewers = channelViewers(data, target);
      final presences = ref.watch(
        presenceProvider(channel.server).select((state) => state.presences),
      );
      return (members: viewers.length, online: onlineCount(viewers, presences));
    });

/// A channel's pinned messages, newest first (§4.4), kept current by
/// message events and reloaded after a fresh Ready.
class PinsNotifier extends Notifier<List<Message>> {
  PinsNotifier(this.channel);

  final ChannelRef channel;

  @override
  List<Message> build() {
    ref.listen(serverProvider(channel.server).select((s) => s.epoch), (
      previous,
      next,
    ) {
      if (previous != null && previous != next) _load();
    });
    Future.microtask(_load);
    return const [];
  }

  Future<void> _load() async {
    final repository = ref.read(repositoryProvider);
    if (!repository.capabilities.pins) return;
    try {
      final pins = await repository.fetchPins(channel.server, channel.channel);
      if (ref.mounted) state = sortPins(pins);
    } on RepoException {
      // Pins are extra; the channel works without them.
    }
  }

  void apply(RepoEvent event) {
    if (event case MessagePinChanged(
      channelId: final pinnedIn,
      pinned: true,
    ) when pinnedIn == channel.channel) {
      unawaited(_load());
      return;
    }
    final next = reducePins(state, event, channelId: channel.channel);
    if (!identical(next, state)) state = next;
  }
}

final pinsProvider =
    NotifierProvider.family<PinsNotifier, List<Message>, ChannelRef>(
      PinsNotifier.new,
    );

/// Unread messages in channels that are not muted, across all servers: the
/// count in the window title, the tray and the badges (§6, §15).
final unreadTotalProvider = Provider<int>((ref) {
  final prefs = ref.watch(notificationPrefsProvider);
  var total = 0;
  for (final server in ref.watch(serverListProvider)) {
    final activity = ref.watch(activityProvider(server.key));
    for (final MapEntry(key: channel, value: state)
        in activity.channels.entries) {
      if (!prefs.muted(server.key, channel)) total += state.read.unread;
    }
  }
  total += ref.watch(privateUnreadProvider);
  return total;
});

/// Mentions of the user that are still unread, across all servers: the
/// tray's tooltip and the badges (§15).
final mentionTotalProvider = Provider<int>((ref) {
  var total = 0;
  for (final server in ref.watch(serverListProvider)) {
    total += ref.watch(activityProvider(server.key)).mentions;
  }
  total += ref.watch(privateUnreadProvider);
  return total;
});

/// Convenience for widgets that only need to know one channel's state.
ChannelActivity channelActivity(WidgetRef ref, ChannelRef channel) => ref.watch(
  activityProvider(channel.server).select((state) => state.of(channel.channel)),
);

/// The read state of a channel without watching it.
ReadState readStateOf(Ref ref, ChannelRef channel) =>
    ref.read(activityProvider(channel.server)).of(channel.channel).read;
