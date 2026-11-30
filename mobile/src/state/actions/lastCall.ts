// The call this device is in, kept in the core's settings while in it (see rejoin.ts).
import { getCore } from '@/core';

export const LAST_CALL_KEY = 'mobile.voice.lastCall';

export function forgetLastCall(): void {
  getCore().settingsSet(LAST_CALL_KEY, undefined);
}
