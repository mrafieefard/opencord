// Upload settings (phone P4, Task 5).
import { Stack, useLocalSearchParams } from 'expo-router';

import { UploadsPage } from '@/features/admin/UploadsPage';

export default function UploadsPageRoute() {
  const { serverKey } = useLocalSearchParams<{ serverKey: string }>();
  return (
    <>
      <Stack.Screen options={{ title: 'Upload settings' }} />
      <UploadsPage serverKey={serverKey ?? ''} />
    </>
  );
}
