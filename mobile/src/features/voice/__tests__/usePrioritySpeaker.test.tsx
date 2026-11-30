// Priority speaker (P5 Task 5): a long press on Mute holds it while the
// finger is down, for those with PRIORITY_SPEAKER in the call's channel.
// Held, it must be let go (`false` sent to the core) on every way out.
import { act, fireEvent, render, screen, type RenderResult } from '@testing-library/react-native';
import { ConnectionRecord, MobileEvent, VoiceLinkState } from '@opencord/core-native';
import * as Haptics from 'expo-haptics';
import { AppState, type AppStateStatus } from 'react-native';
import { GestureHandlerRootView } from 'react-native-gesture-handler';

import type { FakeCore } from '@/core/fake/FakeCore';
import { CHANNELS, NIGHT_OWLS, SELF_ID, snapshot } from '@/core/fake/world';
import { onEvents, useAppStore } from '@/state/store';
import { freshStore, settle } from '@/test/store';

// Android's bar, by its own file: jest resolves `../ControlBar` to iOS's.
import { ControlBar as AndroidBar } from '../ControlBar.tsx';
import { ControlBar as IosBar } from '../ControlBar.ios';

jest.mock('expo-haptics', () => ({
  selectionAsync: jest.fn(async () => {}),
  impactAsync: jest.fn(async () => {}),
  ImpactFeedbackStyle: { Light: 'light', Medium: 'medium', Heavy: 'heavy' },
}));

// The SwiftUI hold gesture: the jest Button drops its modifiers, so the
// gesture hands its listener here, and a test plays the native events.
let mockHoldListener: ((held: boolean) => void) | null = null;
jest.mock('../holdGesture', () => ({
  holdGesture: (onHeld: (held: boolean) => void) => {
    mockHoldListener = onHeld;
    return { $type: 'opencordHold' };
  },
}));

let core: FakeCore;
let appStateListener: ((state: AppStateStatus) => void) | null = null;

/** This device in Lounge on Night Owls; `priority` is PRIORITY_SPEAKER there. */
async function inLounge(priority = true): Promise<void> {
  const snap = snapshot(NIGHT_OWLS);
  snap.access = snap.access.map((entry) => ({ ...entry, prioritySpeaker: priority }));
  onEvents([
    new MobileEvent.Connection({ serverKey: NIGHT_OWLS, state: new ConnectionRecord.Connected() }),
    new MobileEvent.Ready({ snapshot: snap }),
    new MobileEvent.VoiceStateChanged({
      serverKey: NIGHT_OWLS,
      state: { userId: SELF_ID, channelId: CHANNELS.lounge, thisDevice: true, selfMute: false, selfDeaf: false, serverMute: false, serverDeaf: false },
    }),
  ]);
  await settle();
  // The link as a connected call has it, whatever the fake's events say.
  useAppStore.setState({ myVoice: { serverKey: NIGHT_OWLS, channelId: CHANNELS.lounge, link: new VoiceLinkState.Connected(), muted: false, deafened: false } });
}

const props = () => ({
  muted: false,
  deafened: false,
  onToggleMute: jest.fn(),
  onToggleDeafen: jest.fn(),
  onLeave: jest.fn(),
});

async function android(onToggleMute = jest.fn()): Promise<RenderResult> {
  return render(
    <GestureHandlerRootView>
      <AndroidBar {...props()} onToggleMute={onToggleMute} />
    </GestureHandlerRootView>,
  );
}

async function ios(onToggleMute = jest.fn()): Promise<RenderResult> {
  return render(
    <GestureHandlerRootView>
      <IosBar {...props()} onToggleMute={onToggleMute} />
    </GestureHandlerRootView>,
  );
}

/** The Android button's native events, as the gesture handler sends them. */
async function button(name: 'buttonLongPress' | 'buttonPressOut' | 'buttonPress'): Promise<void> {
  await act(async () => {
    fireEvent(screen.getByTestId('control-mute'), name, { nativeEvent: {} });
  });
}

async function nativeHold(held: boolean): Promise<void> {
  await act(async () => {
    mockHoldListener?.(held);
  });
}

beforeEach(() => {
  core = freshStore();
  jest.clearAllMocks();
  mockHoldListener = null;
  appStateListener = null;
  jest.spyOn(AppState, 'addEventListener').mockImplementation((type, listener) => {
    if (type === 'change') appStateListener = listener as (state: AppStateStatus) => void;
    return { remove: jest.fn() } as unknown as ReturnType<typeof AppState.addEventListener>;
  });
});

afterEach(() => {
  jest.restoreAllMocks();
});

