// What the user may do with roles: a port of the desktop's `RoleRules` and
// `PermissionContext` (app/lib/features/settings/server/roles_page.dart,
// app/lib/core/model/permissions.dart). Whom they outrank comes from their
// member record's roles; what they may grant is every bit their roles hold,
// read as names through the facade (`permissionNames`), never as numbers.
// The server re-checks both; its refusal is a toast with its words.
import { permissionNames, type MemberRecord, type RoleRecord, type ServerSnapshot } from '@opencord/core-native';

import { allPermissions } from './permissionInfo';

const ADMINISTRATOR = 'ADMINISTRATOR';

/** Where the user stands among the roles. */
export interface RoleRank {
  isOwner: boolean;
  /** Their highest role's position; 0 (@everyone) without roles. */
  highest: number;
  /** Whether the server lets them manage roles at all (Manage roles, or Administrator). */
  manageRoles: boolean;
  /** Every permission's name they may grant or take away; all of them for the owner and administrators. */
  held: ReadonlySet<string>;
}

function selfMember(snapshot: ServerSnapshot): MemberRecord | undefined {
  return snapshot.members.find((member) => member.user.id === snapshot.selfUser.id);
}

export function roleRank(snapshot: ServerSnapshot): RoleRank {
  const isOwner = snapshot.ownerId === snapshot.selfUser.id;
  const ids = selfMember(snapshot)?.roleIds ?? [];
  const mine = snapshot.roles.filter((role) => ids.includes(role.id) && role.id !== snapshot.everyoneRoleId);
  const highest = mine.reduce((top, role) => Math.max(top, role.position), 0);
  const everyone = snapshot.roles.find((role) => role.id === snapshot.everyoneRoleId);
  const names = new Set<string>();
  for (const role of everyone ? [everyone, ...mine] : mine) for (const name of permissionNames(role.permissions)) names.add(name);
  const held = isOwner || names.has(ADMINISTRATOR) ? new Set(allPermissions.map((permission) => permission.name)) : names;
  return { isOwner, highest, manageRoles: Boolean(snapshot.serverAccess.manageRoles), held };
}

/** The desktop's `canManage`: not a plugin's, Manage roles, and below the user's own (the owner is above every role). @everyone included. */
export function canManageRole(rank: RoleRank, role: RoleRecord): boolean {
  if (role.pluginId !== undefined) return false;
  if (!rank.manageRoles) return false;
  return rank.isOwner || role.position < rank.highest;
}

/** The desktop's `canChange`: turning a permission on or off both need holding it, as the server checks every bit that changes. */
export function canChangePermission(rank: RoleRank, name: string): boolean {
  return rank.held.has(name);
}

/** How many members have the role; everyone has @everyone. */
export function roleMemberCount(snapshot: ServerSnapshot, role: RoleRecord): number {
  if (role.id === snapshot.everyoneRoleId) return snapshot.members.length;
  return snapshot.members.filter((member) => member.roleIds.includes(role.id)).length;
}

/** The desktop's `countLabel`: digits in groups of three. */
export function countLabel(count: number): string {
  const digits = String(Math.abs(count)).replace(/\B(?=(\d{3})+(?!\d))/g, ',');
  return count < 0 ? `-${digits}` : digits;
}

/**
 * `roles` (highest first) with the ones in `order` (the ids of the roles
 * the user may move, highest first) in that order; the roles they may not
 * move keep their places (the desktop's `_ordered`). A role gone since is
 * left out; one not in `order` keeps its turn after those that are.
 */
export function orderedRoles(roles: readonly RoleRecord[], movable: readonly RoleRecord[], order: readonly string[] | null): RoleRecord[] {
  if (order === null) return [...roles];
  const byId = new Map(movable.map((role) => [role.id, role]));
  const moved = [
    ...order.flatMap((id) => {
      const role = byId.get(id);
      return role ? [role] : [];
    }),
    ...movable.filter((role) => !order.includes(role.id)),
  ];
  let next = 0;
  return roles.map((role) => {
    if (!byId.has(role.id)) return role;
    const placed = moved[next] ?? role;
    next += 1;
    return placed;
  });
}

/**
 * The movable roles' order (highest first) after the one at `from` in
 * `roles` (highest first) is dropped at `to` there: only the roles the user
 * may move change places, as on the desktop (`onReorderItem` and `_move`).
 * Null when nothing moved.
 */
export function dropOrder(roles: readonly RoleRecord[], movableIds: ReadonlySet<string>, from: number, to: number): string[] | null {
  const role = roles[from];
  if (!role || !movableIds.has(role.id) || from === to) return null;
  const rest = roles.filter((_, index) => index !== from);
  const before = rest.slice(0, Math.max(0, to)).filter((other) => movableIds.has(other.id)).length;
  const movable = rest.filter((other) => movableIds.has(other.id)).map((other) => other.id);
  movable.splice(Math.min(before, movable.length), 0, role.id);
  const old = roles.filter((other) => movableIds.has(other.id)).map((other) => other.id);
  return movable.every((id, index) => id === old[index]) ? null : movable;
}
