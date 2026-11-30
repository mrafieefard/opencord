// The Commands page (phone P4, Task 6): each command on or off.
import { act, cleanup, fireEvent, render, screen } from '@testing-library/react-native';
import type { ReactElement } from 'react';
import { GestureHandlerRootView } from 'react-native-gesture-handler';
import { ConnectionRecord, MobileError, MobileEvent } from '@opencord/core-native';

import { setErrorShower, startEventLoop, type EventLoop } from '@/core';
import type { FakeCore } from '@/core/fake/FakeCore';
import { NIGHT_OWLS, snapshot } from '@/core/fake/world';
import { openPageKey, serverSheetRows } from '@/features/serverMenu/serverRows';
import { toast } from '@/state/actions/ui';
import { onEvents, useAppStore } from '@/state/store';
import { freshStore, settle } from '@/test/store';

import { CommandsPage, groupCommands, LOAD_FAILED, MUSIC_FOOTER } from '../CommandsPage';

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
const switchOn = (label: string) => screen.getByRole('switch', { name: label }).props.accessibilityState?.checked;
const open = async () => {
  await draw(<CommandsPage serverKey={NIGHT_OWLS} />);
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

// Fails if Commands isn't a row for someone with Manage server, or the page isn't under it.
it('the server sheet opens Commands', async () => {
  await seed();
  const rows = serverSheetRows(useAppStore.getState().servers[NIGHT_OWLS]?.snapshot);
  expect(rows?.find((row) => row.key === 'commands')?.page.label).toBe('Commands');
  expect(openPageKey(NIGHT_OWLS, `/server/${NIGHT_OWLS}/settings/commands`)).toBe('commands');
});

describe('the list', () => {
  // Fails if commands aren't grouped Opencord's by feature then one group per plugin, or a plugin has its raw id for a name.
  it('groups by where each command comes from', async () => {
    await seed();
    await open();
    const groups = groupCommands(await core.commandSettings(NIGHT_OWLS), snapshot(NIGHT_OWLS).pluginUsers);
    expect(groups.map((group) => [group.title, group.commands.map((command) => command.name)])).toEqual([
      ['Music', ['play', 'skip']],
      ['Ticket Bot', ['roll', 'ticket']],
    ]);
    expect(screen.getByText('Music')).toBeTruthy();
    expect(screen.getByText('Ticket Bot')).toBeTruthy();
    expect(screen.getByText(MUSIC_FOOTER)).toBeTruthy();
    expect(screen.getByText('/play')).toBeTruthy();
    expect(screen.getByText('Play a song or playlist · Add music')).toBeTruthy();
  });

  // Fails if a command in two sources doesn't say which is which.
  it('shows the source under a name that repeats', async () => {
    await seed();
    const list = core.admin.commandSettings(NIGHT_OWLS);
    const base = list.commands[0];
    if (!base) throw new Error('the fake world has no commands');
    // /roll also exists as one of Opencord's own.
    list.commands.push({ ...base, name: 'roll', feature: 'music', source: '', description: 'Roll dice', permissionSummary: '' });
    await open();
    expect(screen.getByText('Ticket Bot · Roll a raffle ticket')).toBeTruthy();
    expect(screen.getByText('Music · Roll dice')).toBeTruthy();
  });
});

describe('each control does what it shows', () => {
  // Fails if a switch sends the wrong source, name or value, or shows a value other than the one it holds.
  it('switches one command off and on', async () => {
    await seed();
    await open();
    expect(switchOn('/roll')).toBe(true);
    await fireEvent.press(screen.getByRole('switch', { name: '/roll' }));
    await flush();
    expect(callsOf('updateCommandSettings')).toEqual([[NIGHT_OWLS, { source: 'plugin:ticket-bot', name: 'roll', enabled: false }]]);
    expect(switchOn('/roll')).toBe(false);
    expect(switchOn('/ticket')).toBe(true);
    await fireEvent.press(screen.getByRole('switch', { name: '/roll' }));
    await flush();
    expect(callsOf('updateCommandSettings')[1]).toEqual([NIGHT_OWLS, { source: 'plugin:ticket-bot', name: 'roll', enabled: true }]);
    expect(switchOn('/roll')).toBe(true);
    // Opencord's own command: its source is empty.
    await fireEvent.press(screen.getByRole('switch', { name: '/skip' }));
    await flush();
    expect(callsOf('updateCommandSettings')[2]).toEqual([NIGHT_OWLS, { source: '', name: 'skip', enabled: false }]);
  });

  // Fails if a refused touch leaves the switch where it was put, or hides the server's words.
  it('a refusal puts the value back', async () => {
    await seed();
    await open();
    core.failNext('updateCommandSettings', new MobileError.Server({ code: 'permission_denied', message: 'missing permission: manage server', retryAfterMs: undefined }));
    await fireEvent.press(screen.getByRole('switch', { name: '/roll' }));
    await flush();
    expect(toasts()).toEqual(['missing permission: manage server']);
    expect(switchOn('/roll')).toBe(true);
  });

  // Fails if a change made elsewhere doesn't reach the page (it reloads after CommandsUpdated).
  it('reloads after CommandsUpdated', async () => {
    await seed();
    await open();
    expect(switchOn('/ticket')).toBe(true);
    await act(async () => {
      await core.updateCommandSettings(NIGHT_OWLS, { source: 'plugin:ticket-bot', name: 'ticket', enabled: false });
    });
    await flush();
    expect(switchOn('/ticket')).toBe(false);
    expect(callsOf('commandSettings').length).toBeGreaterThanOrEqual(2);
  });

  // Fails if a load that was slow comes back after a touch and puts the old value on the screen.
  it('a late load does not undo a touch', async () => {
    await seed();
    let release: () => void = () => {};
    const gate = new Promise<void>((resolve) => {
      release = resolve;
    });
    const settings = core.commandSettings.bind(core);
    const stale = await settings(NIGHT_OWLS);
    jest.spyOn(core, 'commandSettings').mockImplementationOnce(async () => {
      await gate;
      return stale;
    });
    await draw(<CommandsPage serverKey={NIGHT_OWLS} />);
    // The first load is still on its way: no list yet.
    expect(screen.queryByText('/roll')).toBeNull();
    // A second load (after an update) is answered at once, then a touch lands, then the first answers late.
    await act(async () => {
      onEvents([new MobileEvent.CommandsUpdated({ serverKey: NIGHT_OWLS, commands: { ...stale, commands: [...stale.commands] } })]);
    });
    await flush();
    await fireEvent.press(screen.getByRole('switch', { name: '/roll' }));
    await flush();
    expect(switchOn('/roll')).toBe(false);
    release();
    await flush();
    expect(switchOn('/roll')).toBe(false);
  });
});

describe('when the commands cannot be loaded', () => {
  // Fails if a failed load is silent, or Try again doesn't ask again.
  it('says so, and Try again loads them', async () => {
    await seed();
    core.failNext('commandSettings', new MobileError.Timeout());
    await open();
    expect(screen.getByText(LOAD_FAILED)).toBeTruthy();
    await fireEvent.press(screen.getByText('Try again'));
    await flush();
    expect(screen.getByText('/roll')).toBeTruthy();
    expect(screen.queryByText(LOAD_FAILED)).toBeNull();
  });

  // Fails if the server's own refusal (missing permission) isn't what is shown.
  it("shows the server's words when it refuses the list", async () => {
    await seed();
    core.failNext('commandSettings', new MobileError.Server({ code: 'permission_denied', message: 'missing permission: manage server', retryAfterMs: undefined }));
    await open();
    expect(screen.getByText('missing permission: manage server')).toBeTruthy();
  });
});