describe('priority speaker is released on every way out', () => {
  // Fails if lifting the finger after a long press leaves it held.
  it('finger up', async () => {
    await inLounge();
    const view = await android();
    await button('buttonLongPress');
    expect(core.prioritySpeakerHeld).toBe(true);
    expect(screen.getByText('Priority speaker')).toBeTruthy();
    expect(Haptics.selectionAsync).toHaveBeenCalledTimes(1);
    await button('buttonPressOut');
    expect(core.prioritySpeakerHeld).toBe(false);
    expect(screen.queryByText('Priority speaker')).toBeNull();
    await view.unmount();
  });

  // Fails if a cancelled SwiftUI gesture (the system took the touch) leaves
  // it held: SwiftUI resets the gesture's state, reported as not held.
  it('gesture cancel', async () => {
    await inLounge();
    const view = await ios();
    await nativeHold(true);
    expect(core.prioritySpeakerHeld).toBe(true);
    expect(screen.getByText('Priority speaker')).toBeTruthy();
    await nativeHold(false);
    expect(core.prioritySpeakerHeld).toBe(false);
    expect(screen.queryByText('Priority speaker')).toBeNull();
    await view.unmount();
  });

  // Fails if the app going to the background with the finger down (a call
  // comes in, the screen locks) leaves it held: no finger-up ever arrives.
  it('AppState leaving active', async () => {
    await inLounge();
    const view = await android();
    await button('buttonLongPress');
    expect(core.prioritySpeakerHeld).toBe(true);
    await act(async () => {
      appStateListener?.('background');
    });
    expect(core.prioritySpeakerHeld).toBe(false);
    expect(screen.queryByText('Priority speaker')).toBeNull();
    await view.unmount();
  });

  // Fails if the call ending under a held press (dropped, kicked, left from
  // the notification) leaves it held, while the bar is still on screen.
  it('leaving the call', async () => {
    await inLounge();
    const view = await android();
    await button('buttonLongPress');
    expect(core.prioritySpeakerHeld).toBe(true);
    await act(async () => {
      useAppStore.setState({ myVoice: null });
    });
    expect(core.prioritySpeakerHeld).toBe(false);
    await view.unmount();
  });

  // Fails if the bar going away under a held press leaves it held.
  it('unmounting', async () => {
    await inLounge();
    const view = await ios();
    await nativeHold(true);
    expect(core.prioritySpeakerHeld).toBe(true);
    const calls = core.calls.filter((call) => call.method === 'prioritySpeakerSet').length;
    await view.unmount();
    expect(core.prioritySpeakerHeld).toBe(false);
    expect(core.calls.filter((call) => call.method === 'prioritySpeakerSet')).toHaveLength(calls + 1);
  });
});

describe('only with the permission', () => {
  // Fails if someone without PRIORITY_SPEAKER in the channel can hold it,
  // or if iOS puts the hold gesture on their Mute button at all.
  it('without PRIORITY_SPEAKER a long press holds nothing', async () => {
    await inLounge(false);
    const androidView = await android();
    await button('buttonLongPress');
    expect(screen.queryByText('Priority speaker')).toBeNull();
    await button('buttonPressOut');
    await androidView.unmount();

    const iosView = await ios();
    expect(mockHoldListener).toBeNull();
    await iosView.unmount();

    expect(core.calls.some((call) => call.method === 'prioritySpeakerSet')).toBe(false);
    expect(Haptics.selectionAsync).not.toHaveBeenCalled();
  });

  it('with it, iOS puts the hold gesture on Mute', async () => {
    await inLounge(true);
    const view = await ios();
    expect(mockHoldListener).not.toBeNull();
    await view.unmount();
  });
});

describe('a hold is not a tap', () => {
  // Fails if letting go of priority speaker also toggles Mute: the button's
  // own tap can follow a long press (SwiftUI's does).
  it('the tap that ends a hold leaves Mute alone; a later tap toggles it', async () => {
    await inLounge();
    let now = 1_000_000;
    jest.spyOn(Date, 'now').mockImplementation(() => now);
    const toggle = jest.fn();
    const view = await ios(toggle);
    await nativeHold(true);
    await act(async () => {
      fireEvent.press(screen.getByTestId('control-mute'));
    });
    await nativeHold(false);
    await act(async () => {
      fireEvent.press(screen.getByTestId('control-mute'));
    });
    expect(toggle).not.toHaveBeenCalled();
    now += 2_000;
    await act(async () => {
      fireEvent.press(screen.getByTestId('control-mute'));
    });
    expect(toggle).toHaveBeenCalledTimes(1);
    await view.unmount();
  });
});
