// How components read the store (plan rule 4): small slices with stable
// references, and derived views built in useMemo from them.
import {
  AttachmentKind,
  ChannelKind,
  ConnectionRecord_Tags,
  ConversationStatus,
  FriendStatus,
  PluginChannelState,
  PresenceStatus,
  type ActivitySessionRecord,
  type ChannelAccess,
  type ChannelRecord,
  type ConnectionRecord,
  type MusicNowPlayingRecord,
  type MusicSessionRecord,
  type MusicSettingsRecord,
  OwnDeviceState,
  type OwnDevicesRecord,
  type PluginActivityRecord,
  type PrivateContactRecord,
  type PrivateMessageRecord,
  type RoleRecord,
  type ScreenStreamRecord,
  type ServerAccess,
  type ServerSnapshot,
  VideoTrackKindRecord,
} from '@opencord/core-native';
import { useEffect, useMemo, useState } from 'react';

import { soundboardPicker, type Picker } from '@/features/soundboard/picker';

import { EMPTY_MESSAGES } from './events';
import { previewText } from './preview';
import { defaultSounds } from './actions/soundboard';
import { DEFAULT_USER_AUDIO, useAppStore } from './store';
import {
  channelKey,
  compareIds,
  type AppState,
  type ChannelActivity,
  type ChannelItem,
  type ChannelMessages,
  type ChannelSection,
  type MusicUploadState,
  type MyVoice,
  type ServerRow,
  type ServerState,
  type UserAudio,
  type VideoTrackState,
  type VoiceMember,
} from './types';

export function memberName(snapshot: ServerSnapshot | null, userId: string): string | undefined {
  const member = snapshot?.members.find((candidate) => candidate.user.id === userId);
  if (member) return member.nickname ?? member.user.displayName;
  const pluginUser = snapshot?.pluginUsers?.find((candidate) => candidate.userId === userId);
  return pluginUser?.name;
}

function channelName(snapshot: ServerSnapshot | null, channelId: string): string | undefined {
  return snapshot?.channels.find((channel) => channel.id === channelId)?.name;
}

function serverRow(server: ServerState, myVoice: MyVoice | null): ServerRow {
  const snapshot = server.snapshot;
  let latest: ChannelActivity | undefined;
  let unread = 0;
  let mentions = 0;
  for (const activity of Object.values(server.activity)) {
    unread += activity.unread;
    mentions += activity.mentions;
    if (activity.last && (!latest?.last || compareIds(activity.last.id, latest.last.id) > 0)) latest = activity;
  }
  const last = latest?.last;
  const selfId = snapshot?.selfUser.id;
  const lookup = {
    member: (id: string) => memberName(snapshot, id),
    channel: (id: string) => channelName(snapshot, id),
  };
  const text = last
    ? previewText(last.content, lookup) ||
      (last.attachments.some((attachment) => attachment.kind === AttachmentKind.Image) ? 'Photo' : last.attachments.length ? 'File' : '')
    : '';
  return {
    key: server.key,
    name: snapshot?.name ?? server.entry.name,
    address: `${server.entry.host}:${server.entry.port}`,
    iconHash: snapshot?.iconHash,
    connection: server.connection,
    preview: last
      ? {
          channelName: channelName(snapshot, last.channelId) ?? '',
          authorName: last.authorId === selfId ? 'You' : (memberName(snapshot, last.authorId) ?? 'Someone'),
          text,
          own: last.authorId === selfId,
        }
      : null,
    lastAtMs: last ? last.createdAtMs : null,
    unread,
    mentions,
    inVoice: myVoice?.serverKey === server.key,
  };
}

/** Latest activity first; servers with none after, by name. */
export function buildServerRows(state: Pick<AppState, 'servers' | 'order' | 'myVoice'>, query: string): ServerRow[] {
  const words = query.trim().toLowerCase();
  return state.order
    .flatMap((key) => {
      const server = state.servers[key];
      return server ? [serverRow(server, state.myVoice)] : [];
    })
    .filter((row) => words === '' || row.name.toLowerCase().includes(words))
    .sort((a, b) => {
      if (a.lastAtMs !== null && b.lastAtMs !== null) return b.lastAtMs - a.lastAtMs;
      if (a.lastAtMs !== null) return -1;
      if (b.lastAtMs !== null) return 1;
      return a.name.localeCompare(b.name);
    });
}

