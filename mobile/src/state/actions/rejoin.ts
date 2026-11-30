// Getting back into a dropped call (phone P5, Task 7; the desktop's
// `voice_reconnect.dart`, D88). The call this device is in is kept in the
// core's settings while in it, so a start after the app closed in a call can
// offer it again, once. Leaving on purpose (or a call that ended, or one
// another device took) forgets it. A refused rejoin and a call taken by
// another device arrive as events (events.ts) and set the same offer.
import { getCore, refusalSentence, report } from '@/core';
import { useAppStore } from '@/state/store';

import { forgetLastCall, LAST_CALL_KEY } from './lastCall';
import { joinVoice } from './voice';

export { LAST_CALL_KEY };

/** At start: the call the app closed in, if it did, offered once. */
export function offerClosedCall(): void {
  // A second start while a call runs (the screen was rebuilt) is not a call the app closed in.
  if (useAppStore.getState().myVoice) return;
  const text = getCore().settingsGet(LAST_CALL_KEY);
  forgetLastCall();
  if (text === undefined) return;
  try {
    const saved: unknown = JSON.parse(text);
    if (saved && typeof saved === 'object' && 'serverKey' in saved && 'channelId' in saved && typeof saved.serverKey === 'string' && typeof saved.channelId === 'string') {
      useAppStore.setState({ reconnect: { serverKey: saved.serverKey, channelId: saved.channelId, reason: 'closed' } });
    }
  } catch {
    // A broken setting offers nothing.
  }
}

/** Keeps the saved call in step with this device's voice; returns the unsubscribe. */
export function watchLastCall(): () => void {
  return useAppStore.subscribe((state, previous) => {
    const now = state.myVoice;
    const before = previous.myVoice;
    const same = now && before && now.serverKey === before.serverKey && now.channelId === before.channelId;
    if (same) return;
    if (now) {
      getCore().settingsSet(LAST_CALL_KEY, JSON.stringify({ serverKey: now.serverKey, channelId: now.channelId }));
      // In a call again: nothing to go back into.
      if (state.reconnect) useAppStore.setState({ reconnect: null });
    } else if (before) {
      forgetLastCall();
    }
  });
}

export function dismissReconnect(): void {
  useAppStore.setState({ reconnect: null });
}

/** Joins the call again, taking it back from another device if need be; a refusal leaves the offer. */
export function reconnect(): Promise<void> {
  const drop = useAppStore.getState().reconnect;
  if (!drop) return Promise.resolve();
  return joinVoice(drop.serverKey, drop.channelId).then(() => {
    if (useAppStore.getState().reconnect === drop) useAppStore.setState({ reconnect: null });
  });
}

/** The bar's button: a refusal is a toast. */
export function reconnectNow(): void {
  report(reconnect(), 'reconnect', refusalSentence);
}
