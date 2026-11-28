// Task 8: comparing words, new keys, and your own devices.
import {
  MobileEvent,
  OwnDeviceState,
  PrivateEventRecord,
  type KeyWordsRecord,
  type OwnDevicesRecord,
  type PrivateContactRecord,
} from '@opencord/core-native';
import { act, fireEvent, render, screen, within } from '@testing-library/react-native';
import { router } from 'expo-router';
import type { ReactElement } from 'react';
import { GestureHandlerRootView } from 'react-native-gesture-handler';

import { startEventLoop, type EventLoop } from '@/core';
import type { FakeCore } from '@/core/fake/FakeCore';
import { KAI_PEER, wordsForSeed } from '@/core/fake/privateWorld';
import { onEvents, useAppStore } from '@/state/store';
import { freshStore, settle } from '@/test/store';

import { ChatList } from '../ChatList';
import { EncryptionSheet, deviceLabel, type KeysSheetTarget } from '../EncryptionSheet';
import { OTHER_DEVICE_TEXT, UNAPPROVED_TEXT } from '../OwnDeviceNotice';
import { PrivateChat } from '../PrivateChat';

const DEVICE = 'b7c8d9e0f1a2b3c4d5e6f708192a3b4c';

let core: FakeCore;
let loop: EventLoop;

async function flush() {
  await act(async () => {
    await settle();
  });
}

function callsOf(method: string): unknown[][] {
  return core.calls.filter((call) => call.method === method).map((call) => call.args);
}

function start(ownDevices?: OwnDevicesRecord) {
  core = freshStore({ ownDevices });
  loop = startEventLoop(core, onEvents);
}

async function show(element: ReactElement) {
  const view = await render(<GestureHandlerRootView style={{ flex: 1 }}>{element}</GestureHandlerRootView>);
  await flush();
  return view;
}

async function press(label: string, inside?: ReturnType<typeof screen.getByTestId>) {
  await fireEvent.press((inside ? within(inside) : screen).getByLabelText(label));
  await flush();
}

function disabled(label: string): boolean {
  return screen.getByLabelText(label).props.accessibilityState?.disabled === true;
}

/** Their record changes in the core, and the core says so, as when a listing shows new keys. */
async function coreChangesContact(peer: string, patch: Partial<PrivateContactRecord>) {
  const contact = core.privateContactsMap.get(peer);
  if (!contact) throw new Error(`no contact ${peer}`);
  const changed = { ...contact, ...patch };
  core.privateContactsMap.set(peer, changed);
  core.emit(MobileEvent.Private.new({ event: PrivateEventRecord.ContactChanged.new({ contact: changed }) }));
  await flush();
}

/** The words fetch answers with the fake's words once, then with other keys: a second fetch shows. */
function otherKeysOnSecondFetch(method: 'privateWords' | 'privatePairingWords') {
  let fetched = 0;
  const later = (words: KeyWordsRecord): KeyWordsRecord => {
    fetched += 1;
    return fetched === 1 ? words : { words: words.words, keys: 'ff'.repeat(32) };
  };
  if (method === 'privateWords') {
    const real = core.privateWords.bind(core);
    jest.spyOn(core, 'privateWords').mockImplementation(async (peer, newKeys) => later(await real(peer, newKeys)));
  } else {
    const real = core.privatePairingWords.bind(core);
    jest.spyOn(core, 'privatePairingWords').mockImplementation(async (deviceId) => later(await real(deviceId)));
  }
}

