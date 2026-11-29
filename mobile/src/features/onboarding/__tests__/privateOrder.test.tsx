import { MobileError } from '@opencord/core-native';
import { AppState } from 'react-native';
import * as SecureStore from 'expo-secure-store';

import { setCore } from '@/core';
import { FakeCore } from '@/core/fake/FakeCore';
import { boot } from '@/features/boot/BootGate';
import { initialState, useAppStore } from '@/state/store';

import { createIdentity } from '../identity';

jest.mock('expo-splash-screen', () => ({ preventAutoHideAsync: jest.fn(async () => {}), hideAsync: jest.fn(async () => {}) }));
jest.mock('expo-file-system', () => ({
  File: class MockFile {},
  Paths: { document: { uri: 'file:///data/' }, cache: { uri: 'file:///cache/' } },
}));

const items = (SecureStore as unknown as { __items: Map<string, string> }).__items;

function fresh(): FakeCore {
  jest.spyOn(AppState, 'addEventListener').mockImplementation(() => ({ remove: () => {} }) as ReturnType<typeof AppState.addEventListener>);
  const core = new FakeCore({ scenario: 'empty' });
  setCore(core);
  items.clear();
  useAppStore.setState(initialState(), true);
  return core;
}

function seedIdentity(core: FakeCore): void {
  items.set('opencord.identity', btoa(String.fromCharCode(...new Uint8Array(32).fill(9))));
  core.settingsSet('mobile.displayName', 'Ava');
}

describe('private database init ordering', () => {
  afterEach(() => {
    jest.restoreAllMocks();
  });

  // Fails if onboarding loads private contacts before the database is open
  // (the live NotInitialized toast, 2026-11-28).
  it('onboarding opens private messages before loading them', async () => {
    const core = fresh();
    await createIdentity('Ava');
    await new Promise((resolve) => setImmediate(resolve));
    const methods = core.calls.map((call) => call.method);
    expect(methods.indexOf('privateOpen')).toBeGreaterThan(-1);
    expect(methods.indexOf('privateContacts')).toBeGreaterThan(methods.indexOf('privateOpen'));
    expect(useAppStore.getState().toasts.filter((t) => t.tone === 'error')).toEqual([]);
  });

  // Fails if private messages that couldn't open also show "Opencord couldn't start".
  it('a private database that fails to open on onboarding says so once', async () => {
    const core = fresh();
    core.failNext('privateOpen', new MobileError.Storage({ message: 'disk full' }));
    await createIdentity('Ava');
    await new Promise((resolve) => setImmediate(resolve));
    const texts = useAppStore.getState().toasts.map((t) => t.text);
    expect(texts).toHaveLength(1);
    expect(texts[0]).toMatch(/^Private messages couldn't be opened\./);
    expect(core.calls.some((c) => c.method === 'privateContacts')).toBe(false);
    expect(useAppStore.getState().private.loaded).toBe(false);
  });

  it('boot opens private messages before loading them', async () => {
    const core = fresh();
    seedIdentity(core);
    await boot();
    await new Promise((resolve) => setImmediate(resolve));
    const methods = core.calls.map((call) => call.method);
    expect(methods.indexOf('privateOpen')).toBeGreaterThan(-1);
    expect(methods.indexOf('privateContacts')).toBeGreaterThan(methods.indexOf('privateOpen'));
    expect(useAppStore.getState().toasts.filter((t) => t.tone === 'error')).toEqual([]);
  });

  it('a private database that fails to open at boot says so once', async () => {
    const core = fresh();
    seedIdentity(core);
    core.failNext('privateOpen', new MobileError.Storage({ message: 'disk full' }));
    await boot();
    await new Promise((resolve) => setImmediate(resolve));
    const texts = useAppStore.getState().toasts.map((t) => t.text);
    expect(texts).toHaveLength(1);
    expect(texts[0]).toMatch(/^Private messages couldn't be opened\./);
    expect(core.calls.some((c) => c.method === 'privateContacts')).toBe(false);
    expect(useAppStore.getState().private.loaded).toBe(false);
  });
});
