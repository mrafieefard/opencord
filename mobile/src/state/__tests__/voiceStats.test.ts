// The call's connection numbers (phone P5, Task 6): the last 300 samples of
// the current call, nothing from another call, the desktop's signal bars.
import { MobileEvent, type VoiceStatsRecord } from '@opencord/core-native';

import { NIGHT_OWLS, SELF_ID } from '@/core/fake/world';
import { barsOf, averagePing, HISTORY_LENGTH, lossOf } from '@/state/voiceStats';
import { onEvents, useAppStore } from '@/state/store';
import { freshStore } from '@/test/store';

const stats = (over: Partial<VoiceStatsRecord> = {}): VoiceStatsRecord => ({
  pingMs: 40,
  jitterMs: 2,
  lossInPercent: 0,
  lossOutPercent: 0,
  bitrateIn: 1,
  bitrateOut: 1,
  voiceNode: 'node:1',
  ...over,
});

const inCall = (channelId: string | undefined) =>
  new MobileEvent.VoiceStateChanged({
    serverKey: NIGHT_OWLS,
    state: { userId: SELF_ID, channelId, thisDevice: true, selfMute: false, selfDeaf: false, serverMute: false, serverDeaf: false },
  });
const sample = (channelId: string, over: Partial<VoiceStatsRecord> = {}, serverKey = NIGHT_OWLS) =>
  new MobileEvent.ConnectionStats({ serverKey, channelId, stats: stats(over) });
const samples = () => useAppStore.getState().voiceStats?.samples ?? [];

beforeEach(() => {
  freshStore();
});

describe('the call’s numbers', () => {
  // Fails if numbers from a call that ended, another channel or another server are kept, or the first of a new call joins the old ones.
  it('stats from an old call are ignored', () => {
    onEvents([inCall('20'), sample('20', { pingMs: 41 }), sample('20', { pingMs: 42 })]);
    expect(samples().map((entry) => entry.stats.pingMs)).toEqual([41, 42]);
    // Another channel, another server: not this call.
    onEvents([sample('21', { pingMs: 99 }), sample('20', { pingMs: 98 }, 'other-server')]);
    expect(samples()).toHaveLength(2);
    // Left: they come late, and are dropped; the history is gone.
    onEvents([inCall(undefined)]);
    expect(useAppStore.getState().voiceStats).toBeNull();
    onEvents([sample('20', { pingMs: 43 })]);
    expect(useAppStore.getState().voiceStats).toBeNull();
    // The same channel again starts over; so does another one.
    onEvents([inCall('20'), sample('20', { pingMs: 50 })]);
    expect(samples().map((entry) => entry.stats.pingMs)).toEqual([50]);
    onEvents([inCall('21'), sample('21', { pingMs: 60 })]);
    expect(samples().map((entry) => entry.stats.pingMs)).toEqual([60]);
  });

  // Fails if the history grows without end, or keeps the oldest.
  it('keeps the last 300 samples', () => {
    onEvents([inCall('20')]);
    for (let ping = 1; ping <= HISTORY_LENGTH + 5; ping += 1) onEvents([sample('20', { pingMs: ping })]);
    expect(samples()).toHaveLength(HISTORY_LENGTH);
    expect(samples()[0]?.stats.pingMs).toBe(6);
    expect(samples().at(-1)?.stats.pingMs).toBe(HISTORY_LENGTH + 5);
  });

  // Fails if the bars drift from the desktop's VoiceStats.bars: 300 ms or 8 % is one, 150 ms or 2 % is two; no ping yet is three.
  it.each([
    [undefined, undefined, undefined, 3],
    [0, 0, 0, 3],
    [149, 1.9, 1.9, 3],
    [150, 0, 0, 2],
    [0, 2, 0, 2],
    [0, 0, 2, 2],
    [299, 7.9, 0, 2],
    [300, 0, 0, 1],
    [0, 8, 0, 1],
    [0, 0, 8, 1],
    [400, 10, 10, 1],
  ])("bars follow the desktop's thresholds (ping %s, loss in %s, loss out %s → %i)", (pingMs, lossIn, lossOut, bars) => {
    expect(barsOf(stats({ pingMs, lossInPercent: lossIn, lossOutPercent: lossOut }))).toBe(bars);
  });

  // Fails if the loss is read as the better of the two ways, or a missing one counts as zero for neither.
  it('the loss is the worse of the two ways; none until one is known', () => {
    expect(lossOf(stats({ lossInPercent: undefined, lossOutPercent: undefined }))).toBeUndefined();
    expect(lossOf(stats({ lossInPercent: 1, lossOutPercent: undefined }))).toBe(1);
    expect(lossOf(stats({ lossInPercent: 1, lossOutPercent: 3 }))).toBe(3);
  });

  // Fails if the average counts samples with no ping as zero.
  it('the average ping skips samples without one', () => {
    const at = (pingMs: number | undefined) => ({ atMs: 0, stats: stats({ pingMs }) });
    expect(averagePing([at(40), at(undefined), at(50)])).toBe(45);
    expect(averagePing([at(undefined)])).toBeUndefined();
    expect(averagePing([])).toBeUndefined();
  });
});
