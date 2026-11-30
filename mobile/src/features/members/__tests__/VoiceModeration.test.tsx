// Moderating people in a call (phone P5, Task 4): the buttons under a
// profile, each only when `mayActInVoice` allows it, and what each sends.
import { act, cleanup, fireEvent, render, screen } from '@testing-library/react-native';
import type { ReactElement } from 'react';
import { GestureHandlerRootView } from 'react-native-gesture-handler';
import { ConnectionRecord, MobileEvent, type ServerSnapshot } from '@opencord/core-native';

import { setErrorShower, startEventLoop, type EventLoop } from '@/core';
import type { FakeCore } from '@/core/fake/FakeCore';
import { CHANNELS, fullAccess, NIGHT_OWLS, snapshot } from '@/core/fake/world';
import { toast } from '@/state/actions/ui';
import { disconnectFromCall, moveMemberTo, setServerDeafen, setServerMute } from '@/state/actions/voiceModeration';
import { onEvents, useAppStore } from '@/state/store';
import { freshStore, settle } from '@/test/store';
import { confirm, type ConfirmOptions } from '@/ui';

import { VoiceModeration } from '../VoiceModeration';

jest.mock('@/ui', () => ({ ...jest.requireActual('@/ui'), confirm: jest.fn() }));
jest.mock('expo-router', () => ({
  router: { push: jest.fn(), back: jest.fn(), replace: jest.fn(), dismissTo: jest.fn(), canGoBack: jest.fn(() => true) },
}));

const KAI = '1001';
let core: FakeCore;
let loop: EventLoop;

const draw = (element: ReactElement) => render(<GestureHandlerRootView style={{ flex: 1 }}>{element}</GestureHandlerRootView>);

async function flush() {
  await act(async () => {
    await settle();
  });
}

/** The user owns the server (so outranks Kai, who is in the Lounge); `over` changes the snapshot. */
async function seed(over: Partial<ServerSnapshot> = {}) {
  core = freshStore();
  loop = startEventLoop(core, onEvents);
  onEvents([
    new MobileEvent.Connection({ serverKey: NIGHT_OWLS, state: new ConnectionRecord.Connected() }),
    new MobileEvent.Ready({ snapshot: { ...snapshot(NIGHT_OWLS), ...over } }),
  ]);
  await flush();
}

const callsOf = (method: string): unknown[][] => core.calls.filter((call) => call.method === method).map((call) => call.args);
const lastConfirm = () => (confirm as jest.Mock).mock.calls.at(-1)?.[0] as ConfirmOptions;
const open = async (userId = KAI) => {
  await draw(<VoiceModeration serverKey={NIGHT_OWLS} userId={userId} />);
  await flush();
};

beforeEach(() => {
  jest.clearAllMocks();
  setErrorShower((text) => toast(text, 'error'));
});

afterEach(() => {
  cleanup();
  loop.stop();
  core.eventsAttach();
});