export function buildVoiceMembers(
  server: ServerState,
  channelId: string,
  speaking: readonly string[],
): VoiceMember[] {
  const selfId = server.snapshot?.selfUser.id;
  return Object.values(server.voice)
    .filter((state) => state.channelId === channelId)
    .map((state) => {
      const member = server.snapshot?.members.find((candidate) => candidate.user.id === state.userId);
      return {
        userId: state.userId,
        name: member ? (member.nickname ?? member.user.displayName) : 'Someone',
        avatarHash: member?.user.avatarHash,
        muted: state.selfMute || state.serverMute,
        deafened: state.selfDeaf || state.serverDeaf,
        speaking: speaking.includes(state.userId),
        isSelf: state.userId === selfId,
      };
    })
    .sort((a, b) => Number(b.isSelf) - Number(a.isSelf) || a.name.localeCompare(b.name));
}

const byPosition = (a: ChannelRecord, b: ChannelRecord) => a.position - b.position || compareIds(a.id, b.id);

/** Channels without a category first, then each category by position. */
export function buildChannelSections(
  server: ServerState,
  speaking: Readonly<Record<string, string[]>>,
): ChannelSection[] {
  const snapshot = server.snapshot;
  if (!snapshot) return [];
  const access = new Map<string, ChannelAccess>(snapshot.access.map((entry) => [entry.channelId, entry]));
  const item = (channel: ChannelRecord): ChannelItem | null => {
    const allowed = access.get(channel.id);
    if (!allowed?.view) return null;
    if (channel.kind === ChannelKind.Voice) {
      const members = buildVoiceMembers(server, channel.id, speaking[channelKey(server.key, channel.id)] ?? []);
      const nowPlaying: MusicNowPlayingRecord | null = server.nowPlaying[channel.id] ?? null;
      const activity = server.activity[channel.id];
      return {
        kind: 'voice',
        channel,
        access: allowed,
        members,
        nowPlaying: nowPlaying && !nowPlaying.ended ? nowPlaying : null,
        count: members.length,
        limit: channel.userLimit,
        unread: activity?.unread ?? 0,
        mentions: activity?.mentions ?? 0,
      };
    }
    if (channel.kind === ChannelKind.Plugin && channel.plugin) {
      const plugin = channel.plugin;
      const type = snapshot.pluginChannelTypes.find((entry) => entry.pluginId === plugin.pluginId && entry.typeKey === plugin.typeKey);
      return {
        kind: 'plugin',
        channel,
        access: allowed,
        typeName: type?.name ?? channel.name,
        icon: type?.icon ?? '',
        state: pluginState(plugin.state),
      };
    }
    const activity = server.activity[channel.id];
    return { kind: 'text', channel, access: allowed, unread: activity?.unread ?? 0, mentions: activity?.mentions ?? 0 };
  };
  const items = (parentId: string | undefined) =>
    snapshot.channels
      .filter((channel) => channel.kind !== ChannelKind.Category && channel.parentId === parentId)
      .sort(byPosition)
      .flatMap((channel) => item(channel) ?? []);
  const sections: ChannelSection[] = [{ category: null, items: items(undefined) }];
  for (const category of snapshot.channels.filter((channel) => channel.kind === ChannelKind.Category).sort(byPosition)) {
    sections.push({ category, items: items(category.id) });
  }
  return sections.filter((section) => section.items.length > 0);
}

function pluginState(state: PluginChannelState): 'available' | 'plugin_stopped' | 'type_gone' {
  switch (state) {
    case PluginChannelState.Available:
      return 'available';
    case PluginChannelState.PluginStopped:
      return 'plugin_stopped';
    case PluginChannelState.TypeGone:
      return 'type_gone';
  }
}

const NO_ACTIVITIES: readonly PluginActivityRecord[] = [];
const NO_SESSIONS: readonly ActivitySessionRecord[] = [];

/** The activities the server's running plugins register. */
export function pluginActivities(server: ServerState | undefined): readonly PluginActivityRecord[] {
  return server?.snapshot?.pluginActivities ?? NO_ACTIVITIES;
}

