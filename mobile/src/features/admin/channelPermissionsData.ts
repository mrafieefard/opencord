// What a channel's Permissions pages read from the store: the live channel
// (so a ChannelUpserted from anyone redraws them), its roles and members
// for names, and the route each target opens.
import { ChannelKind, OverwriteTarget, type ChannelRecord, type MemberRecord, type RoleRecord } from '@opencord/core-native';
import type { Href } from 'expo-router';
import { useMemo } from 'react';

import { useRoles } from '@/state/selectors';
import { useAppStore } from '@/state/store';

import { findOverwrite, mayEditOverwrites, type OverwriteTargetRef } from './overwrites';

const NO_MEMBERS: MemberRecord[] = [];

export interface ChannelPermissionsData {
  channel: ChannelRecord;
  everyoneRoleId: string;
  /** Highest first, as the desktop lists them. */
  roles: RoleRecord[];
  members: MemberRecord[];
  /** Whether the user may change these, by Manage roles or Administrator on the server (overwrites.ts). */
  editable: boolean;
}

export function useChannelPermissionsData(serverKey: string, channelId: string): ChannelPermissionsData | null {
  const channel = useAppStore((state) => state.servers[serverKey]?.snapshot?.channels.find((entry) => entry.id === channelId));
  const everyoneRoleId = useAppStore((state) => state.servers[serverKey]?.snapshot?.everyoneRoleId);
  const access = useAppStore((state) => state.servers[serverKey]?.snapshot?.serverAccess);
  const members = useAppStore((state) => state.servers[serverKey]?.snapshot?.members) ?? NO_MEMBERS;
  const roles = useRoles(serverKey);
  return useMemo(() => {
    if (!channel || everyoneRoleId === undefined) return null;
    return { channel, everyoneRoleId, roles, members, editable: mayEditOverwrites(access) };
  }, [access, channel, everyoneRoleId, members, roles]);
}

/** The route parameter for a kind, and back. */
export type TargetKindParam = 'role' | 'member';

export function kindParam(kind: OverwriteTarget): TargetKindParam {
  return kind === OverwriteTarget.Role ? 'role' : 'member';
}

export function targetOfParams(kind: string | undefined, id: string | undefined): OverwriteTargetRef | null {
  if (!id) return null;
  if (kind === 'role') return { kind: OverwriteTarget.Role, id };
  if (kind === 'member') return { kind: OverwriteTarget.Member, id };
  return null;
}

export function memberDisplayName(member: MemberRecord): string {
  return member.nickname ?? member.user.displayName;
}

/** The target's name as the desktop writes it: a role gone is `Deleted role`. */
export function targetName(data: Pick<ChannelPermissionsData, 'roles' | 'members'>, target: OverwriteTargetRef): string {
  if (target.kind === OverwriteTarget.Role) return data.roles.find((role) => role.id === target.id)?.name ?? 'Deleted role';
  const member = data.members.find((entry) => entry.user.id === target.id);
  return member ? memberDisplayName(member) : 'Someone';
}

/** The channel as the desktop names it in a question: `#general`, a category bare. */
export function channelLabel(channel: ChannelRecord): string {
  return channel.kind === ChannelKind.Category ? channel.name : `#${channel.name}`;
}

export function hasOverwrite(channel: ChannelRecord, target: OverwriteTargetRef): boolean {
  return findOverwrite(channel.overwrites, target) !== undefined;
}

export function permissionsRoute(serverKey: string, channelId: string): Href {
  return `/server/${serverKey}/settings/channels/${channelId}/permissions`;
}

export function targetRoute(serverKey: string, channelId: string, target: OverwriteTargetRef): Href {
  return `/server/${serverKey}/settings/channels/${channelId}/permissions/${kindParam(target.kind)}/${target.id}`;
}

export function pickerRoute(serverKey: string, channelId: string): Href {
  return `/server/${serverKey}/settings/channels/${channelId}/permissions/add`;
}
