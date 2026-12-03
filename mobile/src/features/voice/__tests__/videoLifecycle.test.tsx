// Phone P7, Task 8: the decoder budget's waiting tiles, and video in the background.
import { act, render, screen } from '@testing-library/react-native';
import { AppState, type AppStateStatus, View } from 'react-native';
import { GestureHandlerRootView } from 'react-native-gesture-handler';
import { ConnectionRecord, MobileEvent, VideoTrackKindRecord } from '@opencord/core-native';
import * as videoView from '@opencord/video-view';

import type { FakeCore } from '@/core/fake/FakeCore';
import { CHANNELS, NIGHT_OWLS, snapshot } from '@/core/fake/world';
import { onEvents, useAppStore } from '@/state/store';
import type { VideoTrackState, VoiceMember } from '@/state/types';
import { freshStore, settle } from '@/test/store';

import { ParticipantTile } from '../ParticipantTile';
import { useVideoLifecycle, videoRunsIn } from '../useVideoLifecycle';
import { forgetVideoWants } from '../videoWants';
import { VoicePane } from '../VoicePane';

// The native side, faked: tiles take one of `decoders` as they mount, in
// order, and a tile without one is told it waits until one is freed, as
// DecoderBudget does on the phone.
const fakeNative = { decoders: 4, holders: [] as string[], waiters: [] as { viewId: string; tell: (waiting: boolean) => void }[] };

jest.mock('@opencord/video-view', () => {
  const React = jest.requireActual('react');
  const { View: NativeView } = jest.requireActual('react-native');
  function VideoTile({ viewId, onWaitingChange }: { viewId: string; onWaitingChange?: (waiting: boolean) => void }) {
    React.useEffect(() => {
      const tell = (waiting: boolean) => onWaitingChange?.(waiting);
      if (fakeNative.holders.length < fakeNative.decoders) fakeNative.holders.push(viewId);
      else {
        fakeNative.waiters.push({ viewId, tell });
        tell(true);
      }
      return () => {
        fakeNative.waiters = fakeNative.waiters.filter((waiter) => waiter.viewId !== viewId);
        if (!fakeNative.holders.includes(viewId)) return;
        fakeNative.holders = fakeNative.holders.filter((holder) => holder !== viewId);
        const next = fakeNative.waiters.shift();
        if (next) {
          fakeNative.holders.push(next.viewId);
          next.tell(false);
        }
      };
      // eslint-disable-next-line react-hooks/exhaustive-deps
    }, [viewId]);
    return React.createElement(NativeView, { testID: `video-${viewId}` });
  }
  return { available: true, VideoTile, setVideoActive: jest.fn(), addScreenBroadcastListener: () => ({ remove() {} }) };
});
jest.mock('expo-router', () => ({ router: { back: jest.fn(), push: jest.fn() } }));
jest.mock('expo-audio', () => ({
  getRecordingPermissionsAsync: jest.fn(async () => ({ granted: true, canAskAgain: true, status: 'granted' })),
  requestRecordingPermissionsAsync: jest.fn(async () => ({ granted: true, canAskAgain: true, status: 'granted' })),
  requestNotificationPermissionsAsync: jest.fn(async () => ({ granted: true, canAskAgain: true, status: 'granted' })),
  setAudioModeAsync: jest.fn(async () => {}),
}));

const setVideoActive = videoView.setVideoActive as jest.Mock;
let core: FakeCore;
// Every screen's AppState listeners (the call has others too).
let appStateListeners: ((state: AppStateStatus) => void)[] = [];
const appStateTo = (state: AppStateStatus) => appStateListeners.forEach((listener) => listener(state));

const member = (userId: string): VoiceMember => ({
  userId,
  name: `Person ${userId}`,
  muted: false,
  deafened: false,
  speaking: false,
  isSelf: false,
});

const track = (userId: string): VideoTrackState => ({
  serverKey: NIGHT_OWLS,
  channelId: CHANNELS.lounge,
  userId,
  trackId: `camera-${userId}`,
  kind: VideoTrackKindRecord.Camera,
  viewId: `50${userId}`,
  width: 640,
  height: 360,
});

