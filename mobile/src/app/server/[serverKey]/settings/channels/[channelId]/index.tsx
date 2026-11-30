// One channel or category (phone P4, Task 7); its title is its name as the store has it.
import { Stack, useLocalSearchParams } from 'expo-router';

import { ChannelEditorPage } from '@/features/admin/ChannelEditorPage';
import { useAppStore } from '@/state/store';

export default function ChannelRoute() {
  const { serverKey, channelId } = useLocalSearchParams<{ serverKey: string; channelId: string }>();
  const name = useAppStore((state) => state.servers[serverKey ?? '']?.snapshot?.channels.find((channel) => channel.id === channelId)?.name);
  return (
    <>
      <Stack.Screen options={{ title: name ?? '' }} />
      <ChannelEditorPage serverKey={serverKey ?? ''} channelId={channelId ?? ''} />
    </>
  );
}
