// The camera, asked when it is first turned on in a call (phone P7, Task 11).
// Android asks here; iOS asks by itself the first time the capture session
// starts, and a refusal there comes back as the camera failing to start.
import { Linking, PermissionsAndroid, Platform } from 'react-native';

import { report } from '@/core';
import { confirm } from '@/ui';

/** Whether the camera may be used, asking where Android needs it asked. */
export async function ensureCamera(): Promise<boolean> {
  if (Platform.OS !== 'android') return true;
  if (await PermissionsAndroid.check(PermissionsAndroid.PERMISSIONS.CAMERA)) return true;
  return (await PermissionsAndroid.request(PermissionsAndroid.PERMISSIONS.CAMERA)) === PermissionsAndroid.RESULTS.GRANTED;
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
