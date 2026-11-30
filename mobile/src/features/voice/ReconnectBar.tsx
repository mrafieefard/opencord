// The reconnect bar (phone P5, Task 7; the desktop's `VoiceReconnectBar`):
// shown where the call bar would be while this device is out of a call it
// didn't leave: why, in the desktop's words, and a button to get back in.
import { StyleSheet, View } from 'react-native';
import { useSafeAreaInsets } from 'react-native-safe-area-context';

import { dismissReconnect, reconnectNow } from '@/state/actions/rejoin';
import { useAppStore } from '@/state/store';
import type { VoiceDrop } from '@/state/types';
import { Button, Icon, IconButton, Text, radius, space, useTheme } from '@/ui';

/** What the bar says. */
export function reconnectText(drop: VoiceDrop, channel: string): string {
  switch (drop.reason) {
    case 'closed':
      return `Opencord closed while you were in ${channel}.`;
    case 'elsewhere':
      return `Your call in ${channel} moved to another device.`;
    case 'refused':
      return drop.message ? `Couldn't get back into ${channel}: ${drop.message}` : `Couldn't get back into ${channel}.`;
  }
}

export function ReconnectBar() {
  const { colors } = useTheme();
  const drop = useAppStore((state) => state.reconnect);
  const channel = useAppStore((state) => (drop ? state.servers[drop.serverKey]?.snapshot?.channels.find((entry) => entry.id === drop.channelId)?.name : undefined));
  if (!drop || channel === undefined) return null;
  return (
    <View style={[styles.bar, { backgroundColor: colors.elevated, borderColor: colors.border }]} testID="voice-reconnect-bar">
      <Icon name="deafen" size={18} color="textSecondary" />
      <Text variant="footnote" style={styles.text} numberOfLines={2}>
        {reconnectText(drop, channel)}
      </Text>
      <Button title="Reconnect" variant="primary" onPress={reconnectNow} />
      <IconButton icon="close" label="Dismiss" size={36} onPress={dismissReconnect} />
    </View>
  );
}

const styles = StyleSheet.create({
  bar: {
    flexDirection: 'row',
    alignItems: 'center',
    marginHorizontal: space.sm,
    marginBottom: space.sm,
    paddingLeft: space.md,
    paddingRight: space.xs,
    minHeight: 48,
    borderRadius: radius.tile,
    borderWidth: StyleSheet.hairlineWidth,
  },
  text: { flex: 1, marginHorizontal: space.sm },
  overlay: { position: 'absolute', left: 0, right: 0 },
});

/**
 * Where iOS shows it: its call bar is the floating pill (CallSheet), which
 * needs a call, so with none the bar floats at the same place, above the
 * tab bar. Not seen on an iPhone.
 */
export function ReconnectOverlay() {
  const insets = useSafeAreaInsets();
  return (
    <View pointerEvents="box-none" style={[styles.overlay, { bottom: insets.bottom + 56 }]}>
      <ReconnectBar />
    </View>
  );
}
