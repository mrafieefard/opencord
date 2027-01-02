import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/rust/core_api.dart';
import 'package:opencord/src/rust/api/types.dart' as core;

/// The Rust core's calls, recorded and answered from fields the test sets.
class FakeCoreApi extends Fake implements CoreApi {
  final events = StreamController<core.CoreEvent>.broadcast();
  final media = StreamController<core.MediaEvent>.broadcast();
  final privateEvents = StreamController<core.PrivateEvent>.broadcast();
  final viewOutputs = StreamController<core.ViewOutput>.broadcast();

  void emitViewOutput(core.ViewOutput output) => viewOutputs.add(output);
  final closedViews = <String>{};
  final viewInputs = <({String viewId, String json})>[];

  /// What audioDevices answers.
  var devices = const core.AudioDevices(inputs: [], outputs: []);

  /// What audioApplySettings was last sent.
  core.AudioSettings? audioSettings;

  /// What audioRecommendedNoiseSuppression answers.
  var recommended = core.NoiseSuppressionMode.standard;

  /// What hotkeysSet was last sent, and what it answers.
  List<core.HotkeyBinding>? hotkeys;
  core.HotkeySupport hotkeySupport = const core.HotkeySupport.global(
    method: 'test',
    mouse: true,
  );
  final calls = <String>[];

  /// What setPluginFeatures was last sent, and what it held when the
  /// identity loaded (which connects).
  List<String>? pluginFeatures;
  List<String>? featuresAtLoad;
  var servers = <core.Server>[];
  var identityInfo = const core.IdentityInfo(
    publicKeyHex: 'abcd',
    fingerprint: 'ABCD-EFGH-IJKL-MNOP',
  );

  /// Per channel, newest first.
  final history = <int, List<core.Message>>{};

  /// Holds fetchMessages until completed, when set.
  Completer<void>? fetchGate;

  /// Holds only fetches of older pages (with `before`), when set.
  Completer<void>? olderGate;

  /// Thrown by fetchMessages, when set: something the core never says.
  Exception? fetchFailure;

  /// Thrown by fetchMessages, when set, as the core would.
  core.CoreError? fetchError;
  core.CoreError? sendError;
  core.AddServerOutcome? addOutcome;

  void emit(String server, core.CoreEventPayload payload) =>
      events.add(core.CoreEvent(serverKey: server, payload: payload));

  @override
  Stream<core.CoreEvent> eventStream() => events.stream;

  @override
  Stream<core.MediaEvent> mediaEventStream() => media.stream;

  @override
  Stream<core.PrivateEvent> privateEventStream() => privateEvents.stream;

  var privateOpened = const core.PrivateOpened(
    startedFresh: false,
    keysReset: false,
  );

  @override
  Future<core.PrivateOpened> privateOpen(Uint8List key) async => privateOpened;

  var contacts = <core.PrivateContact>[];

  @override
  Future<List<core.PrivateContact>> privateContacts() async => contacts;

  var privacy = const core.PrivacySettingsData(
    allowFriendRequests: true,
    allowMessageRequests: true,
  );

  @override
  Future<core.PrivacySettingsData> privacySettings() async => privacy;

  @override
  Future<core.AudioDevices> audioDevices() async => devices;

  @override
  void audioApplySettings(core.AudioSettings settings) =>
      audioSettings = settings;

  @override
  void voiceSetPushToTalk(bool held) => calls.add('pushToTalk:$held');

  @override
  void voiceSetPrioritySpeaker(bool held) => calls.add('priority:$held');

  @override
  void audioSetLevelMeter(bool enabled) => calls.add('levelMeter:$enabled');

  @override
  Future<void> audioMicTest(bool enabled) async =>
      calls.add('micTest:$enabled');

  @override
  Future<core.NoiseSuppressionMode> audioRecommendedNoiseSuppression() async =>
      recommended;

  @override
  Future<core.HotkeySupport> hotkeysSet(
    List<core.HotkeyBinding> bindings,
  ) async {
    hotkeys = bindings;
    return hotkeySupport;
  }

  @override
  void voiceSetUserVolume(String serverKey, int userId, double volume) =>
      calls.add('userVolume:$serverKey:$userId:$volume');

