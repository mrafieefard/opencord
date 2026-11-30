// The channel tree as the Channels page lists it, and what a drop in that
// list means for the server. The list is flat, so one drag handle works
// everywhere: loose channels (no category) first, then each category
// followed by its channels, as the channel list draws them.
//
// - A channel dropped lands in the category whose header is the nearest one
//   above it in the new list (none above: outside every category). Moving
//   under another category is an `update_channel` with its `parent_id`;
//   moving within a category changes positions only.
// - A category moves as a block with its channels, and only to the edge of
//   another category's block (or the end), never into the middle of one.
// - Positions are counted within each group: the loose channels, the
//   categories among themselves, and each category's channels, from 0 in
//   the new order. Every channel goes with its position, so the server
//   gets the whole list as it is now.
import { ChannelKind, type ChannelPositionRecord, type ChannelRecord } from '@opencord/core-native';

import { compareIds } from '@/state/types';

export interface ChannelRow {
  channel: ChannelRecord;
  category: boolean;
}

const byPosition = (a: ChannelRecord, b: ChannelRecord) => a.position - b.position || compareIds(a.id, b.id);

/** The category a channel sits under, if that category is still there. */
function parentOf(channel: ChannelRecord, categoryIds: ReadonlySet<string>): string | undefined {
  return channel.parentId !== undefined && categoryIds.has(channel.parentId) ? channel.parentId : undefined;
}

export function channelRows(channels: readonly ChannelRecord[]): ChannelRow[] {
  const categories = channels.filter((channel) => channel.kind === ChannelKind.Category).sort(byPosition);
  const categoryIds = new Set(categories.map((category) => category.id));
  const inside = (parentId: string | undefined) =>
    channels
      .filter((channel) => channel.kind !== ChannelKind.Category && parentOf(channel, categoryIds) === parentId)
      .sort(byPosition)
      .map((channel): ChannelRow => ({ channel, category: false }));
  return [
    ...inside(undefined),
    ...categories.flatMap((category): ChannelRow[] => [{ channel: category, category: true }, ...inside(category.id)]),
  ];
}

export interface DropPlan {
  /** The moved channel's category after the drop (undefined: none, or it is a category). */
  parentId: string | undefined;
  /** Every channel's id in the new list's order: what the drop means once the list has changed. */
  order: string[];
  /** Whether a channel moved to another category: the one thing `update_channel` is for. */
  parentChanged: boolean;
  /** Every channel with its position in its group, in the new order. */
  positions: ChannelPositionRecord[];
}

/** Where a category's block may land in `rest` (the list without it): before any category, or at the end. */
function blockEdges(rest: readonly ChannelRow[]): number[] {
  const edges = rest.flatMap((row, index) => (row.category ? [index] : []));
  return [...edges, rest.length];
}

/** The new list when `movedId` is dropped so that it ends at `to`; null when it isn't in `channels`. */
function reordered(channels: readonly ChannelRecord[], movedId: string, to: number): ChannelRow[] | null {
  const rows = channelRows(channels);
  const from = rows.findIndex((row) => row.channel.id === movedId);
  if (from === -1) return null;
  const moved = rows[from];
  if (!moved) return null;
  if (!moved.category) {
    const rest = rows.filter((_, index) => index !== from);
    const at = Math.min(Math.max(to, 0), rest.length);
    return [...rest.slice(0, at), moved, ...rest.slice(at)];
  }
  const last = rows.findIndex((row, index) => index > from && row.category);
  const end = last === -1 ? rows.length : last;
  const block = rows.slice(from, end);
  const rest = [...rows.slice(0, from), ...rows.slice(end)];
  const edges = blockEdges(rest);
  const at = edges.reduce((best, edge) => (Math.abs(edge - to) < Math.abs(best - to) ? edge : best), edges[0] ?? 0);
  return [...rest.slice(0, at), ...block, ...rest.slice(at)];
}

/** Positions within each group, from 0, for a list in the order of `channelRows`. */
function numbered(rows: readonly ChannelRow[]): Map<string, { position: number; parentId: string | undefined }> {
  const out = new Map<string, { position: number; parentId: string | undefined }>();
  let loose = 0;
  let categories = 0;
  let children = 0;
  let current: string | undefined;
  for (const row of rows) {
    if (row.category) {
      current = row.channel.id;
      children = 0;
      out.set(row.channel.id, { position: categories, parentId: undefined });
      categories += 1;
    } else if (current === undefined) {
      out.set(row.channel.id, { position: loose, parentId: undefined });
      loose += 1;
    } else {
      out.set(row.channel.id, { position: children, parentId: current });
      children += 1;
    }
  }
  return out;
}

