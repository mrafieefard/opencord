import { useLocalSearchParams } from 'expo-router';

import { StreamPage } from '@/features/voice/StreamPage';

export default function StreamRoute() {
  const { serverKey, streamKey } = useLocalSearchParams<{ serverKey: string; streamKey: string }>();
  return <StreamPage serverKey={serverKey ?? ''} streamKey={streamKey ?? ''} />;
}
