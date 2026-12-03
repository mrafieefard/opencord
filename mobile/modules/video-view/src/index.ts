// Video tiles (phone P7, Tasks 3 and 4). The native module registers the phone's
// decoders with the core when the app starts; JavaScript only places tiles
// and gives each the view id the core announced with its track.
import { requireOptionalNativeModule } from 'expo';

/** The screen's size in pixels, as the share will capture it. */
export interface ScreenSize {
  width: number;
  height: number;
}

interface Subscription {
  remove(): void;
}

interface NativeVideoView {
  setActive(active: boolean): void;
  flipCamera?(): void;
  prepareScreenShare?(): Promise<ScreenSize | null>;
  cancelScreenShare?(): void;
  addListener?(event: 'onScreenBroadcast', listener: (size: ScreenSize) => void): Subscription;
}

const native = requireOptionalNativeModule<NativeVideoView>('VideoView');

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

/**
 * Asks the system to share the screen (phone P7, Tasks 12 and 13), before
 * the core's `screenShareStart(request, width, height)`:
 * - Android: the system's consent dialog; on yes the voice service takes
 *   its screen-sharing type. Resolves with the screen's size, or null when
 *   the person said no.
 * - iOS: the system's broadcast picker with Opencord's extension chosen;
 *   resolves once the person started the broadcast and the extension
 *   reached the app, with its screen's size, or null when it didn't come
 *   within a minute.
 * The consent is for the core's next screen share only. Null without the
 * native module.
 */
export async function prepareScreenShare(): Promise<ScreenSize | null> {
  if (!native?.prepareScreenShare) return null;
  return (await native.prepareScreenShare()) ?? null;
}

/**
 * A prepared share that won't go live (the core refused it, the person
 * left the call first): Android lets the consent go and the voice service
 * its screen-sharing type; iOS ends the broadcast. Nothing when none was
 * prepared.
 */
export function cancelScreenShare(): void {
  native?.cancelScreenShare?.();
}

/**
 * iOS: a broadcast to Opencord's extension started without
 * `prepareScreenShare` (from Control Center). The app either goes live with
 * it (`screenShareStart` with this size) or calls `cancelScreenShare()`.
 * Never called on Android.
 */
export function addScreenBroadcastListener(listener: (size: ScreenSize) => void): Subscription {
  return native?.addListener?.('onScreenBroadcast', listener) ?? { remove() {} };
}

export { CameraPreview } from './CameraPreview';
export type { CameraPreviewProps } from './CameraPreview';
export { VideoTile } from './VideoTile';
export type { VideoTileProps } from './VideoView.types';
