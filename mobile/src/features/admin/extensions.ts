// A blocked file type's rules, a port of the desktop's `normalizeExtension`
// and `blockProgramsPreset` (app/lib/core/upload_rules.dart).

export const INVALID_EXTENSION = 'Enter a valid extension (1 to 20 letters, numbers, or dots)';

/** Trim, strip one leading dot, lowercase; null when it isn't 1 to 20 of a-z, 0-9 and inner dots. */
export function normalizeExtension(input: string): string | null {
  let text = input.trim();
  if (text.startsWith('.')) text = text.slice(1);
  const lower = text.toLowerCase();
  if (lower.length === 0 || lower.length > 20) return null;
  if (lower.startsWith('.') || lower.endsWith('.') || lower.includes('..')) return null;
  return /^[a-z0-9.]+$/.test(lower) ? lower : null;
}

/** What "Block programs" adds, in the desktop's order. */
export const BLOCK_PROGRAMS_PRESET = [
  'exe', 'msi', 'msix', 'appx', 'bat', 'cmd', 'com', 'scr', 'pif', 'cpl', 'ps1', 'psm1', 'vbs', 'vbe', 'js', 'jse', 'wsf', 'wsh', 'hta', 'lnk', 'reg', 'jar', 'apk', 'app', 'dmg', 'pkg', 'deb', 'rpm', 'appimage', 'sh', 'run',
];

/** `list` with `extra` added, sorted, each once. */
export function withExtensions(list: readonly string[], extra: readonly string[]): string[] {
  return [...new Set([...list, ...extra])].sort();
}
