// Video and the app's place on screen (phone P7, Task 8). When the app
// leaves the foreground (AppState no longer `active`), both systems take
// hardware decoders and the camera away: every tile's decoder stops and so
// does the camera sender (the native module's VideoLifecycle; Tasks 9 and
// 10 add the camera's listener). The track itself stays, so others see its
// last picture and then the avatar, and a screen share keeps going. The
// core is told nothing is wanted, so no picture comes that nobody sees.
//
// Back in the foreground, decoders start again and the wants are sent
// again. Each watched track then asks for a keyframe twice over: the core
// makes a new receiver for each wanted track and asks its node for one
// (video.rs apply_wants), and each tile that decodes again tells the core
// its view is ready, which asks too (video_bridge.rs view_ready).
//
// Mounted once, at the root: decoders, the camera and the wants are the
// app's, not a screen's, and two screens (the call, a stream page) can be
// open together.
import { useEffect } from 'react';
import { AppState, type AppStateStatus } from 'react-native';
import { setVideoActive } from '@opencord/video-view';

import { suspendVideoWants } from './videoWants';

/** Whether video runs in this AppState: only in the foreground. */
export function videoRunsIn(state: AppStateStatus | string | null | undefined): boolean {
  // `unknown` (iOS before the first change) counts as in front, as at launch.
  return state !== 'background' && state !== 'inactive';
}

function apply(active: boolean): void {
  setVideoActive(active);
  suspendVideoWants(!active);
}

export function useVideoLifecycle(): void {
  useEffect(() => {
    let active = videoRunsIn(AppState.currentState);
    if (!active) apply(false);
    const subscription = AppState.addEventListener('change', (state) => {
      const next = state === 'active';
      if (next === active) return;
      active = next;
      apply(next);
    });
    return () => subscription.remove();
  }, []);
}
