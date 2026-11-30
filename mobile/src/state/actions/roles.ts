// A server's roles, changed from the Roles pages (phone P4, Task 9).
//
// - Touches on one role go to the server one after another (inTurn), and
//   each is worked out when it is sent, from the role as the store has it
//   then. A permission touch is the role's current set with only that name
//   changed (`permissionSetWith`), so bits the page doesn't show
//   (`ADMINISTRATOR`, bits this build has no name for) go back as they came.
// - Each call sends only the fields that change (`RoleChangesRecord`):
//   fields left out stay as the server has them, so someone else's edit to
//   another field isn't undone.
// - A saved change (an edit, a delete, a new order) is written into the
//   store at once, as the events the server sends after it will say, so
//   the next touch starts from it even before those events arrive.
// - The server decides: its refusal is the returned promise's error, and
//   nothing is written.
import { permissionNames, permissionSetWith, type RoleChangesRecord, type RoleRecord, type ServerSnapshot } from '@opencord/core-native';

import { getCore } from '@/core';
import { useAppStore } from '@/state/store';

import { inTurn } from './inTurn';

/** What a new role starts as: the desktop's `createRole(name: 'New role')`, colour 0 and no permissions. */
export const NEW_ROLE = { name: 'New role', color: 0, permissions: { bits: '0' }, hoist: false, mentionable: false, maxUploadBytes: undefined } as const;

function roleOf(serverKey: string, roleId: string): RoleRecord | undefined {
  return useAppStore.getState().servers[serverKey]?.snapshot?.roles.find((role) => role.id === roleId);
}

/** The store's role `roleId` as `change` leaves it, or added when it isn't there. */
function writeRole(serverKey: string, roleId: string, change: (role: RoleRecord | undefined) => RoleRecord | undefined): void {
  useAppStore.setState((state) => {
    const server = state.servers[serverKey];
    const snapshot = server?.snapshot;
    if (!server || !snapshot) return state;
    const current = snapshot.roles.find((role) => role.id === roleId);
    const next = change(current);
    if (!next) return state;
    const roles = current ? snapshot.roles.map((role) => (role.id === roleId ? next : role)) : [...snapshot.roles, next];
    return { servers: { ...state.servers, [serverKey]: { ...server, snapshot: { ...snapshot, roles } } } };
  });
}

/** `role` with `changes` applied as the server applies them: 0 removes the role's own limit. */
function applied(role: RoleRecord, changes: RoleChangesRecord): RoleRecord {
  return {
    ...role,
    name: changes.name ?? role.name,
    color: changes.color ?? role.color,
    permissions: changes.permissions ?? role.permissions,
    hoist: changes.hoist ?? role.hoist,
    mentionable: changes.mentionable ?? role.mentionable,
    maxUploadBytes: changes.maxUploadBytes === undefined ? role.maxUploadBytes : changes.maxUploadBytes === 0 ? undefined : changes.maxUploadBytes,
  };
}

/** `changes` without the fields that already hold on `role`. */
function onlyChanged(role: RoleRecord, changes: RoleChangesRecord): RoleChangesRecord {
  const out: RoleChangesRecord = {};
  if (changes.name !== undefined && changes.name !== role.name) out.name = changes.name;
  if (changes.color !== undefined && changes.color !== role.color) out.color = changes.color;
  if (changes.permissions !== undefined && changes.permissions.bits !== role.permissions.bits) out.permissions = changes.permissions;
  if (changes.hoist !== undefined && changes.hoist !== role.hoist) out.hoist = changes.hoist;
  if (changes.mentionable !== undefined && changes.mentionable !== role.mentionable) out.mentionable = changes.mentionable;
  if (changes.maxUploadBytes !== undefined && changes.maxUploadBytes !== (role.maxUploadBytes ?? 0)) out.maxUploadBytes = changes.maxUploadBytes;
  return out;
}

function inRoleTurn(serverKey: string, roleId: string, work: () => Promise<void>): Promise<void> {
  return inTurn(`role\n${serverKey}\n${roleId}`, work);
}

