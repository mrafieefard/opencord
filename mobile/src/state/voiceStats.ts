// The call's connection numbers (phone P5, Task 6): the last 300 samples
// (one a second, five minutes) of the call this device is in, dropped when
// it leaves; the desktop's signal bars (VoiceStats.bars) and loss rule.
import type { VoiceStatsRecord } from '@opencord/core-native';

import type { MyVoice } from './types';

/** Five minutes of one sample a second. */
export const HISTORY_LENGTH = 300;

export interface StatsSample {
  /** This device's clock, ms. */
  atMs: number;
  stats: VoiceStatsRecord;
}

/** One call's samples, newest last. */
export interface StatsHistory {
  serverKey: string;
  channelId: string;
  samples: StatsSample[];
}

/** The history after a sample: none from a call this device isn't in; a new call starts over. */
export function addSample(
  history: StatsHistory | null,
  myVoice: MyVoice | null,
  serverKey: string,
  channelId: string,
  stats: VoiceStatsRecord,
  atMs: number,
): StatsHistory | null {
  if (!myVoice || myVoice.serverKey !== serverKey || myVoice.channelId !== channelId) return history;
  const kept = history && history.serverKey === serverKey && history.channelId === channelId ? history.samples : [];
  return { serverKey, channelId, samples: [...kept.slice(Math.max(0, kept.length + 1 - HISTORY_LENGTH)), { atMs, stats }] };
}

/** Packet loss, the worse of the two ways; none before either is known. */
export function lossOf(stats: VoiceStatsRecord): number | undefined {
  if (stats.lossInPercent === undefined && stats.lossOutPercent === undefined) return undefined;
  return Math.max(stats.lossInPercent ?? 0, stats.lossOutPercent ?? 0);
}

/** Signal bars, 1–3: three for a call that sounds right, one for one that breaks up; three without a ping yet. */
export function barsOf(stats: VoiceStatsRecord): 1 | 2 | 3 {
  const ping = stats.pingMs ?? 0;
  const loss = lossOf(stats) ?? 0;
  if (ping >= 300 || loss >= 8) return 1;
  if (ping >= 150 || loss >= 2) return 2;
  return 3;
}

/** The mean of the pings there are, rounded; none without any. */
export function averagePing(samples: StatsSample[]): number | undefined {
  const pings = samples.flatMap((sample) => (sample.stats.pingMs === undefined ? [] : [sample.stats.pingMs]));
  if (pings.length === 0) return undefined;
  return Math.round(pings.reduce((sum, ping) => sum + ping, 0) / pings.length);
}

/** The signal icon for the header's button: three bars for a call that sounds right (and before any measurement), two, one. */
export function signalIconOf(stats: VoiceStatsRecord | undefined): 'signalGood' | 'signalFair' | 'signalPoor' {
  const bars = stats ? barsOf(stats) : 3;
  return bars === 3 ? 'signalGood' : bars === 2 ? 'signalFair' : 'signalPoor';
}
