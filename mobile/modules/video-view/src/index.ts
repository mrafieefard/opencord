// Video tiles (phone P7, Tasks 3 and 4). The native module registers the phone's
// decoders with the core when the app starts; JavaScript only places tiles
// and gives each the view id the core announced with its track.
import { requireOptionalNativeModule } from 'expo';

const native = requireOptionalNativeModule('VideoView');

/** False when the native module isn't in the build: tiles draw nothing. */
export const available: boolean = native != null;

export { VideoTile } from './VideoTile';
export type { VideoTileProps } from './VideoView.types';
