// Server settings → Members (desktop: members_page.dart): everyone on the
// server with their roles and when they joined, searched by name. A tap
// opens their profile, where the moderation (roles, kick, ban) is for
// whoever may do it (features/members/MemberModeration.tsx). One list, one
// pass: it holds thousands.
import { FlashList } from '@shopify/flash-list';
import type { MemberRecord, RoleRecord } from '@opencord/core-native';
import { router } from 'expo-router';
import { useMemo, useState } from 'react';
import { StyleSheet, View } from 'react-native';

import { useListEndRoom } from '@/features/voice/callPosition';
import { longDate } from '@/features/servers/formatTime';
import { useImageFile } from '@/features/servers/useImageFile';
import { useAppStore } from '@/state/store';
import { Avatar, EmptyState, Icon, Row, SearchField, Text, space, useTheme } from '@/ui';

import { countLabel } from './roleRules';
import { GONE } from './RolePage';

export const MEMBER_PAGE_ROW_HEIGHT = 64;
const MAX_ROLES_SHOWN = 3;

export function memberRoute(serverKey: string, userId: string) {
  return `/server/${serverKey}/member/${userId}` as const;
}

/** The members whose name (or nickname) holds the query, by name; everyone for an empty query. */
export function filterMembers(members: readonly MemberRecord[], query: string): MemberRecord[] {
  const needle = query.trim().toLowerCase();
  const name = (member: MemberRecord) => member.nickname ?? member.user.displayName;
  return members
    .filter((member) => needle === '' || name(member).toLowerCase().includes(needle) || member.user.displayName.toLowerCase().includes(needle))
    .sort((a, b) => name(a).localeCompare(name(b)));
}

/** The roles as a line: the first few, then how many more; a dash for none (desktop). */
export function rolesLine(roleNames: readonly string[]): string {
  if (roleNames.length === 0) return '—';
  const shown = roleNames.slice(0, MAX_ROLES_SHOWN).join(', ');
  return roleNames.length > MAX_ROLES_SHOWN ? `${shown} +${roleNames.length - MAX_ROLES_SHOWN}` : shown;
}

export function MembersPage({ serverKey }: { serverKey: string }) {
  const snapshot = useAppStore((state) => state.servers[serverKey]?.snapshot);
  const [query, setQuery] = useState('');
  const endRoom = useListEndRoom();
  const members = snapshot?.members;
  const shown = useMemo(() => filterMembers(members ?? [], query), [members, query]);
  const rolesById = useMemo(() => new Map<string, RoleRecord>((snapshot?.roles ?? []).map((role) => [role.id, role])), [snapshot?.roles]);
  const { colors } = useTheme();
  if (!snapshot || !members) return <EmptyState title={GONE} />;

  return (
    <View style={[styles.page, { backgroundColor: colors.chat }]}>
      <View style={styles.search}>
        <SearchField value={query} onChangeText={setQuery} placeholder={`Search ${countLabel(members.length)} members`} />
      </View>
      {shown.length === 0 ? (
        <EmptyState title={`No members match "${query.trim()}".`} />
      ) : (
        <FlashList
          data={shown}
          keyExtractor={(member) => member.user.id}
          contentContainerStyle={{ paddingBottom: endRoom }}
          keyboardShouldPersistTaps="handled"
          renderItem={({ item }) => <MemberLine serverKey={serverKey} member={item} owner={item.user.id === snapshot.ownerId} rolesById={rolesById} everyoneRoleId={snapshot.everyoneRoleId} />}
        />
      )}
    </View>
  );
}

function MemberLine({ serverKey, member, owner, rolesById, everyoneRoleId }: { serverKey: string; member: MemberRecord; owner: boolean; rolesById: ReadonlyMap<string, RoleRecord>; everyoneRoleId: string }) {
  const file = useImageFile(serverKey, member.user.avatarHash);
  const name = member.nickname ?? member.user.displayName;
  const roleNames = member.roleIds
    .filter((id) => id !== everyoneRoleId)
    .flatMap((id) => {
      const role = rolesById.get(id);
      return role ? [role] : [];
    })
    .sort((a, b) => b.position - a.position)
    .map((role) => role.name);
  const joined = member.joinedAtMs > 0 ? `Joined ${longDate(member.joinedAtMs)}` : null;
  return (
    <Row accessibilityLabel={name} height={MEMBER_PAGE_ROW_HEIGHT} onPress={() => router.push(memberRoute(serverKey, member.user.id))} style={styles.row}>
      <Avatar name={name} file={file} size={36} />
      <View style={styles.text}>
        <View style={styles.nameLine}>
          <Text variant="body" numberOfLines={1} style={styles.name}>
            {name}
          </Text>
          {owner && <Icon name="starFill" size={14} color="textMuted" />}
        </View>
        <Text variant="footnote" color="textMuted" numberOfLines={1}>
          {[rolesLine(roleNames), joined].filter((part) => part !== null).join(' · ')}
        </Text>
      </View>
    </Row>
  );
}

const styles = StyleSheet.create({
  page: { flex: 1 },
  search: { paddingHorizontal: space.lg, paddingVertical: space.sm },
  row: { paddingHorizontal: space.lg },
  // Row draws its children in a line without a gap: the room before the name is the name's own.
  text: { flex: 1, marginLeft: space.md },
  nameLine: { flexDirection: 'row', alignItems: 'center', gap: space.xs },
  name: { flexShrink: 1 },
});
