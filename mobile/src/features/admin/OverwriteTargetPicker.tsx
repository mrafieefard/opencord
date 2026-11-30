// Add role or member (desktop: channel_editor.dart's `_TargetPicker`):
// searches the roles and members with no permissions of their own here
// yet, roles highest first, then members by name. A pick opens that one in
// place of the picker; nothing is saved until a permission is set there.
import { OverwriteTarget } from '@opencord/core-native';
import { router } from 'expo-router';
import { useMemo, useState } from 'react';
import { StyleSheet, View } from 'react-native';

import { EmptyState, SearchField, SettingsList, SettingsRow, SettingsSection, space, Text } from '@/ui';

import { hasOverwrite, memberDisplayName, targetRoute, useChannelPermissionsData } from './channelPermissionsData';
import type { OverwriteTargetRef } from './overwrites';

interface Candidate {
  target: OverwriteTargetRef;
  name: string;
}

export interface OverwriteTargetPickerProps {
  serverKey: string;
  channelId: string;
}

export function OverwriteTargetPicker({ serverKey, channelId }: OverwriteTargetPickerProps) {
  const data = useChannelPermissionsData(serverKey, channelId);
  const [query, setQuery] = useState('');

  const candidates = useMemo(() => {
    if (!data) return null;
    const { channel, everyoneRoleId } = data;
    const roles: Candidate[] = data.roles
      .filter((role) => role.id !== everyoneRoleId)
      .map((role) => ({ target: { kind: OverwriteTarget.Role, id: role.id }, name: role.name }))
      .filter(({ target }) => !hasOverwrite(channel, target));
    const members: Candidate[] = data.members
      .map((member) => ({ target: { kind: OverwriteTarget.Member, id: member.user.id }, name: memberDisplayName(member) }))
      .filter(({ target }) => !hasOverwrite(channel, target))
      .sort((a, b) => a.name.toLowerCase().localeCompare(b.name.toLowerCase()));
    return { roles, members };
  }, [data]);

  if (!data || !candidates) return <EmptyState title="That's gone. It may have been deleted." />;
  const text = query.trim().toLowerCase();
  const matches = (candidate: Candidate) => candidate.name.toLowerCase().includes(text);
  const roles = candidates.roles.filter(matches);
  const members = candidates.members.filter(matches);
  const pick = (candidate: Candidate) => router.replace(targetRoute(serverKey, channelId, candidate.target));

  return (
    <SettingsList>
      <View style={styles.search}>
        <SearchField value={query} onChangeText={setQuery} placeholder="Search roles and members" autoFocus />
      </View>
      {roles.length > 0 && (
        <SettingsSection title="Roles">
          {roles.map((candidate) => (
            <SettingsRow key={candidate.target.id} kind="link" label={candidate.name} onPress={() => pick(candidate)} />
          ))}
        </SettingsSection>
      )}
      {members.length > 0 && (
        <SettingsSection title="Members">
          {members.map((candidate) => (
            <SettingsRow key={candidate.target.id} kind="link" label={candidate.name} onPress={() => pick(candidate)} />
          ))}
        </SettingsSection>
      )}
      {roles.length === 0 && members.length === 0 && (
        <Text variant="callout" color="textMuted" style={styles.empty}>
          {text === '' ? 'Every role and member already has its own permissions here.' : 'No role or member matches.'}
        </Text>
      )}
    </SettingsList>
  );
}

const styles = StyleSheet.create({
  search: { paddingHorizontal: space.lg, paddingTop: space.md },
  empty: { paddingHorizontal: space.xxl, paddingTop: space.xxl, textAlign: 'center' },
});
