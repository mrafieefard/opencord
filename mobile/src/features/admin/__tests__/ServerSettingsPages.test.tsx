// Server settings pages (phone P4, Task 5): Voice & video, Upload settings,
// Private messages. Every setting saves when touched.
import { act, cleanup, fireEvent, render, screen } from '@testing-library/react-native';
import type { ReactElement } from 'react';
import { GestureHandlerRootView } from 'react-native-gesture-handler';
import { ConnectionRecord, MobileError, MobileEvent, ScreenShareResolution } from '@opencord/core-native';

import { setErrorShower, startEventLoop, type EventLoop } from '@/core';
import type { FakeCore } from '@/core/fake/FakeCore';
import { CHANNELS, emptyServerAccess, NIGHT_OWLS, snapshot } from '@/core/fake/world';
import { openPageKey, serverSheetRows } from '@/features/serverMenu/serverRows';
import { toast } from '@/state/actions/ui';
import { onEvents, useAppStore } from '@/state/store';
import { freshStore, settle } from '@/test/store';

import { BLOCK_PROGRAMS_PRESET, INVALID_EXTENSION, normalizeExtension, withExtensions } from '../extensions';
import { CONFIG_OFF, ENABLED_DETAIL, FRIENDS_DETAIL, PrivateMessagesPage } from '../PrivateMessagesPage';
import { BLOCKED_FOOTER, UploadsPage } from '../UploadsPage';
import { LATER_NOTE, VoicePage } from '../VoicePage';

jest.mock('expo-router', () => ({
  router: { push: jest.fn(), back: jest.fn(), replace: jest.fn(), dismissTo: jest.fn(), canGoBack: jest.fn(() => true) },
  useNavigation: () => ({ setOptions: jest.fn(), addListener: jest.fn(() => () => {}) }),
}));

let core: FakeCore;
let loop: EventLoop;

const draw = (element: ReactElement) => render(<GestureHandlerRootView style={{ flex: 1 }}>{element}</GestureHandlerRootView>);

async function flush() {
  await act(async () => {
    await settle();
  });
}

async function seed(access = {}) {
  core = freshStore();
  loop = startEventLoop(core, onEvents);
  onEvents([
    new MobileEvent.Connection({ serverKey: NIGHT_OWLS, state: new ConnectionRecord.Connected() }),
    new MobileEvent.Ready({ snapshot: { ...snapshot(NIGHT_OWLS), ...access } }),
  ]);
  await flush();
}

function callsOf(method: string): unknown[][] {
  return core.calls.filter((call) => call.method === method).map((call) => call.args);
}

const toasts = () => useAppStore.getState().toasts.map((entry) => entry.text);
const stored = () => useAppStore.getState().servers[NIGHT_OWLS]?.snapshot;
const switchOn = (label: string) => screen.getByRole('switch', { name: label }).props.accessibilityState?.checked;
const refused = (message = 'missing permission: manage server') => new MobileError.Server({ code: 'permission_denied', message, retryAfterMs: undefined });

async function choose(label: string, key: string) {
  await fireEvent(screen.getByTestId(`settings-choice-${label}`), 'action', key);
  await flush();
}

async function slide(label: string, value: number) {
  await fireEvent(screen.getByLabelText(label), 'change', value);
  await flush();
}

beforeEach(() => {
  jest.clearAllMocks();
  setErrorShower((text) => toast(text, 'error'));
});

afterEach(() => {
  cleanup();
  loop.stop();
  core.eventsAttach();
});

// Fails if a page isn't a row of the sheet for someone who may open it, or isn't under it (so losing the permission closes it).
it('the server sheet opens the three pages', async () => {
  await seed();
  const rows = serverSheetRows(stored());
  expect(rows?.filter((row) => ['voice', 'uploads', 'privateMessages'].includes(row.key)).map((row) => row.page.label)).toEqual(['Voice & video', 'Private messages', 'Upload settings']);
  for (const [key, path] of [['voice', 'voice'], ['uploads', 'uploads'], ['privateMessages', 'private-messages']] as const) {
    expect(openPageKey(NIGHT_OWLS, `/server/${NIGHT_OWLS}/settings/${path}`)).toBe(key);
  }
  const voiceless = serverSheetRows({ ...snapshot(NIGHT_OWLS), voiceEnabled: false });
  expect(voiceless?.some((row) => row.key === 'voice')).toBe(false);
  const only = serverSheetRows({ ...snapshot(NIGHT_OWLS), serverAccess: { ...emptyServerAccess(), manageChannels: true } });
  expect(only?.some((row) => ['voice', 'uploads', 'privateMessages'].includes(row.key))).toBe(false);
});

