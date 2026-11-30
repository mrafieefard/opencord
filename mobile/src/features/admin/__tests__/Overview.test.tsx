// The server's Overview page (phone P4, Task 4): its icon, name and
// description, who may join, the address and fingerprint.
import { act, cleanup, fireEvent, render, screen } from '@testing-library/react-native';
import * as Clipboard from 'expo-clipboard';
import type { ReactElement } from 'react';
import { GestureHandlerRootView } from 'react-native-gesture-handler';
import { ConnectionRecord, MobileError, MobileEvent } from '@opencord/core-native';

import { setErrorShower, startEventLoop, type EventLoop } from '@/core';
import type { FakeCore } from '@/core/fake/FakeCore';
import { NIGHT_OWLS, snapshot } from '@/core/fake/world';
import { pickPhoto } from '@/features/media/pickPhoto';
import { openPageKey, serverSheetRows } from '@/features/serverMenu/serverRows';
import { updateServerFields } from '@/state/actions/server';
import { toast } from '@/state/actions/ui';
import { onEvents, useAppStore } from '@/state/store';
import { freshStore, settle } from '@/test/store';

import { ADDRESS_FOOTER, ICON_FOOTNOTE, NAME_REQUIRED, NO_FINGERPRINT, OverviewPage } from '../OverviewPage';

jest.mock('@/features/media/pickPhoto', () => ({ pickPhoto: jest.fn() }));
jest.mock('expo-clipboard', () => ({ setStringAsync: jest.fn().mockResolvedValue(true) }));

const mockNavigation = { setOptions: jest.fn(), addListener: jest.fn(() => () => {}) };
jest.mock('expo-router', () => ({
  router: { push: jest.fn(), back: jest.fn(), replace: jest.fn(), dismissTo: jest.fn(), canGoBack: jest.fn(() => true) },
  useNavigation: () => mockNavigation,
}));

const FINGERPRINT = 'abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789';

let core: FakeCore;
let loop: EventLoop;

const draw = (element: ReactElement) => render(<GestureHandlerRootView style={{ flex: 1 }}>{element}</GestureHandlerRootView>);

async function flush() {
  await act(async () => {
    await settle();
  });
}

async function seed() {
  core = freshStore();
  loop = startEventLoop(core, onEvents);
  onEvents([
    new MobileEvent.Connection({ serverKey: NIGHT_OWLS, state: new ConnectionRecord.Connected() }),
    new MobileEvent.Ready({ snapshot: snapshot(NIGHT_OWLS) }),
  ]);
  await flush();
}

function callsOf(method: string): unknown[][] {
  return core.calls.filter((call) => call.method === method).map((call) => call.args);
}

const toasts = () => useAppStore.getState().toasts.map((entry) => entry.text);
const storeSnapshot = () => useAppStore.getState().servers[NIGHT_OWLS]?.snapshot;

function save(): { enabled: boolean; onPress: () => void } {
  const options: { headerRight: () => ReactElement<{ enabled: boolean; onPress: () => void }> } = mockNavigation.setOptions.mock.calls.at(-1)?.[0];
  return options.headerRight().props;
}

async function pressSave() {
  await act(async () => save().onPress());
  await flush();
}

const open = () => draw(<OverviewPage serverKey={NIGHT_OWLS} />);
const switchState = (label: string) => screen.getByRole('switch', { name: label }).props.accessibilityState?.checked;

beforeEach(() => {
  jest.clearAllMocks();
  setErrorShower((text) => toast(text, 'error'));
});

afterEach(() => {
  cleanup();
  loop.stop();
  core.eventsAttach();
});

// Fails if Overview isn't a row for someone with Manage server, or the page isn't under it.
it('the server sheet opens Overview', async () => {
  await seed();
  const rows = serverSheetRows(storeSnapshot());
  expect(rows?.find((row) => row.key === 'overview')?.page.label).toBe('Overview');
  expect(openPageKey(NIGHT_OWLS, `/server/${NIGHT_OWLS}/settings/overview`)).toBe('overview');
});