/** The activities running in the call [channelId], oldest first. */
export function activitySessions(server: ServerState | undefined, channelId: string): ActivitySessionRecord[] {
  return (server?.snapshot?.activitySessions ?? NO_SESSIONS)
    .filter((session) => session.channelId === channelId)
    .sort((a, b) => (a.startedAtMs < b.startedAtMs ? -1 : a.startedAtMs > b.startedAtMs ? 1 : compareIds(a.id, b.id)));
}

/** Whether this user may start activities in the call [channelId]. */
export function canStartActivities(server: ServerState | undefined, channelId: string): boolean {
  return server?.snapshot?.access.find((entry) => entry.channelId === channelId)?.startActivities ?? false;
}

export function typingNames(server: ServerState | undefined, channelId: string, nowMs: number): string[] {
  const typing = server?.typing[channelId] ?? {};
  const selfId = server?.snapshot?.selfUser.id;
  return Object.entries(typing)
    .filter(([userId, until]) => until > nowMs && userId !== selfId)
    .map(([userId]) => memberName(server?.snapshot ?? null, userId) ?? 'Someone')
    .sort();
}

// Hooks --------------------------------------------------------------------

export const useBoot = () => useAppStore((state) => state.boot);
export const useSelf = () => useAppStore((state) => state.self);
export const usePrefs = () => useAppStore((state) => state.prefs);
export const useToasts = () => useAppStore((state) => state.toasts);
export const useMyVoice = (): MyVoice | null => useAppStore((state) => state.myVoice);
export const useServer = (serverKey: string): ServerState | undefined =>
  useAppStore((state) => state.servers[serverKey]);

export function useServerRows(query: string): ServerRow[] {
  const servers = useAppStore((state) => state.servers);
  const order = useAppStore((state) => state.order);
  const myVoice = useAppStore((state) => state.myVoice);
  return useMemo(() => buildServerRows({ servers, order, myVoice }, query), [servers, order, myVoice, query]);
}

export function useServerHeader(serverKey: string) {
  const server = useServer(serverKey);
  return useMemo(
    () =>
      server
        ? {
            name: server.snapshot?.name ?? server.entry.name,
            iconHash: server.snapshot?.iconHash,
            connection: server.connection,
            connected: server.connection.tag === ConnectionRecord_Tags.Connected,
            address: `${server.entry.host}:${server.entry.port}`,
          }
        : null,
    [server],
  );
}

export function useChannelSections(serverKey: string): ChannelSection[] {
  const server = useServer(serverKey);
  const speaking = useAppStore((state) => state.speaking);
  return useMemo(() => (server ? buildChannelSections(server, speaking) : []), [server, speaking]);
}

export function useChannelInfo(serverKey: string, channelId: string): { channel: ChannelRecord; access: ChannelAccess } | null {
  const server = useServer(serverKey);
  return useMemo(() => {
    const channel = server?.snapshot?.channels.find((candidate) => candidate.id === channelId);
    const access = server?.snapshot?.access.find((candidate) => candidate.channelId === channelId);
    return channel && access ? { channel, access } : null;
  }, [server, channelId]);
}

export const useChannelActivity = (serverKey: string, channelId: string): ChannelActivity | undefined =>
  useAppStore((state) => state.servers[serverKey]?.activity[channelId]);

export const useChannelMessages = (serverKey: string, channelId: string): ChannelMessages =>
  useAppStore((state) => state.messages[channelKey(serverKey, channelId)] ?? EMPTY_MESSAGES);

export function useTypingNames(serverKey: string, channelId: string, nowMs: number): string[] {
  const server = useServer(serverKey);
  return useMemo(() => typingNames(server, channelId, nowMs), [server, channelId, nowMs]);
}

export function useMember(serverKey: string, userId: string) {
  const server = useServer(serverKey);
  return useMemo(() => {
    const member = server?.snapshot?.members.find((candidate) => candidate.user.id === userId);
    if (member) {
      return {
        userId,
        name: member.nickname ?? member.user.displayName,
        avatarHash: member.user.avatarHash,
        isPlugin: false,
      };
    }
    const pluginUser =
      server?.pluginUsers?.[userId] ?? server?.snapshot?.pluginUsers?.find((candidate) => candidate.userId === userId);
    if (pluginUser) {
      return {
        userId,
        name: pluginUser.name,
        avatarHash: pluginUser.avatarHash,
        isPlugin: true,
      };
    }
    return null;
  }, [server, userId]);
}

