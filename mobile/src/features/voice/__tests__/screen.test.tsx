// Phone P7, Task 14: sharing your screen in a call.
import { act, fireEvent, render, screen } from '@testing-library/react-native';
import { GestureHandlerRootView } from 'react-native-gesture-handler';
import { ConnectionRecord, MobileError, MobileEvent } from '@opencord/core-native';

import { startEventLoop } from '@/core';
import type { FakeCore } from '@/core/fake/FakeCore';
import { CHANNELS, NIGHT_OWLS, snapshot } from '@/core/fake/world';
import { adoptBroadcast } from '@/state/actions/voice';
import { onEvents, setToaster, useAppStore } from '@/state/store';
import { freshStore, settle } from '@/test/store';

import { forgetVideoWants } from '../videoWants';
import { VoicePane } from '../VoicePane';

const mockPrepare = jest.fn();
const mockCancel = jest.fn();
jest.mock('expo-router', () => ({ router: { back: jest.fn(), push: jest.fn() } }));
jest.mock('@opencord/video-view', () => {
  const { View } = jest.requireActual('react-native');
  const React = jest.requireActual('react');
  return {
    available: true,
    flipCamera: jest.fn(),
    prepareScreenShare: () => mockPrepare(),
    cancelScreenShare: () => mockCancel(),
    addScreenBroadcastListener: () => ({ remove() {} }),
    CameraPreview: () => React.createElement(View, { testID: 'camera-preview' }),
    VideoTile: ({ viewId }: { viewId: string }) => React.createElement(View, { testID: `video-${viewId}` }),
  };
});
jest.mock('expo-audio', () => ({
  getRecordingPermissionsAsync: jest.fn(async () => ({ granted: true, canAskAgain: true, status: 'granted' })),
  requestRecordingPermissionsAsync: jest.fn(async () => ({ granted: true, canAskAgain: true, status: 'granted' })),
  requestNotificationPermissionsAsync: jest.fn(async () => ({ granted: true, canAskAgain: true, status: 'granted' })),
  setAudioModeAsync: jest.fn(async () => {}),
}));

let core: FakeCore;
let loop: ReturnType<typeof startEventLoop>;

function connect(change?: (snap: ReturnType<typeof snapshot>) => void) {
  const snap = snapshot(NIGHT_OWLS);
  change?.(snap);
  onEvents([
    new MobileEvent.Connection({ serverKey: NIGHT_OWLS, state: new ConnectionRecord.Connected() }),
    new MobileEvent.Ready({ snapshot: snap }),
  ]);
}

async function draw() {
  await act(async () => {
    render(
      <GestureHandlerRootView style={{ flex: 1 }}>
        <VoicePane serverKey={NIGHT_OWLS} channelId={CHANNELS.lounge} />
      </GestureHandlerRootView>,
    );
    await settle();
  });
}

async function joinLounge() {
  await core.voiceJoin(NIGHT_OWLS, CHANNELS.lounge);
  useAppStore.setState({ myVoice: { serverKey: NIGHT_OWLS, channelId: CHANNELS.lounge, muted: false, deafened: false, link: { state: 'connected' } } as never });
  await settle();
}

const screenCalls = () => core.calls.filter((call) => call.method === 'screenShareStart' || call.method === 'screenShareStop').map((call) => call.method);

beforeEach(async () => {
  jest.clearAllMocks();
  forgetVideoWants();
  mockPrepare.mockResolvedValue({ width: 1080, height: 2400 });
  core = freshStore();
  loop = startEventLoop(core, onEvents);
  await settle();
});

afterEach(() => {
  loop.stop();
  jest.restoreAllMocks();
});

// Fails if the button shows where the phone or the user's access can't share.
it('the button shows only when allowed', async () => {
  connect();
  await settle();
  await joinLounge();
  await draw();
  expect(screen.getByLabelText('Share screen')).toBeTruthy();
  screen.unmount();

  connect((snap) => {
    snap.serverAccess = { ...snap.serverAccess, screenshare: false };
  });
  await settle();
  await draw();
  expect(screen.queryByLabelText('Share screen')).toBeNull();
  screen.unmount();

  connect();
  await settle();
  jest.spyOn(core, 'videoSupport').mockReturnValue({ receive: true, camera: true, screen: false, screenReason: undefined, screenSound: false });
  await draw();
  expect(screen.queryByLabelText('Share screen')).toBeNull();
});

