// The sound window of the trim editor: a port of the desktop's rules
// (app/lib/features/soundboard/trim_editor.dart). A window is 100 ms to 5 s
// long (or the whole file when it is shorter) and lies inside the file; a
// drag moves it, or one of its edges, and the result is clamped to that.

/** The shortest window worth uploading. */
export const MIN_WINDOW_MS = 100;
/** The longest sound the server takes. */
export const MAX_WINDOW_MS = 5_000;
/** A screen reader's step, as the desktop's arrow keys. */
export const NUDGE_MS = 100;

export interface SoundWindow {
  startMs: number;
  lengthMs: number;
}

export type DragKind = 'move' | 'start' | 'end';

const clamp = (value: number, low: number, high: number) => Math.min(Math.max(value, low), Math.max(low, high));

/** `start` and `length` made to fit a file of `totalMs`, whole milliseconds. */
export function clampWindow(totalMs: number, startMs: number, lengthMs: number): SoundWindow {
  const length = clamp(lengthMs, Math.min(MIN_WINDOW_MS, totalMs), Math.min(MAX_WINDOW_MS, totalMs));
  const start = clamp(startMs, 0, totalMs - length);
  return { startMs: Math.round(start), lengthMs: Math.round(length) };
}

/** The window a new file opens with: from the start, as long as it may be. */
export function firstWindow(totalMs: number): SoundWindow {
  return clampWindow(totalMs, 0, MAX_WINDOW_MS);
}

/** `from` dragged by `deltaMs` on its body or one of its edges. */
export function dragWindow(kind: DragKind, from: SoundWindow, deltaMs: number, totalMs: number): SoundWindow {
  switch (kind) {
    case 'move':
      return clampWindow(totalMs, from.startMs + deltaMs, from.lengthMs);
    case 'start': {
      const end = from.startMs + from.lengthMs;
      const start = from.startMs + deltaMs;
      return clampWindow(totalMs, start, end - start);
    }
    case 'end':
      return clampWindow(totalMs, from.startMs, from.lengthMs + deltaMs);
  }
}

/** `m:ss.s`, as the desktop writes a time in the window. */
export function clock(ms: number): string {
  const seconds = ms / 1000;
  const minutes = Math.floor(seconds / 60);
  const rest = (seconds - minutes * 60).toFixed(1).padStart(4, '0');
  return `${minutes}:${rest}`;
}

/** `1.5` for 1,500 ms. */
export function seconds(ms: number): string {
  return (ms / 1000).toFixed(1);
}

export const NAME_PROBLEM = 'Give the sound a name of 2 to 32 characters.';

/** The words for a sound's name that can't be used, or null. */
export function nameProblem(name: string): string | null {
  const length = [...name.trim()].length;
  return length < 2 || length > 32 ? NAME_PROBLEM : null;
}
