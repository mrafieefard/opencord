// The core's events applied to the state, purely (design §6). Ready and the
// held events around it are store.ts's; everything else is here.
import {
  CommandRunStateRecord,
  ConnectionRecord,
  MobileEvent,
  PlaybackItemRecord,
  MobileEvent_Tags,
  UploadPhaseRecord_Tags,
  type ChannelAccess,
  type ServerAccess,
  type MessageRecord,
  type ServerEntry,
  type ServerSnapshot,
  type VoiceStateRecord,
} from '@opencord/core-native';

import { applyPrivateEvent } from './private';
import { appendLog, logKey, removePlugin, removeReview, upsertAnnounced, upsertReview } from './pluginsAdmin';
import { addSample } from './voiceStats';
import {
  channelKey,
  compareIds,
  type AppState,
  type ChannelActivity,
  type ChannelMessages,
  type EphemeralNote,
  type ServerState,
} from './types';

export const TYPING_MS = 10_000;
/** The live waveform keeps the last 20 s of levels (one every 33 ms). */
const RECORD_LEVELS = 600;

/** A voice player's item as one string: a voice message, or a draft here. */
export function playbackKey(item: PlaybackItemRecord): string {
  return PlaybackItemRecord.Attachment.instanceOf(item)
    ? `attachment/${item.inner.serverKey}/${item.inner.attachmentId}`
    : `draft/${item.inner.draftId}`;
}
export const EMPTY_MESSAGES: ChannelMessages = Object.freeze({
  items: [],
  hasOlder: true,
  loadingOlder: false,
  loaded: false,
  pending: [],
}) as ChannelMessages;

export function newServer(entry: ServerEntry): ServerState {
  return {
    key: entry.key,
    entry,
    // Until the core says otherwise.
    connection: new ConnectionRecord.Connecting(),
    snapshot: null,
    seeding: false,
    readyCount: 0,
    held: [],
    activity: {},
    typing: {},
    voice: {},
    nowPlaying: {},
    musicSettings: null,
    pluginUsers: {},
    ephemeral: {},
  };
}

/** Notes kept per channel. */
const NOTES_KEPT = 20;

/** Adds a note; one with the same nonce is replaced (thinking, then the reply). */
export function withNote(current: ServerState, note: EphemeralNote): ServerState {
  const kept = (current.ephemeral?.[note.channelId] ?? []).filter((each) => each.nonce !== note.nonce || note.nonce === '');
  return { ...current, ephemeral: { ...current.ephemeral, [note.channelId]: [...kept, note].slice(-NOTES_KEPT) } };
}

/** A reply can't arrive over a connection that went away. */
function withoutThinking(current: ServerState): ServerState {
  if (!current.ephemeral) return current;
  const ephemeral = Object.fromEntries(
    Object.entries(current.ephemeral).map(([channel, notes]) => [
      channel,
      notes.filter((note) => note.state !== CommandRunStateRecord.Thinking),
    ]),
  );
  return { ...current, ephemeral };
}

function server(state: AppState, serverKey: string): ServerState | undefined {
  return state.servers[serverKey];
}

function withServer(state: AppState, serverKey: string, change: (server: ServerState) => ServerState): AppState {
  const current = server(state, serverKey);
  if (!current) return state;
  return { ...state, servers: { ...state.servers, [serverKey]: change(current) } };
}

/** Merges messages into a list ascending by id, each once. */
export function mergeMessages(items: MessageRecord[], incoming: MessageRecord[]): MessageRecord[] {
  const byId = new Map(items.map((message) => [message.id, message]));
  for (const message of incoming) byId.set(message.id, message);
  return [...byId.values()].sort((a, b) => compareIds(a.id, b.id));
}

function mentions(message: MessageRecord, selfId: string | undefined): boolean {
  return selfId !== undefined && message.content.includes(`<@${selfId}>`);
}

/** Whether the person is looking at the bottom of this channel right now. */
function reading(state: AppState, serverKey: string, channelId: string): boolean {
  const open = state.openChannel;
  return (
    state.appActive && open !== null && open.serverKey === serverKey && open.channelId === channelId && open.atBottom
  );
}

