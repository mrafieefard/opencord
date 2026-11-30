// One role's or member's permissions in a channel (phone P4, Task 8);
// `kind` is `role` or `member`.
import { Stack, useLocalSearchParams } from 'expo-router';

import { ChannelOverwritePage } from '@/features/admin/ChannelOverwritePage';
import { targetName, targetOfParams, useChannelPermissionsData } from '@/features/admin/channelPermissionsData';
import { EmptyState } from '@/ui';

export default function ChannelOverwriteRoute() {
  const { serverKey, channelId, kind, targetId } = useLocalSearchParams<{ serverKey: string; channelId: string; kind: string; targetId: string }>();
  const target = targetOfParams(kind, targetId);
  const data = useChannelPermissionsData(serverKey ?? '', channelId ?? '');
  if (!target) return <EmptyState title="That's gone. It may have been deleted." />;
  return (
    <>
      <Stack.Screen options={{ title: data ? targetName(data, target) : '' }} />
      <ChannelOverwritePage serverKey={serverKey ?? ''} channelId={channelId ?? ''} target={target} />
    </>
  );
}
