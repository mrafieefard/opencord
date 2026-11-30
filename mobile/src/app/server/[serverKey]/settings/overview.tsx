// The server's overview (phone P4, Task 4).
import { Stack, useLocalSearchParams } from 'expo-router';

import { OverviewPage } from '@/features/admin/OverviewPage';

export default function OverviewRoute() {
  const { serverKey } = useLocalSearchParams<{ serverKey: string }>();
  return (
    <>
      <Stack.Screen options={{ title: 'Overview' }} />
      <OverviewPage serverKey={serverKey ?? ''} />
    </>
  );
}
