// Make a sound from an audio file already opened as a draft (phone P4, Task 11): `?draft=<id>`.
import { Stack, useLocalSearchParams } from 'expo-router';

import { TrimPage } from '@/features/admin/TrimPage';

export default function NewSoundRoute() {
  const { serverKey, draft } = useLocalSearchParams<{ serverKey: string; draft?: string }>();
  return (
    <>
      <Stack.Screen options={{ title: 'Upload sound' }} />
      <TrimPage serverKey={serverKey ?? ''} draftId={Number(draft)} />
    </>
  );
}