  @override
  void voiceSetUserLocalMute(String serverKey, int userId, bool muted) =>
      calls.add('localMute:$serverKey:$userId:$muted');

  /// What screenAudioSupport answers; throws when null.
  core.ScreenAudioSupport? screenAudio = const core.ScreenAudioSupport(
    supported: true,
  );

  @override
  Future<core.ScreenAudioSupport> screenAudioSupport() async =>
      screenAudio ?? (throw StateError('no PipeWire'));

  @override
  Future<List<core.ScreenAudioApp>> screenAudioApps() async => const [
    core.ScreenAudioApp(name: 'Firefox', icon: 'firefox'),
  ];

  @override
  void screenShareAudioFrom(String? app) => calls.add('soundFrom:$app');

  @override
  void voiceSetStreamVolume(String serverKey, int userId, double volume) =>
      calls.add('streamVolume:$serverKey:$userId:$volume');

  @override
  void voiceSetStreamMute(String serverKey, int userId, bool muted) =>
      calls.add('streamMute:$serverKey:$userId:$muted');

  @override
  Future<void> voiceServerMute(
    String serverKey,
    int userId,
    bool muted,
  ) async => calls.add('serverMute:$serverKey:$userId:$muted');

  @override
  Future<void> voiceServerDeafen(
    String serverKey,
    int userId,
    bool deafened,
  ) async => calls.add('serverDeafen:$serverKey:$userId:$deafened');

  @override
  Future<void> voiceMoveMember(
    String serverKey,
    int userId,
    int channelId,
  ) async => calls.add('move:$serverKey:$userId:$channelId');

  @override
  Future<void> voiceDisconnectMember(String serverKey, int userId) async =>
      calls.add('disconnect:$serverKey:$userId');

  /// What videoSupport says: video at all, and whether the share dialog
  /// picks the source itself.
  var video = false;
  var ownScreenPicker = false;

  /// What cameraStart answers, or throws.
  core.CameraStarted camera = const core.CameraStarted(
    trackId: 'camera-1',
    width: 1280,
    height: 720,
  );
  core.CoreError? cameraError;

  /// What videoSetWants was last sent.
  List<core.VideoWant>? videoWants;

  @override
  core.VideoSupport videoSupport() => core.VideoSupport(
    receive: video,
    camera: video,
    screen: video,
    screenReason: video ? null : 'not here',
    ownScreenPicker: ownScreenPicker,
  );

  /// What screenSources answers.
  List<core.ScreenSource> screenSourceList = const [];

  @override
  Future<List<core.ScreenSource>> screenSources() async => screenSourceList;

  @override
  Future<core.CameraStarted> cameraStart(String? deviceId) async {
    calls.add('cameraStart:$deviceId');
    if (cameraError case final error?) throw error;
    return camera;
  }

  @override
  void cameraStop() => calls.add('cameraStop');

  @override
  void cameraChoose(String? deviceId) => calls.add('cameraChoose:$deviceId');

  /// The backgrounds set, in order.
  final cameraBackgrounds = <core.CameraBackground>[];

  @override
  Future<void> cameraBackground(core.CameraBackground background) async =>
      cameraBackgrounds.add(background);

  @override
  Future<String> cameraBackgroundKeep(String path) async => '$path.kept';

  /// What screenShareStart answers, or throws.
  core.ScreenShareStarted screen = const core.ScreenShareStarted(
    streamKey: 'stream:5:1',
    trackId: 'screen-1',
    textureId: 9,
    width: 1920,
    height: 1080,
    sourceKind: core.StreamSourceKind.window,
    audioApp: null,
  );
  core.CoreError? screenError;

  @override
  Future<core.ScreenShareStarted> screenShareStart(
    core.ScreenShareRequest request,
    String? sourceId,
  ) async {
    calls.add(
      'screenShareStart:${request.resolution.name}:${request.fps}:'
      '${request.hasAudio}${sourceId == null ? '' : ':$sourceId'}',
    );
    if (screenError case final error?) throw error;
    return screen;
  }