describe('keys', () => {
  beforeEach(() => {
    // setImmediate stays real: settle() waits on it.
    jest.useFakeTimers({ doNotFake: ['setImmediate'], now: 1_761_500_000_000 });
    jest.clearAllMocks();
  });

  afterEach(() => {
    loop.stop();
    // Ends the stopped loop's wait.
    core.eventsAttach();
    jest.useRealTimers();
  });

  // Review focus 1. Fails if the chat shows a composer on a device no other
  // device of yours approved, if the Messages tab has no notice there, or if
  // the gate stays shut once this device took the keys (the walk ends in a
  // send, so the gate, not something else, was what held it).
  it('an unapproved device shows the notice and sends nothing', async () => {
    start({ devices: [{ deviceId: DEVICE, state: OwnDeviceState.Other }], hasChats: false });

    const list = await show(<ChatList />);
    expect(screen.getByTestId('this-device-notice')).toBeTruthy();
    expect(screen.getByText(UNAPPROVED_TEXT)).toBeTruthy();
    expect(screen.getByLabelText('Compare words')).toBeTruthy();
    expect(screen.getByLabelText('Keep new keys')).toBeTruthy();
    await list.unmount();

    const chat = await show(<PrivateChat peer={KAI_PEER} />);
    expect(screen.queryByTestId('composer-input')).toBeNull();
    expect(screen.getByTestId('this-device-notice')).toBeTruthy();
    expect(callsOf('privateSend')).toEqual([]);

    // Compare words: the other device hasn't offered yet, so nothing can be answered.
    await press('Compare words');
    expect(router.push).toHaveBeenCalledWith({ pathname: '/private/keys', params: { device: DEVICE } });
    await chat.unmount();
    await show(<EncryptionSheet target={{ device: DEVICE }} onClose={jest.fn()} />);
    expect(disabled('They match')).toBe(true);
    expect(disabled("They don't match")).toBe(true);

    // The other device tapped Approve and They match: its keys arrive here.
    await act(async () => {
      core.setOwnDevices({ devices: [{ deviceId: DEVICE, state: OwnDeviceState.Offering }], hasChats: false });
    });
    await flush();
    expect(screen.getByText(`${deviceLabel(DEVICE)} wants to give this device its keys.`)).toBeTruthy();
    expect(disabled('They match')).toBe(false);
    await press('They match');
    expect(callsOf('privateAcceptKeysFrom')).toEqual([[DEVICE, true, wordsForSeed(DEVICE).keys]]);
    expect(useAppStore.getState().private.ownDevices.devices).toEqual([]);

    // Approved: the same chat has its composer, and sending reaches the core.
    await show(<PrivateChat peer={KAI_PEER} />);
    expect(screen.queryByTestId('this-device-notice')).toBeNull();
    await fireEvent.changeText(screen.getByTestId('composer-input'), 'hello from the phone');
    await fireEvent.press(screen.getByTestId('composer-send'));
    await flush();
    expect(callsOf('privateSend')).toEqual([[KAI_PEER, 'hello from the phone']]);
  });

  // Fails if an unapproved device whose peer is offering keys shows the composer before taking them.
  it('an unapproved device with an offering device keeps the composer blocked', async () => {
    start({ devices: [{ deviceId: DEVICE, state: OwnDeviceState.Offering }], hasChats: false });
    await show(<PrivateChat peer={KAI_PEER} />);
    expect(screen.queryByTestId('composer-input')).toBeNull();
    expect(screen.getByTestId('offering-notice')).toBeTruthy();
  });

  // Keep new keys is the other way out: the desktop's, a choice on this device only.
  it('keep new keys lets this device send with its own keys', async () => {
    start({ devices: [{ deviceId: DEVICE, state: OwnDeviceState.Other }], hasChats: false });
    await show(<PrivateChat peer={KAI_PEER} />);
    expect(screen.queryByTestId('composer-input')).toBeNull();

    await press('Keep new keys');
    expect(screen.queryByTestId('this-device-notice')).toBeNull();
    expect(screen.getByTestId('composer-input')).toBeTruthy();
    // No core call: the core takes an answer only from a device that offered keys.
    expect(callsOf('privateAcceptKeysFrom')).toEqual([]);
  });

  // Review focus 4. Fails if the banner waits for a reload, if the composer
  // stays while their keys changed, or if either way out doesn't reach the
  // core with this chat (Compare words with the new keys' words).
  it('new keys block sending until chosen', async () => {
    start();
    await show(<PrivateChat peer={KAI_PEER} />);
    expect(screen.getByTestId('composer-input')).toBeTruthy();

    // While the chat is open, a listing shows a device of Kai's with other keys.
    await coreChangesContact(KAI_PEER, { newKeys: true });
    expect(screen.getByTestId('new-keys-banner')).toBeTruthy();
    expect(screen.queryByTestId('composer-input')).toBeNull();

    // Use new keys anyway.
    await press('Use new keys anyway');
    expect(callsOf('privateAcceptNewKeys')).toEqual([[KAI_PEER]]);
    expect(screen.queryByTestId('new-keys-banner')).toBeNull();
    expect(screen.getByTestId('composer-input')).toBeTruthy();

    // Again, and this time Compare words: They match on the new keys' words.
    await coreChangesContact(KAI_PEER, { newKeys: true });
    expect(screen.queryByTestId('composer-input')).toBeNull();
    await press('Compare words');
    expect(router.push).toHaveBeenCalledWith({ pathname: '/private/keys', params: { peer: KAI_PEER, newKeys: '1' } });
    await show(<EncryptionSheet target={{ peer: KAI_PEER, newKeys: true }} onClose={jest.fn()} />);
    expect(screen.getByTestId('encryption-status').props.children).toBe('New keys');
    await press('They match');
    expect(callsOf('privateVerify')).toEqual([[KAI_PEER, true, true, wordsForSeed(`${KAI_PEER}new`).keys]]);
    expect(useAppStore.getState().private.contacts[KAI_PEER]?.newKeys).toBe(false);
  });

  // Fails if They don't match doesn't reach the core with the shown keys, or
  // the chat loses the warning or the block: the core leaves the new keys
  // offered after no match, so both banners show and there's still no composer.
  it("they don't match on new keys warns and keeps sending blocked", async () => {
    start();
    await coreChangesContact(KAI_PEER, { newKeys: true });
    // The chat stays open under the sheet; its own queries read it, as
    // `screen` reads only the latest render (the sheet).
    const chat = await show(<PrivateChat peer={KAI_PEER} />);
    const onClose = jest.fn();
    await show(<EncryptionSheet target={{ peer: KAI_PEER, newKeys: true }} onClose={onClose} />);

    await press("They don't match");
    expect(callsOf('privateVerify')).toEqual([[KAI_PEER, true, false, wordsForSeed(`${KAI_PEER}new`).keys]]);
    expect(onClose).toHaveBeenCalledTimes(1);
    expect(chat.getByTestId('mismatch-banner')).toBeTruthy();
    expect(chat.getByTestId('new-keys-banner')).toBeTruthy();
    expect(chat.queryByTestId('composer-input')).toBeNull();
  });

  // Fails if an answer fetches the words again (and so answers for keys
  // nobody saw) instead of handing back the keys of the words shown: a
  // second fetch here gives other keys.
  it.each<[string, KeysSheetTarget, OwnDevicesRecord, string, unknown[]]>([
    ['a chat', { peer: KAI_PEER }, { devices: [], hasChats: true }, 'privateVerify', [KAI_PEER, false, true]],
    [
      'approving a device',
      { device: DEVICE },
      { devices: [{ deviceId: DEVICE, state: OwnDeviceState.Other }], hasChats: true },
      'privateApproveDevice',
      [DEVICE],
    ],
    [
      'taking keys offered',
      { device: DEVICE },
      { devices: [{ deviceId: DEVICE, state: OwnDeviceState.Offering }], hasChats: false },
      'privateAcceptKeysFrom',
      [DEVICE, true],
    ],
  ])('they match sends the keys the words came from: %s', async (_, target, own, method, args) => {
    start(own);
    const fetch = 'peer' in target ? 'privateWords' : 'privatePairingWords';
    otherKeysOnSecondFetch(fetch);
    const shown = 'peer' in target ? wordsForSeed(target.peer) : wordsForSeed(target.device);
    const onClose = jest.fn();
    await show(<EncryptionSheet target={target} onClose={onClose} />);
    expect(screen.getByTestId('word-grid')).toBeTruthy();
    expect(screen.getByLabelText(`1, ${shown.words[0]}`)).toBeTruthy();

    // Something else changes while the sheet is open: it draws again.
    await act(async () => {
      core.setOwnDevices({ ...own });
    });
    await coreChangesContact(KAI_PEER, { muted: true });

    await press('They match');
    expect(callsOf(fetch)).toHaveLength(1);
    expect(callsOf(method)).toEqual([[...args, shown.keys]]);
    // Closed on the core's reply, not before.
    expect(onClose).toHaveBeenCalledTimes(1);
  });

  // Fails if Not mine doesn't reach private_reject_device with that
  // device's id, or the notice stays after the core dropped the device.
  it('not mine rejects', async () => {
    start({ devices: [{ deviceId: DEVICE, state: OwnDeviceState.Other }], hasChats: true });
    await show(<ChatList />);
    const notice = screen.getByTestId('other-device-notice');
    expect(within(notice).getByText(OTHER_DEVICE_TEXT)).toBeTruthy();

    await press('Not mine', notice);
    expect(callsOf('privateRejectDevice')).toEqual([[DEVICE]]);
    expect(callsOf('privateApproveDevice')).toEqual([]);
    expect(screen.queryByTestId('other-device-notice')).toBeNull();
  });

  // A failed answer shows in the sheet, which stays open to be read.
  it('a refused answer stays in the sheet', async () => {
    start({ devices: [{ deviceId: DEVICE, state: OwnDeviceState.Other }], hasChats: true });
    const onClose = jest.fn();
    await show(<EncryptionSheet target={{ device: DEVICE }} onClose={onClose} />);
    // The device is gone by the time They match is tapped.
    await act(async () => {
      core.setOwnDevices({ devices: [], hasChats: true });
    });
    await flush();
    await press('They match');
    expect(screen.getByTestId('words-error')).toBeTruthy();
    expect(onClose).not.toHaveBeenCalled();
  });
});