describe('each control does what it shows', () => {
  // Fails if Save sends anything but the fields the user changed, or sends them untrimmed.
  it('saves a changed name and description with Save, and only those', async () => {
    await seed();
    await open();
    expect(save().enabled).toBe(false);
    await fireEvent.changeText(screen.getByLabelText('Name'), '  Owls  ');
    await fireEvent.changeText(screen.getByLabelText('Description'), 'Late night');
    expect(save().enabled).toBe(true);
    await pressSave();
    expect(callsOf('updateServer')).toEqual([[NIGHT_OWLS, { name: 'Owls', description: 'Late night' }]]);
    expect(storeSnapshot()).toMatchObject({ name: 'Owls', description: 'Late night' });
    expect(useAppStore.getState().servers[NIGHT_OWLS]?.entry.name).toBe('Owls');
    expect(save().enabled).toBe(false);
    // Only the description this time.
    await fireEvent.changeText(screen.getByLabelText('Description'), 'Later still');
    await pressSave();
    expect(callsOf('updateServer')[1]).toEqual([NIGHT_OWLS, { description: 'Later still' }]);
  });

  // Fails if a field that already holds is sent again (it would undo someone else's change meanwhile).
  it('a field already so is not sent', async () => {
    await seed();
    await updateServerFields(NIGHT_OWLS, { name: snapshot(NIGHT_OWLS).name, description: snapshot(NIGHT_OWLS).description, openJoin: false });
    expect(callsOf('updateServer')).toEqual([]);
    await updateServerFields(NIGHT_OWLS, { name: 'Owls', description: snapshot(NIGHT_OWLS).description });
    expect(callsOf('updateServer')).toEqual([[NIGHT_OWLS, { name: 'Owls' }]]);
  });

  // Fails if an empty name is sent, or its sentence isn't the desktop's.
  it('the server needs a name', async () => {
    await seed();
    await open();
    await fireEvent.changeText(screen.getByLabelText('Name'), '   ');
    expect(screen.getByText(NAME_REQUIRED)).toBeTruthy();
    await pressSave();
    expect(callsOf('updateServer')).toEqual([]);
    expect(toasts()).toEqual([NAME_REQUIRED]);
  });

  // Fails if the switch doesn't save on touch (alone, as openJoin), or doesn't show the value it sent.
  it('open to anyone saves when touched', async () => {
    await seed();
    await open();
    expect(switchState('Open to anyone with the address')).toBe(false);
    await fireEvent.press(screen.getByRole('switch', { name: 'Open to anyone with the address' }));
    await flush();
    expect(callsOf('updateServer')).toEqual([[NIGHT_OWLS, { openJoin: true }]]);
    expect(switchState('Open to anyone with the address')).toBe(true);
    expect(storeSnapshot()?.openJoin).toBe(true);
    expect(screen.getByText('Off: people need an invite to join')).toBeTruthy();
  });

  // Fails if a refused touch leaves the switch where it was put, or hides the server's words.
  it('a refusal puts the value back', async () => {
    await seed();
    await open();
    core.failNext('updateServer', new MobileError.Server({ code: 'permission_denied', message: 'missing permission: manage server', retryAfterMs: undefined }));
    await fireEvent.press(screen.getByRole('switch', { name: 'Open to anyone with the address' }));
    await flush();
    expect(toasts()).toEqual(['missing permission: manage server']);
    expect(switchState('Open to anyone with the address')).toBe(false);
    expect(storeSnapshot()?.openJoin).toBe(false);
  });

  // Fails if someone else's change drops what the user is typing, or isn't shown in a field they haven't touched.
  it('a remote change keeps the local edit', async () => {
    await seed();
    await open();
    await fireEvent.changeText(screen.getByLabelText('Name'), 'My edit');
    await act(async () => {
      await core.updateServer(NIGHT_OWLS, { description: 'Changed elsewhere' });
    });
    await flush();
    expect(screen.getByLabelText('Name').props.value).toBe('My edit');
    expect(screen.getByLabelText('Description').props.value).toBe('Changed elsewhere');
    core.calls.length = 0;
    await pressSave();
    expect(callsOf('updateServer')).toEqual([[NIGHT_OWLS, { name: 'My edit' }]]);
  });
});

