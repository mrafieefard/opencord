import { PluginLogLevel, PluginState, type PluginLogLineRecord, type PluginRecord } from '@opencord/core-native';

import { LOG_KEEP, appendLog, loaded, prependLog, reloadLog, removePlugin, upsertAnnounced, upsertPlugin } from '../pluginsAdmin';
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

  // Fails if an announced plugin (described for nobody, grantable false everywhere) turns off what this viewer may grant.
  it('an announced plugin keeps what the viewer may grant', async () => {
    const [tickets] = (await new FakeCore().fetchPlugins(NIGHT_OWLS)) as [PluginRecord, PluginRecord];
    const announced = { ...tickets, state: PluginState.Crashed, permissions: tickets.permissions.map((permission) => ({ ...permission, grantable: false })) };
    const next = upsertAnnounced(loaded([tickets], []), announced).plugins?.[0];
    expect(next?.state).toBe(PluginState.Crashed);
    expect(next?.permissions.map((permission) => permission.grantable)).toEqual(tickets.permissions.map((permission) => permission.grantable));
    // A plugin not fetched yet is taken as announced.
    expect(upsertAnnounced(loaded([], []), announced).plugins?.[0]?.permissions.every((permission) => !permission.grantable)).toBe(true);
  });

  // Fails if lines arriving out of order (a reload) end up with older ones below newer, or the cap cuts the newest.
  it('keeps the log in order of seq', () => {
    expect(appendLog([line(5), line(6)], [line(3), line(4)]).map((l) => l.seq)).toEqual([3, 4, 5, 6]);
    const many = Array.from({ length: LOG_KEEP }, (_, i) => line(i + 1));
    expect(appendLog([line(LOG_KEEP + 5)], many).at(-1)?.seq).toBe(LOG_KEEP + 5);
  });

  // Fails if a log reloaded after lines were missed leaves older lines below the newest, or joins across a gap.
  it('a reload joins an overlap and replaces across a gap', () => {
    const kept = Array.from({ length: 100 }, (_, i) => line(i + 201));
    const overlapping = Array.from({ length: 100 }, (_, i) => line(i + 251));
    expect(reloadLog(kept, overlapping).map((l) => l.seq)).toEqual(Array.from({ length: 150 }, (_, i) => i + 201));
    const newer = Array.from({ length: 100 }, (_, i) => line(i + 351));
    expect(reloadLog(kept, newer).map((l) => l.seq)).toEqual(Array.from({ length: 100 }, (_, i) => i + 351));
    expect(reloadLog(kept, [])).toEqual(kept);
    expect(reloadLog(undefined, newer)).toHaveLength(100);
  });
});
