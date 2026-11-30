// One sound (phone P4, Task 11); its title is its name as the store has it.
import { Stack, useLocalSearchParams } from 'expo-router';

import { SoundEditPage } from '@/features/admin/SoundEditPage';
import { useAppStore } from '@/state/store';

export default function SoundRoute() {
  const { serverKey, soundId } = useLocalSearchParams<{ serverKey: string; soundId: string }>();
  const name = useAppStore((state) => state.servers[serverKey ?? '']?.snapshot?.soundboardSounds.find((sound) => sound.id === soundId)?.name);
  return (
    <>
      <Stack.Screen options={{ title: name ?? '' }} />
      <SoundEditPage serverKey={serverKey ?? ''} soundId={soundId ?? ''} />
    </>
  );
}