describe('the icon', () => {
  // Fails if choosing a picture doesn't send its path, or "Add a picture" is the wrong word with no icon.
  it('adds a picture', async () => {
    await seed();
    (pickPhoto as jest.Mock).mockResolvedValueOnce({ kind: 'picked', file: { path: '/cache/owl.png', filename: 'owl.png', size: 10, mimeType: 'image/png' } });
    await open();
    expect(screen.queryByText('Remove')).toBeNull();
    await fireEvent.press(screen.getByText('Add a picture'));
    await flush();
    expect(pickPhoto).toHaveBeenCalledWith({ title: 'Server icon', allowRemove: false });
    expect(callsOf('setServerIcon')).toEqual([[NIGHT_OWLS, '/cache/owl.png']]);
    // The new hash arrives with the server's event.
    expect(storeSnapshot()?.iconHash).toBeDefined();
    expect(screen.getByText('Change')).toBeTruthy();
    expect(screen.getByText(ICON_FOOTNOTE)).toBeTruthy();
  });

  // Fails if Remove doesn't send no picture, or Change doesn't offer to remove.
  it('removes the picture', async () => {
    await seed();
    await act(async () => {
      await core.setServerIcon(NIGHT_OWLS, '/cache/owl.png');
    });
    await flush();
    core.calls.length = 0;
    await open();
    await fireEvent.press(screen.getByText('Remove'));
    await flush();
    expect(callsOf('setServerIcon')).toEqual([[NIGHT_OWLS, undefined]]);
    expect(storeSnapshot()?.iconHash).toBeUndefined();
    expect(screen.getByText('Add a picture')).toBeTruthy();
  });

  // Fails if cancelling the picker sends anything.
  it('cancelling sends nothing', async () => {
    await seed();
    (pickPhoto as jest.Mock).mockResolvedValueOnce({ kind: 'cancelled' });
    await open();
    await fireEvent.press(screen.getByText('Add a picture'));
    await flush();
    expect(callsOf('setServerIcon')).toEqual([]);
  });

  // Fails if a refused icon change isn't a toast with the server's words.
  it('a refused icon says why', async () => {
    await seed();
    (pickPhoto as jest.Mock).mockResolvedValueOnce({ kind: 'picked', file: { path: '/cache/owl.png', filename: 'owl.png', size: 10, mimeType: 'image/png' } });
    core.failNext('setServerIcon', new MobileError.Server({ code: 'invalid_argument', message: 'the picture is too large', retryAfterMs: undefined }));
    await open();
    await fireEvent.press(screen.getByText('Add a picture'));
    await flush();
    expect(toasts()).toEqual(['the picture is too large']);
  });
});

describe('the address', () => {
  // Fails if the address or the fingerprint isn't shown as the desktop groups it, or can't be copied.
  it('shows and copies the address and the fingerprint', async () => {
    await seed();
    useAppStore.setState((state) => {
      const server = state.servers[NIGHT_OWLS];
      if (!server) return state;
      return { servers: { ...state.servers, [NIGHT_OWLS]: { ...server, entry: { ...server.entry, fingerprint: FINGERPRINT } } } };
    });
    await open();
    expect(screen.getByText(NIGHT_OWLS)).toBeTruthy();
    expect(screen.getByText('ABCD EF01 2345 6789 ABCD EF01 2345 6789 ABCD EF01 2345 6789 ABCD EF01 2345 6789')).toBeTruthy();
    expect(screen.getByText(ADDRESS_FOOTER)).toBeTruthy();
    await fireEvent.press(screen.getByText('Copy address'));
    await flush();
    await fireEvent.press(screen.getByText('Copy fingerprint'));
    await flush();
    expect((Clipboard.setStringAsync as jest.Mock).mock.calls).toEqual([[NIGHT_OWLS], ['ABCD EF01 2345 6789 ABCD EF01 2345 6789 ABCD EF01 2345 6789 ABCD EF01 2345 6789']]);
    expect(toasts()).toEqual(['Address copied', 'Fingerprint copied']);
  });

  // Fails if a server with no pinned fingerprint doesn't say a certificate vouches for it, or offers to copy nothing.
  it('says a public certificate vouches when there is no fingerprint', async () => {
    await seed();
    await open();
    expect(screen.getByText(NO_FINGERPRINT)).toBeTruthy();
    expect(screen.queryByText('Copy fingerprint')).toBeNull();
  });
});
