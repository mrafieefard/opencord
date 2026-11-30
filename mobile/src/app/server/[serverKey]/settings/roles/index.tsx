// A server's roles (phone P4, Task 9).
import { Stack, useLocalSearchParams } from 'expo-router';

import { RolesPage } from '@/features/admin/RolesPage';

export default function RolesRoute() {
  const { serverKey } = useLocalSearchParams<{ serverKey: string }>();
  return (
    <>
      <Stack.Screen options={{ title: 'Roles' }} />
      <RolesPage serverKey={serverKey ?? ''} />
    </>
  );
}