const wantsCalls = () =>
  core.calls.filter((call) => call.method === 'videoSetWants').map((call) => call.args[0] as { trackId: string; width: number; height: number }[]);

function Lifecycle() {
  useVideoLifecycle();
  return null;
}

beforeEach(() => {
  jest.clearAllMocks();
  forgetVideoWants();
  fakeNative.holders = [];
  fakeNative.waiters = [];
  core = freshStore();
  appStateListeners = [];
  jest.spyOn(AppState, 'addEventListener').mockImplementation((type, listener) => {
    if (type === 'change') appStateListeners.push(listener as (state: AppStateStatus) => void);
    return { remove: jest.fn() } as unknown as ReturnType<typeof AppState.addEventListener>;
  });
});

afterEach(() => {
  jest.restoreAllMocks();
});

// Fails if a camera tile with no decoder shows a blank (or black) picture
// instead of its person's avatar, if it is unmounted to show the avatar (it
// would lose its place in the queue and never get a decoder), or if the
// avatar stays once the freed decoder reaches it.
it('a fifth tile waits for a decoder', async () => {
  function Grid({ people }: { people: string[] }) {
    return (
      <View>
        {people.map((userId) => (
          <ParticipantTile
            key={userId}
            serverKey={NIGHT_OWLS}
            channelId={CHANNELS.lounge}
            member={member(userId)}
            width={160}
            height={90}
            track={track(userId)}
          />
        ))}
      </View>
    );
  }
  const people = ['1', '2', '3', '4', '5'];
  const view = await render(
    <GestureHandlerRootView style={{ flex: 1 }}>
      <Grid people={people} />
    </GestureHandlerRootView>,
  );
  await act(async () => {
    await settle();
  });
  expect(fakeNative.holders).toEqual(['501', '502', '503', '504']);
  // Every tile is mounted, the fifth with the avatar over it.
  for (const userId of people) expect(screen.getByTestId(`video-50${userId}`)).toBeTruthy();
  expect(screen.getAllByTestId('participant-video-waiting')).toHaveLength(1);

  // The first person leaves: their decoder goes to the fifth tile.
  await act(async () => {
    view.rerender(
      <GestureHandlerRootView style={{ flex: 1 }}>
        <Grid people={people.slice(1)} />
      </GestureHandlerRootView>,
    );
    await settle();
  });
  expect(fakeNative.holders).toEqual(['502', '503', '504', '505']);
  expect(screen.queryByTestId('participant-video-waiting')).toBeNull();
  expect(screen.getByTestId('video-505')).toBeTruthy();
});