export function useMemberName(serverKey: string, userId: string): string {
  return useMember(serverKey, userId)?.name ?? 'Someone';
}

export function useVoiceMembers(serverKey: string, channelId: string): VoiceMember[] {
  const server = useServer(serverKey);
  const speaking = useAppStore((state) => state.speaking[channelKey(serverKey, channelId)]);
  return useMemo(() => (server ? buildVoiceMembers(server, channelId, speaking ?? []) : []), [server, channelId, speaking]);
}

/** The camera of someone in a call: its track, when it has one. */
export const useCameraTracks = (serverKey: string, channelId: string): VideoTrackState[] => {
  const tracks = useAppStore((state) => state.videoTracks);
  return useMemo(
    () => Object.values(tracks).filter((track) => track.serverKey === serverKey && track.channelId === channelId && track.kind === VideoTrackKindRecord.Camera),
    [tracks, serverKey, channelId],
  );
};

/** The screen shares running in a channel, from the server's snapshot. */
export function useChannelStreams(serverKey: string, channelId: string): ScreenStreamRecord[] {
  const streams = useServer(serverKey)?.snapshot?.streams;
  return useMemo(() => (streams ?? []).filter((stream) => stream.channelId === channelId), [streams, channelId]);
}

/** The track a watched screen share arrives on, once the core has it. */
export const useScreenTrack = (serverKey: string, channelId: string, userId: string): VideoTrackState | undefined =>
  useAppStore((state) =>
    Object.values(state.videoTracks).find(
      (track) => track.serverKey === serverKey && track.channelId === channelId && track.userId === userId && track.kind === VideoTrackKindRecord.Screen,
    ),
  );

export const useNowPlaying = (serverKey: string, channelId: string): MusicNowPlayingRecord | null =>
  useAppStore((state) => state.servers[serverKey]?.nowPlaying[channelId] ?? null);

export const useMusicSession = (serverKey: string, channelId: string): MusicSessionRecord | null =>
  useAppStore((state) => state.music[channelKey(serverKey, channelId)] ?? null);

/** How someone sounds on this device; the core's defaults until changed. */
export const useUserAudio = (serverKey: string, userId: string): UserAudio =>
  useAppStore((state) => state.userAudio[channelKey(serverKey, userId)] ?? DEFAULT_USER_AUDIO);

export const useMusicSettings = (serverKey: string): MusicSettingsRecord | null =>
  useAppStore((state) => state.servers[serverKey]?.musicSettings ?? null);

export function useMusicUploads(serverKey: string, channelId: string): MusicUploadState[] {
  const uploads = useAppStore((state) => state.uploads);
  return useMemo(
    () => Object.values(uploads).filter((upload) => upload.serverKey === serverKey && upload.channelId === channelId),
    [uploads, serverKey, channelId],
  );
}

/** The soundboard for this device's voice channel, searched; null outside voice. */
export function useSoundboardPicker(query: string): Picker | null {
  const myVoice = useAppStore((state) => state.myVoice);
  const servers = useAppStore((state) => state.servers);
  const order = useAppStore((state) => state.order);
  const prefs = useAppStore((state) => state.prefs);
  return useMemo(() => soundboardPicker({ myVoice, servers, order, prefs }, defaultSounds(), query), [myVoice, servers, order, prefs, query]);
}

/** Whether someone's soundboard ring shows: until their sound ends. */
export function useSoundRing(serverKey: string, channelId: string, userId: string): boolean {
  const endsAt = useAppStore((state) => state.soundRings[channelKey(serverKey, channelId)]?.[userId]);
  // The end that has passed; a newer sound brings a newer end.
  const [ended, setEnded] = useState<number>();
  useEffect(() => {
    if (endsAt === undefined) return;
    const timer = setTimeout(() => setEnded(endsAt), Math.max(endsAt - Date.now(), 0));
    return () => clearTimeout(timer);
  }, [endsAt]);
  return endsAt !== undefined && ended !== endsAt;
}

