// A channel's overwrites, changed from its Permissions page (phone P4,
// Task 8): each touch saved at once, as one call.
//
// - Touches on one channel go to the server one after another, and each is
//   worked out when it is sent, from the channel as the store has it then
//   with only that touch's choice applied. So two quick touches both land:
//   the second starts from the first's result, never from what the page
//   showed when it was pressed.
// - A saved change is written into the store's channel at once, as the
//   ChannelUpserted the server sends after it will say, so the next touch
//   starts from it even before that event arrives.
// - The server decides: its refusal is the returned promise's error, and
//   nothing is written.
import type { ChannelRecord, OverwriteRecord } from '@opencord/core-native';

import { getCore } from '@/core';
import {
  applyOverwriteChoice,
  findOverwrite,
  isEmptyOverwrite,
  NO_PERMISSIONS,
  overwriteState,
  type OverwriteChoice,
  type OverwriteTargetRef,
} from '@/features/admin/overwrites';
import { useAppStore } from '@/state/store';

/** The last touch on each channel, settled or not; an entry leaves once its touch settles. */
const queues = new Map<string, Promise<unknown>>();

/** Runs `work` after every earlier touch on this channel has settled. */
function inTurn(serverKey: string, channelId: string, work: () => Promise<void>): Promise<void> {
  const key = `${serverKey}\n${channelId}`;
  const earlier = queues.get(key) ?? Promise.resolve();
  // An earlier touch's failure is its own caller's to show; this one runs either way.
  const mine = earlier.then(work, work);
  // Never rejects: `mine` carries the failure to the caller.
  const settled: Promise<unknown> = Promise.allSettled([mine]).then(() => {
    if (queues.get(key) === settled) queues.delete(key);
  });
  queues.set(key, settled);
  return mine;
}

function channelOf(serverKey: string, channelId: string): ChannelRecord | undefined {
  return useAppStore.getState().servers[serverKey]?.snapshot?.channels.find((channel) => channel.id === channelId);
}

/** The store's channel with `target`'s overwrite replaced by `overwrite`, or removed for null. */
function writeOverwrite(serverKey: string, channelId: string, target: OverwriteTargetRef, overwrite: OverwriteRecord | null): void {
  useAppStore.setState((state) => {
    const server = state.servers[serverKey];
    const snapshot = server?.snapshot;
    if (!server || !snapshot) return state;
    const channels = snapshot.channels.map((channel) => {
      if (channel.id !== channelId) return channel;
      const rest = channel.overwrites.filter((other) => !(other.targetKind === target.kind && other.targetId === target.id));
      return { ...channel, overwrites: overwrite ? [...rest, overwrite] : rest };
    });
    return { servers: { ...state.servers, [serverKey]: { ...server, snapshot: { ...snapshot, channels } } } };
  });
}

async function chooseNow(serverKey: string, channelId: string, target: OverwriteTargetRef, name: string, choice: OverwriteChoice): Promise<void> {
  const channel = channelOf(serverKey, channelId);
  // Deleted meanwhile: there is nothing left to change.
  if (!channel) return;
  const current = findOverwrite(channel.overwrites, target);
  if (overwriteState(current, name) === choice) return;
  const next = applyOverwriteChoice(current?.allow ?? NO_PERMISSIONS, current?.deny ?? NO_PERMISSIONS, name, choice);
  if (isEmptyOverwrite(next)) {
    // Nothing left to allow or deny: the overwrite goes rather than being saved empty.
    if (!current) return;
    await getCore().deleteChannelOverwrite(serverKey, channelId, target.kind, target.id);
    writeOverwrite(serverKey, channelId, target, null);
    return;
  }
  const overwrite: OverwriteRecord = { targetKind: target.kind, targetId: target.id, allow: next.allow, deny: next.deny };
  await getCore().setChannelOverwrite(serverKey, channelId, overwrite);
  writeOverwrite(serverKey, channelId, target, overwrite);
}

/** Sets the permission `name` of `target`'s overwrite here to `choice`, and saves it. */
export function chooseOverwriteState(
  serverKey: string,
  channelId: string,
  target: OverwriteTargetRef,
  name: string,
  choice: OverwriteChoice,
): Promise<void> {
  return inTurn(serverKey, channelId, () => chooseNow(serverKey, channelId, target, name, choice));
}

/** Deletes `target`'s overwrite here (Reset to inherit, Remove <name>). */
export function removeOverwrite(serverKey: string, channelId: string, target: OverwriteTargetRef): Promise<void> {
  return inTurn(serverKey, channelId, async () => {
    const channel = channelOf(serverKey, channelId);
    if (!channel || !findOverwrite(channel.overwrites, target)) return;
    await getCore().deleteChannelOverwrite(serverKey, channelId, target.kind, target.id);
    writeOverwrite(serverKey, channelId, target, null);
  });
}