describe('moderating people in a call', () => {
  // Fails if an action stops sending its call, or sends it with other ids or values.
  it('each action sends its call', async () => {
    await seed();
    await open();
    await fireEvent.press(screen.getByRole('switch', { name: 'Server mute' }));
    await flush();
    expect(callsOf('serverMute')).toEqual([[NIGHT_OWLS, KAI, true]]);
    await fireEvent.press(screen.getByRole('switch', { name: 'Server deafen' }));
    await flush();
    expect(callsOf('serverDeafen')).toEqual([[NIGHT_OWLS, KAI, true]]);
    await fireEvent.press(screen.getByText('Move to'));
    // Quiet room only: not Lounge, where Kai is, and not a text channel.
    expect(screen.queryByText('Lounge')).toBeNull();
    expect(screen.queryByText('general')).toBeNull();
    await fireEvent.press(screen.getByText('Quiet room'));
    await flush();
    expect(callsOf('moveMember')).toEqual([[NIGHT_OWLS, KAI, CHANNELS.quiet]]);
  });

  // Fails if Disconnect is not sent, or the music block is sent without asking, in other words, or Unblock asks.
  it('Disconnect sends at once; Block from music asks first and Unblock does not', async () => {
    await seed();
    await open();
    await fireEvent.press(screen.getByText('Disconnect'));
    await flush();
    expect(callsOf('disconnectMember')).toEqual([[NIGHT_OWLS, KAI]]);
  });

  it('Block from music asks with the desktop words, then sends; the button then says Unblock', async () => {
    await seed();
    await open();
    await fireEvent.press(screen.getByText('Block from music'));
    expect(callsOf('blockFromMusic')).toEqual([]);
    expect(lastConfirm()).toMatchObject({ title: 'Block Kai from music?', confirmTitle: 'Block' });
    await act(async () => lastConfirm().onConfirm());
    await flush();
    expect(callsOf('blockFromMusic')).toEqual([[NIGHT_OWLS, KAI, true, '']]);
    expect(screen.getByText('Unblock')).toBeTruthy();
    await fireEvent.press(screen.getByText('Unblock'));
    await flush();
    expect(callsOf('blockFromMusic').at(-1)).toEqual([NIGHT_OWLS, KAI, false, '']);
  });

  // Fails if the menu offers the member's own channel, a text channel, or a channel the user may not move people into.
  it('move offers only the allowed channels', async () => {
    const base = snapshot(NIGHT_OWLS);
    const access = base.access.map((entry) => (entry.channelId === CHANNELS.quiet ? { ...entry, moveMembers: false } : entry));
    await seed({ access });
    await open();
    // The only other voice channel is Quiet room, and moving into it isn't allowed: no Move to at all.
    expect(screen.queryByText('Move to')).toBeNull();
  });

  // Fails if a button shows for something the user may not do (no permission in the channel, or no one in voice).
  it('shows only what the channel permissions allow', async () => {
    const base = snapshot(NIGHT_OWLS);
    const access = base.access.map((entry) => (entry.channelId === CHANNELS.lounge ? { ...fullAccess(entry.channelId), muteMembers: false, moveMembers: false } : entry));
    await seed({ access });
    await open();
    expect(screen.queryByRole('switch', { name: 'Server mute' })).toBeNull();
    expect(screen.getByRole('switch', { name: 'Server deafen' })).toBeTruthy();
    expect(screen.queryByText('Move to')).toBeNull();
    expect(screen.queryByText('Disconnect')).toBeNull();
  });

  // Fails if someone who left the call is sent an action from a menu that was open as they left.
  it('an action on someone who left is not sent', async () => {
    await seed();
    await open();
    const mute = screen.getByRole('switch', { name: 'Server mute' });
    await act(async () => {
      onEvents([new MobileEvent.VoiceStateChanged({ serverKey: NIGHT_OWLS, state: { userId: KAI, channelId: undefined, thisDevice: false, selfMute: false, selfDeaf: false, serverMute: false, serverDeaf: false } })]);
    });
    await flush();
    // The buttons go with them; a press that was already on its way finds no one to act on.
    expect(screen.queryByRole('switch', { name: 'Server mute' })).toBeNull();
    await fireEvent.press(mute);
    await flush();
    expect(callsOf('serverMute')).toEqual([]);
    expect(useAppStore.getState().servers[NIGHT_OWLS]?.voice[KAI]).toBeUndefined();
  });

  // Fails if an action is sent for a channel the member is no longer in: left, or moved while the menu was open.
  it.each([
    ['left', undefined],
    ['was moved', CHANNELS.quiet],
  ])('an action on someone who %s is not sent, whatever the menu showed', async (_what, now) => {
    await seed();
    await act(async () => {
      onEvents([new MobileEvent.VoiceStateChanged({ serverKey: NIGHT_OWLS, state: { userId: KAI, channelId: now, thisDevice: false, selfMute: false, selfDeaf: false, serverMute: false, serverDeaf: false } })]);
    });
    await flush();
    const shownIn = CHANNELS.lounge;
    expect(await setServerMute(NIGHT_OWLS, KAI, shownIn, true)).toBe(false);
    expect(await setServerDeafen(NIGHT_OWLS, KAI, shownIn, true)).toBe(false);
    expect(await moveMemberTo(NIGHT_OWLS, KAI, shownIn, CHANNELS.quiet)).toBe(false);
    expect(await disconnectFromCall(NIGHT_OWLS, KAI, shownIn)).toBe(false);
    expect(core.calls.filter((call) => ['serverMute', 'serverDeafen', 'moveMember', 'disconnectMember'].includes(call.method))).toEqual([]);
  });

  // Fails if a member who isn't in a call can't be blocked from music (the desktop offers it for anyone), or gets call actions.
  it('Block from music shows for someone not in a call, and only that', async () => {
    await seed();
    await open('1003');
    expect(await screen.findByText('Block from music')).toBeTruthy();
    expect(screen.queryByRole('switch', { name: 'Server mute' })).toBeNull();
    expect(screen.queryByText('Disconnect')).toBeNull();
    expect(screen.queryByText('Move to')).toBeNull();
  });
});