/** When this device last played a sound on a server, for the cooldown. */
export const useLastSound = (serverKey: string): number | undefined => useAppStore((state) => state.lastSound[serverKey]);

export type ServerRowKey =
  | 'overview'
  | 'voice'
  | 'commands'
  | 'soundboard'
  | 'privateMessages'
  | 'channels'
  | 'roles'
  | 'plugins'
  | 'hosting'
  | 'uploads'
  | 'members'
  | 'invites'
  | 'bans';

export function memberColor(snapshot: ServerSnapshot | null | undefined, userId: string): number | null {
  if (!snapshot) return null;
  const member = snapshot.members.find((m) => m.user.id === userId);
  if (!member) return null;
  const coloredRoles = (snapshot.roles ?? [])
    .filter((r) => member.roleIds.includes(r.id) && r.color !== 0 && r.color != null)
    .sort((a, b) => b.position - a.position);
  return coloredRoles[0]?.color ?? null;
}

export function selectPresence(snapshot: ServerSnapshot | null | undefined, userId: string): PresenceStatus {
  const found = snapshot?.presences?.find((p) => p.userId === userId);
  return found ? found.status : PresenceStatus.Offline;
}

export function serverSettingsRows(access: ServerAccess, voiceEnabled: boolean, isOwner = false): ServerRowKey[] {
  const rows: ServerRowKey[] = [];
  if (access.manageServer) rows.push('overview');
  if (voiceEnabled && access.manageServer) rows.push('voice');
  if (access.manageServer) rows.push('commands');
  if (voiceEnabled && (access.manageServer || access.manageSoundboard)) rows.push('soundboard');
  if (access.manageServer) rows.push('privateMessages');
  if (access.manageChannels) rows.push('channels');
  if (access.manageRoles) rows.push('roles');
  if (access.managePlugins) rows.push('plugins');
  if (isOwner || (voiceEnabled && (access.manageServer || access.musicManage))) rows.push('hosting');
  if (access.manageServer) rows.push('uploads');
  if (access.kickMembers || access.banMembers || access.manageRoles) rows.push('members');
  if (access.manageServer) rows.push('invites');
  if (access.banMembers) rows.push('bans');
  return rows;
}

export function useServerAccess(serverKey: string): ServerAccess | null {
  return useAppStore((state) => state.servers[serverKey]?.snapshot?.serverAccess ?? null);
}

const EMPTY_ROLES: RoleRecord[] = [];

export function useRoles(serverKey: string): RoleRecord[] {
  const roles = useAppStore((state) => state.servers[serverKey]?.snapshot?.roles);
  return useMemo(() => {
    if (!roles || roles.length === 0) return EMPTY_ROLES;
    return [...roles].sort((a, b) => b.position - a.position);
  }, [roles]);
}

export function usePresence(serverKey: string, userId: string): PresenceStatus {
  return useAppStore((state) => selectPresence(state.servers[serverKey]?.snapshot, userId));
}

export function useMemberColor(serverKey: string, userId: string): number | null {
  return useAppStore((state) => memberColor(state.servers[serverKey]?.snapshot, userId));
}

/**
 * Whether the chat shows the last cached state greyed out with the
 * banner (§4.13, Review Focus 5): while reconnecting, or after a failure
 * (including a changed identity, where the chat stays readable, greyed,
 * with the banner and disabled composer).
 */
export function isChatStale(connection: ConnectionRecord | undefined): boolean {
  if (!connection) return false;
  return (
    connection.tag === ConnectionRecord_Tags.Reconnecting ||
    connection.tag === ConnectionRecord_Tags.Failed
  );
}

export function useChatStale(serverKey: string): boolean {
  return useAppStore((state) => {
    const server = state.servers[serverKey];
    return isChatStale(server?.connection);
  });
}

const EMPTY_PRIVATE_MESSAGES: PrivateMessageRecord[] = [];

export type PrivateContactsFilter = 'chats' | 'friends' | 'pending' | 'blocked' | 'requests';

