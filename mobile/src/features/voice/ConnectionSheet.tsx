// The call's connection (phone P5, Task 6; the desktop's `ConnectionGraph`,
// its words): a title, the ping over the last five minutes, then the average
// and last ping, packet loss, jitter and the voice node, as the reports
// come. Before the first one: "Waiting for the first measurement."
import { router } from 'expo-router';
import { StyleSheet, View } from 'react-native';

import { useAppStore } from '@/state/store';
import { averagePing, lossOf } from '@/state/voiceStats';
import { SettingsRow, SettingsSection, SheetHeader, Text, sheetLook, space, useSheetBottomInset, useTheme } from '@/ui';

import { Sparkline } from './Sparkline';

export const WAITING = 'Waiting for the first measurement.';

const ms = (value: number | undefined) => (value === undefined ? '–' : `${value} ms`);

/** The chart's caption and screen-reader label, whole. */
export function pingCaption(lastPing: number | undefined): string {
  return `Ping over the last five minutes, last ${lastPing ?? '–'} ms`;
}

export function ConnectionSheet({ onClose }: { onClose?: () => void }) {
  const { colors } = useTheme();
  const bottomInset = useSheetBottomInset();
  const history = useAppStore((state) => state.voiceStats);
  const close = onClose ?? (() => router.back());
  const last = history?.samples.at(-1)?.stats;
  return (
    <View style={[styles.sheet, { backgroundColor: sheetLook.background(colors), paddingBottom: bottomInset + space.lg }]}>
      <SheetHeader title="Connection" onClose={close} />
      {!history || !last ? (
        <Text variant="callout" color="textSecondary" style={styles.waiting}>
          {WAITING}
        </Text>
      ) : (
        <View style={styles.body}>
          <Sparkline samples={history.samples} label={pingCaption(last.pingMs)} />
          <Text variant="caption" color="textMuted" style={styles.caption}>
            {pingCaption(last.pingMs)}
          </Text>
          <SettingsSection>
            <SettingsRow kind="value" label="Average ping" value={ms(averagePing(history.samples))} />
            <SettingsRow kind="value" label="Last ping" value={ms(last.pingMs)} />
            <SettingsRow kind="value" label="Packet loss rate" value={lossOf(last) === undefined ? '–' : `${lossOf(last)?.toFixed(1)}%`} />
            <SettingsRow kind="value" label="Jitter" value={ms(last.jitterMs === undefined ? undefined : Math.round(last.jitterMs))} />
            <SettingsRow kind="value" label="Voice node" value={last.voiceNode} />
          </SettingsSection>
        </View>
      )}
    </View>
  );
}

const styles = StyleSheet.create({
  sheet: { paddingHorizontal: space.lg },
  waiting: { paddingVertical: space.lg },
  body: { gap: space.md },
  caption: { marginTop: -space.xs },
});