async function updateNow(serverKey: string, roleId: string, make: (role: RoleRecord) => RoleChangesRecord): Promise<void> {
  const role = roleOf(serverKey, roleId);
  // Deleted meanwhile: there is nothing left to change.
  if (!role) return;
  const changes = onlyChanged(role, make(role));
  if (Object.keys(changes).length === 0) return;
  await getCore().updateRole(serverKey, roleId, changes);
  writeRole(serverKey, roleId, (current) => (current ? applied(current, changes) : undefined));
}

/** Saves the fields given (name, colour, display, mention, upload limit); a field already so isn't sent. */
export function updateRoleFields(serverKey: string, roleId: string, changes: Omit<RoleChangesRecord, 'permissions'>): Promise<void> {
  return inRoleTurn(serverKey, roleId, () => updateNow(serverKey, roleId, () => changes));
}

/** Turns the permission `name` on or off for the role, keeping every other bit it has. */
export function setRolePermission(serverKey: string, roleId: string, name: string, on: boolean): Promise<void> {
  return inRoleTurn(serverKey, roleId, () =>
    updateNow(serverKey, roleId, (role) => {
      if (permissionNames(role.permissions).includes(name) === on) return {};
      return { permissions: permissionSetWith(role.permissions, on ? [name] : [], on ? [] : [name]) };
    }),
  );
}

/** Makes a `New role` and puts it in the store, so its page can open on it at once. */
export async function createRole(serverKey: string): Promise<RoleRecord> {
  const role = await getCore().createRole(
    serverKey,
    NEW_ROLE.name,
    NEW_ROLE.color,
    NEW_ROLE.permissions,
    NEW_ROLE.hoist,
    NEW_ROLE.mentionable,
    NEW_ROLE.maxUploadBytes,
  );
  // Its RoleUpserted may already be in: that one is as new.
  writeRole(serverKey, role.id, (current) => current ?? role);
  return role;
}

/** The store's snapshot of `serverKey` with `change` applied to it. */
function writeSnapshot(serverKey: string, change: (snapshot: ServerSnapshot) => Partial<ServerSnapshot>): void {
  useAppStore.setState((state) => {
    const server = state.servers[serverKey];
    const snapshot = server?.snapshot;
    if (!server || !snapshot) return state;
    return { servers: { ...state.servers, [serverKey]: { ...server, snapshot: { ...snapshot, ...change(snapshot) } } } };
  });
}

/** Deletes the role; it leaves the store, and every member loses it, as its RoleDeleted will say. */
export function deleteRole(serverKey: string, roleId: string): Promise<void> {
  return inRoleTurn(serverKey, roleId, async () => {
    await getCore().deleteRole(serverKey, roleId);
    writeSnapshot(serverKey, (snapshot) => ({
      roles: snapshot.roles.filter((role) => role.id !== roleId),
      members: snapshot.members.map((member) => (member.roleIds.includes(roleId) ? { ...member, roleIds: member.roleIds.filter((id) => id !== roleId) } : member)),
    }));
  });
}

/**
 * Gives the roles listed (lowest first) the positions they hold among
 * themselves, in that order, as the server does; then writes them into the
 * store so the list shows the new order before the RoleUpserted events
 * arrive, and a drag right after starts from it. Written again by those
 * events, it comes out the same.
 */
export async function reorderRoles(serverKey: string, roleIdsLowestFirst: string[]): Promise<void> {
  await getCore().reorderRoles(serverKey, roleIdsLowestFirst);
  writeSnapshot(serverKey, (snapshot) => {
    const listed = roleIdsLowestFirst.flatMap((id) => snapshot.roles.filter((role) => role.id === id));
    const held = listed.map((role) => role.position).sort((a, b) => a - b);
    const positions = new Map(listed.map((role, index) => [role.id, held[index] ?? role.position]));
    return { roles: snapshot.roles.map((role) => (positions.has(role.id) ? { ...role, position: positions.get(role.id) ?? role.position } : role)) };
  });
}
