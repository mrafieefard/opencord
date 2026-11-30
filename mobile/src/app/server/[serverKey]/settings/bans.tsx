// Bans (phone P4, Task 10).
import { Stack, useLocalSearchParams } from 'expo-router';

import { BansPage } from '@/features/admin/BansPage';

export default function BansPageRoute() {
  const { serverKey } = useLocalSearchParams<{ serverKey: string }>();
  return (
    <>
      <Stack.Screen options={{ title: 'Bans' }} />
      <BansPage serverKey={serverKey ?? ''} />
    </>
  );
}
