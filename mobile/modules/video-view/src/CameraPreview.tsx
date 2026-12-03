import { requireNativeView, requireOptionalNativeModule } from 'expo';
import type { ComponentType } from 'react';
import type { ViewStyle } from 'react-native';

export interface CameraPreviewProps {
  style?: ViewStyle;
}

// Only looked up when the module is in the build: a missing view manager
// throws.
const NativeView: ComponentType<CameraPreviewProps> | null =
  requireOptionalNativeModule('VideoView') != null ? requireNativeView('VideoView', 'CameraPreviewView') : null;

/**
 * This phone's own camera while it is on (`cameraStart()`): the camera
 * sender draws into it on the phone's GPU (Android) or capture session
 * (iOS), filling it and cropping, the front camera mirrored. It needs no
 * view id (the core gives none for your own camera) and decodes nothing.
 * One shows at a time: the last one mounted. Without the native module it
 * draws nothing.
 */
export function CameraPreview({ style }: CameraPreviewProps) {
  if (!NativeView) return null;
  return <NativeView style={style} />;
}
