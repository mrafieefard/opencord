// What the user may do to another member: a port of the desktop's `_may`
// (app/lib/features/members/member_actions.dart) for the three actions that
// change a member on the server: kick, ban and roles. The voice actions
// (P5) are `mayActInVoice`, in this file: the same rank rules, with the
// permission read in the member's own channel.
//
// Each needs the permission, and the member must be someone else, not the
// owner, and below the user's own highest role (the owner is above everyone).
// The server checks all of it again; its refusal is a toast with its words.
import { ChannelKind, permissionNames, type MemberRecord, type RoleRecord, type ServerSnapshot } from '@opencord/core-native';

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


/** What the voice actions need to know, from the snapshot (`voiceInputsOf`). */
export interface VoiceInputs {
  voiceEnabled: boolean;
  /** The voice channel the member is in; none when they aren't in one. */
  channelId: string | undefined;
  /** The user's voice moderation permissions in that channel, overwrites included. */
  here: { muteMembers: boolean; deafenMembers: boolean; moveMembers: boolean } | undefined;
  /** The voice channels the user may move people into (Move members there), by position, not the member's own. */
  moveTargets: string[];
  /** Manage music, across the server. */
  musicManage: boolean;
}

export interface MayActInVoice {
  serverMute: boolean;
  serverDeafen: boolean;
  /** The channel ids to offer; empty hides `Move to`. */
  move: string[];
  disconnect: boolean;
  blockFromMusic: boolean;
}

const NONE: MayActInVoice = { serverMute: false, serverDeafen: false, move: [], disconnect: false, blockFromMusic: false };

/**
 * The voice branches of the desktop's `_may`: never on the owner; on
 * yourself the voice actions only (the music block has no channel, so
 * the desktop refuses it); otherwise only on someone you outrank. Each
 * voice action needs its permission in the member's own channel; the
 * music block needs voice on the server and Manage music.
 */
export function mayActInVoice(actor: ActorContext, member: MemberContext, voice: VoiceInputs): MayActInVoice {
  const self = member.id === actor.id;
  // Yourself first, as the desktop does: the owner may moderate themselves in voice.
  if (member.isOwner && !self) return NONE;
  if (!self && !(actor.isOwner || actor.highestPosition > member.highestPosition)) return NONE;
  const here = voice.channelId !== undefined ? voice.here : undefined;
  return {
    serverMute: Boolean(here?.muteMembers),
    serverDeafen: Boolean(here?.deafenMembers),
    move: here?.moveMembers ? voice.moveTargets : [],
    disconnect: Boolean(here?.moveMembers),
    blockFromMusic: !self && voice.voiceEnabled && voice.musicManage,
  };
}

/** The voice inputs for a member in `channelId` (none: not in voice). */
export function voiceInputsOf(snapshot: ServerSnapshot, channelId: string | undefined): VoiceInputs {
  const access = channelId === undefined ? undefined : snapshot.access.find((entry) => entry.channelId === channelId);
  const moveTargets = [...snapshot.channels]
    .filter((channel) => channel.kind === ChannelKind.Voice && channel.id !== channelId)
    .filter((channel) => snapshot.access.find((entry) => entry.channelId === channel.id)?.moveMembers)
    .sort((a, b) => a.position - b.position)
    .map((channel) => channel.id);
  return {
    voiceEnabled: snapshot.voiceEnabled,
    channelId,
    here: access ? { muteMembers: access.muteMembers, deafenMembers: access.deafenMembers, moveMembers: access.moveMembers } : undefined,
    moveTargets: channelId === undefined ? [] : moveTargets,
    musicManage: Boolean(snapshot.serverAccess.musicManage),
  };
}
