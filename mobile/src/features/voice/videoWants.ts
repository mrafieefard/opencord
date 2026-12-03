// What the screen asks the core to receive (phone P7, Task 7). Every tile
// that draws video says how big it is, in pixels; the core asks each node
// for the layer that fits, and a track nobody names is not received. A tile
// scrolled out of sight or covered wants 0x0, as on the desktop.
//
// Two screens can want at once (the call, and a stream page above it), so
// each registers its own list under a name and the core is given them
// merged, the largest size for a track.
import { useEffect } from 'react';
import { PixelRatio } from 'react-native';
import type { VideoWantRecord } from '@opencord/core-native';

import { getCore } from '@/core';

export interface WantTile {
  trackId: string;
  /** Size on screen, in points. */
  width: number;
  height: number;
  /** Not scrolled out or covered. */
  visible: boolean;
}

/** The core's wants for tiles at a pixel ratio: a hidden tile wants nothing. */
export function wantsFor(tiles: WantTile[], ratio: number): VideoWantRecord[] {
  return tiles.map((tile) => ({
    trackId: tile.trackId,
    width: tile.visible ? Math.round(tile.width * ratio) : 0,
    height: tile.visible ? Math.round(tile.height * ratio) : 0,
  }));
}

const owners = new Map<string, VideoWantRecord[]>();
// Out of the foreground nothing is wanted (useVideoLifecycle).
let suspended = false;

function publish(): void {
  if (suspended) {
    getCore().videoSetWants([]);
    return;
  }
  const merged = new Map<string, VideoWantRecord>();
  for (const list of owners.values()) {
    for (const want of list) {
      const held = merged.get(want.trackId);
      if (!held || want.width * want.height > held.width * held.height) merged.set(want.trackId, want);
    }
  }
  getCore().videoSetWants([...merged.values()]);
}

/** For tests: forget every screen's wants. */
export function forgetVideoWants(): void {
  owners.clear();
  suspended = false;
}

/**
 * Out of the foreground (true) the core is told nothing is wanted, so the
 * node stops sending pictures nobody can see and the core drops its
 * decoders' receivers; screens may go on registering what they show. Back
 * in front (false) every screen's wants are sent again: each watched track
 * then gets a new receiver, and the core asks its node for a keyframe
 * (video.rs apply_wants).
 */
export function suspendVideoWants(suspend: boolean): void {
  if (suspend === suspended) return;
  suspended = suspend;
  publish();
}

/** Registers what `owner` shows now; what it showed before it is replaced, and it is dropped when it unmounts. */
export function useVideoWants(owner: string, tiles: WantTile[]): void {
  const key = JSON.stringify(wantsFor(tiles, PixelRatio.get()));
  useEffect(() => {
    owners.set(owner, JSON.parse(key) as VideoWantRecord[]);
    publish();
  }, [owner, key]);
  useEffect(
    () => () => {
      owners.delete(owner);
      publish();
    },
    [owner],
  );
}
