// The Rust core as the app sees it (design §5): one method per facade
// function, with the same names and types. NativeCore is the real one;
// FakeCore answers the same way for tests and screenshots.
import type {
  ActivitySessionRecord,
  BanRecord,
  ChannelChangesRecord,
  ChannelKind,
  ChannelPositionRecord,
  ChannelRecord,
  CommandListRecord,
  CommandSettingsChangesRecord,
  OverwriteRecord,
  OverwriteTarget,
  PermissionSet,
  RoleChangesRecord,
  RoleRecord,
  ServerChangesRecord,
  SoundDraftRecord,
  SoundSelectionRecord,
  SoundboardSoundChangesRecord,
  SoundboardSoundRecord,
  CameraStartedRecord,
  ScreenShareRequestRecord,
  ScreenShareStartedRecord,
  VideoSupportRecord,
  VideoWantRecord,
  VoiceSettingsChangesRecord,
  AddServerResult,
  AttachmentVariant,
  CommandChoiceRecord,
  CommandOptionValueRecord,
  CommandOutcomeRecord,
  DefaultSoundRecord,
  ExternalSoundRecord,
  IdentityInfo,
  InviteRecord,
  KeyWordsRecord,
  MessageRecord,
  MobileEvent,
  MusicAction,
  MusicPlacement,
  MusicRepeat,
  MusicSearchResultsRecord,
  MusicSessionRecord,
  MusicSettingsRecord,
  NewIdentity,
  OutgoingFileRecord,
  OwnAvatarRecord,
  OwnDevicesRecord,
  PhoneAudioSettings,
  PlaybackItemRecord,
  PrivacySettingsRecord,
  PrivateContactRecord,
  PrivateMessageRecord,
  PrivateOpenedRecord,
  SharedServerRecord,
  VoiceCueKind,
  VoiceDraftRecord,
  ServerEntry,
  UserRecord,
  VoiceStateRecord,
  MusicBlockRecord,
  PluginConfigValueRecord,
  PluginLogLineRecord,
  PluginRecord,
  PluginReviewRecord,
  ViewOutputRecord,
  PresenceStatus,
} from '@opencord/core-native';

export type PresenceStatusInput = PresenceStatus | 'Online' | 'Idle' | 'Dnd' | 'Offline';

export type * from '@opencord/core-native';

export interface CoreApi {
  coreInit(dataDir: string, cacheDir: string): void;
  coreVersion(): string;
  eventsAttach(): bigint;
  nextEvents(generation: bigint, max: number): Promise<MobileEvent[]>;
  settingsGet(key: string): string | undefined;
  settingsSet(key: string, value: string | undefined): void;

  identityGenerate(): NewIdentity;
  identityCheck(secret: ArrayBuffer, displayName: string): IdentityInfo;
  identityLoad(secret: ArrayBuffer, displayName: string): IdentityInfo;
  identityBackupEncode(secret: ArrayBuffer): string;
  identityBackupDecode(text: string): ArrayBuffer;

  serversList(): ServerEntry[];
  serverAdd(linkOrAddress: string, claimToken: string | undefined): Promise<AddServerResult>;
  serverTrust(address: string, fingerprint: string): void;
  serverRetryNow(serverKey: string): Promise<void>;
  serverRemove(serverKey: string): Promise<void>;
  profileUpdate(serverKey: string, displayName: string): Promise<UserRecord>;
  presenceUpdate(serverKey: string, status: PresenceStatusInput): Promise<void>;
  avatarFile(serverKey: string, hash: string): Promise<string>;
  avatarSet(sourcePath: string | undefined): string | undefined;
  avatarUpload(serverKey: string): Promise<UserRecord>;
  ownAvatar(): OwnAvatarRecord;
  cacheSize(): Promise<number>;
  cacheClear(): Promise<void>;
  logsExport(): Promise<string>;
  logsCrashed(): Promise<string | null>;

  inviteCreate(serverKey: string, maxUses?: number, expiresInS?: number): Promise<InviteRecord>;
  invitesFetch(serverKey: string): Promise<InviteRecord[]>;
  inviteRevoke(serverKey: string, code: string): Promise<void>;

  messagesFetch(serverKey: string, channelId: string, before: string | undefined, limit: number): Promise<MessageRecord[]>;
  messageSend(serverKey: string, channelId: string, content: string, nonce: string): Promise<MessageRecord>;
  messageSendFiles(
    serverKey: string,
    channelId: string,
    content: string,
    nonce: string,
    files: OutgoingFileRecord[],
  ): Promise<MessageRecord>;
  sendCancel(serverKey: string, nonce: string): void;
  messageEdit(serverKey: string, messageId: string, content: string): Promise<MessageRecord>;
  messageDelete(serverKey: string, messageId: string): Promise<void>;
  typingStart(serverKey: string, channelId: string): Promise<void>;
  attachmentFile(serverKey: string, attachmentId: string, variant: AttachmentVariant): Promise<string>;