describe('Voice & video', () => {
  const open = () => draw(<VoicePage serverKey={NIGHT_OWLS} />);

  // Fails if a control saves a field other than its own, or shows a value other than what it holds.
  it('each control does what it shows', async () => {
    await seed();
    await open();
    expect(screen.getByText('96 kbps')).toBeTruthy();
    expect(screen.getByText('10')).toBeTruthy();
    expect(switchOn('Allow cameras')).toBe(true);
    expect(screen.getByText(LATER_NOTE)).toBeTruthy();

    await choose('Highest resolution', String(ScreenShareResolution.P480));
    await choose('Highest frame rate', '60');
    await slide('Viewers per stream', 25);
    await fireEvent.press(screen.getByRole('switch', { name: 'Allow cameras' }));
    await flush();
    await slide('Cameras on at once, per channel', 4);
    await slide('Highest voice bitrate', 128);
    await choose('AFK channel', CHANNELS.quiet);
    await choose('Move idle people after', '15');
    expect(callsOf('updateVoiceSettings')).toEqual([
      [NIGHT_OWLS, { screenShareMaxResolution: ScreenShareResolution.P480 }],
      [NIGHT_OWLS, { screenShareMaxFps: 60 }],
      [NIGHT_OWLS, { maxStreamViewers: 25 }],
      [NIGHT_OWLS, { cameraAllowed: false }],
      [NIGHT_OWLS, { maxCameraParticipants: 4 }],
      [NIGHT_OWLS, { maxVoiceBitrate: 128_000 }],
      [NIGHT_OWLS, { afkChannelId: CHANNELS.quiet }],
      [NIGHT_OWLS, { afkTimeoutS: 900 }],
    ]);
    expect(stored()?.voiceSettings).toMatchObject({ screenShareMaxResolution: ScreenShareResolution.P480, screenShareMaxFps: 60, maxStreamViewers: 25, cameraAllowed: false, maxCameraParticipants: 4, maxVoiceBitrate: 128_000, afkChannelId: CHANNELS.quiet, afkTimeoutS: 900 });
    expect(screen.getByText('128 kbps')).toBeTruthy();
    expect(switchOn('Allow cameras')).toBe(false);
    // None clears the AFK channel with "0".
    await choose('AFK channel', '0');
    expect(callsOf('updateVoiceSettings')[8]).toEqual([NIGHT_OWLS, { afkChannelId: '0' }]);
    expect(stored()?.voiceSettings.afkChannelId).toBeUndefined();
  });

  // Fails if the AFK choice lists text channels or categories.
  it('offers only voice channels as the AFK channel', async () => {
    await seed();
    await open();
    const menu = screen.getByTestId('settings-choice-AFK channel');
    expect(menu.props.actions.map((action: { id: string; title: string }) => [action.id, action.title])).toEqual([
      ['0', 'None'],
      [CHANNELS.lounge, 'Lounge'],
      [CHANNELS.quiet, 'Quiet room'],
    ]);
  });

  // Fails if a refused touch leaves the control where it was put, or hides the server's words.
  it('a refusal puts the value back', async () => {
    await seed();
    await open();
    core.failNext('updateVoiceSettings', refused());
    await fireEvent.press(screen.getByRole('switch', { name: 'Allow cameras' }));
    await flush();
    expect(toasts()).toEqual(['missing permission: manage server']);
    expect(switchOn('Allow cameras')).toBe(true);
    expect(stored()?.voiceSettings.cameraAllowed).toBe(true);
  });

  // Fails if a setting someone else changed isn't shown, or the touch resends a field that already holds.
  it('shows a change from elsewhere, and does not resend what already holds', async () => {
    await seed();
    await open();
    await act(async () => {
      await core.updateVoiceSettings(NIGHT_OWLS, { maxVoiceBitrate: 64_000 });
    });
    await flush();
    expect(screen.getByText('64 kbps')).toBeTruthy();
    core.calls.length = 0;
    await slide('Highest voice bitrate', 64);
    expect(callsOf('updateVoiceSettings')).toEqual([]);
  });
});

