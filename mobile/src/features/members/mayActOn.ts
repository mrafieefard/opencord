// What the user may do to another member: a port of the desktop's `_may`
// (app/lib/features/members/member_actions.dart) for the three actions that
// change a member on the server: kick, ban and roles. P5 adds the voice
// actions to this same function.
//
// Each needs the permission, and the member must be someone else, not the
// owner, and below the user's own highest role (the owner is above everyone).
// The server checks all of it again; its refusal is a toast with its words.
import { permissionNames, type MemberRecord, type RoleRecord, type ServerSnapshot } from '@opencord/core-native';

export interface ActorContext {
  id: string;
  isOwner: boolean;
  /** Their highest role's position; 0 without roles. */
  highestPosition: number;
  kickMembers: boolean;
  banMembers: boolean;
  manageRoles: boolean;
}

export interface MemberContext {
  id: string;
  isOwner: boolean;
  highestPosition: number;
}

export interface MayActOn {
  kick: boolean;
  ban: boolean;
  roles: boolean;
}

export function mayActOn(actor: ActorContext, member: MemberContext): MayActOn {
  // Never on yourself, never on the owner.
  if (member.id === actor.id || member.isOwner) return { kick: false, ban: false, roles: false };
  // The owner outranks everyone else; anyone else only members whose highest role is lower.
  const outranks = actor.isOwner || actor.highestPosition > member.highestPosition;
  return {
    kick: outranks && actor.kickMembers,
    ban: outranks && actor.banMembers,
    roles: outranks && actor.manageRoles,
  };
}

/** The highest position among the member's roles, not counting @everyone; 0 without any. */
function highestOf(snapshot: ServerSnapshot, member: MemberRecord | undefined): number {
  if (!member) return 0;
  return snapshot.roles
    .filter((role) => member.roleIds.includes(role.id) && role.id !== snapshot.everyoneRoleId)
    .reduce((top, role) => Math.max(top, role.position), 0);
}

export function actorOf(snapshot: ServerSnapshot): ActorContext {
  const id = snapshot.selfUser.id;
  const access = snapshot.serverAccess;
  return {
    id,
    isOwner: snapshot.ownerId === id,
    highestPosition: highestOf(snapshot, snapshot.members.find((member) => member.user.id === id)),
    kickMembers: Boolean(access.kickMembers),
    banMembers: Boolean(access.banMembers),
    manageRoles: Boolean(access.manageRoles),
  };
}

export function memberContextOf(snapshot: ServerSnapshot, userId: string): MemberContext {
  return { id: userId, isOwner: snapshot.ownerId === userId, highestPosition: highestOf(snapshot, snapshot.members.find((member) => member.user.id === userId)) };
}

/** The roles the user can hand out or take away, highest first (desktop `manageableRoles`): below their own, not @everyone, not a plugin's. */
export function assignableRoles(snapshot: ServerSnapshot, actor: ActorContext): RoleRecord[] {
  if (!actor.manageRoles) return [];
  return [...snapshot.roles]
    .filter((role) => role.id !== snapshot.everyoneRoleId && role.pluginId === undefined && (actor.isOwner || role.position < actor.highestPosition))
    .sort((a, b) => b.position - a.position);
}

/**
 * Giving a role also needs every permission it carries (the server's rule,
 * protocol AddMemberRole); the owner and administrators hold them all.
 * `held` is every permission name the user holds (roleRules.roleRank).
 */
export function mayGrantRole(role: RoleRecord, held: ReadonlySet<string>): boolean {
  return permissionNames(role.permissions).every((name) => held.has(name));
}