function messageCreated(state: AppState, serverKey: string, message: MessageRecord): AppState {
  const key = channelKey(serverKey, message.channelId);
  const loaded = state.messages[key];
  let next = state;
  if (loaded) {
    const pending = loaded.pending.filter((send) => send.nonce !== message.nonce || message.nonce === undefined);
    next = {
      ...next,
      messages: { ...next.messages, [key]: { ...loaded, items: mergeMessages(loaded.items, [message]), pending } },
    };
  }
  return withServer(next, serverKey, (current) => {
    const selfId = current.snapshot?.selfUser.id;
    const activity: ChannelActivity = current.activity[message.channelId] ?? { lastReadId: '0', unread: 0, mentions: 0 };
    // Known already (a seeding fetch had it): counted once.
    if (activity.last && compareIds(message.id, activity.last.id) <= 0) return current;
    const counts = message.authorId !== selfId && !reading(state, serverKey, message.channelId);
    const typing = { ...current.typing };
    if (typing[message.channelId]?.[message.authorId] !== undefined) {
      const { [message.authorId]: _gone, ...rest } = typing[message.channelId] ?? {};
      typing[message.channelId] = rest;
    }
    return {
      ...current,
      typing,
      activity: {
        ...current.activity,
        [message.channelId]: {
          last: message,
          lastReadId: counts ? activity.lastReadId : message.id,
          unread: counts ? activity.unread + 1 : 0,
          mentions: counts && mentions(message, selfId) ? activity.mentions + 1 : counts ? activity.mentions : 0,
        },
      },
    };
  });
}

function messageUpdated(state: AppState, serverKey: string, message: MessageRecord): AppState {
  const key = channelKey(serverKey, message.channelId);
  const loaded = state.messages[key];
  let next = state;
  if (loaded && loaded.items.some((item) => item.id === message.id)) {
    next = {
      ...next,
      messages: {
        ...next.messages,
        [key]: { ...loaded, items: loaded.items.map((item) => (item.id === message.id ? message : item)) },
      },
    };
  }
  return withServer(next, serverKey, (current) => {
    const activity = current.activity[message.channelId];
    if (activity?.last?.id !== message.id) return current;
    return { ...current, activity: { ...current.activity, [message.channelId]: { ...activity, last: message } } };
  });
}

function messageDeleted(state: AppState, serverKey: string, channelId: string, messageId: string): AppState {
  const key = channelKey(serverKey, channelId);
  const loaded = state.messages[key];
  let next = state;
  let items: MessageRecord[] = [];
  if (loaded) {
    items = loaded.items.filter((item) => item.id !== messageId);
    next = { ...next, messages: { ...next.messages, [key]: { ...loaded, items } } };
  }
  return withServer(next, serverKey, (current) => {
    const activity = current.activity[channelId];
    if (activity?.last?.id !== messageId) return current;
    return { ...current, activity: { ...current.activity, [channelId]: { ...activity, last: items.at(-1) } } };
  });
}

function channelDeleted(state: AppState, serverKey: string, channelId: string): AppState {
  const { [channelKey(serverKey, channelId)]: _gone, ...messages } = state.messages;
  return withServer({ ...state, messages }, serverKey, (current) => {
    const { [channelId]: _activity, ...activity } = current.activity;
    const snapshot = current.snapshot && {
      ...current.snapshot,
      channels: current.snapshot.channels.filter((channel) => channel.id !== channelId),
      access: current.snapshot.access.filter((access) => access.channelId !== channelId),
    };
    return { ...current, snapshot, activity };
  });
}