  @override
  Future<void> screenShareUpdate(core.ScreenShareRequest request) async =>
      calls.add('screenShareUpdate:${request.resolution.name}:${request.fps}');

  @override
  Future<void> screenShareStop() async => calls.add('screenShareStop');

  /// Thrown by streamWatch, for tests.
  core.CoreError? watchError;

  @override
  Future<void> streamWatch(String streamKey) async {
    calls.add('streamWatch:$streamKey');
    if (watchError case final error?) throw error;
  }

  @override
  Future<void> streamUnwatch(String streamKey) async =>
      calls.add('streamUnwatch:$streamKey');

  /// Thrown by soundboardPlay, when set.
  core.CoreError? playError;

  @override
  List<core.DefaultSound> soundboardDefaultSounds() => const [
    core.DefaultSound(id: 'boing', name: 'Boing', emoji: '🪀', durationMs: 900),
  ];

  @override
  Future<void> soundboardPlay(
    String serverKey,
    int channelId,
    String soundRef, {
    String? externalServerKey,
    core.SoundboardSound? externalSound,
  }) async {
    calls.add(
      'soundboardPlay:$serverKey:$channelId:$soundRef:'
      '${externalServerKey ?? '-'}:${externalSound?.name ?? '-'}',
    );
    if (playError case final error?) throw error;
  }

  @override
  void soundboardSetListening(double volume, bool muted) =>
      calls.add('soundboardSetListening:$volume:$muted');

  @override
  void musicSetListening(double volume, bool muted, bool duckWhileTalking) =>
      calls.add('musicSetListening:$volume:$muted:$duckWhileTalking');

  @override
  void playCue(core.VoiceCue cue, double volume) =>
      calls.add('playCue:${cue.name}:$volume');

  var attenuationSupported = false;

  @override
  bool audioAttenuationSupported() => attenuationSupported;

  @override
  void videoSetWants(List<core.VideoWant> wants) => videoWants = wants;

  @override
  core.GeneratedIdentity identityGenerate() => core.GeneratedIdentity(
    secret: Uint8List.fromList([1, 2, 3]),
    info: identityInfo,
  );

  @override
  core.IdentityInfo identityCheck(List<int> secret, String displayName) {
    if (displayName.isEmpty) {
      throw const core.CoreError.invalidInput(message: 'Choose a name.');
    }
    return identityInfo;
  }

  @override
  void setPluginFeatures(List<String> features) => pluginFeatures = features;

  @override
  core.IdentityInfo identityLoad(List<int> secret, String displayName) {
    calls.add('identityLoad:$displayName');
    featuresAtLoad = pluginFeatures;
    return identityCheck(secret, displayName);
  }

  @override
  String identityBackupEncode(List<int> secret) => 'backup:${secret.join(',')}';

  @override
  Uint8List identityBackupDecode(String backup) {
    if (!backup.startsWith('backup:')) {
      throw const core.CoreError.invalidInput(message: 'Not a backup.');
    }
    return Uint8List.fromList([
      for (final part in backup.substring(7).split(',')) int.parse(part),
    ]);
  }

  @override
  List<core.Server> serversList() => servers;

  @override
  Future<core.AddServerOutcome> serverAdd(
    String linkOrAddress,
    String? claimToken,
  ) async {
    calls.add('add:$linkOrAddress');
    final outcome = addOutcome!;
    if (outcome case core.AddServerOutcome_Added(:final field0)) {
      servers = [...servers, field0];
    }
    return outcome;
  }

  @override
  Future<void> serverRetryNow(String serverKey) async =>
      calls.add('retry:$serverKey');

  @override
  Future<List<core.Message>> fetchMessages(
    String serverKey,
    int channelId,
    int? before,
    int limit,
  ) async {
    calls.add('fetch:$channelId');
    await fetchGate?.future;
    if (before != null) await olderGate?.future;
    if (fetchFailure case final failure?) throw failure;
    if (fetchError case final error?) throw error;
    return (history[channelId] ?? const [])
        .where((message) => before == null || message.id < before)
        .take(limit)
        .toList();
  }

