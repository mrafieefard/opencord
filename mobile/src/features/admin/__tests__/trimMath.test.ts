import { clampWindow, clock, dragWindow, firstWindow, MAX_WINDOW_MS, nameProblem, seconds, NAME_PROBLEM } from '../trimMath';

describe('the sound window', () => {
  // Fails if a window can be longer than 5 seconds (the server's limit), or longer than a short file.
  it('the selection can not pass the limit', () => {
    expect(clampWindow(30_000, 0, 9_000)).toEqual({ startMs: 0, lengthMs: MAX_WINDOW_MS });
    expect(clampWindow(3_000, 0, 9_000)).toEqual({ startMs: 0, lengthMs: 3_000 });
    expect(firstWindow(30_000)).toEqual({ startMs: 0, lengthMs: 5_000 });
    expect(firstWindow(6_500)).toEqual({ startMs: 0, lengthMs: 5_000 });
    expect(firstWindow(2_000)).toEqual({ startMs: 0, lengthMs: 2_000 });
  });

  // Fails if a window can be shorter than 100 ms, or leave the file.
  it('stays inside the file and at least 100 ms long', () => {
    expect(clampWindow(10_000, 0, 10)).toEqual({ startMs: 0, lengthMs: 100 });
    expect(clampWindow(10_000, 9_900, 2_000)).toEqual({ startMs: 8_000, lengthMs: 2_000 });
    expect(clampWindow(10_000, -500, 2_000)).toEqual({ startMs: 0, lengthMs: 2_000 });
    expect(clampWindow(50, 0, 1_000)).toEqual({ startMs: 0, lengthMs: 50 });
  });

  // Fails if the body moves the length, or an edge moves the other edge.
  it('a drag moves the body, or one edge', () => {
    const from = { startMs: 1_000, lengthMs: 2_000 };
    expect(dragWindow('move', from, 500, 10_000)).toEqual({ startMs: 1_500, lengthMs: 2_000 });
    expect(dragWindow('move', from, 99_999, 10_000)).toEqual({ startMs: 8_000, lengthMs: 2_000 });
    // The start edge: the end stays where it is.
    expect(dragWindow('start', from, 500, 10_000)).toEqual({ startMs: 1_500, lengthMs: 1_500 });
    expect(dragWindow('start', from, -500, 10_000)).toEqual({ startMs: 500, lengthMs: 2_500 });
    // The end edge: the start stays.
    expect(dragWindow('end', from, 1_000, 10_000)).toEqual({ startMs: 1_000, lengthMs: 3_000 });
    expect(dragWindow('end', from, 99_999, 10_000)).toEqual({ startMs: 1_000, lengthMs: 5_000 });
    expect(dragWindow('end', from, -99_999, 10_000)).toEqual({ startMs: 1_000, lengthMs: 100 });
  });

  // Fails if the clock or the seconds aren't written as the desktop writes them.
  it('writes times as m:ss.s', () => {
    expect(clock(0)).toBe('0:00.0');
    expect(clock(65_400)).toBe('1:05.4');
    expect(clock(5_000)).toBe('0:05.0');
    expect(seconds(1_500)).toBe('1.5');
  });

  // Fails if a name of 1 or 33 characters is let through, or an emoji counts as two.
  it('a sound needs a name of 2 to 32 characters', () => {
    expect(nameProblem('a')).toBe(NAME_PROBLEM);
    expect(nameProblem(' a ')).toBe(NAME_PROBLEM);
    expect(nameProblem('ab')).toBeNull();
    expect(nameProblem('x'.repeat(32))).toBeNull();
    expect(nameProblem('x'.repeat(33))).toBe(NAME_PROBLEM);
    expect(nameProblem('😀😀')).toBeNull();
  });
});
