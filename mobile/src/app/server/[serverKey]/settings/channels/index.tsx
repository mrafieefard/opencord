// A server's channels (phone P4, Task 7).
import { Stack, useLocalSearchParams } from 'expo-router';

import { ChannelsPage } from '@/features/admin/ChannelsPage';

export default function ChannelsRoute() {
  const { serverKey } = useLocalSearchParams<{ serverKey: string }>();
  return (
    <>
      <Stack.Screen options={{ title: 'Channels' }} />
      <ChannelsPage serverKey={serverKey ?? ''} />
    </>
  );
}
