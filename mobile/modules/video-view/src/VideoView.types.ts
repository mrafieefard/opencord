import type { ViewStyle } from 'react-native';

export interface VideoTileProps {
  /**
   * The track's view id, a decimal string: the `texture_id` of its
   * `VideoTrackAdded`. While the tile shows it, the phone's decoder draws
   * the track here; null or absent shows nothing.
   */
  viewId?: string | null;
  /** `cover` fills the tile and crops; `contain` shows the whole picture. */
  fit?: 'cover' | 'contain';
  /**
   * The tile has no decoder (at most four decode at once, and none in the
   * background) and waits for one; false when it has one again. The caller
   * shows the avatar over a waiting tile, which stays mounted to keep its
   * place in the queue.
   */
  onWaitingChange?: (waiting: boolean) => void;
  style?: ViewStyle;
}