  commandExecute(
    serverKey: string,
    channelId: string,
    name: string,
    source: string,
    options: CommandOptionValueRecord[],
    nonce: string,
  ): Promise<CommandOutcomeRecord>;
  commandAutocomplete(
    serverKey: string,
    channelId: string,
    name: string,
    source: string,
    option: string,
    value: string,
  ): Promise<CommandChoiceRecord[]>;

  voiceJoin(serverKey: string, channelId: string): Promise<VoiceStateRecord>;
  voiceLeave(): Promise<void>;
  voiceSetMute(muted: boolean): void;
  voiceSetDeaf(deafened: boolean): void;
  /** The tiles showing video and their sizes in pixels; a track not named is not received. */
  videoSetWants(wants: VideoWantRecord[]): void;
  videoSupport(): VideoSupportRecord;
  /**
   * Turns this device's camera on in its call. A phone's own camera has no
   * view id (`viewId` is always undefined): its preview is `CameraPreview`.
   */
  cameraStart(): Promise<CameraStartedRecord>;
  cameraStop(): void;
  /**
   * Goes live with this phone's screen, after the system's consent
   * (`prepareScreenShare()` from '@opencord/video-view' gives `width` and
   * `height`). On a refusal, call `cancelScreenShare()` there.
   */
  screenShareStart(request: ScreenShareRequestRecord, width: number, height: number): Promise<ScreenShareStartedRecord>;
  /** Ends this phone's screen share, here and on the server. */
  screenShareStop(): Promise<void>;
  /** A screen share reaches this phone only while it watches. */
  streamWatch(streamKey: string, watching: boolean): Promise<void>;
  setStreamVolume(serverKey: string, userId: string, volume: number): void;
  setStreamMute(serverKey: string, userId: string, muted: boolean): void;
  voiceSetUserVolume(serverKey: string, userId: string, volume: number): void;
  voiceSetUserLocalMute(serverKey: string, userId: string, muted: boolean): void;

  // Moderating a call (phone P5). The server decides who may; a refusal is the error.
  serverMute(serverKey: string, userId: string, value: boolean): Promise<void>;
  serverDeafen(serverKey: string, userId: string, value: boolean): Promise<void>;
  moveMember(serverKey: string, userId: string, channelId: string): Promise<void>;
  disconnectMember(serverKey: string, userId: string): Promise<void>;
  /** Holds priority speaker while true. */
  prioritySpeakerSet(held: boolean): void;
  musicBlocks(serverKey: string): Promise<MusicBlockRecord[]>;
  blockFromMusic(serverKey: string, userId: string, blocked: boolean, reason: string): Promise<MusicBlockRecord[]>;

  // Managing plugins (phone P6). The server decides who may (Manage plugins).
  fetchPlugins(serverKey: string): Promise<PluginRecord[]>;
  fetchPluginReviews(serverKey: string): Promise<PluginReviewRecord[]>;
  /** [path] is a plain path (paths.ts), read in Rust; a package over the limit is refused unread. */
  uploadPluginPackageFile(serverKey: string, path: string): Promise<PluginReviewRecord>;
  confirmPluginReview(serverKey: string, reviewId: string, granted: string[], config: PluginConfigValueRecord[], acceptLicense: boolean): Promise<PluginRecord>;
  discardPluginReview(serverKey: string, reviewId: string): Promise<void>;
  setPluginPermissions(serverKey: string, pluginId: string, granted: string[]): Promise<PluginRecord>;
  /** A Secret's value is "" to keep the stored one. */
  setPluginConfig(serverKey: string, pluginId: string, config: PluginConfigValueRecord[]): Promise<PluginRecord>;
  setPluginRunning(serverKey: string, pluginId: string, running: boolean): Promise<PluginRecord>;
  restartPlugin(serverKey: string, pluginId: string): Promise<PluginRecord>;
  uninstallPlugin(serverKey: string, pluginId: string, deleteData: boolean): Promise<void>;
  /** Oldest first; [before] is a line's seq. */
  fetchPluginLog(serverKey: string, pluginId: string, before: number | undefined, limit: number): Promise<PluginLogLineRecord[]>;
  watchPluginLog(serverKey: string, pluginId: string, watch: boolean): Promise<void>;
  createPluginChannel(serverKey: string, pluginId: string, typeKey: string, name: string, topic: string | undefined, parentId: string | undefined): Promise<ChannelRecord>;

  audioSettingsApply(settings: PhoneAudioSettings): void;
  micTestSet(on: boolean): Promise<void>;
  levelMeterSet(on: boolean): void;
  cuePlay(cue: VoiceCueKind, volume: number): void;

