// The 16 words two screens compare (design 2026-11-01 §9): a 4×4 grid read
// left to right, top to bottom, each word numbered, in the mono face. The
// desktop's WordGrid in encryption_dialog.dart.
import { StyleSheet, View } from 'react-native';

import { Text, radius, space, useTheme } from '@/ui';

const COLUMNS = 4;
const ROWS = 4;

export function WordGrid({ words }: { words: readonly string[] }) {
  const { colors } = useTheme();
  return (
    <View style={styles.grid} testID="word-grid" accessibilityRole="list">
      {Array.from({ length: ROWS }, (_, row) => (
        <View key={row} style={styles.row}>
          {Array.from({ length: COLUMNS }, (_, column) => {
            const index = row * COLUMNS + column;
            const word = words[index] ?? '';
            return (
              <View
                key={column}
                style={[styles.cell, { backgroundColor: colors.selected }]}
                accessible
                accessibilityLabel={`${index + 1}, ${word}`}
              >
                <Text variant="badge" color="textMuted" tabular>
                  {index + 1}
                </Text>
                {/* BIP-39 words are at most 8 letters: 8 × 0.6 em × 14 pt = 67 pt; on a
                    360 pt phone a cell is (360 − 2 × 16 − 3 × 6) / 4 = 77.5 pt, with no
                    side padding. */}
                <Text variant="mono" numberOfLines={1}>
                  {word}
                </Text>
              </View>
            );
          })}
        </View>
      ))}
    </View>
  );
}

const styles = StyleSheet.create({
  grid: { gap: space.xs + 2 },
  row: { flexDirection: 'row', gap: space.xs + 2 },
  cell: {
    flex: 1,
    alignItems: 'center',
    paddingVertical: space.sm,
    borderRadius: radius.row,
    gap: 2,
  },
});
