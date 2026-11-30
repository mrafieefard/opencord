// The three-state overwrite rule, a port of the desktop's
// `app/lib/features/settings/server/overwrites.dart` (§8.2): what an
// overwrite says about one permission, and the sets after a choice.
//
// Sets are changed only through the facade's `permissionSetWith(base, add,
// remove)`, never rebuilt from names: bits this page doesn't show
// (`ADMINISTRATOR`, `START_ACTIVITIES`) and bits this build has no name for
// (a newer server's) go back to the server as they came.
//
// Who may choose. The desktop also gates each choice by what its user
// holds in the channel (`canSetState`). The phone has no per-channel
// permission bits (`ChannelAccess` is a named subset), so that gate isn't
// ported: the page lets someone with Manage roles or Administrator on the
// server choose (`mayEditOverwrites`), and is read-only otherwise, with the
// desktop's sentence. The server re-checks what they may grant; its
// refusal shows as a toast with its words and the control goes back to
// what it was (state/actions/channelOverwrites.ts).
import { permissionNames, permissionSetWith, type OverwriteRecord, type PermissionSet, type ServerAccess } from '@opencord/core-native';

/** What an overwrite says about one permission. */
export type OverwriteChoice = 'allow' | 'inherit' | 'deny';

/** The desktop's three states with its words, in its order (`TriState`: Deny · Inherit · Allow). */
export const OVERWRITE_CHOICES: readonly { choice: OverwriteChoice; label: string }[] = [
  { choice: 'deny', label: 'Deny' },
  { choice: 'inherit', label: 'Inherit' },
  { choice: 'allow', label: 'Allow' },
];

export interface OverwriteSets {
  allow: PermissionSet;
  deny: PermissionSet;
}

export const NO_PERMISSIONS: PermissionSet = { bits: '0' };

/** What `overwrite` says about the permission `name`; no overwrite is inherit. */
export function overwriteState(overwrite: OverwriteSets | undefined, name: string): OverwriteChoice {
  if (!overwrite) return 'inherit';
  if (permissionNames(overwrite.allow).includes(name)) return 'allow';
  if (permissionNames(overwrite.deny).includes(name)) return 'deny';
  return 'inherit';
}

/**
 * The sets with `name` set to `choice`: allowing adds it to allow and takes
 * it from deny, denying the reverse, inherit takes it from both. Every other
 * bit stays.
 */
export function applyOverwriteChoice(allow: PermissionSet, deny: PermissionSet, name: string, choice: OverwriteChoice): OverwriteSets {
  return {
    allow: permissionSetWith(allow, choice === 'allow' ? [name] : [], choice === 'allow' ? [] : [name]),
    deny: permissionSetWith(deny, choice === 'deny' ? [name] : [], choice === 'deny' ? [] : [name]),
  };
}

/** Both sets empty, every bit, named or not: such an overwrite is deleted, not saved. */
export function isEmptyOverwrite(sets: OverwriteSets): boolean {
  return sets.allow.bits === '0' && sets.deny.bits === '0';
}

/** Whose overwrite: a role or a member, by id. */
export interface OverwriteTargetRef {
  kind: OverwriteRecord['targetKind'];
  id: string;
}

export function findOverwrite(overwrites: readonly OverwriteRecord[], target: OverwriteTargetRef): OverwriteRecord | undefined {
  return overwrites.find((overwrite) => overwrite.targetKind === target.kind && overwrite.targetId === target.id);
}

/** Whether this user may change a channel's overwrites from the phone (see the module's comment). */
export function mayEditOverwrites(access: ServerAccess | null | undefined): boolean {
  return Boolean(access && (access.manageRoles || access.administrator));
}
