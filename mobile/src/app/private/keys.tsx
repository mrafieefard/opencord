import { useLocalSearchParams } from 'expo-router';

import { EncryptionSheet } from '@/features/private/EncryptionSheet';

/** The words sheet: `?peer=…&newKeys=1` for a chat, `?device=…` for one of your devices. */
export default function KeysRoute() {
  const { peer, newKeys, device } = useLocalSearchParams<{ peer?: string; newKeys?: string; device?: string }>();
  return <EncryptionSheet target={device ? { device } : { peer: peer ?? '', newKeys: newKeys === '1' }} />;
}
