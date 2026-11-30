// The ping over the last five minutes, newest at the right: one column a
// slice of time, as tall as the highest ping in it, on a panel with the
// scale's top beside it (the desktop's `_PingChart`, in columns). A sample
// with no ping leaves its column empty.
import { StyleSheet, View } from 'react-native';

import { Text, useTheme } from '@/ui';

import type { StatsSample } from '@/state/voiceStats';

export const PLOT_HEIGHT = 72;
const COLUMNS = 60;

/** The chart's top: a round number a little above the highest ping, never under 10 ms (the desktop's `_niceTop`). */
export function niceTop(highest: number): number {
  const wanted = Math.max(10, Math.ceil(highest * 1.2));
  for (let step = 1; ; step *= 10) {
    for (const nice of [1, 2, 5]) if (nice * step >= wanted) return nice * step;
  }
}

/** Each column's height as a share of the top: the highest ping of the samples that fall in it, oldest column first. */
export function columnsOf(samples: readonly StatsSample[], top: number): number[] {
  const per = Math.max(1, Math.ceil(samples.length / COLUMNS));
  const columns: number[] = [];
  for (let from = 0; from < samples.length; from += per) {
    const ping = samples.slice(from, from + per).reduce((most, sample) => Math.max(most, sample.stats.pingMs ?? 0), 0);
    columns.push(Math.min(1, ping / top));
  }
  return columns;
}

export function Sparkline({ samples, label }: { samples: readonly StatsSample[]; label: string }) {
  const { colors } = useTheme();
  const top = niceTop(samples.reduce((most, sample) => Math.max(most, sample.stats.pingMs ?? 0), 0));
  const columns = columnsOf(samples, top);
  return (
    <View style={styles.row} accessible accessibilityLabel={label}>
      <View style={[styles.plot, { backgroundColor: colors.elevated }]}>
        {columns.map((share, index) => (
          <View key={index} style={styles.slot}>
            <View style={{ height: Math.max(share > 0 ? 2 : 0, share * (PLOT_HEIGHT - 2)), backgroundColor: colors.text, borderRadius: 1 }} />
          </View>
        ))}
      </View>
      <View style={styles.scale}>
        {[top, Math.floor(top / 2), 0].map((value) => (
          <Text key={value} variant="caption" color="textMuted" tabular>
            {value}
          </Text>
        ))}
      </View>
    </View>
  );
}

const styles = StyleSheet.create({
  row: { flexDirection: 'row', alignItems: 'flex-start' },
  plot: { flex: 1, height: PLOT_HEIGHT, flexDirection: 'row', alignItems: 'flex-end', borderRadius: 6, overflow: 'hidden', paddingHorizontal: 2 },
  slot: { flex: 1, paddingHorizontal: 0.5, justifyContent: 'flex-end' },
  scale: { width: 32, height: PLOT_HEIGHT, justifyContent: 'space-between', alignItems: 'flex-end' },
});
