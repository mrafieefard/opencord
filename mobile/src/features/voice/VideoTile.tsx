// One camera or shared screen, drawn by the phone's hardware decoder into a
// native tile (phone P7). Without the native module (jest, a build without
// it) or a view id yet, it draws nothing and the caller keeps the avatar.
import { available, VideoTile as NativeVideoTile } from '@opencord/video-view';
import type { ViewStyle } from 'react-native';

import type { VideoTrackState } from '@/state/types';

/** Whether the track can be drawn here and now. */
export function canDraw(track: VideoTrackState | undefined): track is VideoTrackState & { viewId: string } {
  return available && track?.viewId !== undefined;
}

export interface VideoTileProps {
  track: VideoTrackState & { viewId: string };
  fit?: 'cover' | 'contain';
  /** The tile waits for a decoder (or has one again): the caller draws over it meanwhile. */
  onWaitingChange?: (waiting: boolean) => void;
  style?: ViewStyle;
}

export function VideoTile({ track, fit = 'cover', onWaitingChange, style }: VideoTileProps) {
  return <NativeVideoTile viewId={track.viewId} fit={fit} onWaitingChange={onWaitingChange} style={style} />;
}
