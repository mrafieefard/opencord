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
  style?: ViewStyle;
}