function voiceStateChanged(state: AppState, serverKey: string, voiceState: VoiceStateRecord): AppState {
  let next = withServer(state, serverKey, (current) => {
    const { [voiceState.userId]: _old, ...others } = current.voice;
    return { ...current, voice: voiceState.channelId === undefined ? others : { ...others, [voiceState.userId]: voiceState } };
  });
  // Another of the user's devices took the call: the core sends only the user's
  // state with thisDevice false (and drops its own media), so this call is over
  // here (as the desktop's `_ownVoice = null`), and the call is offered back, for
  // the channel this device was in (`ownVoiceChanged`).
  const selfId = next.servers[serverKey]?.snapshot?.selfUser.id;
  if (!voiceState.thisDevice && voiceState.userId === selfId && next.myVoice?.serverKey === serverKey) {
    const was = next.myVoice.channelId;
    next = {
      ...next,
      myVoice: null,
      voiceStats: null,
      reconnect: voiceState.channelId !== undefined ? { serverKey, channelId: was, reason: 'elsewhere' } : next.reconnect,
    };
  }
  if (voiceState.thisDevice) {
    // The numbers belong to the call: leaving it, or another channel, drops them.
    const sameCall = voiceState.channelId !== undefined && next.voiceStats?.serverKey === serverKey && next.voiceStats.channelId === voiceState.channelId;
    if (!sameCall) next = { ...next, voiceStats: null };
    next =
      voiceState.channelId === undefined
        ? { ...next, myVoice: null }
        : {
            ...next,
            myVoice: {
              serverKey,
              channelId: voiceState.channelId,
              link: next.myVoice?.channelId === voiceState.channelId ? next.myVoice.link : null,
              muted: voiceState.selfMute,
              deafened: voiceState.selfDeaf,
              cameraOn: next.myVoice?.channelId === voiceState.channelId && next.myVoice.serverKey === serverKey ? next.myVoice.cameraOn : false,
              screenOn: next.myVoice?.channelId === voiceState.channelId && next.myVoice.serverKey === serverKey ? next.myVoice.screenOn : false,
            },
          };
  }
  return next;
}

function accessChanged(
  state: AppState,
  serverKey: string,
  access: ChannelAccess[],
  serverAccess: ServerAccess,
): AppState {
  return withServer(state, serverKey, (current) =>
    current.snapshot ? { ...current, snapshot: { ...current.snapshot, access, serverAccess } } : current,
  );
}

/** [patch] applied to the server's snapshot, when it has one. */
function withSnapshot(state: AppState, serverKey: string, patch: (snapshot: ServerSnapshot) => ServerSnapshot): AppState {
  return withServer(state, serverKey, (current) => (current.snapshot ? { ...current, snapshot: patch(current.snapshot) } : current));
}

/** Applies events that aren't Ready, in order. */
export function applyEvents(state: AppState, events: MobileEvent[], nowMs: number): AppState {
  let next = state;
  for (const event of events) next = applyEvent(next, event, nowMs);
  return next;
}