/** What dropping `movedId` at index `to` means for the server, or null when it changes nothing (or the channel is gone). */
export function planDrop(channels: readonly ChannelRecord[], movedId: string, to: number): DropPlan | null {
  const rows = reordered(channels, movedId, to);
  if (!rows) return null;
  const now = numbered(rows);
  const categoryIds = new Set(channels.filter((channel) => channel.kind === ChannelKind.Category).map((channel) => channel.id));
  const before = channels.find((channel) => channel.id === movedId);
  const after = now.get(movedId);
  if (!before || !after) return null;
  const parentChanged = before.kind !== ChannelKind.Category && parentOf(before, categoryIds) !== after.parentId;
  const positions = rows.map((row): ChannelPositionRecord => ({ channelId: row.channel.id, position: now.get(row.channel.id)?.position ?? 0 }));
  // Nothing moved: the same order as the list shows now (stored positions needn't be 0, 1, 2 ...).
  const shown = channelRows(channels);
  const same = rows.every((row, index) => row.channel.id === shown[index]?.channel.id);
  if (!parentChanged && same) return null;
  return { parentId: after.parentId, order: rows.map((row) => row.channel.id), parentChanged, positions };
}

/** `channels` as they look once `plan` (from dropping `movedId`) has happened. */
export function applyDrop(channels: readonly ChannelRecord[], movedId: string, plan: DropPlan): ChannelRecord[] {
  const position = new Map(plan.positions.map((entry) => [entry.channelId, entry.position]));
  return channels.map((channel) => ({
    ...channel,
    position: position.get(channel.id) ?? channel.position,
    parentId: channel.id === movedId && plan.parentChanged ? plan.parentId : channel.parentId,
  }));
}

/**
 * The drop as the server should get it, from what the drop meant (the moved
 * channel's category, and the order of the list it was dropped in) applied to
 * the channels as they are now, not to an index into a list that may have
 * changed: a channel deleted meanwhile is left out; one added meanwhile
 * keeps its category and goes after those already in it; the moved channel
 * goes under its category if that is still there and out of every category
 * if it isn't. Null when that changes nothing.
 */
export function planFromOrder(channels: readonly ChannelRecord[], movedId: string, parentId: string | undefined, order: readonly string[]): DropPlan | null {
  const moved = channels.find((channel) => channel.id === movedId);
  if (!moved) return null;
  const categoryIds = new Set(channels.filter((channel) => channel.kind === ChannelKind.Category).map((channel) => channel.id));
  const wanted = moved.kind !== ChannelKind.Category && parentId !== undefined && categoryIds.has(parentId) ? parentId : undefined;
  const parentNow = (channel: ChannelRecord): string | undefined => (channel.kind === ChannelKind.Category ? undefined : channel.id === movedId ? wanted : parentOf(channel, categoryIds));
  const place = new Map(order.map((id, index) => [id, index]));
  const rank = (channel: ChannelRecord) => place.get(channel.id) ?? Number.MAX_SAFE_INTEGER;
  const groups = new Map<string, ChannelRecord[]>();
  for (const channel of channels) {
    const key = channel.kind === ChannelKind.Category ? '\u0000categories' : (parentNow(channel) ?? '\u0000loose');
    groups.set(key, [...(groups.get(key) ?? []), channel]);
  }
  const positions: ChannelPositionRecord[] = [];
  for (const group of groups.values()) {
    group.sort((a, b) => rank(a) - rank(b) || byPosition(a, b));
    group.forEach((channel, index) => {
      positions.push({ channelId: channel.id, position: index });
    });
  }
  // In the list's order (a channel added meanwhile last), as the plan of the list itself is.
  positions.sort((a, b) => (place.get(a.channelId) ?? Number.MAX_SAFE_INTEGER) - (place.get(b.channelId) ?? Number.MAX_SAFE_INTEGER) || compareIds(a.channelId, b.channelId));
  const parentChanged = moved.kind !== ChannelKind.Category && wanted !== parentOf(moved, categoryIds);
  // Nothing moved: every group in the order it shows now.
  const shown = channelRows(channels);
  const unchanged = [...groups.values()].every((group) => {
    const before = shown.filter((row) => group.some((channel) => channel.id === row.channel.id)).map((row) => row.channel.id);
    return group.every((channel, index) => channel.id === before[index]);
  });
  if (!parentChanged && unchanged) return null;
  return { parentId: wanted, order: [...order], parentChanged, positions };
}
