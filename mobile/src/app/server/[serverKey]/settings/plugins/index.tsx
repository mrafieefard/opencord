// A server's plugins (phone P6, Task 3).
import { Stack, useLocalSearchParams } from 'expo-router';

import { PluginsPage } from '@/features/pluginsAdmin/PluginsPage';

export default function PluginsRoute() {
  const { serverKey } = useLocalSearchParams<{ serverKey: string }>();
  return (
    <>
      <Stack.Screen options={{ title: 'Plugins' }} />
      <PluginsPage serverKey={serverKey ?? ''} />
    </>
  );
}
