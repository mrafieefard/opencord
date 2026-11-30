// Invites (phone P4, Task 10).
import { Stack, useLocalSearchParams } from 'expo-router';

import { InvitesPage } from '@/features/admin/InvitesPage';

export default function InvitesPageRoute() {
  const { serverKey } = useLocalSearchParams<{ serverKey: string }>();
  return (
    <>
      <Stack.Screen options={{ title: 'Invites' }} />
      <InvitesPage serverKey={serverKey ?? ''} />
    </>
  );
}
