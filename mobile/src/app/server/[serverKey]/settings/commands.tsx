// Commands on and off (phone P4, Task 6).
import { Stack, useLocalSearchParams } from 'expo-router';

import { CommandsPage } from '@/features/admin/CommandsPage';

export default function CommandsRoute() {
  const { serverKey } = useLocalSearchParams<{ serverKey: string }>();
  return (
    <>
      <Stack.Screen options={{ title: 'Commands' }} />
      <CommandsPage serverKey={serverKey ?? ''} />
    </>
  );
}