  @override
  Future<core.Message> sendMessage(
    String serverKey,
    int channelId,
    String content,
    String nonce,
    int? replyToId,
  ) async {
    if (sendError case final error?) throw error;
    return core.Message(
      commandState: core.CommandRunState.answered,
      reactions: const [],
      pinned: false,
      isPinNotice: false,
      id: 900,
      channelId: channelId,
      authorId: 1,
      content: content,
      createdAtMs: 0,
      nonce: nonce,
      attachments: const [],
      replyToId: replyToId,
    );
  }

  /// What `fetchPins` answers, newest pin first.
  List<core.Message> pins = const [];

  @override
  Future<void> toggleReaction(
    String serverKey,
    int messageId,
    String emoji,
  ) async => calls.add('react:$messageId:$emoji');

  @override
  Future<void> pinMessage(String serverKey, int messageId, bool pinned) async =>
      calls.add('pin:$messageId:$pinned');

  @override
  Future<List<core.Message>> fetchPins(String serverKey, int channelId) async {
    calls.add('pins:$channelId');
    return pins;
  }

  @override
  Future<core.Channel> createChannel(
    String serverKey,
    core.ChannelKind kind,
    String name,
    String? topic,
    int? parentId,
  ) async {
    calls.add('createChannel:$name');
    return core.Channel(
      icon: '',
      bitrate: 0,
      userLimit: 0,
      textInVoice: false,
      id: 77,
      kind: kind,
      name: name,
      topic: topic,
      parentId: parentId,
      position: 0,
      overwrites: const [],
    );
  }

  /// Thrown by setChannelOverwrite, when set.
  core.CoreError? overwriteError;

  /// Thrown by updateProfile for these servers.
  final profileErrors = <String, core.CoreError>{};

  @override
  Future<core.Channel> setChannelOverwrite(
    String serverKey,
    int channelId,
    core.PermissionOverwrite overwrite,
  ) async {
    calls.add(
      'overwrite:$channelId:${overwrite.targetKind.name}:${overwrite.targetId}'
      ':allow=${overwrite.allow}:deny=${overwrite.deny}',
    );
    if (overwriteError case final error?) throw error;
    return core.Channel(
      icon: '',
      bitrate: 0,
      userLimit: 0,
      textInVoice: false,
      id: channelId,
      kind: core.ChannelKind.text,
      name: 'private',
      position: 0,
      overwrites: [overwrite],
    );
  }

  /// Thrown by voiceJoin, when set.
  core.CoreError? joinError;

  /// What updateVoiceSettings was last sent.
  core.VoiceSettingsChanges? voiceChanges;

  @override
  Future<core.VoiceState> voiceJoin(String serverKey, int channelId) async {
    calls.add('voiceJoin:$serverKey:$channelId');
    if (joinError case final error?) throw error;
    return voiceState(1, channelId);
  }

  @override
  Future<void> voiceLeave() async => calls.add('voiceLeave');

  @override
  Future<core.VoiceState> voiceJoinCall(
    String serverKey,
    int channelId, {
    required bool muted,
    required bool deafened,
  }) async {
    calls.add('voiceJoinCall:$serverKey:$channelId:$muted:$deafened');
    if (joinError case final error?) throw error;
    return voiceState(1, channelId, selfMute: muted);
  }

  @override
  Future<void> voiceLeaveCall(String serverKey) async =>
      calls.add('voiceLeaveCall:$serverKey');

  /// Every focus voiceSetFocus was sent, in order.
  final focuses = <core.VoiceFocus>[];

  @override
  void voiceSetFocus(core.VoiceFocus focus) {
    calls.add('voiceSetFocus:${focus.micServer}');
    focuses.add(focus);
  }

  @override
  void voiceSetSelfMute(bool muted) => calls.add('selfMute:$muted');

  @override
  void voiceSetSelfDeaf(bool deafened) => calls.add('selfDeaf:$deafened');

  @override
  Future<core.VoiceSettings> updateVoiceSettings(
    String serverKey,
    core.VoiceSettingsChanges changes,
  ) async {
    calls.add('voiceSettings:$serverKey');
    voiceChanges = changes;
    return coreVoiceSettings;
  }

  /// Thrown by deleteChannel, when set.
  core.CoreError? deleteError;

