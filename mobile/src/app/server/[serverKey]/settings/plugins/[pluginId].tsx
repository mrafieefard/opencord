// One plugin (phone P6, Task 4).
import { Stack, useLocalSearchParams } from 'expo-router';

import { PluginPage } from '@/features/pluginsAdmin/PluginPage';

export default function PluginRoute() {
  const { serverKey, pluginId } = useLocalSearchParams<{ serverKey: string; pluginId: string }>();
  return (
    <>
      <Stack.Screen options={{ title: 'Plugin' }} />
      <PluginPage serverKey={serverKey ?? ''} pluginId={pluginId ?? ''} />
    </>
  );
}
