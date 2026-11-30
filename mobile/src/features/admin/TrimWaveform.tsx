// The trim editor's waveform with its window (desktop: `SoundWaveform` in
// trim_editor.dart): the loudest sample of each slice across the width, and a
// window over it that is dragged by its body, or by either edge to make it
// shorter or longer. A drag shows as it goes and sends nothing; the screen
// holds the window. A screen reader steps it by 100 ms.
import { useState } from 'react';
import { StyleSheet, View, type LayoutChangeEvent } from 'react-native';
import { GestureDetector, usePanGesture } from 'react-native-gesture-handler';

import { space, TOUCH, useTheme } from '@/ui';

import { dragWindow, NUDGE_MS, seconds, type DragKind, type SoundWindow } from './trimMath';

export const WAVEFORM_HEIGHT = 96;
const EDGE = TOUCH / 2;

export interface TrimWaveformProps {
  waveform: readonly number[];
  durationMs: number;
  window: SoundWindow;
  onChange: (window: SoundWindow) => void;
}

export function TrimWaveform({ waveform, durationMs, window, onChange }: TrimWaveformProps) {
  const { colors } = useTheme();
  const [width, setWidth] = useState(0);
  // The window as it was when the finger went down: a drag is measured from there
  // (until the first re-render of the drag, it is the window itself).
  const [anchor, setAnchor] = useState<SoundWindow | null>(null);
  const total = Math.max(1, durationMs);
  const msPerPixel = width > 0 ? total / width : 0;
  const x = (ms: number) => (ms / total) * width;

  const gesture = (kind: DragKind) => ({
    testID: `trim-${kind}`,
    runOnJS: true,
    activeOffsetX: [-2, 2] as [number, number],
    onActivate: () => setAnchor(window),
    onUpdate: (event: { translationX: number }) => onChange(dragWindow(kind, anchor ?? window, event.translationX * msPerPixel, durationMs)),
    onDeactivate: () => setAnchor(null),
  });
  const move = usePanGesture(gesture('move'));
  const start = usePanGesture(gesture('start'));
  const end = usePanGesture(gesture('end'));

  const span = (startMs: number) => `${seconds(startMs)} to ${seconds(startMs + window.lengthMs)} seconds`;
  const left = x(window.startMs);
  const size = x(window.lengthMs);
  const bars = waveform.length > 0 ? waveform : [0];

  return (
    <View
      accessible
      accessibilityLabel="Sound window"
      accessibilityValue={{ text: span(window.startMs) }}
      accessibilityActions={[
        { name: 'increment', label: 'Later' },
        { name: 'decrement', label: 'Earlier' },
      ]}
      onAccessibilityAction={(event) => {
        const step = event.nativeEvent.actionName === 'increment' ? NUDGE_MS : -NUDGE_MS;
        onChange(dragWindow('move', window, step, durationMs));
      }}
      onLayout={(event: LayoutChangeEvent) => setWidth(event.nativeEvent.layout.width)}
      style={[styles.box, { backgroundColor: colors.surface }]}
    >
      <View style={styles.bars} pointerEvents="none">
        {bars.map((level, index) => {
          const at = ((index + 0.5) / bars.length) * total;
          const inside = at >= window.startMs && at <= window.startMs + window.lengthMs;
          return <View key={index} style={[styles.bar, { height: Math.max(2, Math.min(1, level) * WAVEFORM_HEIGHT * 0.9), backgroundColor: inside ? colors.text : colors.textMuted }]} />;
        })}
      </View>
      {width > 0 && (
        <>
          <GestureDetector gesture={move}>
            <View testID="trim-window" style={[styles.window, { left, width: size, borderColor: colors.text }]} />
          </GestureDetector>
          <GestureDetector gesture={start}>
            <View testID="trim-start-handle" accessibilityElementsHidden style={[styles.edge, { left: left - EDGE }]}>
              <View style={[styles.grip, { backgroundColor: colors.text }]} />
            </View>
          </GestureDetector>
          <GestureDetector gesture={end}>
            <View testID="trim-end-handle" accessibilityElementsHidden style={[styles.edge, { left: left + size - EDGE }]}>
              <View style={[styles.grip, { backgroundColor: colors.text }]} />
            </View>
          </GestureDetector>
        </>
      )}
    </View>
  );
}

const styles = StyleSheet.create({
  box: { height: WAVEFORM_HEIGHT, borderRadius: space.sm, overflow: 'hidden', justifyContent: 'center' },
  bars: { ...StyleSheet.absoluteFill, flexDirection: 'row', alignItems: 'center', paddingHorizontal: 0 },
  bar: { flex: 1, marginHorizontal: 0.5, borderRadius: 1 },
  window: { position: 'absolute', top: 0, bottom: 0, borderWidth: 2, borderRadius: 4 },
  edge: { position: 'absolute', top: 0, bottom: 0, width: TOUCH, alignItems: 'center', justifyContent: 'center' },
  grip: { width: 4, height: 32, borderRadius: 2 },
});
