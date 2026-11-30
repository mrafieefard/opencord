// A server's roles (desktop: roles_page.dart's list): highest first, each
// with its colour and member count, @everyone at the bottom on its own; a
// tap opens one. Roles below the user's own (all of them for the owner)
// have a handle and are put in order by dragging it: one `reorder_roles`
// when the finger lifts, with those roles in their new order, lowest
// first. The roles the user may not move keep their places. Until the
// server answers the list shows the new order; a refusal is a toast with
// the server's words and the list as it was.
import { refusalSentence, report } from '@/core';
import { router, type Href } from 'expo-router';
import { useMemo, useRef, useState } from 'react';
import { Platform, StyleSheet, View } from 'react-native';
import type { RoleRecord, ServerSnapshot } from '@opencord/core-native';

import { createRole, reorderRoles } from '@/state/actions/roles';
import { useRoles } from '@/state/selectors';
import { useAppStore } from '@/state/store';
import { DragList, EmptyState, Icon, Row, SettingsList, SettingsRow, SettingsSection, space, Text, useTheme } from '@/ui';

import { roleColorHex } from './roleColors';
import { canManageRole, countLabel, dropOrder, orderedRoles, roleMemberCount, roleRank } from './roleRules';
import { useLive } from './useLive';

/** A role row's height: the list counts a drag in rows. */
export const ROLE_ROW_HEIGHT = 52;

export function rolesRoute(serverKey: string): Href {
  return `/server/${serverKey}/settings/roles`;
}

export function roleRoute(serverKey: string, roleId: string): Href {
  return `/server/${serverKey}/settings/roles/${roleId}`;
}

export function RolesPage({ serverKey }: { serverKey: string }) {
  const snapshot = useAppStore((state) => state.servers[serverKey]?.snapshot);
  const sorted = useRoles(serverKey);
  // The movable roles' order (highest first) while its reorder is on its way.
  const [order, setOrder] = useState<string[] | null>(null);
  const drops = useRef(0);
  const [dragging, setDragging] = useState(false);
  const live = useLive();
  const [creating, setCreating] = useState(false);

  const list = useMemo(() => {
    if (!snapshot) return null;
    const rank = roleRank(snapshot);
    const everyone = sorted.find((role) => role.id === snapshot.everyoneRoleId);
    const saved = sorted.filter((role) => role.id !== snapshot.everyoneRoleId);
    const movable = saved.filter((role) => canManageRole(rank, role));
    return { rank, everyone, roles: orderedRoles(saved, movable, order), movableIds: new Set(movable.map((role) => role.id)) };
  }, [order, snapshot, sorted]);

  if (!snapshot || !list) return <EmptyState title="That's gone. It may have been deleted." />;
  const { roles, movableIds, everyone, rank } = list;

  const drop = (key: string, to: number) => {
    const next = dropOrder(roles, movableIds, roles.findIndex((role) => role.id === key), to);
    if (next === null) return;
    drops.current += 1;
    const mine = drops.current;
    setOrder(next);
    report(
      reorderRoles(serverKey, [...next].reverse()).finally(() => {
        // A later drop keeps its own order shown.
        if (drops.current === mine) setOrder(null);
      }),
      'reorder roles',
      refusalSentence,
    );
  };

  const create = () => {
    setCreating(true);
    report(
      createRole(serverKey)
        .then((role) => {
          if (live.current) router.push(roleRoute(serverKey, role.id));
        })
        .finally(() => setCreating(false)),
      'create role',
      refusalSentence,
    );
  };

  return (
    <SettingsList scrollEnabled={!dragging}>
      <SettingsSection>
        <SettingsRow kind="action" label="Create role" onPress={create} disabled={creating || !rank.manageRoles} />
      </SettingsSection>
      {roles.length > 0 && (
        <SettingsSection>
          <DragList
            items={roles}
            keyOf={(role) => role.id}
            rowHeight={ROLE_ROW_HEIGHT}
            canDrag={(role) => movableIds.has(role.id)}
            renderRow={(role) => <RoleRow serverKey={serverKey} snapshot={snapshot} role={role} />}
            onDrop={drop}
            onDragging={setDragging}
            handleLabel={(role) => `Move ${role.name}`}
            dividerInset={Platform.OS === 'ios' ? space.lg : undefined}
          />
        </SettingsSection>
      )}
      {everyone && (
        <SettingsSection>
          <RoleRow serverKey={serverKey} snapshot={snapshot} role={everyone} />
        </SettingsSection>
      )}
    </SettingsList>
  );
}

function RoleRow({ serverKey, snapshot, role }: { serverKey: string; snapshot: ServerSnapshot; role: RoleRecord }) {
  const { colors } = useTheme();
  const count = countLabel(roleMemberCount(snapshot, role));
  const hex = roleColorHex(role.color);
  return (
    <Row
      accessibilityLabel={`${role.name}, ${count} members`}
      height={ROLE_ROW_HEIGHT}
      onPress={() => router.push(roleRoute(serverKey, role.id))}
      style={styles.row}
    >
      <View testID={`role-dot-${role.id}`} style={[styles.dot, hex ? { backgroundColor: hex } : { borderColor: colors.textMuted, borderWidth: StyleSheet.hairlineWidth * 2 }]} />
      <Text variant="body" numberOfLines={1} style={styles.name}>
        {role.name}
      </Text>
      {role.pluginId !== undefined && <Icon name="lock" size={14} color="textMuted" />}
      <Text variant="body" color="textMuted" tabular>
        {count}
      </Text>
    </Row>
  );
}

const styles = StyleSheet.create({
  row: { paddingHorizontal: space.lg },
  dot: { width: 12, height: 12, borderRadius: 6, marginRight: space.md },
  name: { flex: 1, marginRight: space.sm },
});
