// Private messages (phone P4, Task 5).
import { Stack, useLocalSearchParams } from 'expo-router';

import { PrivateMessagesPage } from '@/features/admin/PrivateMessagesPage';

export default function PrivateMessagesPageRoute() {
  const { serverKey } = useLocalSearchParams<{ serverKey: string }>();
  return (
    <>
      <Stack.Screen options={{ title: 'Private messages' }} />
      <PrivateMessagesPage serverKey={serverKey ?? ''} />
    </>
  );
}
