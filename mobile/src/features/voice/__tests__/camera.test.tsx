// Phone P7, Task 11: your camera in a call.
import { act, fireEvent, render, screen } from '@testing-library/react-native';
import { Platform, PermissionsAndroid } from 'react-native';
import { GestureHandlerRootView } from 'react-native-gesture-handler';
import { ConnectionRecord, MobileError, MobileEvent } from '@opencord/core-native';

import { startEventLoop } from '@/core';
import type { FakeCore } from '@/core/fake/FakeCore';
import { CHANNELS, NIGHT_OWLS, snapshot } from '@/core/fake/world';
import { onEvents, setToaster, useAppStore } from '@/state/store';
import { freshStore, settle } from '@/test/store';

import { nearestCorner, PREVIEW_HEIGHT, PREVIEW_WIDTH } from '../SelfPreview';
import { forgetVideoWants } from '../videoWants';
import { VoicePane } from '../VoicePane';

jest.mock('expo-router', () => ({ router: { back: jest.fn(), push: jest.fn() } }));
jest.mock('@opencord/video-view', () => {
  const { View } = jest.requireActual('react-native');
  const React = jest.requireActual('react');
  return {
    available: true,
    flipCamera: jest.fn(),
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
const mockGranted = jest.fn(async () => ({ granted: true }));
jest.mock('expo-image-picker', () => ({
  getCameraPermissionsAsync: jest.fn(async () => ({ granted: false })),
  requestCameraPermissionsAsync: () => mockGranted(),
}));
const mockConfirm = jest.fn();
jest.mock('@/ui/confirm', () => ({ confirm: (...args: unknown[]) => mockConfirm(...args) }));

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

const cameraCalls = () => core.calls.filter((call) => call.method === 'cameraStart' || call.method === 'cameraStop').map((call) => call.method);

beforeEach(async () => {
  jest.clearAllMocks();
  forgetVideoWants();
  core = freshStore();
  loop = startEventLoop(core, onEvents);
  await settle();
});

afterEach(() => {
  loop.stop();
  jest.restoreAllMocks();
});

async function joinLounge() {
  await core.voiceJoin(NIGHT_OWLS, CHANNELS.lounge);
  useAppStore.setState({ myVoice: { serverKey: NIGHT_OWLS, channelId: CHANNELS.lounge, muted: false, deafened: false, link: { state: 'connected' } } as never });
  await settle();
}

// Fails if the camera button shows when the phone, the server or the user's access can't have a camera.
it('the button shows only when allowed', async () => {
  connect();
  await settle();
  await joinLounge();
  await draw();
  expect(screen.getByLabelText('Turn camera on')).toBeTruthy();
  screen.unmount();

  connect((snap) => {
    snap.voiceSettings = { ...snap.voiceSettings, cameraAllowed: false };
  });
  await settle();
  await draw();
  expect(screen.queryByLabelText('Turn camera on')).toBeNull();
  screen.unmount();

  connect((snap) => {
    snap.serverAccess = { ...snap.serverAccess, video: false };
  });
  await settle();
  await draw();
  expect(screen.queryByLabelText('Turn camera on')).toBeNull();
  screen.unmount();

  connect();
  await settle();
  jest.spyOn(core, 'videoSupport').mockReturnValue({ receive: true, camera: false, screen: false, screenReason: undefined, screenSound: false });
  await draw();
  expect(screen.queryByLabelText('Turn camera on')).toBeNull();
});

// Fails if the button doesn't turn the camera on and off in the core, or your own picture isn't the small preview.
it('on and off reach the core, and you see yourself as the preview', async () => {
  connect();
  await settle();
  await joinLounge();
  await draw();
  await fireEvent.press(screen.getByLabelText('Turn camera on'));
  await act(async () => {
    await settle();
  });
  expect(cameraCalls()).toEqual(['cameraStart']);
  expect(screen.getByTestId('self-preview')).toBeTruthy();
  // The camera's own preview, once: the core announces no track for your own camera, and your tile stays an avatar.
  expect(screen.getAllByTestId('camera-preview')).toHaveLength(1);
  await fireEvent.press(screen.getByLabelText('Turn camera off'));
  await act(async () => {
    await settle();
  });
  expect(cameraCalls()).toEqual(['cameraStart', 'cameraStop']);
  expect(screen.queryByTestId('self-preview')).toBeNull();
});

// Fails if the camera ending by itself (another app took it) leaves the button and the preview showing it on.
it('the camera stopping by itself turns the button and the preview off and says so', async () => {
  connect();
  await settle();
  await joinLounge();
  await draw();
  const shown: string[] = [];
  setToaster((text) => shown.push(text));
  await fireEvent.press(screen.getByLabelText('Turn camera on'));
  await act(async () => {
    await settle();
  });
  expect(screen.getByTestId('self-preview')).toBeTruthy();
  await act(async () => {
    onEvents([new MobileEvent.CameraStopped({ message: 'Another app is using the camera' })]);
    await settle();
  });
  expect(screen.queryByTestId('self-preview')).toBeNull();
  expect(screen.getByLabelText('Turn camera on')).toBeTruthy();
  expect(shown).toEqual(['Another app is using the camera']);
  setToaster(() => {});
});

// Fails if the server's refusal (a full call of cameras) isn't shown in its own words.
it("a refusal shows the server's words", async () => {
  connect();
  await settle();
  await joinLounge();
  await draw();
  core.failNext('cameraStart', new MobileError.Server({ code: 'max_camera_participants', message: 'Only 8 cameras fit in a call.', retryAfterMs: undefined }));
  await fireEvent.press(screen.getByLabelText('Turn camera on'));
  await act(async () => {
    await settle();
  });
  expect(useAppStore.getState().toasts.map((toast) => toast.text)).toEqual(['Only 8 cameras fit in a call.']);
  expect(screen.queryByTestId('self-preview')).toBeNull();
});

// Fails if a refused camera permission still starts the camera, or says nothing.
it('without the permission nothing starts and it says why', async () => {
  const original = Platform.OS;
  Object.defineProperty(Platform, 'OS', { value: 'android', configurable: true });
  jest.spyOn(PermissionsAndroid, 'check').mockResolvedValue(false);
  jest.spyOn(PermissionsAndroid, 'request').mockResolvedValue('denied');
  try {
    connect();
    await settle();
    await joinLounge();
    await draw();
    await fireEvent.press(screen.getByLabelText('Turn camera on'));
    await act(async () => {
      await settle();
    });
    expect(cameraCalls()).toEqual([]);
    expect(mockConfirm).toHaveBeenCalledWith(expect.objectContaining({ title: 'Opencord needs the camera to show you in a call.' }));
  } finally {
    Object.defineProperty(Platform, 'OS', { value: original, configurable: true });
  }
});

// Fails if a refusal on iOS, asked from JavaScript, still starts the camera or says nothing.
it('on iOS a refused camera is explained before anything starts', async () => {
  mockGranted.mockResolvedValueOnce({ granted: false });
  connect();
  await settle();
  await joinLounge();
  await draw();
  await fireEvent.press(screen.getByLabelText('Turn camera on'));
  await act(async () => {
    await settle();
  });
  expect(cameraCalls()).toEqual([]);
  expect(mockConfirm).toHaveBeenCalledWith(expect.objectContaining({ title: 'Opencord needs the camera to show you in a call.' }));
});

// Fails if the preview doesn't settle into the corner nearest where it was let go.
it('the preview goes to the nearest corner', () => {
  expect(nearestCorner(0, 0, 400, 600)).toEqual({ right: false, bottom: false });
  expect(nearestCorner(400 - PREVIEW_WIDTH, 0, 400, 600)).toEqual({ right: true, bottom: false });
  expect(nearestCorner(0, 600 - PREVIEW_HEIGHT, 400, 600)).toEqual({ right: false, bottom: true });
  expect(nearestCorner(400 - PREVIEW_WIDTH, 600 - PREVIEW_HEIGHT, 400, 600)).toEqual({ right: true, bottom: true });
});
