// Members (phone P4, Task 10).
import { Stack, useLocalSearchParams } from 'expo-router';

import { MembersPage } from '@/features/admin/MembersPage';

export default function MembersPageRoute() {
  const { serverKey } = useLocalSearchParams<{ serverKey: string }>();
  return (
    <>
      <Stack.Screen options={{ title: 'Members' }} />
      <MembersPage serverKey={serverKey ?? ''} />
    </>
  );
}
