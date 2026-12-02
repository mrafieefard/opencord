// Phone P7, Task 6: video tracks in the store.
import { MobileEvent, VideoTrackKindRecord } from '@opencord/core-native';

import { onEvents, useAppStore } from '@/state/store';
import { freshStore } from '@/test/store';

const added = (trackId: string, viewId: string | undefined) =>
  new MobileEvent.VideoTrackAdded({
    serverKey: 's',
    channelId: '20',
    userId: '7',
    trackId,
    kind: VideoTrackKindRecord.Camera,
    viewId,
    width: 640,
    height: 360,
  });

beforeEach(() => {
  freshStore();
});

// Fails if a track's view id (a string) isn't kept, or a removal or resize isn't applied.
it('tracks come and go with their view ids and sizes', () => {
  onEvents([added('t1', '9007199254740993'), added('t2', undefined)]);
  expect(useAppStore.getState().videoTracks.t1?.viewId).toBe('9007199254740993');
  expect(useAppStore.getState().videoTracks.t2?.viewId).toBeUndefined();
  onEvents([new MobileEvent.VideoSizeChanged({ trackId: 't1', width: 320, height: 180 })]);
  expect(useAppStore.getState().videoTracks.t1).toMatchObject({ width: 320, height: 180 });
  onEvents([new MobileEvent.VideoTrackRemoved({ serverKey: 's', channelId: '20', userId: '7', trackId: 't1' })]);
  expect(Object.keys(useAppStore.getState().videoTracks)).toEqual(['t2']);
});

// Fails if a resize for a track we don't have creates one.
it('a size change for an unknown track is ignored', () => {
  onEvents([new MobileEvent.VideoSizeChanged({ trackId: 'nope', width: 1, height: 1 })]);
  expect(useAppStore.getState().videoTracks).toEqual({});
});
