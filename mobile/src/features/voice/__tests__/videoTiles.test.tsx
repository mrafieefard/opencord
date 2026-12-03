// Phone P7, Task 7: video in the call and on the stream page.
import { act, fireEvent, render, screen } from '@testing-library/react-native';
import { router } from 'expo-router';
import { PixelRatio } from 'react-native';
import { GestureHandlerRootView } from 'react-native-gesture-handler';
import { ConnectionRecord, MobileEvent, VideoTrackKindRecord } from '@opencord/core-native';

import { startEventLoop } from '@/core';
import type { FakeCore } from '@/core/fake/FakeCore';
import { CHANNELS, NIGHT_OWLS, SELF_ID, snapshot } from '@/core/fake/world';
import { onEvents, useAppStore } from '@/state/store';
import { freshStore, settle } from '@/test/store';

import { StreamPage, parseStreamKey } from '../StreamPage';
import { tileGrid, tileVisible } from '../tileGrid';
import { forgetVideoWants, wantsFor } from '../videoWants';
import { VoicePane } from '../VoicePane';

jest.mock('expo-router', () => ({ router: { back: jest.fn(), push: jest.fn() } }));
// The native view isn't in jest; a stand-in that says which view it was asked to draw.
jest.mock('@opencord/video-view', () => {
  const { View } = jest.requireActual('react-native');
  const React = jest.requireActual('react');
  return {
    available: true,
    addScreenBroadcastListener: () => ({ remove() {} }),
    VideoTile: ({ viewId }: { viewId: string }) => React.createElement(View, { testID: `video-${viewId}` }),
  };
});
jest.mock('expo-audio', () => ({
  getRecordingPermissionsAsync: jest.fn(async () => ({ granted: true, canAskAgain: true, status: 'granted' })),
  requestRecordingPermissionsAsync: jest.fn(async () => ({ granted: true, canAskAgain: true, status: 'granted' })),
  requestNotificationPermissionsAsync: jest.fn(async () => ({ granted: true, canAskAgain: true, status: 'granted' })),
  setAudioModeAsync: jest.fn(async () => {}),
}));

const STREAM = `stream:${CHANNELS.lounge}:1001`;
let core: FakeCore;

function connect() {
  onEvents([
    new MobileEvent.Connection({ serverKey: NIGHT_OWLS, state: new ConnectionRecord.Connected() }),
    new MobileEvent.Ready({ snapshot: snapshot(NIGHT_OWLS) }),
  ]);
}

async function draw(element: React.ReactElement) {
  await act(async () => {
    render(<GestureHandlerRootView style={{ flex: 1 }}>{element}</GestureHandlerRootView>);
    await settle();
  });
}

const camera = (userId: string, viewId: string | undefined) =>
  new MobileEvent.VideoTrackAdded({
    serverKey: NIGHT_OWLS,
    channelId: CHANNELS.lounge,
    userId,
    trackId: `camera-${userId}`,
    kind: VideoTrackKindRecord.Camera,
    viewId,
    width: 640,
    height: 360,
  });

const lastWants = () => {
  const calls = core.calls.filter((call) => call.method === 'videoSetWants');
  return (calls.at(-1)?.args[0] ?? []) as { trackId: string; width: number; height: number }[];
};

beforeEach(() => {
  jest.clearAllMocks();
  forgetVideoWants();
  core = freshStore();
  useAppStore.setState({ myVoice: { serverKey: NIGHT_OWLS, channelId: CHANNELS.lounge, muted: false, deafened: false, link: { state: 'connected' } } as never });
});

// Fails if a tile asks for its size in points, not pixels, or the sizes don't follow the layout.
it('wants follow tile sizes', () => {
  expect(wantsFor([{ trackId: 'a', width: 200.4, height: 112.5, visible: true }], 2)).toEqual([{ trackId: 'a', width: 401, height: 225 }]);
  expect(wantsFor([{ trackId: 'a', width: 200, height: 100, visible: true }], 3)).toEqual([{ trackId: 'a', width: 600, height: 300 }]);
});

// Fails if a tile scrolled out or covered still has the core receiving its picture.
it('a hidden tile wants nothing', () => {
  expect(wantsFor([{ trackId: 'a', width: 200, height: 100, visible: false }], 2)).toEqual([{ trackId: 'a', width: 0, height: 0 }]);
  const grid = { ...tileGrid(12, 360, 400, 8), scrolls: true };
  expect(tileVisible(0, grid, 0, 400, 12, 8)).toBe(true);
  expect(tileVisible(11, grid, 0, 400, 12, 8)).toBe(false);
  expect(tileVisible(11, grid, 5000, 400, 12, 8)).toBe(false);
  expect(tileVisible(0, { ...grid, scrolls: false }, 5000, 400, 12, 8)).toBe(true);
});

