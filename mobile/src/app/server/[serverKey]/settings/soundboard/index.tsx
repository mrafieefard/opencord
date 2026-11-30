// The soundboard's settings and sounds (phone P4, Task 11).
import { Stack, useLocalSearchParams } from 'expo-router';

import { SoundboardPage } from '@/features/admin/SoundboardPage';

export default function SoundboardRoute() {
  const { serverKey } = useLocalSearchParams<{ serverKey: string }>();
  return (
    <>
      <Stack.Screen options={{ title: 'Soundboard' }} />
      <SoundboardPage serverKey={serverKey ?? ''} />
    </>
  );
}
