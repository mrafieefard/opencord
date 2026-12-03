// Phone P7, Task 6: video tracks in the store.
import { ConnectionRecord, MobileEvent, VideoTrackKindRecord } from '@opencord/core-native';

import { startEventLoop } from '@/core';
import { CHANNELS, NIGHT_OWLS, snapshot } from '@/core/fake/world';

import { onEvents, useAppStore } from '@/state/store';
import { freshStore, settle } from '@/test/store';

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

const streamKey = `stream:${CHANNELS.lounge}:1002`;
const stream = { streamKey, channelId: CHANNELS.lounge, userId: '1002', fps: 30, hasAudio: false, viewerCount: 0 };
const streamsOf = () => useAppStore.getState().servers[NIGHT_OWLS]?.snapshot?.streams.map((entry) => entry.streamKey) ?? [];

function ready() {
  onEvents([
    new MobileEvent.Connection({ serverKey: NIGHT_OWLS, state: new ConnectionRecord.Connected() }),
    new MobileEvent.Ready({ snapshot: snapshot(NIGHT_OWLS) }),
  ]);
}

// Fails if a share already running when the phone connected is lost, or live shares don't come and go.
it('screen shares are in the snapshot and follow the events', async () => {
  await settle();
  ready();
  await settle();
  expect(streamsOf()).toEqual([`stream:${CHANNELS.lounge}:1001`]);
  onEvents([new MobileEvent.StreamUpserted({ serverKey: NIGHT_OWLS, stream })]);
  expect(streamsOf()).toEqual([`stream:${CHANNELS.lounge}:1001`, streamKey]);
  onEvents([new MobileEvent.StreamUpserted({ serverKey: NIGHT_OWLS, stream: { ...stream, viewerCount: 3 } })]);
  expect(useAppStore.getState().servers[NIGHT_OWLS]?.snapshot?.streams.find((entry) => entry.streamKey === streamKey)?.viewerCount).toBe(3);
  expect(streamsOf()).toHaveLength(2);
  onEvents([new MobileEvent.StreamDeleted({ serverKey: NIGHT_OWLS, streamKey, channelId: CHANNELS.lounge })]);
  expect(streamsOf()).toEqual([`stream:${CHANNELS.lounge}:1001`]);
});

// Fails if the fake's call has no cameras with view ids (strings), or they stay after leaving.
it('the fake has tracks with view ids', async () => {
  const core = freshStore();
  const loop = startEventLoop(core, onEvents);
  await settle();
  ready();
  await settle();
  await core.voiceJoin(NIGHT_OWLS, CHANNELS.lounge);
  await settle();
  const tracks = Object.values(useAppStore.getState().videoTracks);
  expect(tracks.map((track) => track.userId).sort()).toEqual(['1001', '1002']);
  expect(tracks.every((track) => typeof track.viewId === 'string' && track.viewId !== '')).toBe(true);
  await core.streamWatch(`stream:${CHANNELS.lounge}:1001`, true);
  await settle();
  expect(useAppStore.getState().videoTracks['screen-1001']).toMatchObject({ kind: VideoTrackKindRecord.Screen, width: 1280 });
  await core.streamWatch(`stream:${CHANNELS.lounge}:1001`, false);
  await core.voiceLeave();
  await settle();
  expect(useAppStore.getState().videoTracks).toEqual({});
  loop.stop();
});

// Fails if stream volume and mute don't reach the core.
it('stream volume and mute reach the core', () => {
  const core = freshStore();
  core.setStreamVolume(NIGHT_OWLS, '1001', 0.5);
  core.setStreamMute(NIGHT_OWLS, '1001', true);
  expect(core.calls.filter((call) => call.method.startsWith('setStream')).map((call) => [call.method, ...call.args])).toEqual([
    ['setStreamVolume', NIGHT_OWLS, '1001', 0.5],
    ['setStreamMute', NIGHT_OWLS, '1001', true],
  ]);
});
