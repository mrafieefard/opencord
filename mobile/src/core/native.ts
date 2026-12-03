// The real core: the generated bindings, as they are. They throw the
// generated MobileError, which describeError reads.
import * as native from '@opencord/core-native';
import { PresenceStatus } from '@opencord/core-native';

import type { CoreApi, PresenceStatusInput } from './api';

export { PresenceStatus } from '@opencord/core-native';

function toPresenceStatus(status: PresenceStatusInput): PresenceStatus {
  if (typeof status === 'string') {
    switch (status) {
      case 'Online':
        return PresenceStatus.Online;
      case 'Idle':
        return PresenceStatus.Idle;
      case 'Dnd':
        return PresenceStatus.Dnd;
      case 'Offline':
        return PresenceStatus.Offline;
    }
  }
  return status;
}

export const NativeCore: CoreApi = {
  coreInit: (dataDir, cacheDir) => native.coreInit(dataDir, cacheDir),
  coreVersion: () => native.coreVersion(),
  eventsAttach: () => native.eventsAttach(),
  nextEvents: (generation, max) => native.nextEvents(generation, max),
  settingsGet: (key) => native.settingsGet(key),
  settingsSet: (key, value) => native.settingsSet(key, value),

  identityGenerate: () => native.identityGenerate(),
  identityCheck: (secret, name) => native.identityCheck(secret, name),
  identityLoad: (secret, name) => native.identityLoad(secret, name),
  identityBackupEncode: (secret) => native.identityBackupEncode(secret),
  identityBackupDecode: (text) => native.identityBackupDecode(text),

  serversList: () => native.serversList(),
  serverAdd: (link, claim) => native.serverAdd(link, claim),
  serverTrust: (address, fingerprint) => native.serverTrust(address, fingerprint),
  serverRetryNow: (key) => native.serverRetryNow(key),
  serverRemove: (key) => native.serverRemove(key),
  profileUpdate: (key, name) => native.profileUpdate(key, name),
  presenceUpdate: (key, status) => native.presenceUpdate(key, toPresenceStatus(status)),
  avatarFile: (key, hash) => native.avatarFile(key, hash),
  avatarSet: (sourcePath) => native.avatarSet(sourcePath),
  avatarUpload: (key) => native.avatarUpload(key),
  ownAvatar: () => native.ownAvatar(),
  cacheSize: () => native.cacheSize(),
  cacheClear: () => native.cacheClear(),
  logsExport: async () => native.logsExport(),
  logsCrashed: async () => native.logsCrashed() ?? null,

  inviteCreate: (serverKey, maxUses, expiresInS) => native.inviteCreate(serverKey, maxUses, expiresInS),
  invitesFetch: (serverKey) => native.invitesFetch(serverKey),
  inviteRevoke: (serverKey, code) => native.inviteRevoke(serverKey, code),

  messagesFetch: (key, channel, before, limit) => native.messagesFetch(key, channel, before, limit),
  messageSend: (key, channel, content, nonce) => native.messageSend(key, channel, content, nonce),
  messageSendFiles: (key, channel, content, nonce, files) =>
    native.messageSendFiles(key, channel, content, nonce, files),
  sendCancel: (key, nonce) => native.sendCancel(key, nonce),
  messageEdit: (key, message, content) => native.messageEdit(key, message, content),
  messageDelete: (key, message) => native.messageDelete(key, message),
  typingStart: (key, channel) => native.typingStart(key, channel),
  attachmentFile: (key, attachment, variant) => native.attachmentFile(key, attachment, variant),

  commandExecute: (key, channel, name, source, options, nonce) =>
    native.commandExecute(key, channel, name, source, options, nonce),
  commandAutocomplete: (key, channel, name, source, option, value) =>
    native.commandAutocomplete(key, channel, name, source, option, value),

  voiceJoin: (key, channel) => native.voiceJoin(key, channel),
  voiceLeave: () => native.voiceLeave(),
  voiceSetMute: (muted) => native.voiceSetMute(muted),
  voiceSetDeaf: (deafened) => native.voiceSetDeaf(deafened),
  videoSetWants: (wants) => native.videoSetWants(wants),
  videoSupport: () => native.videoSupport(),
  cameraStart: () => native.cameraStart(),
  cameraStop: () => native.cameraStop(),
  screenShareStart: (request, width, height) => native.screenShareStart(request, width, height),
  screenShareStop: () => native.screenShareStop(),
  streamWatch: (key, watching) => native.streamWatch(key, watching),
  setStreamVolume: (key, user, volume) => native.setStreamVolume(key, user, volume),
  setStreamMute: (key, user, muted) => native.setStreamMute(key, user, muted),
  voiceSetUserVolume: (key, user, volume) => native.voiceSetUserVolume(key, user, volume),
  voiceSetUserLocalMute: (key, user, muted) => native.voiceSetUserLocalMute(key, user, muted),

  serverMute: (key, user, value) => native.serverMute(key, user, value),
  serverDeafen: (key, user, value) => native.serverDeafen(key, user, value),
  moveMember: (key, user, channel) => native.moveMember(key, user, channel),
  disconnectMember: (key, user) => native.disconnectMember(key, user),
  prioritySpeakerSet: (held) => native.prioritySpeakerSet(held),
  musicBlocks: (key) => native.musicBlocks(key),
  blockFromMusic: (key, user, blocked, reason) => native.blockFromMusic(key, user, blocked, reason),

  fetchPlugins: (key) => native.fetchPlugins(key),
  fetchPluginReviews: (key) => native.fetchPluginReviews(key),
  uploadPluginPackageFile: (key, path) => native.uploadPluginPackageFile(key, path),
  confirmPluginReview: (key, review, granted, config, accept) => native.confirmPluginReview(key, review, granted, config, accept),
  discardPluginReview: (key, review) => native.discardPluginReview(key, review),
  setPluginPermissions: (key, plugin, granted) => native.setPluginPermissions(key, plugin, granted),
  setPluginConfig: (key, plugin, config) => native.setPluginConfig(key, plugin, config),
  setPluginRunning: (key, plugin, running) => native.setPluginRunning(key, plugin, running),
  restartPlugin: (key, plugin) => native.restartPlugin(key, plugin),
  uninstallPlugin: (key, plugin, deleteData) => native.uninstallPlugin(key, plugin, deleteData),
  fetchPluginLog: (key, plugin, before, limit) => native.fetchPluginLog(key, plugin, before, limit),
  watchPluginLog: (key, plugin, watch) => native.watchPluginLog(key, plugin, watch),
  createPluginChannel: (key, plugin, type, name, topic, parent) => native.createPluginChannel(key, plugin, type, name, topic, parent),

  audioSettingsApply: (settings) => native.audioSettingsApply(settings),
  micTestSet: (on) => native.micTestSet(on),
  levelMeterSet: (on) => native.levelMeterSet(on),
  cuePlay: (cue, volume) => native.cuePlay(cue, volume),

  musicSettings: (key) => native.musicSettings(key),
  musicSubscribe: (key, channel) => native.musicSubscribe(key, channel),
  musicUnsubscribe: (key, channel) => native.musicUnsubscribe(key, channel),
  musicSearch: (key, channel, query, source) => native.musicSearch(key, channel, query, source),
  musicEnqueue: (key, channel, results, history, before, placement) =>
    native.musicEnqueue(key, channel, results, history, before, placement),
  musicPlayback: (key, channel, action, position, expected) =>
    native.musicPlayback(key, channel, action, position, expected),
  musicSetMode: (key, channel, repeat, shuffle) => native.musicSetMode(key, channel, repeat, shuffle),
  musicQueueMove: (key, channel, item, before) => native.musicQueueMove(key, channel, item, before),
  musicQueueRemove: (key, channel, items) => native.musicQueueRemove(key, channel, items),
  musicQueueClear: (key, channel) => native.musicQueueClear(key, channel),
  musicVoteSkip: (key, channel, expected) => native.musicVoteSkip(key, channel, expected),
  musicSetListening: (volume, muted, duck) => native.musicSetListening(volume, muted, duck),
  musicArtwork: (key, artwork, size) => native.musicArtwork(key, artwork, size),
  musicUploadSong: (key, channel, upload, path, playNow) =>
    native.musicUploadSong(key, channel, upload, path, playNow),
  musicCancelSong: (key, upload) => native.musicCancelSong(key, upload),

  soundboardDefaultSounds: () => native.soundboardDefaultSounds(),
  soundboardPlay: (key, channel, soundRef, external) => native.soundboardPlay(key, channel, soundRef, external),
  soundboardPreview: (key, soundRef) => native.soundboardPreview(key, soundRef),
  soundboardSetListening: (volume, muted) => native.soundboardSetListening(volume, muted),

  updateServer: (key, changes) => native.updateServer(key, changes),
  setServerIcon: (key, source) => native.setServerIcon(key, source),
  createChannel: (key, kind, name, topic, parentId) => native.createChannel(key, kind, name, topic, parentId),
  updateChannel: (key, channelId, changes) => native.updateChannel(key, channelId, changes),
  deleteChannel: (key, channelId) => native.deleteChannel(key, channelId),
  reorderChannels: (key, positions) => native.reorderChannels(key, positions),
  setChannelOverwrite: (key, channelId, overwrite) => native.setChannelOverwrite(key, channelId, overwrite),
  deleteChannelOverwrite: (key, channelId, kind, targetId) => native.deleteChannelOverwrite(key, channelId, kind, targetId),
  createRole: (key, name, color, permissions, hoist, mentionable, maxUploadBytes) =>
    native.createRole(key, name, color, permissions, hoist, mentionable, maxUploadBytes),
  updateRole: (key, roleId, changes) => native.updateRole(key, roleId, changes),
  deleteRole: (key, roleId) => native.deleteRole(key, roleId),
  reorderRoles: (key, roleIds) => native.reorderRoles(key, roleIds),
  addMemberRole: (key, userId, roleId) => native.addMemberRole(key, userId, roleId),
  removeMemberRole: (key, userId, roleId) => native.removeMemberRole(key, userId, roleId),
  kickMember: (key, userId, reason) => native.kickMember(key, userId, reason),
  banMember: (key, userId, reason) => native.banMember(key, userId, reason),
  unbanMember: (key, userId) => native.unbanMember(key, userId),
  fetchBans: (key) => native.fetchBans(key),
  updateVoiceSettings: (key, changes) => native.updateVoiceSettings(key, changes),
  updateUploadSettings: (key, blocked) => native.updateUploadSettings(key, blocked),
  updatePrivateSettings: (key, enabled, friendsOnly) => native.updatePrivateSettings(key, enabled, friendsOnly),
  commandSettings: (key) => native.commandSettings(key),
  updateCommandSettings: (key, changes) => native.updateCommandSettings(key, changes),
  updateSoundboardSound: (key, soundId, changes) => native.updateSoundboardSound(key, soundId, changes),
  deleteSoundboardSound: (key, soundId) => native.deleteSoundboardSound(key, soundId),
  soundboardOpenDraft: (path) => native.soundboardOpenDraft(path),
  soundboardPreviewDraft: (selection) => native.soundboardPreviewDraft(selection),
  soundboardUpload: (key, selection, name, emoji) => native.soundboardUpload(key, selection, name, emoji),
  soundboardCloseDraft: (draftId) => native.soundboardCloseDraft(draftId),

  voiceRecordStart: (maxSeconds) => native.voiceRecordStart(maxSeconds),
  voiceRecordStop: () => native.voiceRecordStop(),
  voiceRecordCancel: () => native.voiceRecordCancel(),
  voiceDraftDiscard: (draftId) => native.voiceDraftDiscard(draftId),
  voiceMessageSend: (key, channel, nonce, draftId) => native.voiceMessageSend(key, channel, nonce, draftId),
  voicePlay: (item, positionMs, speed) => native.voicePlay(item, positionMs, speed),
  voicePause: () => native.voicePause(),
  voiceResume: () => native.voiceResume(),
  voiceSeek: (positionMs) => native.voiceSeek(positionMs),
  voiceSetSpeed: (speed) => native.voiceSetSpeed(speed),
  voiceStop: () => native.voiceStop(),

  setPluginFeatures: (features) => native.setPluginFeatures(features),
  viewOutputsAttach: () => native.viewOutputsAttach(),
  nextViewOutputs: (generation, max) => native.nextViewOutputs(generation, max),
  viewOpen: (key, channel, context) => native.viewOpen(key, channel, context),
  viewOpenActivity: (key, session, channel, activity, context) => native.viewOpenActivity(key, session, channel, activity, context),
  viewInput: (view, json) => native.viewInput(view, json),
  viewClose: (view) => native.viewClose(view),
  pluginAssetFile: (key, plugin, path) => native.pluginAssetFile(key, plugin, path),
  pluginImageFile: (key, plugin, source) => native.pluginImageFile(key, plugin, source),
  viewUpload: (view, node, path) => native.viewUpload(view, node, path),
  activityStart: (key, channel, plugin, activity) => native.activityStart(key, channel, plugin, activity),
  activityEnd: (key, session) => native.activityEnd(key, session),

  privateKeyGenerate: () => native.privateKeyGenerate(),
  privateOpen: (key) => native.privateOpen(key),
  privateContacts: () => native.privateContacts(),
  privateMessages: (peer, before, limit) => native.privateMessages(peer, before, limit ?? 50),
  privateSend: (peer, content) => native.privateSend(peer, content),
  privateEdit: (peer, messageId, content) => native.privateEdit(peer, messageId, content),
  privateDelete: (peer, messageId) => native.privateDelete(peer, messageId),
  privateRetry: (messageId) => native.privateRetry(messageId),
  friendRequestSend: (serverKey, userId) => native.friendRequestSend(serverKey, userId),
  friendRequestAnswer: (peer, accept) => native.friendRequestAnswer(peer, accept),
  friendRequestCancel: (peer) => native.friendRequestCancel(peer),
  friendRemove: (peer) => native.friendRemove(peer),
  messageRequestAccept: (peer) => native.messageRequestAccept(peer),
  messageRequestIgnore: (peer) => native.messageRequestIgnore(peer),
  privateBlock: (peer) => native.privateBlock(peer),
  privateUnblock: (peer) => native.privateUnblock(peer),
  privacySettings: () => native.privacySettings(),
  privacySettingsSet: (settings) => native.privacySettingsSet(settings),
  privateOpenConversation: (serverKey, userId) => native.privateOpenConversation(serverKey, userId),
  privateSharedServers: (peer) => native.privateSharedServers(peer),
  privateMove: (peer, serverKey) => native.privateMove(peer, serverKey),
  privateMoveToo: (peer, messageId) => native.privateMoveToo(peer, messageId),
  privateTyping: (peer) => native.privateTyping(peer),
  privateMarkRead: (peer) => native.privateMarkRead(peer),
  privateSetMuted: (peer, muted) => native.privateSetMuted(peer, muted),
  privateHide: (peer) => native.privateHide(peer),
  privateOwnDevices: () => native.privateOwnDevices(),
  privatePairingWords: (deviceId) => native.privatePairingWords(deviceId),
  privateApproveDevice: (deviceId, keys) => native.privateApproveDevice(deviceId, keys),
  privateAcceptKeysFrom: (deviceId, matched, keys) => native.privateAcceptKeysFrom(deviceId, matched, keys),
  privateWords: (peer, newKeys) => native.privateWords(peer, newKeys),
  privateVerify: (peer, newKeys, matched, keys) => native.privateVerify(peer, newKeys, matched, keys),
  privateAcceptNewKeys: (peer) => native.privateAcceptNewKeys(peer),
  privateRejectDevice: (deviceId) => native.privateRejectDevice(deviceId),
};
