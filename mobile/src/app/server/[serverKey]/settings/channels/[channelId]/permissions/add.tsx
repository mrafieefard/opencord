// Add role or member: the picker for a new overwrite (phone P4, Task 8).
import { Stack, useLocalSearchParams } from 'expo-router';

import { OverwriteTargetPicker } from '@/features/admin/OverwriteTargetPicker';

export default function OverwriteTargetPickerRoute() {
  const { serverKey, channelId } = useLocalSearchParams<{ serverKey: string; channelId: string }>();
  return (
    <>
      <Stack.Screen options={{ title: 'Add role or member' }} />
      <OverwriteTargetPicker serverKey={serverKey ?? ''} channelId={channelId ?? ''} />
    </>
  );
}
