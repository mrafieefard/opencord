// A server's channels, changed from the Channels pages (phone P4, Task 7).
//
// - Everything that changes channels on one server goes to it one after
//   another (inTurn), each worked out when it is sent from the channels as
//   the store has them then: a drop sends the list as it is now (a channel
//   deleted meanwhile isn't sent, one added meanwhile is in it), and an
//   edit sends only the fields that differ.
// - A drop is `update_channel` with the new `parent_id` first, when the
//   channel moved to another category ("0": out of every category), then
//   `reorder_channels` with every channel's position; each is written into
//   the store once the server has said yes, as the ChannelUpserted events
//   after it will say, so the next drop starts from it.
// - The server decides: its refusal is the returned promise's error, and
//   nothing is written for the call it refused.
import type { ChannelChangesRecord, ChannelKind, ChannelRecord } from '@opencord/core-native';

import { getCore } from '@/core';
import { planDrop } from '@/features/admin/channelOrder';
import { useAppStore } from '@/state/store';

import { inTurn } from './inTurn';

function channelsOf(serverKey: string): readonly ChannelRecord[] | undefined {
  return useAppStore.getState().servers[serverKey]?.snapshot?.channels;
}

/** The store's channels as `change` leaves them. */
function writeChannels(serverKey: string, change: (channels: ChannelRecord[]) => ChannelRecord[]): void {
  useAppStore.setState((state) => {
    const server = state.servers[serverKey];
    const snapshot = server?.snapshot;
    if (!server || !snapshot) return state;
    return { servers: { ...state.servers, [serverKey]: { ...server, snapshot: { ...snapshot, channels: change(snapshot.channels) } } } };
  });
}

function inChannelsTurn(serverKey: string, work: () => Promise<void>): Promise<void> {
  return inTurn(`channels\n${serverKey}`, work);
}

/** `channel` with `changes` applied as the server applies them: parent "0" is none. */
function applied(channel: ChannelRecord, changes: ChannelChangesRecord): ChannelRecord {
  return {
    ...channel,
    name: changes.name ?? channel.name,
    topic: changes.topic ?? channel.topic,
    parentId: changes.parentId === undefined ? channel.parentId : changes.parentId === '0' ? undefined : changes.parentId,
    bitrate: changes.bitrate ?? channel.bitrate,
    userLimit: changes.userLimit ?? channel.userLimit,
    textInVoice: changes.textInVoice ?? channel.textInVoice,
  };
}

/** `changes` without the fields that already hold on `channel`. */
function onlyChanged(channel: ChannelRecord, changes: ChannelChangesRecord): ChannelChangesRecord {
  const out: ChannelChangesRecord = {};
  if (changes.name !== undefined && changes.name !== channel.name) out.name = changes.name;
  if (changes.topic !== undefined && changes.topic !== (channel.topic ?? '')) out.topic = changes.topic;
  if (changes.parentId !== undefined && changes.parentId !== (channel.parentId ?? '0')) out.parentId = changes.parentId;
  if (changes.bitrate !== undefined && changes.bitrate !== channel.bitrate) out.bitrate = changes.bitrate;
  if (changes.userLimit !== undefined && changes.userLimit !== channel.userLimit) out.userLimit = changes.userLimit;
  if (changes.textInVoice !== undefined && changes.textInVoice !== channel.textInVoice) out.textInVoice = changes.textInVoice;
  return out;
}

/** Makes a channel or a category and puts it in the store, so the list shows it at once. */
export async function createChannel(serverKey: string, kind: ChannelKind, name: string, topic: string | undefined, parentId: string | undefined): Promise<ChannelRecord> {
  const channel = await getCore().createChannel(serverKey, kind, name, topic, parentId);
  // Its ChannelUpserted may already be in: that one is as new.
  writeChannels(serverKey, (channels) => (channels.some((entry) => entry.id === channel.id) ? channels : [...channels, channel]));
  return channel;
}

/** Saves the fields given; one already so isn't sent, and a channel deleted meanwhile has nothing left to change. */
export function updateChannelFields(serverKey: string, channelId: string, changes: ChannelChangesRecord): Promise<void> {
  return inChannelsTurn(serverKey, async () => {
    const channel = channelsOf(serverKey)?.find((entry) => entry.id === channelId);
    if (!channel) return;
    const send = onlyChanged(channel, changes);
    if (Object.keys(send).length === 0) return;
    await getCore().updateChannel(serverKey, channelId, send);
    writeChannels(serverKey, (channels) => channels.map((entry) => (entry.id === channelId ? applied(entry, send) : entry)));
  });
}

/** Deletes the channel or category; it leaves the store with its ChannelDeleted, which also clears what the app kept of it. */
export function deleteChannel(serverKey: string, channelId: string): Promise<void> {
  return inChannelsTurn(serverKey, () => getCore().deleteChannel(serverKey, channelId));
}

/** What a drop of `channelId` at index `to` of the Channels list does, worked out from the channels as they are now. */
export function moveChannel(serverKey: string, channelId: string, to: number): Promise<void> {
  return inChannelsTurn(serverKey, async () => {
    const channels = channelsOf(serverKey);
    if (!channels) return;
    const plan = planDrop(channels, channelId, to);
    if (!plan) return;
    const core = getCore();
    if (plan.parentChanged) {
      const parentId = plan.parentId ?? '0';
      await core.updateChannel(serverKey, channelId, { parentId });
      writeChannels(serverKey, (all) => all.map((entry) => (entry.id === channelId ? applied(entry, { parentId }) : entry)));
    }
    // A channel deleted while the parent change was on its way isn't sent; one added meanwhile isn't in the plan and keeps its own position.
    const now = channelsOf(serverKey);
    const positions = plan.positions.filter((entry) => now?.some((channel) => channel.id === entry.channelId));
    if (positions.length === 0) return;
    await core.reorderChannels(serverKey, positions);
    const position = new Map(positions.map((entry) => [entry.channelId, entry.position]));
    writeChannels(serverKey, (all) => all.map((entry) => ({ ...entry, position: position.get(entry.id) ?? entry.position })));
  });
}

