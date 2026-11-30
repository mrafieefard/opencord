// A list whose rows can be dragged into a new order by their handle (the
// roles, and later the channels). While the finger moves, the row follows
// it and the rows it passes step aside: a preview only. When the finger
// lifts, `onDrop` runs once with where the row came from and where it
// landed (one gesture, one action); a cancelled drag, or one that lands
// where it started, calls nothing. Rows are all `rowHeight` tall, so the
// landing place comes from how far the finger went.
import { useState, type ReactNode } from 'react';
import { StyleSheet, View } from 'react-native';
import { GestureDetector, usePanGesture } from 'react-native-gesture-handler';

import { Divider } from './Divider';
import { Icon } from './Icon';
import { space, TOUCH } from './theme/space';
import { useTheme } from './theme/useTheme';

/** How far the finger moves on the handle before the row lifts: a tap on it does nothing. */
const LIFT_DISTANCE = 4;

export interface DragListProps<T> {
  items: readonly T[];
  keyOf: (item: T) => string;
  /** Every row's height; the landing place is counted in rows. */
  rowHeight: number;
  /** Whether a row has a handle; the others stay where they are while one moves past. */
  canDrag: (item: T) => boolean;
  renderRow: (item: T) => ReactNode;
  /**
   * Once, when the finger lifts somewhere other than where it started: the
   * row's key, and the index into `items` it landed at. By key, so a list
   * that changed while the finger was down still finds the row.
   */
  onDrop: (key: string, to: number) => void;
  /** While a row is lifted, so the list around it can stop scrolling. */
  onDragging?: (dragging: boolean) => void;
  /** The handle's words for screen readers, per row. */
  handleLabel: (item: T) => string;
  /** Hairlines between rows, inset from the start (iOS's grouped lists). */
  dividerInset?: number;
}

interface Drag {
  from: number;
  dy: number;
}

/** Where a row lifted from `from` lands after moving `dy`, within the list. */
export function landingIndex(from: number, dy: number, rowHeight: number, count: number): number {
  const to = from + Math.round(dy / rowHeight);
  return Math.min(Math.max(to, 0), count - 1);
}

/** How far the row at `index` steps aside while the one at `drag.from` is held over `to`. */
function shiftOf(index: number, drag: Drag | null, to: number, rowHeight: number): number {
  if (!drag || index === drag.from) return 0;
  if (drag.from < index && index <= to) return -rowHeight;
  if (to <= index && index < drag.from) return rowHeight;
  return 0;
}

export function DragList<T>({ items, keyOf, rowHeight, canDrag, renderRow, onDrop, onDragging, handleLabel, dividerInset }: DragListProps<T>) {
  const [drag, setDrag] = useState<Drag | null>(null);
  const to = drag ? landingIndex(drag.from, drag.dy, rowHeight, items.length) : -1;

  const lift = (from: number) => {
    setDrag({ from, dy: 0 });
    onDragging?.(true);
  };
  const move = (from: number, dy: number) => setDrag({ from, dy });
  const release = (key: string, from: number, dy: number, canceled: boolean) => {
    setDrag(null);
    onDragging?.(false);
    if (canceled) return;
    const landed = landingIndex(from, dy, rowHeight, items.length);
    if (landed !== from) onDrop(key, landed);
  };

  return (
    <View>
      {items.map((item, index) => {
        const held = drag?.from === index;
        const offset = held ? drag.dy : shiftOf(index, drag, to, rowHeight);
        return (
          <View key={keyOf(item)} style={[{ height: rowHeight, transform: [{ translateY: offset }] }, held && styles.held]}>
            {index > 0 && dividerInset !== undefined && !held && <Divider inset={dividerInset} />}
            <DragRow
              testID={`drag-${keyOf(item)}`}
              draggable={canDrag(item)}
              held={held}
              label={handleLabel(item)}
              onLift={() => lift(index)}
              onMove={(dy) => move(index, dy)}
              onRelease={(dy, canceled) => release(keyOf(item), index, dy, canceled)}
            >
              {renderRow(item)}
            </DragRow>
          </View>
        );
      })}
    </View>
  );
}

interface DragRowProps {
  testID: string;
  draggable: boolean;
  held: boolean;
  label: string;
  onLift: () => void;
  onMove: (dy: number) => void;
  onRelease: (dy: number, canceled: boolean) => void;
  children: ReactNode;
}

function DragRow({ testID, draggable, held, label, onLift, onMove, onRelease, children }: DragRowProps) {
  const { colors } = useTheme();
  return (
    <View style={[styles.row, held && { backgroundColor: colors.selected }]}>
      <View style={styles.content}>{children}</View>
      {draggable && <Handle testID={testID} label={label} onLift={onLift} onMove={onMove} onRelease={onRelease} />}
    </View>
  );
}

/** The handle, and its gesture: a row that can't be dragged has neither. */
function Handle({ testID, label, onLift, onMove, onRelease }: Omit<DragRowProps, 'draggable' | 'held' | 'children'>) {
  const pan = usePanGesture({
    testID,
    runOnJS: true,
    activeOffsetY: [-LIFT_DISTANCE, LIFT_DISTANCE],
    onActivate: () => onLift(),
    onUpdate: (event) => onMove(event.translationY),
    onDeactivate: (event) => onRelease(event.translationY, event.canceled),
  });
  return (
    <GestureDetector gesture={pan}>
      <View accessible accessibilityLabel={label} style={styles.handle}>
        <Icon name="dragHandle" size={18} color="textMuted" />
      </View>
    </GestureDetector>
  );
}

const styles = StyleSheet.create({
  row: { flex: 1, flexDirection: 'row', alignItems: 'center' },
  content: { flex: 1 },
  handle: { width: TOUCH, height: TOUCH, alignItems: 'center', justifyContent: 'center', marginRight: space.xs },
  held: { zIndex: 1, elevation: 4 },
});
