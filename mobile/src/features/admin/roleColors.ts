// A role's colour (new on the phone: the desktop has no colour control and
// creates every role with colour 0). The phone draws a role's colour on
// its members' names and on the role dots of a profile, so the role page
// offers a few to pick from. 0 is no colour of its own.

export interface RoleColor {
  /** 0xRRGGBB, as the protocol carries it; 0 is none. */
  value: number;
  /** For screen readers. */
  name: string;
}

export const ROLE_COLORS: readonly RoleColor[] = [
  { value: 0, name: 'No colour' },
  { value: 0x1abc9c, name: 'Teal' },
  { value: 0x2ecc71, name: 'Green' },
  { value: 0x3498db, name: 'Blue' },
  { value: 0x5865f2, name: 'Indigo' },
  { value: 0x9b59b6, name: 'Purple' },
  { value: 0xe91e63, name: 'Pink' },
  { value: 0xe74c3c, name: 'Red' },
  { value: 0xe67e22, name: 'Orange' },
  { value: 0xf1c40f, name: 'Yellow' },
  { value: 0x95a5a6, name: 'Grey' },
  { value: 0x607d8b, name: 'Slate' },
];

/** The swatches for a role whose colour is `current`: one not in the list (set elsewhere) comes first, as `Its own colour`. */
export function roleColorChoices(current: number): readonly RoleColor[] {
  if (ROLE_COLORS.some((color) => color.value === current)) return ROLE_COLORS;
  return [{ value: current, name: 'Its own colour' }, ...ROLE_COLORS];
}

/** The colour's name as the swatches call it. */
export function roleColorName(value: number): string {
  return roleColorChoices(value).find((color) => color.value === value)?.name ?? 'Its own colour';
}

/** `#rrggbb` for drawing; null for no colour of its own. */
export function roleColorHex(value: number): string | null {
  if (!value) return null;
  return `#${(value & 0xffffff).toString(16).padStart(6, '0')}`;
}