// Fails if the share goes live without the system's yes, at another size than it gave, or isn't stopped by the button.
it('consent first, then live at the screen size; the button stops it', async () => {
  connect();
  await settle();
  await joinLounge();
  await draw();
  await fireEvent.press(screen.getByLabelText('Share screen'));
  await act(async () => {
    await settle();
  });
  expect(mockPrepare).toHaveBeenCalledTimes(1);
  const start = core.calls.find((call) => call.method === 'screenShareStart');
  expect(start?.args[1]).toBe(1080);
  expect(start?.args[2]).toBe(2400);
  expect(screen.getByLabelText('Stop sharing screen')).toBeTruthy();
  await fireEvent.press(screen.getByLabelText('Stop sharing screen'));
  await act(async () => {
    await settle();
  });
  expect(screenCalls()).toEqual(['screenShareStart', 'screenShareStop']);
  expect(screen.getByLabelText('Share screen')).toBeTruthy();
});

// Fails if saying no to the system's dialog still goes live.
it('a no from the system starts nothing', async () => {
  mockPrepare.mockResolvedValue(null);
  connect();
  await settle();
  await joinLounge();
  await draw();
  await fireEvent.press(screen.getByLabelText('Share screen'));
  await act(async () => {
    await settle();
  });
  expect(screenCalls()).toEqual([]);
  expect(screen.getByLabelText('Share screen')).toBeTruthy();
});

// Fails if a core refusal leaves the system's capture running or the button on.
it('a refusal from the core cancels the capture and says why', async () => {
  connect();
  await settle();
  await joinLounge();
  await draw();
  core.failNext('screenShareStart', new MobileError.Server({ code: 'forbidden', message: 'You cannot share here.', retryAfterMs: undefined }));
  await fireEvent.press(screen.getByLabelText('Share screen'));
  await act(async () => {
    await settle();
  });
  expect(mockCancel).toHaveBeenCalledTimes(1);
  expect(useAppStore.getState().toasts.map((toast) => toast.text)).toEqual(['You cannot share here.']);
  expect(screen.getByLabelText('Share screen')).toBeTruthy();
});

// Fails if the system ending the share leaves the button on, or says nothing.
it('the share ending by itself turns the button off and says so', async () => {
  const toasts: string[] = [];
  setToaster((text) => toasts.push(text));
  connect();
  await settle();
  await joinLounge();
  await draw();
  await fireEvent.press(screen.getByLabelText('Share screen'));
  await act(async () => {
    await settle();
  });
  expect(screen.getByLabelText('Stop sharing screen')).toBeTruthy();
  await act(async () => {
    onEvents([new MobileEvent.ScreenShareStopped({ message: 'Screen sharing was stopped.' })]);
    await settle();
  });
  expect(screen.getByLabelText('Share screen')).toBeTruthy();
  expect(toasts).toContain('Screen sharing was stopped.');
});

// Fails if a Control Center broadcast outside a call goes live, or one inside a call is ignored.
it('a broadcast from Control Center joins the call, and is refused outside one', async () => {
  connect();
  await settle();
  adoptBroadcast({ width: 1170, height: 2532 });
  expect(mockCancel).toHaveBeenCalledTimes(1);
  expect(screenCalls()).toEqual([]);
  await joinLounge();
  adoptBroadcast({ width: 1170, height: 2532 });
  await act(async () => {
    await settle();
  });
  expect(screenCalls()).toEqual(['screenShareStart']);
  expect(useAppStore.getState().myVoice?.screenOn).toBe(true);
});

// Fails if one broadcast answered twice starts two shares (or the second cancels the first).
it('a broadcast answered twice goes live once', async () => {
  connect();
  await settle();
  await joinLounge();
  adoptBroadcast({ width: 1170, height: 2532 });
  adoptBroadcast({ width: 1170, height: 2532 });
  await act(async () => {
    await settle();
  });
  expect(screenCalls()).toEqual(['screenShareStart']);
  expect(mockCancel).toHaveBeenCalledTimes(1);
  expect(useAppStore.getState().myVoice?.screenOn).toBe(true);
});