  @override
  Future<void> deleteChannel(String serverKey, int channelId) async {
    calls.add('deleteChannel:$channelId');
    if (deleteError case final error?) throw error;
  }

  @override
  Future<core.User> updateProfile(String serverKey, String displayName) async {
    calls.add('profile:$serverKey:$displayName');
    if (profileErrors[serverKey] case final error?) throw error;
    return core.User(
      id: 1,
      publicKeyHex: identityInfo.publicKeyHex,
      fingerprint: identityInfo.fingerprint,
      displayName: displayName,
      avatarHash: null,
    );
  }

  /// This device's profile picture's hash, as the core keeps it.
  String? avatarHash;

  @override
  String? ownAvatarHash() => avatarHash;

  @override
  String? ownAvatarFile() => null;

  @override
  Future<core.User> uploadAvatar(String serverKey) async {
    calls.add('avatar:$serverKey:$avatarHash');
    return core.User(
      id: 1,
      publicKeyHex: identityInfo.publicKeyHex,
      fingerprint: identityInfo.fingerprint,
      displayName: 'Me',
      avatarHash: avatarHash,
    );
  }

  @override
  Future<void> updatePresence(
    String serverKey,
    core.PresenceStatus status,
  ) async => calls.add('presence:$serverKey:${status.name}');

  @override
  Stream<core.ViewOutput> viewOutputStream() => viewOutputs.stream;

  /// What viewOpen answers instead of a view with no screen, or throws.
  core.ViewOpen? viewOpened;
  core.CoreError? viewOpenError;

  @override
  Future<core.ViewOpen> viewOpen({
    required String serverKey,
    required int channelId,
  }) async {
    calls.add('viewOpen:$serverKey:$channelId');
    if (viewOpenError case final error?) throw error;
    return viewOpened ?? core.ViewOpen.noScreen(viewId: 'view_$channelId');
  }

  /// What startActivity answers, and what the three activity calls throw
  /// when set.
  core.ActivitySession? startedSession;
  core.CoreError? activityError;

  @override
  Future<core.ActivitySession> startActivity({
    required String serverKey,
    required int channelId,
    required String pluginId,
    required String activityKey,
  }) async {
    calls.add('startActivity:$serverKey:$channelId:$pluginId:$activityKey');
    if (activityError case final error?) throw error;
    return startedSession!;
  }

  @override
  Future<void> endActivity({
    required String serverKey,
    required int sessionId,
  }) async {
    calls.add('endActivity:$serverKey:$sessionId');
    if (activityError case final error?) throw error;
  }

  @override
  Future<core.ViewOpen> viewOpenActivity({
    required String serverKey,
    required int sessionId,
    required int channelId,
    required String activityKey,
  }) async {
    calls.add('viewOpenActivity:$serverKey:$sessionId:$channelId:$activityKey');
    if (activityError case final error?) throw error;
    return core.ViewOpen.noScreen(viewId: 'activity_view_$sessionId');
  }

  @override
  void viewInput({required String viewId, required String json}) {
    viewInputs.add((viewId: viewId, json: json));
    calls.add('viewInput:$viewId:$json');
  }

  @override
  Future<void> viewClose({required String viewId}) async {
    closedViews.add(viewId);
    calls.add('viewClose:$viewId');
  }

  @override
  Future<String> pluginAssetFile({
    required String serverKey,
    required String pluginId,
    required String path,
    required String sha256,
  }) async {
    calls.add('pluginAssetFile:$serverKey:$pluginId:$path:$sha256');
    return 'assets/$path';
  }

  /// What the web app calls answer.
  core.AgreementState agreement = const core.AgreementState.covered();
  var settings = const <core.PluginSetting>[];
  var storages = const <core.WebStorage>[];
  core.WebAppResponse fetched = const core.WebAppResponse(
    status: 404,
    headers: [],
    body: core.WebAppBody.file(''),
  );

  /// The view asked about is one the core doesn't know.
  var unknownView = false;

  void _known() {
    if (unknownView) {
      throw const core.CoreError.invalidInput(message: 'gone');
    }
  }

  @override
  Future<core.WebAppResponse> webAppFetch({
    required String viewId,
    required String url,
  }) async {
    _known();
    return fetched;
  }

