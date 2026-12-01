import { PluginLogLevel, type PluginLogLineRecord, type PluginRecord } from '@opencord/core-native';

import { LOG_KEEP, appendLog, loaded, prependLog, removePlugin, upsertPlugin } from '../pluginsAdmin';
import { FakeCore } from '@/core/fake/FakeCore';
import { NIGHT_OWLS } from '@/core/fake/world';

const line = (seq: number): PluginLogLineRecord => ({ seq, atMs: seq, level: PluginLogLevel.Info, text: `line ${seq}` });

describe('plugins state', () => {
  // Fails if an event for a list that hasn't been fetched makes a half-list appear.
  it('ignores a plugin event until the list is fetched', async () => {
    const [tickets] = (await new FakeCore().fetchPlugins(NIGHT_OWLS)) as [PluginRecord, PluginRecord];
    expect(upsertPlugin(undefined, tickets).plugins).toBeNull();
    expect(removePlugin(undefined, tickets.id).plugins).toBeNull();
  });

  // Fails if an upsert adds a plugin twice or a removal misses.
  it('upserts and removes by id', async () => {
    const [tickets, board] = (await new FakeCore().fetchPlugins(NIGHT_OWLS)) as [PluginRecord, PluginRecord];
    const start = loaded([tickets], []);
    expect(upsertPlugin(start, board).plugins).toHaveLength(2);
    expect(upsertPlugin(start, { ...tickets, name: 'T2' }).plugins?.map((p) => p.name)).toEqual(['T2']);
    expect(removePlugin(start, tickets.id).plugins).toEqual([]);
  });

  // Fails if the log keeps more than 1,000 lines or drops the newest instead of the oldest.
  it('the log keeps 1000 lines', () => {
    const many = Array.from({ length: LOG_KEEP + 50 }, (_, i) => line(i + 1));
    const kept = appendLog(undefined, many);
    expect(kept).toHaveLength(LOG_KEEP);
    expect(kept[0]?.seq).toBe(51);
    expect(kept[LOG_KEEP - 1]?.seq).toBe(LOG_KEEP + 50);
  });

  // Fails if a line arriving twice is shown twice.
  it('a line is not added twice', () => {
    expect(appendLog([line(1)], [line(1), line(2)]).map((l) => l.seq)).toEqual([1, 2]);
  });

  // Fails if older lines go to the bottom, or the cap isn't kept.
  it('older lines go on top, and the cap then drops the newest (the reader scrolled up)', () => {
    const full = Array.from({ length: LOG_KEEP }, (_, i) => line(i + 101));
    const next = prependLog(full, [line(99), line(100)]);
    expect(next).toHaveLength(LOG_KEEP);
    expect(next[0]?.seq).toBe(99);
  });
});