// Fails if a camera that is on doesn't draw in its person's tile, or a person with none loses their avatar.
it('a camera replaces the avatar and asks the core for its size', async () => {
  connect();
  await draw(<VoicePane serverKey={NIGHT_OWLS} channelId={CHANNELS.lounge} />);
  await act(async () => {
    onEvents([camera('1001', '501')]);
    await settle();
  });
  expect(screen.getByTestId('video-501')).toBeTruthy();
  expect(screen.queryByTestId('video-502')).toBeNull();
  const wants = lastWants();
  expect(wants.map((want) => want.trackId)).toEqual(['camera-1001']);
  expect(wants[0]?.width).toBeGreaterThan(0);
  expect(wants[0]?.width).toBeLessThanOrEqual(Math.ceil(400 * PixelRatio.get()) * 3);
  expect(screen.getByText('Mira')).toBeTruthy();
});

// Fails if a track without a view id (not yet drawn) is requested or drawn.
it('a track with no view yet is not drawn or wanted', async () => {
  connect();
  await draw(<VoicePane serverKey={NIGHT_OWLS} channelId={CHANNELS.lounge} />);
  await act(async () => {
    onEvents([camera('1002', undefined)]);
    await settle();
  });
  expect(screen.queryByTestId('video-502')).toBeNull();
  expect(lastWants()).toEqual([]);
});

// Fails if a screen share already running isn't a tile, or a tap doesn't open its page.
it('a running stream is a tile and a tap opens it', async () => {
  connect();
  await draw(<VoicePane serverKey={NIGHT_OWLS} channelId={CHANNELS.lounge} />);
  expect(screen.getByText("Kai's screen")).toBeTruthy();
  expect(screen.getByText('LIVE')).toBeTruthy();
  await fireEvent.press(screen.getByLabelText("Kai's screen, live"));
  expect(router.push).toHaveBeenCalledWith(`/server/${NIGHT_OWLS}/stream/${STREAM}`);
});

// Fails if the page doesn't ask for the share when it opens, or goes on receiving it after it closes.
it('opening a stream watches it and closing stops', async () => {
  connect();
  const loop = startEventLoop(core, onEvents);
  await core.voiceJoin(NIGHT_OWLS, CHANNELS.lounge);
  await draw(<StreamPage serverKey={NIGHT_OWLS} streamKey={STREAM} />);
  const watches = () => core.calls.filter((call) => call.method === 'streamWatch').map((call) => call.args);
  expect(watches()).toEqual([[STREAM, true]]);
  // The core answers with the picture.
  await act(async () => {
    await settle();
  });
  expect(screen.getByTestId('video-503')).toBeTruthy();
  expect(lastWants().map((want) => want.trackId)).toEqual(['screen-1001']);
  await act(async () => {
    screen.unmount();
    await settle();
  });
  expect(watches()).toEqual([
    [STREAM, true],
    [STREAM, false],
  ]);
  expect(lastWants()).toEqual([]);
  loop.stop();
});

// Fails if a share that ended leaves the page showing a dead picture.
it('a stream that ends says so', async () => {
  connect();
  await draw(<StreamPage serverKey={NIGHT_OWLS} streamKey={STREAM} />);
  await act(async () => {
    onEvents([new MobileEvent.StreamDeleted({ serverKey: NIGHT_OWLS, streamKey: STREAM, channelId: CHANNELS.lounge })]);
    await settle();
  });
  expect(screen.getByText('This screen share has ended.')).toBeTruthy();
});

// Fails if the share's sound can't be turned down or off from its page.
it('the stream page has its own volume and mute', async () => {
  connect();
  await draw(<StreamPage serverKey={NIGHT_OWLS} streamKey={STREAM} />);
  await fireEvent.press(screen.getByLabelText('Mute'));
  expect(core.calls.filter((call) => call.method === 'setStreamMute').map((call) => call.args)).toEqual([[NIGHT_OWLS, '1001', true]]);
  expect(screen.getByLabelText('Unmute')).toBeTruthy();
});

it('stream keys are parsed, others are not', () => {
  expect(parseStreamKey(STREAM)).toEqual({ channelId: CHANNELS.lounge, userId: '1001' });
  expect(parseStreamKey('stream:1')).toBeNull();
  expect(parseStreamKey('nope:1:2')).toBeNull();
  expect(SELF_ID).toBeTruthy();
});
