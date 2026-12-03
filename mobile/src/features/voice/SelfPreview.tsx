// Your own camera in a call (phone P7, Task 11): a small tile in a corner
// of the call, which you can drag to another corner, and tap to turn the
// camera round (front and back). It draws the preview the camera's own
// native view shows, so what you see is what the others get.
import { useState } from 'react';
import { StyleSheet, View } from 'react-native';
import { Gesture, GestureDetector } from 'react-native-gesture-handler';
import Animated, { useAnimatedStyle, useSharedValue, withSpring } from 'react-native-reanimated';
import { flipCamera } from '@opencord/video-view';

import type { VideoTrackState } from '@/state/types';
import { space } from '@/ui';

import { canDraw, VideoTile } from './VideoTile';

export const PREVIEW_WIDTH = 96;
export const PREVIEW_HEIGHT = 128;

export interface SelfPreviewProps {
  track: VideoTrackState | undefined;
  /** The room it moves in: the call's grid. */
  width: number;
  height: number;
}

/** The corner nearest a drop: whether it sits on the right and at the bottom. */
export function nearestCorner(x: number, y: number, width: number, height: number): { right: boolean; bottom: boolean } {
  return { right: x + PREVIEW_WIDTH / 2 > width / 2, bottom: y + PREVIEW_HEIGHT / 2 > height / 2 };
}

function cornerPosition(corner: { right: boolean; bottom: boolean }, width: number, height: number): { x: number; y: number } {
  return {
    x: corner.right ? width - PREVIEW_WIDTH - space.md : space.md,
    y: corner.bottom ? height - PREVIEW_HEIGHT - space.md : space.md,
  };
}

export function SelfPreview({ track, width, height }: SelfPreviewProps) {
  const [corner] = useState({ right: true, bottom: false });
  const start = cornerPosition(corner, width, height);
  const x = useSharedValue(start.x);
  const y = useSharedValue(start.y);
  const origin = useSharedValue({ x: start.x, y: start.y });

  const drag = Gesture.Pan()
    .onBegin(() => {
      origin.set({ x: x.get(), y: y.get() });
    })
    .onUpdate((event) => {
      x.set(origin.get().x + event.translationX);
      y.set(origin.get().y + event.translationY);
    })
    .onEnd(() => {
      const target = cornerPosition(nearestCorner(x.get(), y.get(), width, height), width, height);
      x.set(withSpring(target.x));
      y.set(withSpring(target.y));
    });
  const flip = Gesture.Tap().runOnJS(true).onEnd(() => flipCamera());
  const moved = useAnimatedStyle(() => ({ transform: [{ translateX: x.get() }, { translateY: y.get() }] }));

  if (!canDraw(track)) return null;
  return (
    <GestureDetector gesture={Gesture.Exclusive(drag, flip)}>
      <Animated.View testID="self-preview" accessible accessibilityRole="button" accessibilityLabel="Your camera. Tap to turn it round" style={[styles.preview, moved]}>
        <View style={styles.clip}>
          <VideoTile track={track} style={StyleSheet.absoluteFill} />
        </View>
      </Animated.View>
    </GestureDetector>
  );
}

const styles = StyleSheet.create({
  preview: { position: 'absolute', left: 0, top: 0, width: PREVIEW_WIDTH, height: PREVIEW_HEIGHT },
  clip: { flex: 1 },
});
