import { requireNativeView, requireOptionalNativeModule } from 'expo';
import type { ComponentType } from 'react';

import type { VideoTileProps } from './VideoView.types';

interface NativeProps {
  viewId: string;
  fit: 'cover' | 'contain';
  onWaiting?: (event: { nativeEvent: { waiting: boolean } }) => void;
  style?: VideoTileProps['style'];
}

// Only looked up when the module is in the build: a missing view manager
// throws.
const NativeView: ComponentType<NativeProps> | null =
  requireOptionalNativeModule('VideoView') != null ? requireNativeView('VideoView') : null;

/**
 * One track's video, decoded by the phone's hardware into the tile. Without
 * the native module (jest, a build without it) it draws nothing, and the
 * caller shows the avatar instead (`available`).
 */
export function VideoTile({ viewId, fit = 'cover', onWaitingChange, style }: VideoTileProps) {
  if (!NativeView) return null;
  return (
    <NativeView
      viewId={viewId ?? ''}
      fit={fit}
      onWaiting={onWaitingChange ? (event) => onWaitingChange(event.nativeEvent.waiting) : undefined}
      style={style}
    />
  );
}
