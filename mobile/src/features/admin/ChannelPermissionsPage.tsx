// A channel's overwrites (desktop: the Permissions tab of
// channel_editor.dart): @everyone first, then each role and member with
// permissions of its own here, and Add role or member. A tap opens one.
import { ChannelKind, OverwriteTarget } from '@opencord/core-native';
import { router } from 'expo-router';
import { useMemo } from 'react';

import { EmptyState, SettingsList, SettingsRow, SettingsSection } from '@/ui';

import { CATEGORY_SENTENCE, PermissionsSentence, READ_ONLY_SENTENCE } from './ChannelOverwritePage';
import { hasOverwrite, memberDisplayName, pickerRoute, targetRoute, useChannelPermissionsData } from './channelPermissionsData';
import type { OverwriteTargetRef } from './overwrites';

export interface ChannelPermissionsPageProps {
  serverKey: string;
  channelId: string;
}

export function ChannelPermissionsPage({ serverKey, channelId }: ChannelPermissionsPageProps) {
  const data = useChannelPermissionsData(serverKey, channelId);

  const lists = useMemo(() => {
    if (!data) return null;
    const { channel, everyoneRoleId } = data;
    const roles: { target: OverwriteTargetRef; name: string }[] = [
      { target: { kind: OverwriteTarget.Role, id: everyoneRoleId }, name: data.roles.find((role) => role.id === everyoneRoleId)?.name ?? '@everyone' },
      ...data.roles
        .filter((role) => role.id !== everyoneRoleId)
        .map((role) => ({ target: { kind: OverwriteTarget.Role, id: role.id }, name: role.name }))
        .filter(({ target }) => hasOverwrite(channel, target)),
    ];
    const members = data.members
      .map((member) => ({ target: { kind: OverwriteTarget.Member, id: member.user.id }, name: memberDisplayName(member) }))
      .filter(({ target }) => hasOverwrite(channel, target))
      .sort((a, b) => a.name.toLowerCase().localeCompare(b.name.toLowerCase()));
    return { roles, members };
  }, [data]);

  if (!data || !lists) return <EmptyState title="That's gone. It may have been deleted." />;
  const sentence = [data.channel.kind === ChannelKind.Category ? CATEGORY_SENTENCE : null, data.editable ? null : READ_ONLY_SENTENCE]
    .filter((part) => part !== null)
    .join(' ');

  return (
    <SettingsList>
      {sentence !== '' && <PermissionsSentence text={sentence} />}
      <SettingsSection title="Roles">
        {lists.roles.map(({ target, name }) => (
          <SettingsRow key={target.id} kind="link" label={name} onPress={() => router.push(targetRoute(serverKey, channelId, target))} />
        ))}
      </SettingsSection>
      {lists.members.length > 0 && (
        <SettingsSection title="Members">
          {lists.members.map(({ target, name }) => (
            <SettingsRow key={target.id} kind="link" label={name} onPress={() => router.push(targetRoute(serverKey, channelId, target))} />
          ))}
        </SettingsSection>
      )}
      {data.editable && (
        <SettingsSection>
          <SettingsRow kind="action" label="Add role or member" onPress={() => router.push(pickerRoute(serverKey, channelId))} />
        </SettingsSection>
      )}
    </SettingsList>
  );
}