export function selectPrivateContacts(
  contacts: Record<string, PrivateContactRecord>,
  filter: PrivateContactsFilter,
): PrivateContactRecord[] {
  const all = Object.values(contacts);
  switch (filter) {
    case 'chats':
      return all
        .filter((c) => c.conversation === ConversationStatus.Accepted && !c.hidden && !c.blocked)
        .sort((a, b) => (b.lastActivityMs ?? 0) - (a.lastActivityMs ?? 0));
    case 'friends':
      return all
        .filter((c) => c.friend === FriendStatus.Friends && !c.blocked)
        .sort((a, b) => (a.name ?? '').localeCompare(b.name ?? ''));
    case 'pending':
      return all
        .filter((c) => !c.blocked && (c.friend === FriendStatus.Incoming || c.friend === FriendStatus.Outgoing))
        .sort((a, b) => (a.requestSpam ? 1 : 0) - (b.requestSpam ? 1 : 0) || (a.name ?? '').localeCompare(b.name ?? ''));
    case 'blocked':
      return all
        .filter((c) => c.blocked)
        .sort((a, b) => (a.name ?? '').localeCompare(b.name ?? ''));
    case 'requests':
      return all
        .filter((c) => c.conversation === ConversationStatus.Request && !c.blocked)
        .sort((a, b) => (a.requestSpam ? 1 : 0) - (b.requestSpam ? 1 : 0) || (b.lastActivityMs ?? 0) - (a.lastActivityMs ?? 0));
  }
}

export function selectPrivateUnreadTotal(contacts: Record<string, PrivateContactRecord>): number {
  let total = 0;
  for (const contact of Object.values(contacts)) {
    if (!contact.blocked && !contact.muted && contact.conversation === ConversationStatus.Accepted) {
      total += contact.unread;
    }
  }
  return total;
}

export function usePrivateContacts(filter: PrivateContactsFilter): PrivateContactRecord[] {
  const contacts = useAppStore((state) => state.private.contacts);
  return useMemo(() => selectPrivateContacts(contacts, filter), [contacts, filter]);
}

export function usePrivateMessages(peer: string): PrivateMessageRecord[] {
  return useAppStore((state) => state.private.messages[peer] ?? EMPTY_PRIVATE_MESSAGES);
}

export function usePrivateTyping(peer: string): boolean {
  const endsAt = useAppStore((state) => state.private.typing[peer]);
  const [ended, setEnded] = useState<number>();
  useEffect(() => {
    if (endsAt === undefined) return;
    const timer = setTimeout(() => setEnded(endsAt), Math.max(endsAt - Date.now(), 0));
    return () => clearTimeout(timer);
  }, [endsAt]);
  return endsAt !== undefined && ended !== endsAt;
}

export function useOwnDevices(): OwnDevicesRecord {
  return useAppStore((state) => state.private.ownDevices);
}

/**
 * This device has no chats while another of yours has other keys, and Keep
 * new keys wasn't tapped: it waits to be approved and sends nothing
 * (design 2026-11-01 §7.1; the phone's plan, review focus 1).
 */
export function selectThisDeviceUnapproved(state: AppState): boolean {
  const own = state.private.ownDevices;
  return !own.hasChats && own.devices.some((d) => d.state === OwnDeviceState.Other) && !state.private.keepingNewKeys;
}

export function useThisDeviceUnapproved(): boolean {
  return useAppStore(selectThisDeviceUnapproved);
}

/**
 * Whether sending in private chats is blocked because this device has no chats
 * and another device has other keys or is offering its keys, and Keep new keys
 * wasn't tapped (plan review focus 1).
 */
export function selectPrivateSendingBlockedByDevices(state: AppState): boolean {
  const own = state.private.ownDevices;
  return (
    !own.hasChats &&
    own.devices.some((d) => d.state === OwnDeviceState.Other || d.state === OwnDeviceState.Offering) &&
    !state.private.keepingNewKeys
  );
}

export function usePrivateSendingBlockedByDevices(): boolean {
  return useAppStore(selectPrivateSendingBlockedByDevices);
}

export function usePrivateUnreadTotal(): number {
  const contacts = useAppStore((state) => state.private.contacts);
  return useMemo(() => selectPrivateUnreadTotal(contacts), [contacts]);
}