  @override
  String webAppInitScript({required String viewId, required String startJson}) {
    _known();
    return 'script for $viewId $startJson';
  }

  @override
  Future<core.PickedFile> webAppPick({
    required String viewId,
    required String path,
  }) async => core.PickedFile(
    token: 't0',
    name: path.split('/').last,
    contentType: 'image/png',
    size: BigInt.from(12),
  );

  @override
  Future<core.AgreementState> webAppAgreement({
    required String serverKey,
    required String pluginId,
  }) async => agreement;

  @override
  Future<void> webAppAgree({
    required String serverKey,
    required String pluginId,
  }) async => calls.add('webAppAgree:$serverKey:$pluginId');

  @override
  Future<List<core.PluginSetting>> webAppPluginSettings() async => settings;

  @override
  Future<void> webAppForget({
    required String serverKey,
    required String pluginId,
  }) async => calls.add('webAppForget:$serverKey:$pluginId');

  @override
  Future<void> webAppSetDialogsAllowed({
    required String serverKey,
    required String pluginId,
    required bool allowed,
  }) async =>
      calls.add('webAppSetDialogsAllowed:$serverKey:$pluginId:$allowed');

  @override
  Future<List<core.WebStorage>> webAppStorages() async => storages;

  @override
  Future<void> webAppForgetStorage({required String storageId}) async =>
      calls.add('webAppForgetStorage:$storageId');

  @override
  Future<core.Plugin> confirmPluginReview(
    String serverKey,
    String reviewId,
    List<String> granted,
    List<core.PluginConfigValue> config,
    bool acceptLicense,
  ) async {
    calls.add('confirmPluginReview:$reviewId');
    throw const core.CoreError.invalidInput(message: 'fake');
  }

  @override
  Future<core.UploadedFile> viewUpload({
    required String viewId,
    required String path,
  }) async {
    calls.add('viewUpload:$viewId:$path');
    return core.UploadedFile(name: path.split('/').last, size: BigInt.zero);
  }

  @override
  Future<core.Channel> createPluginChannel({
    required String serverKey,
    required String pluginId,
    required String typeKey,
    required String name,
    String? topic,
    int? parentId,
  }) async {
    calls.add('createPluginChannel:$serverKey:$pluginId:$typeKey:$name');
    return core.Channel(
      icon: '',
      id: 9999,
      kind: core.ChannelKind.plugin,
      name: name,
      topic: topic,
      parentId: parentId,
      position: 0,
      overwrites: const [],
      bitrate: 64000,
      userLimit: 0,
      textInVoice: true,
      pluginId: pluginId,
      typeKey: typeKey,
      pluginState: core.PluginChannelState.available,
    );
  }
}

/// The server's default voice settings, as the core reports them.
final coreUploadSettings = core.UploadSettings(
  blockedExtensions: const [],
  voiceMessageMaxSeconds: 300,
  maxFileBytes: BigInt.from(4096 * 1024 * 1024),
  maxAttachments: 10,
);

const coreVoiceSettings = core.VoiceSettings(
  screenShareMaxResolution: core.ScreenShareResolution.p720,
  screenShareMaxFps: 30,
  maxStreamViewers: 50,
  cameraAllowed: true,
  maxCameraParticipants: 25,
  maxVoiceBitrate: 96000,
  afkTimeoutS: 300,
  soundboardEnabled: true,
  allowDefaultSounds: true,
  allowExternalSounds: true,
  soundCooldownS: 3,
  maxSounds: 48,
);

/// Someone in voice, as the core reports them; [channelId] null has left.
core.VoiceState voiceState(
  int userId,
  int? channelId, {
  bool thisDevice = true,
  bool selfMute = false,
  bool serverMute = false,
  bool suppress = false,
}) => core.VoiceState(
  userId: userId,
  channelId: channelId,
  thisDevice: thisDevice,
  selfMute: selfMute,
  selfDeaf: false,
  serverMute: serverMute,
  serverDeaf: false,
  suppress: suppress,
  selfVideo: false,
  selfStream: false,
  selfVideoPaused: false,
  selfStreamPaused: false,
);
