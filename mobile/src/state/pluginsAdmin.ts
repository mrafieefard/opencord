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

/** New lines go at the bottom (they are newest); only the last LOG_KEEP stay. */
export function appendLog(lines: PluginLogLineRecord[] | undefined, added: PluginLogLineRecord[]): PluginLogLineRecord[] {
  const seen = new Set((lines ?? []).map((line) => line.seq));
  const merged = [...(lines ?? []), ...added.filter((line) => !seen.has(line.seq))];
  return merged.length > LOG_KEEP ? merged.slice(merged.length - LOG_KEEP) : merged;
}

/** Older lines fetched on scroll up go on top; the cap drops the newest only if it must. */
export function prependLog(lines: PluginLogLineRecord[] | undefined, older: PluginLogLineRecord[]): PluginLogLineRecord[] {
  const seen = new Set((lines ?? []).map((line) => line.seq));
  const merged = [...older.filter((line) => !seen.has(line.seq)), ...(lines ?? [])];
  return merged.length > LOG_KEEP ? merged.slice(0, LOG_KEEP) : merged;
}