describe('Upload settings', () => {
  const open = () => draw(<UploadsPage serverKey={NIGHT_OWLS} />);
  const type = (text: string) => fireEvent.changeText(screen.getByLabelText('Add extension'), text);
  const press = async (label: string) => {
    await fireEvent.press(screen.getByText(label));
    await flush();
  };

  // Fails if an extension isn't cleaned and added once, in order, on touch.
  it('adds an extension when touched, cleaned and sorted', async () => {
    await seed();
    await open();
    expect(screen.getByText(BLOCKED_FOOTER)).toBeTruthy();
    await type(' .SH ');
    await press('Add');
    await type('exe');
    await press('Add');
    expect(callsOf('updateUploadSettings')).toEqual([[NIGHT_OWLS, ['sh']], [NIGHT_OWLS, ['exe', 'sh']]]);
    expect(stored()?.uploadSettings.blockedExtensions).toEqual(['exe', 'sh']);
    expect(screen.getByLabelText('Add extension').props.value).toBe('');
    // The same one again changes nothing, so nothing is sent.
    await type('EXE');
    await press('Add');
    expect(callsOf('updateUploadSettings')).toHaveLength(2);
  });

  // Fails if a bad extension is sent, or its message isn't the desktop's.
  it('says what is wrong with an extension, and sends nothing', async () => {
    await seed();
    await open();
    for (const bad of ['no spaces', 'a'.repeat(21), '..', 'tar..gz', 'ex$e']) {
      await type(bad);
      await press('Add');
      expect(screen.getByText(INVALID_EXTENSION)).toBeTruthy();
    }
    expect(callsOf('updateUploadSettings')).toEqual([]);
    await type('tar.gz');
    expect(screen.queryByText(INVALID_EXTENSION)).toBeNull();
  });

  // Fails if Block programs doesn't add the desktop's whole list, or drops what was blocked already.
  it('Block programs adds the whole list and keeps what was there', async () => {
    await seed();
    await open();
    await type('iso');
    await press('Add');
    await press('Block programs');
    expect(stored()?.uploadSettings.blockedExtensions).toEqual(withExtensions(['iso'], BLOCK_PROGRAMS_PRESET));
    expect(BLOCK_PROGRAMS_PRESET).toHaveLength(31);
    expect(callsOf('updateUploadSettings')).toHaveLength(2);
    // Again: all there already, nothing to send.
    await press('Block programs');
    expect(callsOf('updateUploadSettings')).toHaveLength(2);
  });

  // Fails if Remove removes another extension, or doesn't ask the server.
  it('removes an extension', async () => {
    await seed();
    await open();
    await type('exe');
    await press('Add');
    await type('sh');
    await press('Add');
    await fireEvent.press(screen.getByLabelText('Remove exe'));
    await flush();
    expect(callsOf('updateUploadSettings')[2]).toEqual([NIGHT_OWLS, ['sh']]);
    expect(screen.queryByLabelText('Remove exe')).toBeNull();
    expect(screen.getByLabelText('Remove sh')).toBeTruthy();
  });

  // Fails if two quick touches are worked out from the list as it was drawn
  // (the second would undo the first), or the second goes before the first.
  it('two quick touches both land', async () => {
    await seed();
    await open();
    let release: () => void = () => {};
    const gate = new Promise<void>((resolve) => {
      release = resolve;
    });
    const update = core.updateUploadSettings.bind(core);
    jest.spyOn(core, 'updateUploadSettings').mockImplementationOnce(async (...args) => {
      await gate;
      return update(...args);
    });
    await type('exe');
    await fireEvent.press(screen.getByText('Add'));
    await type('sh');
    await fireEvent.press(screen.getByText('Add'));
    // The first is still on its way: the second has not been sent yet.
    expect(callsOf('updateUploadSettings')).toEqual([]);
    release();
    await flush();
    expect(callsOf('updateUploadSettings')).toEqual([[NIGHT_OWLS, ['exe']], [NIGHT_OWLS, ['exe', 'sh']]]);
    expect(stored()?.uploadSettings.blockedExtensions).toEqual(['exe', 'sh']);
  });

  // Fails if the typed extension is wiped when the server refuses it (the user would have to type it again).
  it('a refusal keeps what was typed', async () => {
    await seed();
    await open();
    core.failNext('updateUploadSettings', refused());
    await type('exe');
    await press('Add');
    expect(screen.getByLabelText('Add extension').props.value).toBe('exe');
    await press('Add');
    expect(stored()?.uploadSettings.blockedExtensions).toEqual(['exe']);
    expect(screen.getByLabelText('Add extension').props.value).toBe('');
  });

  // Fails if a refused change is kept in the list, or its words are lost.
  it('a refusal leaves the list as it was', async () => {
    await seed();
    await open();
    core.failNext('updateUploadSettings', refused());
    await type('exe');
    await press('Add');
    expect(toasts()).toEqual(['missing permission: manage server']);
    expect(stored()?.uploadSettings.blockedExtensions).toEqual([]);
  });

  // Fails if a rule of the desktop's `normalizeExtension` is lost.
  it('normalizes as the desktop does', () => {
    expect(normalizeExtension(' .EXE ')).toBe('exe');
    expect(normalizeExtension('tar.gz')).toBe('tar.gz');
    expect(normalizeExtension('')).toBeNull();
    expect(normalizeExtension('.')).toBeNull();
    expect(normalizeExtension('..exe')).toBeNull();
    expect(normalizeExtension('exe.')).toBeNull();
    expect(normalizeExtension('a'.repeat(20))).toBe('a'.repeat(20));
    expect(normalizeExtension('a'.repeat(21))).toBeNull();
    expect(normalizeExtension('é')).toBeNull();
  });
});

