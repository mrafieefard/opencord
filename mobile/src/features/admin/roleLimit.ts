// A role's Maximum file size, as the desktop's role editor reads, checks
// and sends it (roles_page.dart: `_initUploadLimit`, `_limitError`,
// `_parsedBytes`; app/lib/core/upload_rules.dart: `effectiveUploadLimit`).
import type { RoleRecord, ServerSnapshot } from '@opencord/core-native';

import { formatFileSize } from '@/features/you/StoragePage';

export type LimitUnit = 'MB' | 'GB';

export const MB = 1024 * 1024;
export const GB = 1024 * MB;

/** What the size field, its unit and `Not set` show. */
export interface LimitDraft {
  text: string;
  unit: LimitUnit;
  /** No limit of the role's own (not offered on @everyone). */
  notSet: boolean;
}

/** What the server allows the user to set. */
export interface LimitBounds {
  /** The server's ceiling (`uploadSettings.maxFileBytes`). */
  ceiling: number;
  /** The user's own limit, the most any of their roles allows. */
  own: number;
  owner: boolean;
}

/** The field as it opens for `role`: its own limit in GB when whole, else MB; @everyone without one shows the ceiling. */
export function initialLimit(role: RoleRecord, everyone: boolean, ceiling: number): LimitDraft {
  const current = role.maxUploadBytes;
  if (current !== undefined && current > 0) {
    if (current >= GB && current % GB === 0) return { text: String(current / GB), unit: 'GB', notSet: false };
    return { text: String(Math.floor(current / MB)), unit: 'MB', notSet: false };
  }
  if (everyone) return { text: String(Math.floor(ceiling / MB)), unit: 'MB', notSet: false };
  return { text: '', unit: 'MB', notSet: true };
}

/** Only digits go in the field, as the desktop's `digitsOnly`. */
export function limitDigits(text: string): string {
  return text.replace(/\D/g, '');
}

/** Bytes to send: 0 for no limit of its own; null while the field isn't a number. */
export function limitBytes(draft: LimitDraft): number | null {
  if (draft.notSet) return 0;
  const text = draft.text.trim();
  if (!/^\d+$/.test(text)) return null;
  return Number(text) * (draft.unit === 'GB' ? GB : MB);
}

/** What is wrong with the field, in the desktop's words; null when it can be saved. */
export function limitError(draft: LimitDraft, everyone: boolean, bounds: LimitBounds): string | null {
  if (draft.notSet) return everyone ? 'A limit is required for @everyone' : null;
  const text = draft.text.trim();
  if (text === '') return 'Enter a number';
  const bytes = limitBytes(draft);
  if (bytes === null || bytes <= 0) return 'Enter a valid positive number';
  if (bytes < MB) return 'Must be at least 1 MB';
  if (bytes > bounds.ceiling) return `Cannot exceed server maximum (${formatFileSize(bounds.ceiling)})`;
  if (!bounds.owner && bytes > bounds.own) return `You can't set more than your own limit (${formatFileSize(bounds.own)})`;
  return null;
}

/** Whether two states of the field ask for the same limit. */
export function sameLimit(a: LimitDraft, b: LimitDraft): boolean {
  if (a.notSet || b.notSet) return a.notSet === b.notSet;
  const left = limitBytes(a);
  const right = limitBytes(b);
  if (left === null || right === null) return a.text.trim() === b.text.trim() && a.unit === b.unit;
  return left === right;
}

/** The user's own upload limit (the desktop's `myUploadLimit`): the owner's is the ceiling; else the most among @everyone's and their roles', at most the ceiling. */
export function ownUploadLimit(snapshot: ServerSnapshot): LimitBounds {
  const ceiling = snapshot.uploadSettings.maxFileBytes;
  const owner = snapshot.ownerId === snapshot.selfUser.id;
  const everyone = snapshot.roles.find((role) => role.id === snapshot.everyoneRoleId)?.maxUploadBytes ?? ceiling;
  const ids = snapshot.members.find((member) => member.user.id === snapshot.selfUser.id)?.roleIds ?? [];
  const most = snapshot.roles
    .filter((role) => ids.includes(role.id))
    .reduce((top, role) => (role.maxUploadBytes !== undefined && role.maxUploadBytes > top ? role.maxUploadBytes : top), everyone);
  return { ceiling, own: owner ? ceiling : Math.min(most, ceiling), owner };
}
