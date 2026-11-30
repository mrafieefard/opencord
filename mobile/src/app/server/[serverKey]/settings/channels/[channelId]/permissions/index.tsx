// A channel's permissions: its overwrites (phone P4, Task 8).
import { Stack, useLocalSearchParams } from 'expo-router';

import { ChannelPermissionsPage } from '@/features/admin/ChannelPermissionsPage';

export default function ChannelPermissionsRoute() {
  const { serverKey, channelId } = useLocalSearchParams<{ serverKey: string; channelId: string }>();
  return (
    <>
      <Stack.Screen options={{ title: 'Permissions' }} />
      <ChannelPermissionsPage serverKey={serverKey ?? ''} channelId={channelId ?? ''} />
    </>
  );
}
