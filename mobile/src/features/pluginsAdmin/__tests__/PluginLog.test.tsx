// Phone P6, Task 6: a plugin's log.
import { act, fireEvent, render, screen } from '@testing-library/react-native';
import { AppState, Share } from 'react-native';
import type { ReactElement } from 'react';
import { GestureHandlerRootView } from 'react-native-gesture-handler';
import { ConnectionRecord, MobileEvent, PluginLogLevel } from '@opencord/core-native';

import { startEventLoop, type EventLoop } from '@/core';
import type { FakeCore } from '@/core/fake/FakeCore';
import { TICKETS } from '@/core/fake/pluginsFake';
import { NIGHT_OWLS, snapshot } from '@/core/fake/world';
import { logKey, LOG_KEEP } from '@/state/pluginsAdmin';
import { onEvents, useAppStore } from '@/state/store';
import { freshStore, settle } from '@/test/store';

import { logText, NO_LOG, PluginLog } from '../PluginLog';

let core: FakeCore;
let loop: EventLoop;
let appStateListener: ((state: string) => void) | undefined;

async function draw(element: ReactElement) {
  return act(async () => {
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

const watchCalls = () => core.calls.filter((call) => call.method === 'watchPluginLog').map((call) => call.args[2]);
const shown = () => useAppStore.getState().pluginLogs[logKey(NIGHT_OWLS, TICKETS)] ?? [];

beforeEach(() => {
  jest.clearAllMocks();
  appStateListener = undefined;
  jest.spyOn(AppState, 'addEventListener').mockImplementation(((_type: string, listener: (state: string) => void) => {
    appStateListener = listener;
    return { remove: jest.fn() };
  }) as never);
});

afterEach(() => {
  loop.stop();
  core.eventsAttach();
  jest.restoreAllMocks();
});

// Fails if an empty log says nothing, or the newest lines aren't fetched and shown on opening.
it('shows the newest lines when it opens', async () => {
  await seed();
  expect(shown()).toEqual([]);
  core.plugins.writeLog(NIGHT_OWLS, TICKETS, ['started', 'listening'], PluginLogLevel.Error);
  await draw(<PluginLog serverKey={NIGHT_OWLS} pluginId={TICKETS} />);
  await flush();
  expect(screen.getByText('started')).toBeTruthy();
  expect(screen.getByText('listening')).toBeTruthy();
  expect(screen.getAllByText('ERROR').length).toBe(2);
});

it('says so when nothing is logged', async () => {
  await seed();
  await draw(<PluginLog serverKey={NIGHT_OWLS} pluginId={TICKETS} />);
  await flush();
  expect(screen.getByText(NO_LOG)).toBeTruthy();
});

// Fails if lines written while the page is open don't appear.
it('adds new lines while watching', async () => {
  await seed();
  await draw(<PluginLog serverKey={NIGHT_OWLS} pluginId={TICKETS} />);
  await flush();
  await act(async () => {
    core.plugins.writeLog(NIGHT_OWLS, TICKETS, ['hello']);
  });
  await flush();
  expect(screen.getByText('hello')).toBeTruthy();
});

// Fails if the page keeps the server sending after it is left or the app goes behind.
it('watching stops on leave', async () => {
  await seed();
  await draw(<PluginLog serverKey={NIGHT_OWLS} pluginId={TICKETS} />);
  await flush();
  expect(watchCalls()).toEqual([true]);
  await act(async () => appStateListener?.('background'));
  expect(watchCalls()).toEqual([true, false]);
  await act(async () => appStateListener?.('active'));
  await flush();
  expect(watchCalls()).toEqual([true, false, true]);
  await act(async () => screen.unmount());
  expect(watchCalls()).toEqual([true, false, true, false]);
});

// Fails if coming back to the log after lines were missed leaves it out of order (older lines below newer).
it('a log reopened after missed lines stays in order', async () => {
  await seed();
  core.plugins.writeLog(NIGHT_OWLS, TICKETS, ['one', 'two', 'three']);
  await draw(<PluginLog serverKey={NIGHT_OWLS} pluginId={TICKETS} />);
  await flush();
  expect(shown().map((line) => line.seq)).toEqual([1, 2, 3]);
  await act(async () => screen.unmount());
  core.plugins.writeLog(NIGHT_OWLS, TICKETS, Array.from({ length: 120 }, (_, i) => `later ${i + 4}`));
  await draw(<PluginLog serverKey={NIGHT_OWLS} pluginId={TICKETS} />);
  await flush();
  const seqs = shown().map((line) => line.seq);
  expect(seqs).toEqual([...seqs].sort((a, b) => a - b));
  expect(seqs.at(-1)).toBe(123);
  expect(seqs).toHaveLength(100);
});

// Fails if the log can grow past 1,000 lines through the page.
it('the log keeps 1000 lines', async () => {
  await seed();
  await draw(<PluginLog serverKey={NIGHT_OWLS} pluginId={TICKETS} />);
  await flush();
  await act(async () => {
    core.plugins.writeLog(NIGHT_OWLS, TICKETS, Array.from({ length: LOG_KEEP + 20 }, (_, i) => `line ${i + 1}`));
  });
  await flush();
  expect(shown()).toHaveLength(LOG_KEEP);
  expect(shown()[LOG_KEEP - 1]?.text).toBe(`line ${LOG_KEEP + 20}`);
});

// Fails if Share sends anything but the lines shown, as text.
it('shares the lines as text', async () => {
  await seed();
  core.plugins.writeLog(NIGHT_OWLS, TICKETS, ['one']);
  const share = jest.spyOn(Share, 'share').mockResolvedValue({ action: 'sharedAction', activityType: undefined });
  await draw(<PluginLog serverKey={NIGHT_OWLS} pluginId={TICKETS} />);
  await flush();
  await fireEvent.press(screen.getByText('Share'));
  expect(share).toHaveBeenCalledWith({ message: logText(shown()) });
  expect(logText(shown())).toMatch(/\d\d:\d\d:\d\d INFO one$/);
});
