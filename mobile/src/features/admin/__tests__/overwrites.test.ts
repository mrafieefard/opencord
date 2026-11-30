// The three-state overwrite rule, a port of app/test/unit/overwrites_test.dart
// (its `overwriteState` and `withState` cases). The desktop's `canSetState`
// cases aren't ported: the phone has no per-channel permission bits to gate
// a choice by, and the server re-checks what its sender may grant (see
// overwrites.ts).
import { OverwriteTarget } from '@opencord/core-native';

import { bitsOf, permissionFunctions, setOf, setWithBits } from '@/test/permissionSets';

import { applyOverwriteChoice, isEmptyOverwrite, overwriteState } from '../overwrites';

jest.mock('@opencord/core-native', () => ({
  ...jest.requireActual('@opencord/core-native'),
  ...jest.requireActual('@/test/permissionSets').permissionFunctions,
}));

const none = { bits: '0' };
const set = (...names: string[]) => permissionFunctions.permissionSet(names);
const names = permissionFunctions.permissionNames;

describe('the stand-in for the facade (permissions.rs)', () => {
  // Fails if the stand-in drifts from the Rust test vectors the facade pins
  // (bit_63_round_trips_as_a_string): then every high-bit test below only
  // tests the stand-in.
  it('crosses bit 63 as the i64 minimum and keeps bits without a name', () => {
    expect(set('ADMINISTRATOR')).toEqual({ bits: '-9223372036854775808' });
    expect(names({ bits: '-9223372036854775808' })).toEqual(['ADMINISTRATOR']);
    const unnamed = setWithBits(40);
    expect(names(unnamed)).toEqual([]);
    expect(permissionFunctions.permissionSetWith(unnamed, ['VIEW_CHANNEL'], [])).toEqual(setWithBits(0, 40));
    expect(() => permissionFunctions.permissionSetWith(none, ['VIEW_CHANNEL'], ['VIEW_CHANNEL'])).toThrow();
    expect(() => set('NOT_A_PERMISSION')).toThrow();
  });
});

describe('overwrites', () => {
  // Fails if overwriteState reads the wrong set, or says anything but
  // inherit for no overwrite at all.
  it('an overwrite says allow, deny or nothing about a bit', () => {
    const overwrite = { targetKind: OverwriteTarget.Role, targetId: '1', allow: set('SEND_MESSAGES'), deny: set('VIEW_CHANNEL') };

    expect(overwriteState(overwrite, 'SEND_MESSAGES')).toBe('allow');
    expect(overwriteState(overwrite, 'VIEW_CHANNEL')).toBe('deny');
    expect(overwriteState(overwrite, 'READ_HISTORY')).toBe('inherit');
    expect(overwriteState(undefined, 'READ_HISTORY')).toBe('inherit');
  });

  // Fails if allowing leaves the name in deny (or denying leaves it in
  // allow), or inherit leaves it in either: a name in both is a set the
  // server refuses, and one left behind grants or takes away what the user
  // just changed.
  it('setting a state moves the bit between allow and deny', () => {
    const allowed = applyOverwriteChoice(none, none, 'SEND_MESSAGES', 'allow');
    expect(allowed.allow).toEqual(set('SEND_MESSAGES'));
    expect(allowed.deny).toEqual(none);

    const denied = applyOverwriteChoice(allowed.allow, allowed.deny, 'SEND_MESSAGES', 'deny');
    expect(denied.allow).toEqual(none);
    expect(denied.deny).toEqual(set('SEND_MESSAGES'));

    const reallowed = applyOverwriteChoice(denied.allow, denied.deny, 'SEND_MESSAGES', 'allow');
    expect(reallowed.allow).toEqual(set('SEND_MESSAGES'));
    expect(reallowed.deny).toEqual(none);

    const inherited = applyOverwriteChoice(denied.allow, denied.deny, 'SEND_MESSAGES', 'inherit');
    expect(inherited.allow).toEqual(none);
    expect(inherited.deny).toEqual(none);
  });

  // Fails if a choice touches any other name, or a set is rebuilt from the
  // names this build knows: bit 40 has no name and is lost then; bit 63 is
  // lost by a JavaScript number.
  it('a choice keeps every other bit, those without a name too', () => {
    const allow = setOf((1n << 63n) | (1n << 40n) | (1n << 1n));
    const deny = setWithBits(0, 33, 41);

    const next = applyOverwriteChoice(allow, deny, 'READ_HISTORY', 'deny');

    expect(bitsOf(next.allow)).toBe(bitsOf(allow));
    expect(bitsOf(next.deny)).toBe(bitsOf(setWithBits(0, 2, 33, 41)));
    expect(next.allow.bits).toBe(allow.bits);

    const back = applyOverwriteChoice(next.allow, next.deny, 'SEND_MESSAGES', 'inherit');
    expect(back.allow).toEqual(setOf((1n << 63n) | (1n << 40n)));
    expect(back.deny).toEqual(next.deny);
  });

  // Fails if "empty" looks at only one set, or at the names (an overwrite
  // holding only a bit without a name isn't empty: deleting it would drop
  // that bit).
  it('an overwrite is empty only with both sets empty', () => {
    expect(isEmptyOverwrite({ allow: none, deny: none })).toBe(true);
    expect(isEmptyOverwrite({ allow: set('VIEW_CHANNEL'), deny: none })).toBe(false);
    expect(isEmptyOverwrite({ allow: none, deny: set('VIEW_CHANNEL') })).toBe(false);
    expect(isEmptyOverwrite({ allow: setWithBits(40), deny: none })).toBe(false);
  });
});