describe('Private messages', () => {
  const open = () => draw(<PrivateMessagesPage serverKey={NIGHT_OWLS} />);

  // Fails if a switch saves the other's field, or the second isn't disabled while the first is off.
  it('each switch saves its own setting; friends only waits for private messages', async () => {
    await seed();
    await open();
    expect(screen.getByText(ENABLED_DETAIL)).toBeTruthy();
    expect(screen.getByText(FRIENDS_DETAIL)).toBeTruthy();
    expect(switchOn('Private messages')).toBe(true);
    await fireEvent.press(screen.getByRole('switch', { name: 'Only between friends' }));
    await flush();
    expect(callsOf('updatePrivateSettings')).toEqual([[NIGHT_OWLS, undefined, true]]);
    expect(switchOn('Only between friends')).toBe(true);
    await fireEvent.press(screen.getByRole('switch', { name: 'Private messages' }));
    await flush();
    expect(callsOf('updatePrivateSettings')[1]).toEqual([NIGHT_OWLS, false, undefined]);
    expect(screen.getByRole('switch', { name: 'Only between friends' }).props.accessibilityState?.disabled).toBe(true);
  });

  // Fails if a refused touch stays on, or its words are lost.
  it('a refusal puts the value back', async () => {
    await seed();
    await open();
    core.failNext('updatePrivateSettings', refused());
    await fireEvent.press(screen.getByRole('switch', { name: 'Private messages' }));
    await flush();
    expect(toasts()).toEqual(['missing permission: manage server']);
    expect(switchOn('Private messages')).toBe(true);
  });

  // Fails if a server whose config turns private messages off still lets the owner turn them on, or doesn't say why.
  it('says so, and offers nothing, when the config file turns them off', async () => {
    await seed();
    onEvents([new MobileEvent.PrivateSettingsChanged({ serverKey: NIGHT_OWLS, settings: { enabled: true, friendsOnly: false, allowedByConfig: false } })]);
    await flush();
    await open();
    expect(screen.getByText(CONFIG_OFF)).toBeTruthy();
    expect(switchOn('Private messages')).toBe(false);
    expect(screen.getByRole('switch', { name: 'Private messages' }).props.accessibilityState?.disabled).toBe(true);
    expect(screen.getByRole('switch', { name: 'Only between friends' }).props.accessibilityState?.disabled).toBe(true);
  });
});
