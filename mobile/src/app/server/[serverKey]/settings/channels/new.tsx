// Make a channel or a category (phone P4, Task 7): `?kind=channel` or `?kind=category`.
import { Stack, useLocalSearchParams } from 'expo-router';

import { CreateChannelPage } from '@/features/admin/CreateChannelPage';

export default function NewChannelRoute() {
  const { serverKey, kind } = useLocalSearchParams<{ serverKey: string; kind?: string }>();
  const category = kind === 'category';
  return (
    <>
      <Stack.Screen options={{ title: category ? 'Create category' : 'Create channel' }} />
      <CreateChannelPage serverKey={serverKey ?? ''} kind={category ? 'category' : 'channel'} />
    </>
  );
}
