// Video tiles (phone P7, Tasks 3 and 4). The native module registers the phone's
// decoders with the core when the app starts; JavaScript only places tiles
// and gives each the view id the core announced with its track.
import { requireOptionalNativeModule } from 'expo';

const native = requireOptionalNativeModule<{ setActive(active: boolean): void; flipCamera?(): void }>('VideoView');

/** False when the native module isn't in the build: tiles draw nothing. */
export const available: boolean = native != null;

/**
 * Whether the app is in front (AppState `active`). Out of it, every tile's
 * decoder stops, and so does the camera sender; back in it, tiles decode
 * again and each asks the core for a keyframe. The native side also hears
 * the app's own background and foreground events; whichever comes first
 * counts. Without the module it does nothing.
 */
export function setVideoActive(active: boolean): void {
  native?.setActive(active);
}

/** Turns the camera round (front and back), keeping its track; does nothing when no camera is on. */
export function flipCamera(): void {
  native?.flipCamera?.();
}

export { CameraPreview } from './CameraPreview';
export type { CameraPreviewProps } from './CameraPreview';
export { VideoTile } from './VideoTile';
export type { VideoTileProps } from './VideoView.types';
