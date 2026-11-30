// The facade's permission-set functions (crates/opencord-mobile/src/api/
// permissions.rs) for jest, where the generated bindings have no native
// module. Same rules as the Rust: bits without a name are kept, an unknown
// name is refused, a name in both lists is refused, and a set crosses as
// the i64's decimal string. A test file swaps them in with:
//
//   jest.mock('@opencord/core-native', () => ({
//     ...jest.requireActual('@opencord/core-native'),
//     ...jest.requireActual('@/test/permissionSets').permissionFunctions,
//   }));
import { MobileError, type PermissionSet } from '@opencord/core-native';

/** `opencord_common::permissions`, in its order. */
const BITS: readonly [string, number][] = [
  ['VIEW_CHANNEL', 0],
  ['SEND_MESSAGES', 1],
  ['READ_HISTORY', 2],
  ['MANAGE_MESSAGES', 3],
  ['MANAGE_CHANNELS', 4],
  ['MANAGE_ROLES', 5],
  ['KICK_MEMBERS', 6],
  ['BAN_MEMBERS', 7],
  ['CREATE_INVITE', 8],
  ['MANAGE_SERVER', 9],
  ['ATTACH_FILES', 10],
  ['MENTION_EVERYONE', 11],
  ['CHANGE_NICKNAME', 12],
  ['MANAGE_NICKNAMES', 13],
  ['SEND_VOICE_MESSAGES', 14],
  ['MANAGE_PLUGINS', 15],
  ['CONNECT', 16],
  ['SPEAK', 17],
  ['VIDEO', 18],
  ['SCREENSHARE', 19],
  ['MUTE_MEMBERS', 20],
  ['DEAFEN_MEMBERS', 21],
  ['MOVE_MEMBERS', 22],
  ['PRIORITY_SPEAKER', 23],
  ['USE_VOICE_ACTIVITY', 24],
  ['USE_SOUNDBOARD', 25],
  ['USE_EXTERNAL_SOUNDS', 26],
  ['MANAGE_SOUNDBOARD', 27],
  ['MUSIC_ADD', 28],
  ['MUSIC_CONTROL', 29],
  ['MUSIC_MANAGE_QUEUE', 30],
  ['MUSIC_MANAGE', 31],
  ['MUSIC_ALL_LOCAL_SONGS', 32],
  ['START_ACTIVITIES', 33],
  ['ADMINISTRATOR', 63],
];

function invalid(message: string): never {
  throw new MobileError.InvalidInput({ message });
}

/** A set's bits as an unsigned 64-bit value. */
export function bitsOf(set: PermissionSet): bigint {
  if (!/^-?\d+$/.test(set.bits)) invalid(`not a permission set: ${set.bits}`);
  return BigInt.asUintN(64, BigInt(set.bits));
}

/** The set as the facade sends it: the i64's decimal string. */
export function setOf(bits: bigint): PermissionSet {
  return { bits: BigInt.asIntN(64, bits).toString() };
}

/** The set with these bit positions (named or not) set. */
export function setWithBits(...positions: number[]): PermissionSet {
  return setOf(positions.reduce((bits, position) => bits | (1n << BigInt(position)), 0n));
}

function named(names: string[]): bigint {
  return names.reduce((bits, name) => {
    const found = BITS.find(([candidate]) => candidate === name);
    if (!found) invalid(`not a permission: "${name}"`);
    return bits | (1n << BigInt(found[1]));
  }, 0n);
}

export const permissionFunctions = {
  permissionNames(set: PermissionSet): string[] {
    const bits = bitsOf(set);
    return BITS.filter(([, position]) => (bits & (1n << BigInt(position))) !== 0n).map(([name]) => name);
  },
  permissionSet(names: string[]): PermissionSet {
    return setOf(named(names));
  },
  permissionSetWith(base: PermissionSet, add: string[], remove: string[]): PermissionSet {
    const both = add.find((name) => remove.includes(name));
    if (both !== undefined) invalid(`${both} is both added and removed`);
    return setOf((bitsOf(base) | named(add)) & ~named(remove));
  },
};