  musicSettings(serverKey: string): Promise<MusicSettingsRecord>;
  musicSubscribe(serverKey: string, channelId: string): Promise<MusicSessionRecord>;
  musicUnsubscribe(serverKey: string, channelId: string): Promise<void>;
  musicSearch(serverKey: string, channelId: string, query: string, source: string): Promise<MusicSearchResultsRecord>;
  musicEnqueue(
    serverKey: string,
    channelId: string,
    resultIds: string[],
    historyItemIds: string[],
    beforeItemId: string | undefined,
    placement: MusicPlacement,
  ): Promise<MusicSessionRecord>;
  musicPlayback(
    serverKey: string,
    channelId: string,
    action: MusicAction,
    positionMs: number | undefined,
    expectedItemId: string | undefined,
  ): Promise<MusicSessionRecord>;
  musicSetMode(
    serverKey: string,
    channelId: string,
    repeat: MusicRepeat | undefined,
    shuffle: boolean | undefined,
  ): Promise<MusicSessionRecord>;
  musicQueueMove(serverKey: string, channelId: string, itemId: string, beforeItemId: string | undefined): Promise<MusicSessionRecord>;
  musicQueueRemove(serverKey: string, channelId: string, itemIds: string[]): Promise<MusicSessionRecord>;
  musicQueueClear(serverKey: string, channelId: string): Promise<MusicSessionRecord>;
  musicVoteSkip(serverKey: string, channelId: string, expectedItemId: string): Promise<MusicSessionRecord>;
  musicSetListening(volume: number, muted: boolean, duck: boolean): void;
  musicArtwork(serverKey: string, artworkId: string, size: number): Promise<string>;
  musicUploadSong(serverKey: string, channelId: string, uploadId: string, path: string, playNow: boolean): Promise<void>;
  musicCancelSong(serverKey: string, uploadId: string): void;

  soundboardDefaultSounds(): DefaultSoundRecord[];
  soundboardPlay(serverKey: string, channelId: string, soundRef: string, external: ExternalSoundRecord | undefined): Promise<void>;
  soundboardPreview(serverKey: string, soundRef: string): Promise<void>;
  soundboardSetListening(volume: number, muted: boolean): void;

  // Running a server (phone P4). A field left out of a changes record stays
  // as it is. The change itself arrives as an event; the server's refusal is
  // the error. Permission bits are decimal strings (`PermissionSet`), and a
  // role's set is saved through `permissionSetWith`, never rebuilt.
  updateServer(serverKey: string, changes: ServerChangesRecord): Promise<void>;
  setServerIcon(serverKey: string, source: string | undefined): Promise<void>;
  createChannel(serverKey: string, kind: ChannelKind, name: string, topic: string | undefined, parentId: string | undefined): Promise<ChannelRecord>;
  updateChannel(serverKey: string, channelId: string, changes: ChannelChangesRecord): Promise<void>;
  deleteChannel(serverKey: string, channelId: string): Promise<void>;
  reorderChannels(serverKey: string, positions: ChannelPositionRecord[]): Promise<void>;
  setChannelOverwrite(serverKey: string, channelId: string, overwrite: OverwriteRecord): Promise<void>;
  deleteChannelOverwrite(serverKey: string, channelId: string, targetKind: OverwriteTarget, targetId: string): Promise<void>;
  createRole(
    serverKey: string,
    name: string,
    color: number,
    permissions: PermissionSet,
    hoist: boolean,
    mentionable: boolean,
    maxUploadBytes: number | undefined,
  ): Promise<RoleRecord>;
  updateRole(serverKey: string, roleId: string, changes: RoleChangesRecord): Promise<void>;
  deleteRole(serverKey: string, roleId: string): Promise<void>;
  reorderRoles(serverKey: string, roleIds: string[]): Promise<void>;
  addMemberRole(serverKey: string, userId: string, roleId: string): Promise<void>;
  removeMemberRole(serverKey: string, userId: string, roleId: string): Promise<void>;
  kickMember(serverKey: string, userId: string, reason: string | undefined): Promise<void>;
  banMember(serverKey: string, userId: string, reason: string | undefined): Promise<void>;
  unbanMember(serverKey: string, userId: string): Promise<void>;
  fetchBans(serverKey: string): Promise<BanRecord[]>;
  updateVoiceSettings(serverKey: string, changes: VoiceSettingsChangesRecord): Promise<void>;
  updateUploadSettings(serverKey: string, blockedExtensions: string[] | undefined): Promise<void>;
  updatePrivateSettings(serverKey: string, enabled: boolean | undefined, friendsOnly: boolean | undefined): Promise<void>;
  commandSettings(serverKey: string): Promise<CommandListRecord>;
  updateCommandSettings(serverKey: string, changes: CommandSettingsChangesRecord): Promise<CommandListRecord>;
  updateSoundboardSound(serverKey: string, soundId: string, changes: SoundboardSoundChangesRecord): Promise<SoundboardSoundRecord>;
  deleteSoundboardSound(serverKey: string, soundId: string): Promise<void>;
  soundboardOpenDraft(path: string): Promise<SoundDraftRecord>;
  soundboardPreviewDraft(selection: SoundSelectionRecord): Promise<void>;
  soundboardUpload(serverKey: string, selection: SoundSelectionRecord, name: string, emoji: string | undefined): Promise<SoundboardSoundRecord>;
  soundboardCloseDraft(draftId: number): void;

