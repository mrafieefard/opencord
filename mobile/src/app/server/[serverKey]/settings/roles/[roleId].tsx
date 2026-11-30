// One role (phone P4, Task 9); its title is the role's name as the store has it.
import { Stack, useLocalSearchParams } from 'expo-router';

import { RolePage } from '@/features/admin/RolePage';
import { useAppStore } from '@/state/store';

export default function RoleRoute() {
  const { serverKey, roleId } = useLocalSearchParams<{ serverKey: string; roleId: string }>();
  const name = useAppStore((state) => state.servers[serverKey ?? '']?.snapshot?.roles.find((role) => role.id === roleId)?.name);
  return (
    <>
      <Stack.Screen options={{ title: name ?? '' }} />
      <RolePage serverKey={serverKey ?? ''} roleId={roleId ?? ''} />
    </>
  );
}
