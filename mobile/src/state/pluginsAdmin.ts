// What the phone knows of a server's plugins (phone P6): the list and the
// pending reviews, pulled once by the Plugins page and kept current by the
// core's events, and each plugin's log lines, capped. Pure helpers; the
// reducer in events.ts calls them.
import type { PluginLogLineRecord, PluginRecord, PluginReviewRecord } from '@opencord/core-native';

/** The most log lines kept for one plugin. */
export const LOG_KEEP = 1000;

export interface ServerPlugins {
  /** null until the page has fetched them; events before that are in the fetch. */
  plugins: PluginRecord[] | null;
  reviews: PluginReviewRecord[];
}

export const NO_PLUGINS: ServerPlugins = { plugins: null, reviews: [] };

export function logKey(serverKey: string, pluginId: string): string {
  return `${serverKey}/${pluginId}`;
}

export function loaded(plugins: PluginRecord[], reviews: PluginReviewRecord[]): ServerPlugins {
  return { plugins, reviews };
}

export function upsertPlugin(entry: ServerPlugins | undefined, plugin: PluginRecord): ServerPlugins {
  const current = entry ?? NO_PLUGINS;
  if (current.plugins === null) return current;
  const known = current.plugins.some((item) => item.id === plugin.id);
  return { ...current, plugins: known ? current.plugins.map((item) => (item.id === plugin.id ? plugin : item)) : [...current.plugins, plugin] };
}

/**
 * A plugin the core announced (a restart, a crash, another admin's change). It
 * is described for nobody, so every permission comes with `grantable: false`;
 * what this viewer may grant is kept from the record they fetched.
 */
export function upsertAnnounced(entry: ServerPlugins | undefined, plugin: PluginRecord): ServerPlugins {
  const known = entry?.plugins?.find((item) => item.id === plugin.id);
  if (!known) return upsertPlugin(entry, plugin);
  const grantable = new Map(known.permissions.map((permission) => [permission.name, permission.grantable]));
  return upsertPlugin(entry, { ...plugin, permissions: plugin.permissions.map((permission) => ({ ...permission, grantable: grantable.get(permission.name) ?? permission.grantable })) });
}

export function removePlugin(entry: ServerPlugins | undefined, pluginId: string): ServerPlugins {
  const current = entry ?? NO_PLUGINS;
  if (current.plugins === null) return current;
  return { ...current, plugins: current.plugins.filter((item) => item.id !== pluginId) };
}

export function upsertReview(entry: ServerPlugins | undefined, review: PluginReviewRecord): ServerPlugins {
  const current = entry ?? NO_PLUGINS;
  const known = current.reviews.some((item) => item.reviewId === review.reviewId);
  return { ...current, reviews: known ? current.reviews.map((item) => (item.reviewId === review.reviewId ? review : item)) : [...current.reviews, review] };
}

export function removeReview(entry: ServerPlugins | undefined, reviewId: string): ServerPlugins {
  const current = entry ?? NO_PLUGINS;
  return { ...current, reviews: current.reviews.filter((item) => item.reviewId !== reviewId) };
}

function bySeq(lines: PluginLogLineRecord[]): PluginLogLineRecord[] {
  const seen = new Set<number>();
  return lines.filter((line) => !seen.has(line.seq) && seen.add(line.seq)).sort((a, b) => a.seq - b.seq);
}

/** New lines join in order of `seq`; only the newest LOG_KEEP stay. */
export function appendLog(lines: PluginLogLineRecord[] | undefined, added: PluginLogLineRecord[]): PluginLogLineRecord[] {
  const merged = bySeq([...(lines ?? []), ...added]);
  return merged.length > LOG_KEEP ? merged.slice(merged.length - LOG_KEEP) : merged;
}

/** Older lines fetched on scroll up join in order; past the cap the newest give way (the reader scrolled up). */
export function prependLog(lines: PluginLogLineRecord[] | undefined, older: PluginLogLineRecord[]): PluginLogLineRecord[] {
  const merged = bySeq([...older, ...(lines ?? [])]);
  return merged.length > LOG_KEEP ? merged.slice(0, LOG_KEEP) : merged;
}

/**
 * The newest lines fetched while some are already kept (the page was left and
 * came back). When they overlap, they join; when they are all newer (lines
 * were written in between that no fetch brings back), they replace the kept
 * ones, so a gap never sits unmarked in the middle.
 */
export function reloadLog(kept: PluginLogLineRecord[] | undefined, fetched: PluginLogLineRecord[]): PluginLogLineRecord[] {
  const old = kept ?? [];
  const first = fetched[0];
  const last = old[old.length - 1];
  if (!first) return old;
  if (!last || last.seq >= first.seq) return appendLog(old, fetched);
  return appendLog([], fetched);
}