  voiceRecordStart(maxSeconds: number): void;
  voiceRecordStop(): VoiceDraftRecord;
  voiceRecordCancel(): void;
  voiceDraftDiscard(draftId: number): void;
  voiceMessageSend(serverKey: string, channelId: string, nonce: string, draftId: number): Promise<MessageRecord>;
  voicePlay(item: PlaybackItemRecord, positionMs: number, speed: number): Promise<void>;
  voicePause(): void;
  voiceResume(): void;
  voiceSeek(positionMs: number): void;
  voiceSetSpeed(speed: number): void;
  voiceStop(): void;

  // Plugin views (plugins M4): batches for the plugin areas, pulled as
  // events are; inputs back.
  setPluginFeatures(features: string[]): void;
  viewOutputsAttach(): bigint;
  nextViewOutputs(generation: bigint, max: number): Promise<ViewOutputRecord[]>;
  viewOpen(serverKey: string, channelId: string, contextJson: string): Promise<string>;
  viewOpenActivity(serverKey: string, sessionId: string, channelId: string, activityKey: string, contextJson: string): Promise<string>;
  viewInput(viewId: string, json: string): void;
  viewClose(viewId: string): void;
  pluginAssetFile(serverKey: string, pluginId: string, path: string): Promise<string>;
  pluginImageFile(serverKey: string, pluginId: string, sourceJson: string): Promise<string>;
  viewUpload(viewId: string, nodeId: bigint, path: string): Promise<void>;
  activityStart(serverKey: string, channelId: string, pluginId: string, activityKey: string): Promise<ActivitySessionRecord>;
  activityEnd(serverKey: string, sessionId: string): Promise<void>;

  // Private messages (phone P3).
  /** 32 bytes from the operating system's random source. */
  privateKeyGenerate(): ArrayBuffer;
  /** Opens the private database with its 32-byte master key. */
  privateOpen(key: ArrayBuffer): Promise<PrivateOpenedRecord>;
  privateContacts(): Promise<PrivateContactRecord[]>;
  privateMessages(peer: string, before?: string, limit?: number): Promise<PrivateMessageRecord[]>;
  privateSend(peer: string, content: string): Promise<PrivateMessageRecord>;
  privateEdit(peer: string, messageId: string, content: string): Promise<void>;
  privateDelete(peer: string, messageId: string): Promise<void>;
  privateRetry(messageId: string): Promise<void>;
  friendRequestSend(serverKey: string, userId: string): Promise<void>;
  friendRequestAnswer(peer: string, accept: boolean): Promise<void>;
  friendRequestCancel(peer: string): Promise<void>;
  friendRemove(peer: string): Promise<void>;
  messageRequestAccept(peer: string): Promise<void>;
  messageRequestIgnore(peer: string): Promise<void>;
  privateBlock(peer: string): Promise<void>;
  privateUnblock(peer: string): Promise<void>;
  privacySettings(): Promise<PrivacySettingsRecord>;
  privacySettingsSet(settings: PrivacySettingsRecord): Promise<void>;
  privateOpenConversation(serverKey: string, userId: string): Promise<PrivateContactRecord>;
  privateSharedServers(peer: string): Promise<SharedServerRecord[]>;
  privateMove(peer: string, serverKey: string): Promise<void>;
  privateMoveToo(peer: string, messageId: string): Promise<void>;
  privateTyping(peer: string): Promise<void>;
  privateMarkRead(peer: string): Promise<void>;
  privateSetMuted(peer: string, muted: boolean): Promise<void>;
  privateHide(peer: string): Promise<void>;
  privateOwnDevices(): Promise<OwnDevicesRecord>;
  privatePairingWords(deviceId: string): Promise<KeyWordsRecord>;
  privateApproveDevice(deviceId: string, keys: string): Promise<void>;
  privateAcceptKeysFrom(deviceId: string, matched: boolean, keys: string): Promise<void>;
  privateWords(peer: string, newKeys: boolean): Promise<KeyWordsRecord>;
  privateVerify(peer: string, newKeys: boolean, matched: boolean, keys: string): Promise<void>;
  privateAcceptNewKeys(peer: string): Promise<void>;
  privateRejectDevice(deviceId: string): Promise<void>;
}
