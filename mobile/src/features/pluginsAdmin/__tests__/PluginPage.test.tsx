// Phone P6, Task 4: a plugin's page, as the desktop's plugin_page.dart.
import { act, fireEvent, render, screen } from '@testing-library/react-native';
import { router } from 'expo-router';
import type { ReactElement } from 'react';
import { GestureHandlerRootView } from 'react-native-gesture-handler';
import { ConnectionRecord, MobileEvent } from '@opencord/core-native';

import { startEventLoop, type EventLoop } from '@/core';
import type { FakeCore } from '@/core/fake/FakeCore';
import { BOARD, TICKETS } from '@/core/fake/pluginsFake';
import { NIGHT_OWLS, snapshot } from '@/core/fake/world';
import { onEvents, useAppStore } from '@/state/store';
import { freshStore, settle } from '@/test/store';
import { confirm, type ConfirmOptions } from '@/ui';

import { PluginPage } from '../PluginPage';
import { pluginsRoute } from '../PluginsPage';

const mockNavigation = { setOptions: jest.fn(), addListener: jest.fn(() => () => {}) };
jest.mock('expo-router', () => ({
  router: { push: jest.fn(), back: jest.fn(), replace: jest.fn(), dismissTo: jest.fn(), canGoBack: jest.fn(() => true) },
  useNavigation: () => mockNavigation,
}));
jest.mock('@/ui', () => ({ ...jest.requireActual('@/ui'), confirm: jest.fn() }));

let core: FakeCore;
let loop: EventLoop;

async function draw(element: ReactElement) {
  await act(async () => {
    render(<GestureHandlerRootView style={{ flex: 1 }}>{element}</GestureHandlerRootView>);
  });
}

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

async function open(pluginId: string) {
  await seed();
  await draw(<PluginPage serverKey={NIGHT_OWLS} pluginId={pluginId} />);
  await flush();
}

function callsOf(method: string): unknown[][] {
  return core.calls.filter((call) => call.method === method).map((call) => call.args);
}

const lastConfirm = () => (confirm as jest.Mock).mock.calls.at(-1)?.[0] as ConfirmOptions;

beforeEach(() => jest.clearAllMocks());

afterEach(() => {
  loop.stop();
  core.eventsAttach();
});

// Fails if the details the desktop's Overview tab shows are missing or wrong.
it('shows the plugin as the overview does', async () => {
  await open(TICKETS);
  for (const text of ['Overview', 'Version', '1.2.0', 'Ava', 'ava/tickets', 'MIT', 'Key fingerprint', 'AB12 CD34 EF56', 'Installed', 'Updated', 'Storage usage']) {
    expect(screen.getAllByText(text).length).toBeGreaterThan(0);
  }
  expect(screen.queryByText('Plugin has crashed')).toBeNull();
});

// Fails if a crashed plugin doesn't say so with Start again, or Start again doesn't start it.
it('a crash shows start again', async () => {
  await open(BOARD);
  expect(screen.getByText('Plugin has crashed')).toBeTruthy();
  expect(screen.getByText('exited with code 1')).toBeTruthy();
  await fireEvent.press(screen.getByText('Start again'));
  await flush();
  expect(callsOf('setPluginRunning')).toEqual([[NIGHT_OWLS, BOARD, true]]);
  expect(screen.queryByText('Plugin has crashed')).toBeNull();
});

// Fails if a crash while the page is open doesn't reach it (the event reaches the page through the store).
it('a plugin that crashes while its page is open shows start again', async () => {
  await open(TICKETS);
  expect(screen.queryByText('Plugin has crashed')).toBeNull();
  await act(async () => core.plugins.crash(NIGHT_OWLS, TICKETS));
  await flush();
  expect(screen.getByText('Plugin has crashed')).toBeTruthy();
  expect(screen.getByText('Start again')).toBeTruthy();
});

// Fails if a switch sends anything but the whole granted list, or leaves another permission out.
it('each permission switch sends the granted list', async () => {
  await open(TICKETS);
  // Tickets has messages.send on and channels.manage off.
  await fireEvent.press(screen.getByRole('switch', { name: 'channels.manage' }));
  await flush();
  expect(callsOf('setPluginPermissions')[0]).toEqual([NIGHT_OWLS, TICKETS, ['messages.send', 'channels.manage']]);
  await fireEvent.press(screen.getByRole('switch', { name: 'messages.send' }));
  await flush();
  expect(callsOf('setPluginPermissions')[1]).toEqual([NIGHT_OWLS, TICKETS, ['channels.manage']]);
});

