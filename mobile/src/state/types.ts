// The app's state (design §6). Records come from the core as they are.
import type {
  ChannelAccess,
  ChannelRecord,
  ConnectionRecord,
  EphemeralNoteRecord,
  MessageRecord,
  MobileEvent,
  MusicNowPlayingRecord,
  MusicSessionRecord,
  MusicSettingsRecord,
  PhoneAudioSettings,
  PluginLogLineRecord,
  PluginUserRecord,
  ServerEntry,
  ServerSnapshot,
  UploadPhaseRecord,
  VideoTrackKindRecord,
  VoiceLinkState,
  VoiceStateRecord,
} from '@opencord/core-native';

import type { SelfInfo } from '@/core/boot';
import type { PrivateState } from './private';
import type { ServerPlugins } from './pluginsAdmin';
import type { StatsHistory } from './voiceStats';

export interface ChannelActivity {
  /** The newest message known. */
  last?: MessageRecord;
  /** Read up to here; "0" for a channel started empty. */
  lastReadId: string;
  unread: number;
  mentions: number;
}

export interface ServerState {
  key: string;
  entry: ServerEntry;
  connection: ConnectionRecord;
  /** From the latest Ready, patched by events since. */
  snapshot: ServerSnapshot | null;
  /** Recent activity is being fetched after a Ready; events wait in `held`. */
  seeding: boolean;
  /** Counts Readys, so an older seeding's result is thrown away. */
  readyCount: number;
  held: MobileEvent[];
  activity: Record<string, ChannelActivity>;
  /** channel → user → when it ends (ms). */
  typing: Record<string, Record<string, number>>;
  /** Everyone in a voice channel. */
  voice: Record<string, VoiceStateRecord>;
  nowPlaying: Record<string, MusicNowPlayingRecord>;
  musicSettings: MusicSettingsRecord | null;
  /** Plugin users by user id. */
  pluginUsers?: Record<string, PluginUserRecord>;
  /** Replies only this device sees, by channel; never stored. */
  ephemeral?: Record<string, EphemeralNote[]>;
  /** The presented fingerprint of a changed server identity already presented once. */
  shownFingerprint?: string;
}

export interface EphemeralNote extends EphemeralNoteRecord {
  /** What the server refused, or a failed request. */
  error?: boolean;
}

export interface PickedFile {
  path: string;
  filename: string;
  size: number;
  mimeType: string;
}

export interface PendingSend {
  nonce: string;
  serverKey: string;
  channelId: string;
  content: string;
  files: PickedFile[];
  state: 'sending' | 'failed';
  error?: string;
  createdAtMs: number;
  progress?: { sentBytes: number; totalBytes: number };
}

export interface EditingMessage {
  serverKey: string;
  channelId: string;
  messageId: string;
  text: string;
}

export interface ChannelMessages {
  /** Ascending by id, each once. */
  items: MessageRecord[];
  hasOlder: boolean;
  loadingOlder: boolean;
  loaded: boolean;
  pending: PendingSend[];
}

/** Why this device is out of a call it didn't leave (the desktop's `VoiceDropReason`). */
/** A camera or a shared screen in the call, drawn by the native tile view `viewId`. */
export type VideoTrackState = {
  serverKey: string;
  channelId: string;
  userId: string;
  trackId: string;
  kind: VideoTrackKindRecord;
  viewId: string | undefined;
  width: number;
  height: number;
};

export type VoiceDropReason = 'closed' | 'elsewhere' | 'refused';

/** A call to offer going back into, until dismissed or in a call again. */
export interface VoiceDrop {
  serverKey: string;
  channelId: string;
  reason: VoiceDropReason;
  /** The server's reason, for `refused`. */
  message?: string;
}

export interface MyVoice {
  serverKey: string;
  channelId: string;
  link: VoiceLinkState | null;
  muted: boolean;
  deafened: boolean;
  /** This device's camera is on in the call (the core announces no track for your own). */
  cameraOn?: boolean;
  /** This device is sharing its screen in the call. */
  screenOn?: boolean;
}

export interface MusicUploadState {
  uploadId: string;
  serverKey: string;
  channelId: string;
  filename: string;
  sentBytes: number;
  totalBytes: number;
  phase: UploadPhaseRecord;
  /** The picker's copy, deleted once the upload ends. */
  path: string;
}

/** What a voice player is doing: a voice message or a draft, by playbackKey. */
export interface VoicePlayback {
  key: string;
  positionMs: number;
  durationMs: number;
  playing: boolean;
  buffering: boolean;
}

/** A voice message being recorded on this device. */
export interface VoiceRecording {
  /** The microphone's levels so far, 0–1, about every 33 ms. */
  levels: number[];
  startedAtMs: number;
  /** It stopped by itself: at the server's maximum, or the microphone went away. */
  stopped: 'maxLength' | 'deviceLost' | null;
}

export type Theme = 'system' | 'light' | 'dark';

export interface MusicListening {
  volume: number;
  muted: boolean;
  duck: boolean;
}

export type UserStatus = 'online' | 'idle' | 'dnd';

export type CueGroup =
  | 'joinLeave'
  | 'othersJoinLeave'
  | 'mute'
  | 'deafen'
  | 'stream';

export interface SoundboardPrefs {
  volume: number;
  muted: boolean;
}

export interface Prefs {
  theme: Theme;
  music: MusicListening;
  /** Soundboard favourites, by picker.ts's favoriteKey. */
  soundFavorites: string[];
  /** Noise suppression and the two volumes (Voice & audio), given to the core at boot and on change. */
  audio: PhoneAudioSettings;
  /** The person's presence status, stored with the other prefs. */
  status: UserStatus;
  /** How loud soundboards are on this device, and whether muted. */
  soundboard: SoundboardPrefs;
  /** Which voice sound groups are turned off. */
  cuesOff: CueGroup[];
  /** Recent emoji characters (at most 24), kept in settings. */
  recentEmoji: string[];
}

