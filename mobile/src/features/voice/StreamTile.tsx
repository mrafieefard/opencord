// A screen share in the call (phone P7): a tile with the sharer's name and
// LIVE. It draws no picture of its own, so a share nobody opens costs
// nothing; a tap opens it full screen (StreamPage).
import { StyleSheet, View } from 'react-native';
import { Touchable } from 'react-native-gesture-handler';

import { Icon, onHue, radius, space, Text, useTheme } from '@/ui';

export interface StreamTileProps {
  /** Who is sharing. */
  name: string;
  width: number;
  height: number;
  onPress: () => void;
}

export function StreamTile({ name, width, height, onPress }: StreamTileProps) {
  const { colors } = useTheme();
  return (
    <Touchable onPress={onPress} accessible accessibilityRole="button" accessibilityLabel={`${name}'s screen, live`}>
      <View style={[styles.tile, { width, height, backgroundColor: colors.surface }]}>
        <Icon name="screenShare" size={Math.min(48, Math.max(24, height / 3))} color="textSecondary" />
        <View style={styles.footer}>
          <Text variant="callout" numberOfLines={1} style={styles.name}>
            {`${name}'s screen`}
          </Text>
          <View style={[styles.live, { backgroundColor: colors.recording }]}>
            <Text variant="caption" style={styles.liveText}>
              LIVE
            </Text>
          </View>
        </View>
      </View>
    </Touchable>
  );
}

const styles = StyleSheet.create({
  tile: { borderRadius: radius.tile, alignItems: 'center', justifyContent: 'center', padding: space.sm, gap: space.sm },
  footer: { flexDirection: 'row', alignItems: 'center', gap: space.xs, maxWidth: '100%', paddingHorizontal: space.xs },
  name: { flexShrink: 1 },
  live: { borderRadius: radius.pill, paddingHorizontal: space.sm },
  liveText: { color: onHue },
});
