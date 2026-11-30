// Voice & video (phone P4, Task 5).
import { Stack, useLocalSearchParams } from 'expo-router';

import { VoicePage } from '@/features/admin/VoicePage';

export default function VoicePageRoute() {
  const { serverKey } = useLocalSearchParams<{ serverKey: string }>();
  return (
    <>
      <Stack.Screen options={{ title: 'Voice & video' }} />
      <VoicePage serverKey={serverKey ?? ''} />
    </>
  );
}