export interface Toast {
  id: number;
  text: string;
  tone: 'neutral' | 'error';
}

export type BootState =
  | { state: 'starting' }
  | { state: 'onboarding' }
  | { state: 'ready' }
  | { state: 'failed'; message: string };

export interface OpenChannel {
  serverKey: string;
  channelId: string;
  atBottom: boolean;
}

export interface AppState {
  boot: BootState;
  self: SelfInfo | null;
  servers: Record<string, ServerState>;
  /** As the core lists them. */
  order: string[];
  /** Keyed `serverKey/channelId`. */
  messages: Record<string, ChannelMessages>;
  openChannel: OpenChannel | null;
  appActive: boolean;
  myVoice: MyVoice | null;
  /** The numbers of the call this device is in (voiceStats.ts); none outside one. */
  voiceStats: StatsHistory | null;
  /** The call the reconnect bar offers (actions/rejoin.ts). */
  reconnect: VoiceDrop | null;
  /** Keyed by server: the plugins list and pending reviews (pluginsAdmin.ts). */
  pluginsAdmin: Record<string, ServerPlugins>;
  /** Keyed `serverKey/pluginId`: the plugin's log, at most 1,000 lines, oldest first. */
  pluginLogs: Record<string, PluginLogLineRecord[]>;
  /** Keyed `serverKey/channelId`: who speaks now. */
  speaking: Record<string, string[]>;
  /** Keyed `serverKey/channelId`. */
  music: Record<string, MusicSessionRecord>;
  uploads: Record<string, MusicUploadState>;
  /** Keyed `serverKey/userId`: how someone sounds here, as handed to the core (which keeps it in memory too). */
  userAudio: Record<string, UserAudio>;
  /** Keyed `serverKey/channelId`: who played a sound, and when its ring ends (ms, this device's clock). */
  soundRings: Record<string, Record<string, number>>;
  /** When this device last played a sound, per server: the cooldown runs from it. */
  lastSound: Record<string, number>;
  voicePlayback: VoicePlayback | null;
  /** A text or plugin channel fills a phone's screen: the tab bar (and the floating voice bar, but in a chat's room for it) steps aside. */
  chatInFront: boolean;
  /** The server whose screen is in front, if one is: iOS's search slot becomes its server button. */
  serverInFront: string | null;
  /** The tab bar's room at the foot of a tab's screen (its bottom inset there); 0 unknown. */
  tabInset: number;
  /** Where a chat keeps room for the floating voice pill (iOS), if one does now. */
  voiceSlot: { y: number; height: number } | null;
  /** The call the call sheet shows (features/voice/callPosition.ts), open or not. */
  call: { serverKey: string; channelId: string } | null;
  /** Cameras and screens in this device's call, by track id; each draws in a native tile view. */
  videoTracks: Record<string, VideoTrackState>;
  /** The activity this device has open in its call (plugins M4 Task 15); at most one. */
  openActivity: { serverKey: string; channelId: string; sessionId: string } | null;
  /** The voice page of a channel fills a phone's screen. */
  voicePageInFront: { serverKey: string; channelId: string } | null;
  /** Voice messages play at 1, 1.5 or 2 times. */
  voiceSpeed: number;
  voiceRecording: VoiceRecording | null;
  /** The microphone test (Voice & audio) is on, or asked to be: its button shows Stop test. */
  micTest: boolean;
  prefs: Prefs;
  toasts: Toast[];
  editingMessage: EditingMessage | null;
  /** Recent channel visits in order of most recent visit (§4.9). */
  recentChannels: { serverKey: string; channelId: string }[];
  private: PrivateState;
}

/** A row of the server list (design §8.2). */
export interface ServerRow {
  key: string;
  name: string;
  address: string;
  iconHash?: string;
  connection: ConnectionRecord;
  preview: { channelName: string; authorName: string; text: string; own: boolean } | null;
  lastAtMs: number | null;
  unread: number;
  mentions: number;
  inVoice: boolean;
}

/** How loud someone is on this device (spec §8.6, their sheet). */
export interface UserAudio {
  /** 0–2, 1 being as sent. */
  volume: number;
  mutedForMe: boolean;
}

export interface VoiceMember {
  userId: string;
  name: string;
  avatarHash?: string;
  muted: boolean;
  deafened: boolean;
  speaking: boolean;
  isSelf: boolean;
}

export type ChannelItem =
  | { kind: 'text'; channel: ChannelRecord; access: ChannelAccess; unread: number; mentions: number }
  | {
      kind: 'voice';
      channel: ChannelRecord;
      access: ChannelAccess;
      members: VoiceMember[];
      nowPlaying: MusicNowPlayingRecord | null;
      count: number;
      limit: number;
      unread: number;
      mentions: number;
    }
  | {
      kind: 'plugin';
      channel: ChannelRecord;
      access: ChannelAccess;
      /** The type's name, or the channel's own when the type isn't registered. */
      typeName: string;
      /** A path under the plugin's assets/, or empty. */
      icon: string;
      state: 'available' | 'plugin_stopped' | 'type_gone';
    };

export interface ChannelSection {
  category: ChannelRecord | null;
  items: ChannelItem[];
}

export function channelKey(serverKey: string, channelId: string): string {
  return `${serverKey}/${channelId}`;
}

/** Ids are decimal strings of 64-bit numbers: compare them as numbers. */
export function compareIds(a: string, b: string): number {
  const left = BigInt(a);
  const right = BigInt(b);
  return left < right ? -1 : left > right ? 1 : 0;
}
