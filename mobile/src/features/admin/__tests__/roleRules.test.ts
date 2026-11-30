// The roles' rules (roleRules.ts) and the upload limit's (roleLimit.ts), ported from roles_page.dart.
import type { RoleRecord } from '@opencord/core-native';

import { emptyServerAccess } from '@/core/fake/world';

import { GB, initialLimit, limitError, MB, sameLimit } from '../roleLimit';
import { countLabel, dropOrder, orderedRoles } from '../roleRules';

function role(id: string, position: number, extra: Partial<RoleRecord> = {}): RoleRecord {
  return {
    id,
    name: id,
    color: 0,
    position,
    hoist: false,
    mentionable: false,
    maxUploadBytes: undefined,
    pluginId: undefined,
    permissions: { bits: '0' },
    access: emptyServerAccess(),
    ...extra,
  };
}

// Highest first; `p` (a plugin's) sits between the movable b and d.
const ROLES = [role('a', 5), role('b', 4), role('p', 3), role('c', 2), role('d', 1)];
const MOVABLE = new Set(['b', 'c', 'd']);
const BOUNDS = { ceiling: 100 * MB, own: 40 * MB, owner: false };

describe('dropOrder', () => {
  // Fails if a role the user may not move is sent, or the unmovable roles count as places.
  it('orders only the movable roles, highest first', () => {
    expect(dropOrder(ROLES, MOVABLE, 1, 4)).toEqual(['c', 'd', 'b']);
    expect(dropOrder(ROLES, MOVABLE, 4, 0)).toEqual(['d', 'b', 'c']);
    // Dropped next to the plugin's role, past no movable one: nothing moved.
    expect(dropOrder(ROLES, MOVABLE, 1, 2)).toBeNull();
    // A role the user may not move: nothing.
    expect(dropOrder(ROLES, MOVABLE, 0, 3)).toBeNull();
  });

  // Fails if the unmovable roles don't keep their places in the shown order, or a gone role stays.
  it('the order shown keeps the others in place', () => {
    const movable = ROLES.filter((entry) => MOVABLE.has(entry.id));
    expect(orderedRoles(ROLES, movable, ['c', 'd', 'b']).map((entry) => entry.id)).toEqual(['a', 'c', 'p', 'd', 'b']);
    // c deleted meanwhile: the order still covers the rest.
    const left = ROLES.filter((entry) => entry.id !== 'c');
    expect(orderedRoles(left, movable.filter((entry) => entry.id !== 'c'), ['c', 'd', 'b']).map((entry) => entry.id)).toEqual(['a', 'd', 'p', 'b']);
  });
});

describe('the upload limit', () => {
  it("opens on the role's own limit, in GB when whole", () => {
    expect(initialLimit(role('r', 1, { maxUploadBytes: 2 * GB }), false, BOUNDS.ceiling)).toEqual({ text: '2', unit: 'GB', notSet: false });
    expect(initialLimit(role('r', 1, { maxUploadBytes: 1536 * MB }), false, BOUNDS.ceiling)).toEqual({ text: '1536', unit: 'MB', notSet: false });
    expect(initialLimit(role('r', 1), false, BOUNDS.ceiling)).toEqual({ text: '', unit: 'MB', notSet: true });
    // @everyone without one shows the server's ceiling.
    expect(initialLimit(role('e', 0), true, BOUNDS.ceiling)).toEqual({ text: '100', unit: 'MB', notSet: false });
  });

  // Fails if a message isn't the desktop's, or a size over the user's own passes.
  it("says what is wrong in the desktop's words", () => {
    const draft = (text: string, unit: 'MB' | 'GB' = 'MB') => ({ text, unit, notSet: false });
    expect(limitError({ text: '', unit: 'MB', notSet: true }, true, BOUNDS)).toBe('A limit is required for @everyone');
    expect(limitError({ text: '', unit: 'MB', notSet: true }, false, BOUNDS)).toBeNull();
    expect(limitError(draft(''), false, BOUNDS)).toBe('Enter a number');
    expect(limitError(draft('0'), false, BOUNDS)).toBe('Enter a valid positive number');
    expect(limitError(draft('1', 'GB'), false, BOUNDS)).toBe('Cannot exceed server maximum (100 MB)');
    expect(limitError(draft('41'), false, BOUNDS)).toBe("You can't set more than your own limit (40.0 MB)");
    expect(limitError(draft('41'), false, { ...BOUNDS, owner: true })).toBeNull();
    expect(limitError(draft('40'), false, BOUNDS)).toBeNull();
  });

  it('the same limit in other units is no change', () => {
    expect(sameLimit({ text: '1', unit: 'GB', notSet: false }, { text: '1024', unit: 'MB', notSet: false })).toBe(true);
    expect(sameLimit({ text: '', unit: 'MB', notSet: true }, { text: '5', unit: 'MB', notSet: true })).toBe(true);
    expect(sameLimit({ text: '5', unit: 'MB', notSet: false }, { text: '', unit: 'MB', notSet: true })).toBe(false);
  });
});

it('counts as the desktop writes them', () => {
  expect(countLabel(7)).toBe('7');
  expect(countLabel(1234567)).toBe('1,234,567');
});
