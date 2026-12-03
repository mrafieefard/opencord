// The camera, asked when it is first turned on in a call (phone P7, Task 11).
// Android asks with its own prompt; iOS with expo-image-picker's, which
// carries the camera sentence (app.config.ts). Asked here, a refusal is
// explained before anything starts, rather than as the camera failing
// later. The native side asks too, as a fallback.
import { getCameraPermissionsAsync, requestCameraPermissionsAsync } from 'expo-image-picker';
import { Linking, PermissionsAndroid, Platform } from 'react-native';

import { report } from '@/core';
import { confirm } from '@/ui';

/** Whether the camera may be used, asking if it isn't. */
export async function ensureCamera(): Promise<boolean> {
  if (Platform.OS === 'android') {
    if (await PermissionsAndroid.check(PermissionsAndroid.PERMISSIONS.CAMERA)) return true;
    return (await PermissionsAndroid.request(PermissionsAndroid.PERMISSIONS.CAMERA)) === PermissionsAndroid.RESULTS.GRANTED;
  }
  if ((await getCameraPermissionsAsync()).granted) return true;
  return (await requestCameraPermissionsAsync()).granted;
}

/** Says why the camera can't start, with the way to Settings. */
export function explainCamera(): void {
  confirm({
    title: 'Opencord needs the camera to show you in a call.',
    message: 'You can allow it in Settings.',
    confirmTitle: 'Open Settings',
    onConfirm: () => report(Linking.openSettings(), 'open settings'),
  });
}
