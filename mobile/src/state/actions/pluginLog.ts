// A plugin's log (phone P6, Task 6): the newest lines when the page opens,
// older ones as the reader scrolls up, and new ones while it is watched
// (the core pushes them as PluginLogAppended). The lines live in the store
// (pluginsAdmin.ts keeps at most 1,000).
import { getCore } from '@/core';

import { logKey, prependLog, reloadLog } from '../pluginsAdmin';
import { useAppStore } from '../store';

export const FIRST_LINES = 100;
export const OLDER_LINES = 100;

/** The newest lines; lines already kept (or that came in meanwhile) join them in order. */
export async function loadLog(serverKey: string, pluginId: string): Promise<void> {
  const lines = await getCore().fetchPluginLog(serverKey, pluginId, undefined, FIRST_LINES);
  const key = logKey(serverKey, pluginId);
  useAppStore.setState((state) => ({ pluginLogs: { ...state.pluginLogs, [key]: reloadLog(state.pluginLogs[key], lines) } }));
}

/** Lines before the oldest shown; how many came, so the page knows when it has reached the start. */
export async function loadOlder(serverKey: string, pluginId: string): Promise<number> {
  const key = logKey(serverKey, pluginId);
  const first = useAppStore.getState().pluginLogs[key]?.[0];
  if (!first) return 0;
  const lines = await getCore().fetchPluginLog(serverKey, pluginId, first.seq, OLDER_LINES);
  useAppStore.setState((state) => ({ pluginLogs: { ...state.pluginLogs, [key]: prependLog(state.pluginLogs[key], lines) } }));
  return lines.length;
}

export function watchLog(serverKey: string, pluginId: string, watch: boolean): Promise<void> {
  return getCore().watchPluginLog(serverKey, pluginId, watch);
}

/** Forgets the lines (the plugin was uninstalled). */
export function dropLog(serverKey: string, pluginId: string): void {
  const key = logKey(serverKey, pluginId);
  useAppStore.setState((state) => {
    if (!(key in state.pluginLogs)) return state;
    const { [key]: _gone, ...rest } = state.pluginLogs;
    return { pluginLogs: rest };
  });
}