function applyEvent(state: AppState, event: MobileEvent, nowMs: number): AppState {
  switch (event.tag) {
    case MobileEvent_Tags.Connection:
      return withServer(state, event.inner.serverKey, (current) => ({
        ...(ConnectionRecord.Connected.instanceOf(event.inner.state) ? withoutThinking(current) : current),
        connection: event.inner.state,
      }));
    case MobileEvent_Tags.CommandsUpdated:
      return withServer(state, event.inner.serverKey, (current) =>
        current.snapshot ? { ...current, snapshot: { ...current.snapshot, commands: event.inner.commands } } : current,
      );
    case MobileEvent_Tags.EphemeralReceived:
      return withServer(state, event.inner.serverKey, (current) => withNote(current, event.inner.note));
    case MobileEvent_Tags.Ready:
      return withServer(state, event.inner.snapshot.serverKey, (current) => ({
        ...current,
        snapshot: event.inner.snapshot,
        pluginUsers: Object.fromEntries((event.inner.snapshot.pluginUsers ?? []).map((u) => [u.userId, u])),
      }));
    case MobileEvent_Tags.MessageCreated:
      return messageCreated(state, event.inner.serverKey, event.inner.message);
    case MobileEvent_Tags.MessageUpdated:
      return messageUpdated(state, event.inner.serverKey, event.inner.message);
    case MobileEvent_Tags.MessageDeleted:
      return messageDeleted(state, event.inner.serverKey, event.inner.channelId, event.inner.messageId);
    case MobileEvent_Tags.ChannelUpserted:
      return withServer(state, event.inner.serverKey, (current) => {
        if (!current.snapshot) return current;
        const channels = current.snapshot.channels.filter((channel) => channel.id !== event.inner.channel.id);
        return { ...current, snapshot: { ...current.snapshot, channels: [...channels, event.inner.channel] } };
      });
    case MobileEvent_Tags.ChannelDeleted:
      return channelDeleted(state, event.inner.serverKey, event.inner.channelId);
    case MobileEvent_Tags.AccessChanged:
      return accessChanged(state, event.inner.serverKey, [...event.inner.access], event.inner.serverAccess);
    case MobileEvent_Tags.MemberUpserted:
      return withServer(state, event.inner.serverKey, (current) => {
        if (!current.snapshot) return current;
        const members = current.snapshot.members.filter((member) => member.user.id !== event.inner.member.user.id);
        return { ...current, snapshot: { ...current.snapshot, members: [...members, event.inner.member] } };
      });
    case MobileEvent_Tags.MemberLeft:
      return withServer(state, event.inner.serverKey, (current) => {
        if (!current.snapshot) return current;
        const members = current.snapshot.members.filter((member) => member.user.id !== event.inner.userId);
        return { ...current, snapshot: { ...current.snapshot, members } };
      });
    case MobileEvent_Tags.Typing:
      return withServer(state, event.inner.serverKey, (current) => ({
        ...current,
        typing: {
          ...current.typing,
          [event.inner.channelId]: { ...current.typing[event.inner.channelId], [event.inner.userId]: nowMs + TYPING_MS },
        },
      }));
    case MobileEvent_Tags.ServerInfoChanged:
      return withServer(state, event.inner.serverKey, (current) => ({
        ...current,
        entry: { ...current.entry, name: event.inner.name },
        snapshot: current.snapshot && {
          ...current.snapshot,
          name: event.inner.name,
          description: event.inner.description,
          iconHash: event.inner.iconHash,
          openJoin: event.inner.openJoin,
          everyoneRoleId: event.inner.everyoneRoleId,
        },
      }));
    case MobileEvent_Tags.VoiceSettingsChanged:
      return withServer(state, event.inner.serverKey, (current) =>
        current.snapshot ? { ...current, snapshot: { ...current.snapshot, voiceSettings: event.inner.settings } } : current,
      );
    case MobileEvent_Tags.UploadSettingsChanged:
      return withServer(state, event.inner.serverKey, (current) =>
        current.snapshot ? { ...current, snapshot: { ...current.snapshot, uploadSettings: event.inner.settings } } : current,
      );
    case MobileEvent_Tags.PrivateSettingsChanged:
      return withServer(state, event.inner.serverKey, (current) =>
        current.snapshot ? { ...current, snapshot: { ...current.snapshot, privateSettings: event.inner.settings } } : current,
      );
    case MobileEvent_Tags.VoiceStateChanged:
      return voiceStateChanged(state, event.inner.serverKey, event.inner.state);
    case MobileEvent_Tags.VoiceLink: {
      const mine = state.myVoice;
      if (!mine || mine.serverKey !== event.inner.serverKey || mine.channelId !== event.inner.channelId) return state;
      return { ...state, myVoice: { ...mine, link: event.inner.state } };
    }
    case MobileEvent_Tags.ConnectionStats:
      return { ...state, voiceStats: addSample(state.voiceStats, state.myVoice, event.inner.serverKey, event.inner.channelId, event.inner.stats, nowMs) };
    case MobileEvent_Tags.Speaking: {
      const key = channelKey(event.inner.serverKey, event.inner.channelId);
      const speaking = new Set(state.speaking[key] ?? []);
      for (const change of event.inner.changes) {
        if (change.speaking) speaking.add(change.userId);
        else speaking.delete(change.userId);
      }
      return { ...state, speaking: { ...state.speaking, [key]: [...speaking] } };
    }
    case MobileEvent_Tags.MusicSession: {
      const key = channelKey(event.inner.serverKey, event.inner.session.channelId);
      const held = state.music[key];
      if (held && held.version > event.inner.session.version) return state;
      return { ...state, music: { ...state.music, [key]: event.inner.session } };
    }
    case MobileEvent_Tags.MusicNowPlaying:
      return withServer(state, event.inner.serverKey, (current) => ({
        ...current,
        nowPlaying: { ...current.nowPlaying, [event.inner.nowPlaying.channelId]: event.inner.nowPlaying },
      }));
    case MobileEvent_Tags.MusicSettingsChanged:
      return withServer(state, event.inner.serverKey, (current) => ({ ...current, musicSettings: event.inner.settings }));
    case MobileEvent_Tags.SoundboardSettingsChanged:
      return withServer(state, event.inner.serverKey, (current) =>
        current.snapshot ? { ...current, snapshot: { ...current.snapshot, soundboard: event.inner.settings } } : current,
      );
    case MobileEvent_Tags.SoundboardSoundUpserted:
      return withServer(state, event.inner.serverKey, (current) => {
        if (!current.snapshot) return current;
        const sounds = current.snapshot.soundboardSounds.filter((sound) => sound.id !== event.inner.sound.id);
        return { ...current, snapshot: { ...current.snapshot, soundboardSounds: [...sounds, event.inner.sound] } };
      });
    case MobileEvent_Tags.SoundboardSoundDeleted:
      return withServer(state, event.inner.serverKey, (current) => {
        if (!current.snapshot) return current;
        const sounds = current.snapshot.soundboardSounds.filter((sound) => sound.id !== event.inner.soundId);
        return { ...current, snapshot: { ...current.snapshot, soundboardSounds: sounds } };
      });
    case MobileEvent_Tags.VoiceMessageLimitChanged:
      return withServer(state, event.inner.serverKey, (current) =>
        current.snapshot
          ? { ...current, snapshot: { ...current.snapshot, voiceMessageMaxSeconds: event.inner.maxSeconds } }
          : current,
      );
    case MobileEvent_Tags.VoiceRecordLevel: {
      const recording = state.voiceRecording;
      if (!recording) return state;
      const levels = [...recording.levels, event.inner.level];
      return { ...state, voiceRecording: { ...recording, levels: levels.length > RECORD_LEVELS ? levels.slice(-RECORD_LEVELS) : levels } };
    }
    case MobileEvent_Tags.VoiceRecordStopped:
      return state.voiceRecording
        ? { ...state, voiceRecording: { ...state.voiceRecording, stopped: event.inner.maxLength ? 'maxLength' : 'deviceLost' } }
        : state;
    case MobileEvent_Tags.Playback: {
      const { item, positionMs, durationMs, playing, buffering } = event.inner;
      return { ...state, voicePlayback: { key: playbackKey(item), positionMs, durationMs, playing, buffering } };
    }
    case MobileEvent_Tags.VideoTrackAdded: {
      const { serverKey, channelId, userId, trackId, kind, viewId, width, height } = event.inner;
      return { ...state, videoTracks: { ...state.videoTracks, [trackId]: { serverKey, channelId, userId, trackId, kind, viewId, width, height } } };
    }
    case MobileEvent_Tags.VideoTrackRemoved: {
      if (!(event.inner.trackId in state.videoTracks)) return state;
      const { [event.inner.trackId]: _gone, ...rest } = state.videoTracks;
      return { ...state, videoTracks: rest };
    }
    // Screen shares live in the server's snapshot with the people in its calls.
    case MobileEvent_Tags.StreamUpserted:
      return withServer(state, event.inner.serverKey, (current) => {
        if (!current.snapshot) return current;
        const others = current.snapshot.streams.filter((stream) => stream.streamKey !== event.inner.stream.streamKey);
        return { ...current, snapshot: { ...current.snapshot, streams: [...others, event.inner.stream] } };
      });
    case MobileEvent_Tags.StreamDeleted:
      return withServer(state, event.inner.serverKey, (current) => {
        if (!current.snapshot) return current;
        const streams = current.snapshot.streams.filter((stream) => stream.streamKey !== event.inner.streamKey);
        return streams.length === current.snapshot.streams.length ? current : { ...current, snapshot: { ...current.snapshot, streams } };
      });
    // The camera ended by itself (another app took it, it failed, it was refused): off, and the store says so.
    // So does a screen share (the system ended it, or the broadcast stopped).
    case MobileEvent_Tags.ScreenShareStopped:
      return state.myVoice?.screenOn ? { ...state, myVoice: { ...state.myVoice, screenOn: false } } : state;
    case MobileEvent_Tags.CameraStopped:
      return state.myVoice?.cameraOn ? { ...state, myVoice: { ...state.myVoice, cameraOn: false } } : state;
    case MobileEvent_Tags.VideoSizeChanged: {
      const held = state.videoTracks[event.inner.trackId];
      if (!held) return state;
      return { ...state, videoTracks: { ...state.videoTracks, [event.inner.trackId]: { ...held, width: event.inner.width, height: event.inner.height } } };
    }
    case MobileEvent_Tags.PlaybackEnded: {
      const key = playbackKey(event.inner.item);
      const held = state.voicePlayback;
      if (held && held.key !== key) return state;
      // Back to the start, as a voice bubble rests.
      return { ...state, voicePlayback: { key, positionMs: 0, durationMs: held?.durationMs ?? 0, playing: false, buffering: false } };
    }
    case MobileEvent_Tags.PlaybackFailed:
      return state.voicePlayback?.key === playbackKey(event.inner.item) ? { ...state, voicePlayback: null } : state;
    case MobileEvent_Tags.SoundPlayed: {
      // Timed here: the server's clock may not be this device's.
      const { effect } = event.inner;
      const key = channelKey(event.inner.serverKey, effect.channelId);
      return {
        ...state,
        soundRings: { ...state.soundRings, [key]: { ...state.soundRings[key], [effect.userId]: nowMs + effect.durationMs } },
      };
    }
    case MobileEvent_Tags.MusicUpload: {
      const held = state.uploads[event.inner.uploadId];
      return {
        ...state,
        uploads: {
          ...state.uploads,
          [event.inner.uploadId]: {
            uploadId: event.inner.uploadId,
            serverKey: event.inner.serverKey,
            channelId: event.inner.channelId,
            filename: event.inner.filename,
            sentBytes: event.inner.sentBytes,
            totalBytes: event.inner.totalBytes,
            phase: event.inner.phase,
            path: held?.path ?? '',
          },
        },
      };
    }
    case MobileEvent_Tags.SendProgress: {
      const { nonce, sentBytes, totalBytes } = event.inner;
      let changed = false;
      const nextMessages = { ...state.messages };
      for (const [k, channelMsgs] of Object.entries(nextMessages)) {
        if (channelMsgs.pending.some((p) => p.nonce === nonce)) {
          changed = true;
          nextMessages[k] = {
            ...channelMsgs,
            pending: channelMsgs.pending.map((p) =>
              p.nonce === nonce ? { ...p, progress: { sentBytes, totalBytes } } : p,
            ),
          };
          break;
        }
      }
      return changed ? { ...state, messages: nextMessages } : state;
    }
    case MobileEvent_Tags.AudioProblem:
    case MobileEvent_Tags.SpeakingWhileMuted:
    case MobileEvent_Tags.MusicNotice:
    case MobileEvent_Tags.Notice:
    case MobileEvent_Tags.InputLevel:
    case MobileEvent_Tags.NoiseSuppressionFellBack:
      // Shown, not kept: store.ts hands them on (toasts; Voice & audio's
      // level, fallback and microphone problem to actions/audio.ts).
      return state;
    case MobileEvent_Tags.VoiceRejoinFailed:
      return { ...state, reconnect: { serverKey: event.inner.serverKey, channelId: event.inner.channelId, reason: 'refused', message: event.inner.message } };
    case MobileEvent_Tags.Private:
      return applyPrivateEvent(state, event.inner.event, nowMs);
    case MobileEvent_Tags.PluginUpserted:
      return { ...state, pluginsAdmin: { ...state.pluginsAdmin, [event.inner.serverKey]: upsertAnnounced(state.pluginsAdmin[event.inner.serverKey], event.inner.plugin) } };
    case MobileEvent_Tags.PluginRemoved:
      return { ...state, pluginsAdmin: { ...state.pluginsAdmin, [event.inner.serverKey]: removePlugin(state.pluginsAdmin[event.inner.serverKey], event.inner.pluginId) } };
    case MobileEvent_Tags.PluginReviewUpserted:
      return { ...state, pluginsAdmin: { ...state.pluginsAdmin, [event.inner.serverKey]: upsertReview(state.pluginsAdmin[event.inner.serverKey], event.inner.review) } };
    case MobileEvent_Tags.PluginReviewRemoved:
      return { ...state, pluginsAdmin: { ...state.pluginsAdmin, [event.inner.serverKey]: removeReview(state.pluginsAdmin[event.inner.serverKey], event.inner.reviewId) } };
    case MobileEvent_Tags.PluginLogAppended: {
      const key = logKey(event.inner.serverKey, event.inner.pluginId);
      return { ...state, pluginLogs: { ...state.pluginLogs, [key]: appendLog(state.pluginLogs[key], event.inner.lines) } };
    }
    case MobileEvent_Tags.PluginChannelTypesUpdated:
      return withSnapshot(state, event.inner.serverKey, (snapshot) => ({ ...snapshot, pluginChannelTypes: event.inner.types }));
    case MobileEvent_Tags.PluginActivitiesUpdated:
      return withSnapshot(state, event.inner.serverKey, (snapshot) => ({ ...snapshot, pluginActivities: event.inner.activities }));
    case MobileEvent_Tags.ActivitySessionCreated:
    case MobileEvent_Tags.ActivitySessionUpdated: {
      const session = event.inner.session;
      return withSnapshot(state, event.inner.serverKey, (snapshot) => ({
        ...snapshot,
        activitySessions: [...snapshot.activitySessions.filter((s) => s.id !== session.id), session],
      }));
    }
    case MobileEvent_Tags.ActivitySessionDeleted: {
      const { sessionId } = event.inner;
      return withSnapshot(state, event.inner.serverKey, (snapshot) => ({
        ...snapshot,
        activitySessions: snapshot.activitySessions.filter((s) => s.id !== sessionId),
      }));
    }
    case MobileEvent_Tags.PluginUsersUpdated:
      return withServer(state, event.inner.serverKey, (current) => ({
        ...current,
        snapshot: current.snapshot ? { ...current.snapshot, pluginUsers: event.inner.pluginUsers } : null,
        pluginUsers: Object.fromEntries(event.inner.pluginUsers.map((u) => [u.userId, u])),
      }));
    case MobileEvent_Tags.RoleUpserted:
      return withServer(state, event.inner.serverKey, (current) => {
        if (!current.snapshot) return current;
        const role = event.inner.role;
        const roles = current.snapshot.roles ?? [];
        const exists = roles.some((r) => r.id === role.id);
        const updated = exists ? roles.map((r) => (r.id === role.id ? role : r)) : [...roles, role];
        return { ...current, snapshot: { ...current.snapshot, roles: updated } };
      });
    case MobileEvent_Tags.RoleDeleted:
      return withServer(state, event.inner.serverKey, (current) => {
        if (!current.snapshot) return current;
        const { roleId } = event.inner;
        const roles = (current.snapshot.roles ?? []).filter((r) => r.id !== roleId);
        const members = (current.snapshot.members ?? []).map((m) =>
          m.roleIds.includes(roleId) ? { ...m, roleIds: m.roleIds.filter((id) => id !== roleId) } : m,
        );
        return { ...current, snapshot: { ...current.snapshot, roles, members } };
      });
    case MobileEvent_Tags.PresenceChanged:
      return withServer(state, event.inner.serverKey, (current) => {
        if (!current.snapshot) return current;
        const presence = event.inner.presence;
        const presences = current.snapshot.presences ?? [];
        const exists = presences.some((p) => p.userId === presence.userId);
        const updated = exists
          ? presences.map((p) => (p.userId === presence.userId ? presence : p))
          : [...presences, presence];
        return { ...current, snapshot: { ...current.snapshot, presences: updated } };
      });
  }
}

/** Whether an upload has ended, one way or another. */
export function uploadEnded(tag: UploadPhaseRecord_Tags): boolean {
  return tag === UploadPhaseRecord_Tags.Done || tag === UploadPhaseRecord_Tags.Failed || tag === UploadPhaseRecord_Tags.Cancelled;
}