// Fails if a permission the plugin holds that this admin can't grant is left out of what a switch sends (the server would revoke it), or shown off.
it('keeps a held permission this admin cannot grant', async () => {
  await open(TICKETS);
  const [tickets] = await core.fetchPlugins(NIGHT_OWLS);
  if (!tickets) throw new Error('no plugin');
  const held = { ...tickets, permissions: [...tickets.permissions, { name: 'members.kick', granted: true, grantable: false }] };
  await act(async () => onEvents([new MobileEvent.PluginUpserted({ serverKey: NIGHT_OWLS, plugin: held })]));
  await flush();
  const kick = screen.getByRole('switch', { name: 'members.kick' });
  expect(kick.props.accessibilityState?.checked).toBe(true);
  await fireEvent.press(screen.getByRole('switch', { name: 'channels.manage' }));
  await flush();
  expect(callsOf('setPluginPermissions').at(-1)).toEqual([NIGHT_OWLS, TICKETS, ['messages.send', 'channels.manage', 'members.kick']]);
});

// Fails if an event for the plugin (a crash elsewhere) turns this admin's permission switches off and grey.
it('a crash event keeps the permission switches usable', async () => {
  await open(TICKETS);
  await act(async () => core.plugins.crashAnnounced(NIGHT_OWLS, TICKETS));
  await flush();
  expect(screen.getByText('Plugin has crashed')).toBeTruthy();
  expect(screen.getByRole('switch', { name: 'channels.manage' }).props.accessibilityState?.disabled).toBeFalsy();
  expect(screen.getByRole('switch', { name: 'messages.send' }).props.accessibilityState?.checked).toBe(true);
});

// Fails if the Running switch or Restart doesn't reach the core, or Restart says nothing.
it('stops and restarts the plugin', async () => {
  await open(TICKETS);
  await fireEvent.press(screen.getByRole('switch', { name: 'Running' }));
  await flush();
  expect(callsOf('setPluginRunning')).toEqual([[NIGHT_OWLS, TICKETS, false]]);
  await fireEvent.press(screen.getByText('Restart'));
  await flush();
  expect(callsOf('restartPlugin')).toEqual([[NIGHT_OWLS, TICKETS]]);
  expect(useAppStore.getState().toasts.map((item) => item.text)).toContain('Plugin restarted');
});

describe('uninstalling', () => {
  // Fails if the question's words differ from the desktop's or the plugin goes before the answer.
  it('asks first', async () => {
    await open(TICKETS);
    await fireEvent.press(screen.getAllByText('Uninstall').at(-1) as never);
    expect(lastConfirm()).toMatchObject({ title: 'Uninstall Tickets?', message: 'Are you sure you want to uninstall Tickets?', confirmTitle: 'Uninstall' });
    expect(callsOf('uninstallPlugin')).toEqual([]);
  });

  // Fails if the switch doesn't decide deleteData, either way.
  it.each([false, true])('uninstall sends delete data when switched (%s)', async (on) => {
    await open(TICKETS);
    if (on) await fireEvent.press(screen.getByRole('switch', { name: 'Also delete its data and files' }));
    await fireEvent.press(screen.getAllByText('Uninstall').at(-1) as never);
    await act(async () => lastConfirm().onConfirm());
    await flush();
    expect(callsOf('uninstallPlugin')).toEqual([[NIGHT_OWLS, TICKETS, on]]);
    expect(router.replace).toHaveBeenCalledWith(pluginsRoute(NIGHT_OWLS));
  });
});

// Fails if a plugin that isn't there (uninstalled elsewhere) leaves a blank page.
it('says so when the plugin is gone', async () => {
  await open('9999');
  expect(screen.getByText('Plugin not found.')).toBeTruthy();
  await fireEvent.press(screen.getByText('Back to plugins'));
  expect(router.replace).toHaveBeenCalledWith(pluginsRoute(NIGHT_OWLS));
});

// Fails if a plugin removed by the core's event while its page is open keeps showing.
it('a plugin removed while open says not found', async () => {
  await open(TICKETS);
  await act(async () => onEvents([new MobileEvent.PluginRemoved({ serverKey: NIGHT_OWLS, pluginId: TICKETS })]));
  await flush();
  expect(screen.getByText('Plugin not found.')).toBeTruthy();
});