// Fails if the background leaves decoders or the camera running (the
// systems take them away there), if the camera's track is ended instead
// (others should see its last picture, then the avatar), if the node keeps
// sending pictures nobody can see, or if coming back doesn't start the
// decoders and send the wants again (which is what makes the core ask each
// watched track for a keyframe: video.rs apply_wants; the tile's own
// view_ready asks too, pinned natively in TileSurfaceTest and TilesTests).
it('the background stops decoders and the camera, and the foreground asks for keyframes', async () => {
  useAppStore.setState({ myVoice: { serverKey: NIGHT_OWLS, channelId: CHANNELS.lounge, muted: false, deafened: false, link: { state: 'connected' } } as never });
  onEvents([
    new MobileEvent.Connection({ serverKey: NIGHT_OWLS, state: new ConnectionRecord.Connected() }),
    new MobileEvent.Ready({ snapshot: snapshot(NIGHT_OWLS) }),
  ]);
  await act(async () => {
    render(
      <GestureHandlerRootView style={{ flex: 1 }}>
        <Lifecycle />
        <VoicePane serverKey={NIGHT_OWLS} channelId={CHANNELS.lounge} />
      </GestureHandlerRootView>,
    );
    await settle();
  });
  await act(async () => {
    onEvents([
      new MobileEvent.VideoTrackAdded({
        serverKey: NIGHT_OWLS,
        channelId: CHANNELS.lounge,
        userId: '1001',
        trackId: 'camera-1001',
        kind: VideoTrackKindRecord.Camera,
        viewId: '501',
        width: 640,
        height: 360,
      }),
    ]);
    await settle();
  });
  const watched = wantsCalls().at(-1) ?? [];
  expect(watched.map((want) => want.trackId)).toEqual(['camera-1001']);
  expect(watched[0]?.width).toBeGreaterThan(0);
  expect(setVideoActive).not.toHaveBeenCalled();
  const before = core.calls.length;

  await act(async () => {
    appStateTo('background');
    await settle();
  });
  expect(setVideoActive.mock.calls).toEqual([[false]]);
  expect(wantsCalls().at(-1)).toEqual([]);
  // The camera's track stays: the native sender pauses, the core isn't told to stop it.
  const during = core.calls.slice(before).map((call) => call.method);
  expect(during).not.toContain('cameraStop');
  expect(during).not.toContain('streamWatch');

  // Still out of the foreground (iOS passes through inactive): nothing more.
  await act(async () => {
    appStateTo('inactive');
    await settle();
  });
  expect(setVideoActive).toHaveBeenCalledTimes(1);

  await act(async () => {
    appStateTo('active');
    await settle();
  });
  expect(setVideoActive.mock.calls).toEqual([[false], [true]]);
  expect(wantsCalls().at(-1)).toEqual(watched);
  expect(screen.getByTestId('video-501')).toBeTruthy();
});

// Fails if a layout change while in the background (a rotation, a track
// coming) asks the core for pictures nobody can see.
it('wants stay empty while in the background', async () => {
  useAppStore.setState({ myVoice: { serverKey: NIGHT_OWLS, channelId: CHANNELS.lounge, muted: false, deafened: false, link: { state: 'connected' } } as never });
  onEvents([
    new MobileEvent.Connection({ serverKey: NIGHT_OWLS, state: new ConnectionRecord.Connected() }),
    new MobileEvent.Ready({ snapshot: snapshot(NIGHT_OWLS) }),
  ]);
  await act(async () => {
    render(
      <GestureHandlerRootView style={{ flex: 1 }}>
        <Lifecycle />
        <VoicePane serverKey={NIGHT_OWLS} channelId={CHANNELS.lounge} />
      </GestureHandlerRootView>,
    );
    await settle();
  });
  await act(async () => {
    appStateTo('background');
    await settle();
  });
  await act(async () => {
    onEvents([
      new MobileEvent.VideoTrackAdded({
        serverKey: NIGHT_OWLS,
        channelId: CHANNELS.lounge,
        userId: '1001',
        trackId: 'camera-1001',
        kind: VideoTrackKindRecord.Camera,
        viewId: '501',
        width: 640,
        height: 360,
      }),
    ]);
    await settle();
  });
  expect(wantsCalls().at(-1)).toEqual([]);
  await act(async () => {
    appStateTo('active');
    await settle();
  });
  expect(wantsCalls().at(-1)?.map((want) => want.trackId)).toEqual(['camera-1001']);
});

it('video runs only in the foreground', () => {
  expect(videoRunsIn('active')).toBe(true);
  expect(videoRunsIn('unknown')).toBe(true);
  expect(videoRunsIn('inactive')).toBe(false);
  expect(videoRunsIn('background')).toBe(false);
});

// Fails if a hook mounted while the app is already in the background (a
// call kept alive by its service) lets video start.
it('mounted in the background, video starts stopped', async () => {
  Object.defineProperty(AppState, 'currentState', { configurable: true, get: () => 'background' });
  try {
    await act(async () => {
      render(<Lifecycle />);
      await settle();
    });
    expect(setVideoActive.mock.calls).toEqual([[false]]);
    expect(wantsCalls().at(-1)).toEqual([]);
  } finally {
    Object.defineProperty(AppState, 'currentState', { configurable: true, get: () => 'active' });
  }
});
