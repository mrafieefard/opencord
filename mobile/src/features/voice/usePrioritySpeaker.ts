// Priority speaker on the phone (P5 Task 5). The desktop holds it with a
// key; here, for those with PRIORITY_SPEAKER in the call's channel, a long
// press on Mute holds it while the finger is down, with a haptic tick.
//
// Held is a state in the call's audio (others are lowered while it lasts),
// so it's let go — `false` sent to the core — on every way out: the finger
// coming up, the gesture cancelled, the app leaving the foreground (no
// finger-up arrives then), the call ending or the permission going, and the
// bar unmounting.
import * as Haptics from 'expo-haptics';
import { useCallback, useEffect, useRef, useState } from 'react';
import { AppState } from 'react-native';

import { getCore } from '@/core';
import { useAppStore } from '@/state/store';

/** A tap this soon after a hold ends is the hold's own finger-up, not a tap. */
const TAP_AFTER_HOLD_MS = 600;

export interface PrioritySpeaker {
  /** PRIORITY_SPEAKER in the call's channel: Mute's long press holds it. */
  allowed: boolean;
  held: boolean;
  /** The long press began. */
  hold: () => void;
  /** The finger came up, or the gesture was cancelled. */
  release: () => void;
  /** Mute's tap: dropped while held and just after, as the hold's own. */
  tap: (toggle: () => void) => void;
}

export function usePrioritySpeaker(): PrioritySpeaker {
  const call = useAppStore((s) => (s.myVoice ? `${s.myVoice.serverKey}/${s.myVoice.channelId}` : null));
  const allowed = useAppStore((s) => {
    const voice = s.myVoice;
    if (!voice) return false;
    const access = s.servers[voice.serverKey]?.snapshot?.access.find((entry) => entry.channelId === voice.channelId);
    return access?.prioritySpeaker ?? false;
  });
  const [held, setHeld] = useState(false);
  // What the core was last told, for the ways out that come from outside a
  // render (AppState, cleanups).
  const heldRef = useRef(false);
  const releasedAt = useRef(0);

  const tell = useCallback((next: boolean) => {
    if (heldRef.current === next) return;
    heldRef.current = next;
    if (!next) releasedAt.current = Date.now();
    setHeld(next);
    try {
      getCore().prioritySpeakerSet(next);
    } catch (error: unknown) {
      // Out of the call already: the core has nothing to hold.
      console.warn(`priority speaker: ${String(error)}`);
    }
  }, []);

  const release = useCallback(() => tell(false), [tell]);

  const hold = useCallback(() => {
    if (!allowed) return;
    tell(true);
    void Haptics.selectionAsync();
  }, [allowed, tell]);

  const tap = useCallback((toggle: () => void) => {
    if (heldRef.current || Date.now() - releasedAt.current < TAP_AFTER_HOLD_MS) return;
    toggle();
  }, []);

  // The call ends or changes, the permission goes, or the bar unmounts.
  useEffect(() => release, [call, allowed, release]);

  // The app leaves the foreground with the finger still down.
  useEffect(() => {
    const subscription = AppState.addEventListener('change', (state) => {
      if (state !== 'active') release();
    });
    return () => subscription.remove();
  }, [release]);

  return { allowed, held, hold, release, tap };
}
