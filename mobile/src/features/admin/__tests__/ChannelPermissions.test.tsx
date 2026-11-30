// A channel's Permissions pages (phone P4, Task 8): the overwrite list, one
// overwrite's three-state controls saved on touch, and the picker.
import { act, cleanup, fireEvent, render, screen, within } from '@testing-library/react-native';
import { router } from 'expo-router';
import type { ReactElement } from 'react';
import { GestureHandlerRootView } from 'react-native-gesture-handler';
import {
  ChannelKind,
  ConnectionRecord,
  MobileError,
  MobileEvent,
  OverwriteTarget,
  type OverwriteRecord,
  type PermissionSet,
} from '@opencord/core-native';

import { setErrorShower, startEventLoop, type EventLoop } from '@/core';
import type { FakeCore } from '@/core/fake/FakeCore';
import { CHANNELS, emptyServerAccess, NIGHT_OWLS, snapshot } from '@/core/fake/world';
import { toast } from '@/state/actions/ui';
import { onEvents, useAppStore } from '@/state/store';
import { permissionFunctions, setOf, setWithBits } from '@/test/permissionSets';
import { freshStore, settle } from '@/test/store';
import { confirm, type ConfirmOptions } from '@/ui';

import { ChannelOverwritePage } from '../ChannelOverwritePage';
import { ChannelPermissionsPage } from '../ChannelPermissionsPage';
import { OverwriteTargetPicker } from '../OverwriteTargetPicker';

jest.mock('@opencord/core-native', () => ({
  ...jest.requireActual('@opencord/core-native'),
  ...jest.requireActual('@/test/permissionSets').permissionFunctions,
}));

jest.mock('@/ui', () => ({
  ...jest.requireActual('@/ui'),
  confirm: jest.fn(),
}));

const EVERYONE = { kind: OverwriteTarget.Role, id: '2000' };
const MODERATORS = { kind: OverwriteTarget.Role, id: '2001' };
const JONAS = { kind: OverwriteTarget.Member, id: '1003' };
const GENERAL = CHANNELS.general;
const none: PermissionSet = { bits: '0' };
const set = (...names: string[]) => permissionFunctions.permissionSet(names);

let core: FakeCore;
let loop: EventLoop;

const draw = (element: ReactElement) => render(<GestureHandlerRootView style={{ flex: 1 }}>{element}</GestureHandlerRootView>);

async function flush() {
  await act(async () => {
    await settle();
  });
}

async function seed(serverAccess = snapshot(NIGHT_OWLS).serverAccess) {
  core = freshStore();
  loop = startEventLoop(core, onEvents);
  onEvents([
    new MobileEvent.Connection({ serverKey: NIGHT_OWLS, state: new ConnectionRecord.Connected() }),
    new MobileEvent.Ready({ snapshot: { ...snapshot(NIGHT_OWLS), serverAccess } }),
  ]);
  await flush();
}

/** An overwrite already on the server: set through the fake, so its world and the store agree. */
async function existing(channelId: string, target: { kind: OverwriteTarget; id: string }, allow: PermissionSet, deny: PermissionSet) {
  await core.setChannelOverwrite(NIGHT_OWLS, channelId, { targetKind: target.kind, targetId: target.id, allow, deny });
  await flush();
  core.calls.length = 0;
}

function callsOf(method: string): unknown[][] {
  return core.calls.filter((call) => call.method === method).map((call) => call.args);
}

function storeOverwrite(channelId: string, target: { kind: OverwriteTarget; id: string }): OverwriteRecord | undefined {
  return useAppStore
    .getState()
    .servers[NIGHT_OWLS]?.snapshot?.channels.find((channel) => channel.id === channelId)
    ?.overwrites.find((overwrite) => overwrite.targetKind === target.kind && overwrite.targetId === target.id);
}

/** The segment for `label` (Deny, Inherit, Allow) in the permission's row. */
function segment(name: string, label: string) {
  return within(screen.getByTestId(`permission-${name}`)).getByLabelText(`Theme ${label}`);
}

function shown(name: string): string | undefined {
  const row = within(screen.getByTestId(`permission-${name}`));
  return ['Deny', 'Inherit', 'Allow'].find((label) => row.getByLabelText(`Theme ${label}`).props.accessibilityState?.selected);
}

async function touch(name: string, label: string) {
  await fireEvent.press(segment(name, label));
  await flush();
}

const openOverwrite = (target: { kind: OverwriteTarget; id: string }, channelId: string = GENERAL) =>
  draw(<ChannelOverwritePage serverKey={NIGHT_OWLS} channelId={channelId} target={target} />);

beforeEach(() => {
  jest.clearAllMocks();
  setErrorShower((text) => toast(text, 'error'));
});

afterEach(() => {
  cleanup();
  loop.stop();
  // Ends the stopped loop's wait.
  core.eventsAttach();
});

describe('one overwrite', () => {
  // Fails if a touch doesn't save at once, sends anything but the whole
  // overwrite with both sets as decimal strings, or a second touch on the
  // same permission doesn't move it from allow to deny.
  it('a choice saves on touch', async () => {
    await seed();
    await openOverwrite(EVERYONE);
    expect(shown('MENTION_EVERYONE')).toBe('Inherit');

    await touch('MENTION_EVERYONE', 'Allow');
    expect(callsOf('setChannelOverwrite')).toEqual([
      [NIGHT_OWLS, GENERAL, { targetKind: OverwriteTarget.Role, targetId: '2000', allow: { bits: '2048' }, deny: { bits: '0' } }],
    ]);
    expect(shown('MENTION_EVERYONE')).toBe('Allow');

    await touch('MENTION_EVERYONE', 'Deny');
    expect(callsOf('setChannelOverwrite')[1]).toEqual([
      NIGHT_OWLS,
      GENERAL,
      { targetKind: OverwriteTarget.Role, targetId: '2000', allow: { bits: '0' }, deny: { bits: '2048' } },
    ]);
    expect(shown('MENTION_EVERYONE')).toBe('Deny');
    expect(callsOf('deleteChannelOverwrite')).toEqual([]);
  });

  // Fails if setting the last permission back to inherit saves an empty
  // overwrite (setChannelOverwrite with '0' and '0') instead of deleting it.
  it('an empty overwrite is removed', async () => {
    await seed();
    await existing(GENERAL, MODERATORS, set('SEND_MESSAGES'), none);
    await openOverwrite(MODERATORS);
    expect(shown('SEND_MESSAGES')).toBe('Allow');

    await touch('SEND_MESSAGES', 'Inherit');

    expect(callsOf('deleteChannelOverwrite')).toEqual([[NIGHT_OWLS, GENERAL, OverwriteTarget.Role, '2001']]);
    expect(callsOf('setChannelOverwrite')).toEqual([]);
    expect(storeOverwrite(GENERAL, MODERATORS)).toBeUndefined();
    expect(shown('SEND_MESSAGES')).toBe('Inherit');
  });

  // Fails if a set is rebuilt from the names the page shows (bit 40 has no
  // name, bit 63 isn't on the page), turned into a number (bit 63), or an
  // overwrite holding only bits the page doesn't show is deleted when its
  // last shown permission goes back to inherit.
  it('bits the page does not show are kept', async () => {
    const hidden = setOf((1n << 63n) | (1n << 40n));
    await seed();
    await existing(GENERAL, MODERATORS, hidden, setWithBits(41));
    await openOverwrite(MODERATORS);

    await touch('VIEW_CHANNEL', 'Allow');
    expect(callsOf('setChannelOverwrite')[0]).toEqual([
      NIGHT_OWLS,
      GENERAL,
      { targetKind: OverwriteTarget.Role, targetId: '2001', allow: setOf((1n << 63n) | (1n << 40n) | 1n), deny: setWithBits(41) },
    ]);

    await touch('VIEW_CHANNEL', 'Inherit');
    expect(callsOf('setChannelOverwrite')[1]).toEqual([
      NIGHT_OWLS,
      GENERAL,
      { targetKind: OverwriteTarget.Role, targetId: '2001', allow: hidden, deny: setWithBits(41) },
    ]);
    expect(callsOf('deleteChannelOverwrite')).toEqual([]);
    expect(storeOverwrite(GENERAL, MODERATORS)?.allow).toEqual(hidden);
  });

  // Fails if a refusal leaves the control on what was touched, writes the
  // store, shows a sentence other than the server's, or keeps the control
  // from working after it.
  it('a refusal puts the value back', async () => {
    await seed();
    await openOverwrite(EVERYONE);
    core.failNext(
      'setChannelOverwrite',
      new MobileError.Server({ code: 'forbidden', message: 'You can only allow or deny permissions you have here.', retryAfterMs: undefined }),
    );

    await touch('SEND_MESSAGES', 'Allow');

    expect(useAppStore.getState().toasts.map((entry) => entry.text)).toEqual(['You can only allow or deny permissions you have here.']);
    expect(shown('SEND_MESSAGES')).toBe('Inherit');
    expect(storeOverwrite(GENERAL, EVERYONE)).toBeUndefined();

    await touch('SEND_MESSAGES', 'Allow');
    expect(callsOf('setChannelOverwrite')).toHaveLength(2);
    expect(shown('SEND_MESSAGES')).toBe('Allow');
    expect(storeOverwrite(GENERAL, EVERYONE)?.allow).toEqual(set('SEND_MESSAGES'));
  });

  // Fails if the second touch is worked out from the channel as it was when
  // the page drew (a stale closure) or both are sent at once: then the
  // second save drops the first touch.
  it('two quick touches both land', async () => {
    await seed();
    await openOverwrite(EVERYONE);
    // The first save waits for its reply while the second touch comes.
    let reply!: () => void;
    const replied = new Promise<void>((resolve) => {
      reply = resolve;
    });
    const save = core.setChannelOverwrite.bind(core);
    const saves = jest.spyOn(core, 'setChannelOverwrite').mockImplementationOnce(async (...args) => {
      await replied;
      return save(...args);
    });

    await touch('SEND_MESSAGES', 'Allow');
    await touch('ATTACH_FILES', 'Deny');
    expect(saves).toHaveBeenCalledTimes(1);
    expect(shown('SEND_MESSAGES')).toBe('Allow');
    expect(shown('ATTACH_FILES')).toBe('Deny');

    reply();
    await flush();

    expect(saves).toHaveBeenCalledTimes(2);
    expect(saves.mock.calls[1]).toEqual([
      NIGHT_OWLS,
      GENERAL,
      { targetKind: OverwriteTarget.Role, targetId: '2000', allow: set('SEND_MESSAGES'), deny: set('ATTACH_FILES') },
    ]);
    expect(shown('SEND_MESSAGES')).toBe('Allow');
    expect(shown('ATTACH_FILES')).toBe('Deny');
    expect(storeOverwrite(GENERAL, EVERYONE)).toEqual({
      targetKind: OverwriteTarget.Role,
      targetId: '2000',
      allow: set('SEND_MESSAGES'),
      deny: set('ATTACH_FILES'),
    });
  });

  // Fails if the page reads a copy of the channel taken when it opened
  // instead of the store's live one.
  it('a remote change shows at once', async () => {
    await seed();
    await openOverwrite(EVERYONE);
    expect(shown('VIEW_CHANNEL')).toBe('Inherit');

    const general = snapshot(NIGHT_OWLS).channels.find((channel) => channel.id === GENERAL);
    if (!general) throw new Error('no general');
    core.emit(
      new MobileEvent.ChannelUpserted({
        serverKey: NIGHT_OWLS,
        channel: { ...general, overwrites: [{ targetKind: OverwriteTarget.Role, targetId: '2000', allow: none, deny: set('VIEW_CHANNEL') }] },
      }),
    );
    await flush();

    expect(shown('VIEW_CHANNEL')).toBe('Deny');
    expect(screen.getByText('Reset to inherit')).toBeTruthy();
  });

  // Fails if someone without Manage roles or Administrator gets controls,
  // or Reset / Remove, or the desktop's sentence is missing.
  it('is read-only without Manage roles', async () => {
    await seed({ ...emptyServerAccess(), manageChannels: true });
    await existing(GENERAL, MODERATORS, set('SEND_MESSAGES'), none);
    await openOverwrite(MODERATORS);

    expect(screen.queryAllByRole('radio')).toEqual([]);
    expect(within(screen.getByTestId('permission-SEND_MESSAGES')).getByText('Allow')).toBeTruthy();
    expect(
      screen.getByText(
        'Allow or deny for Moderators here. Inherit keeps what their roles say. You need Manage roles here to change these.',
      ),
    ).toBeTruthy();
    expect(screen.queryByText('Remove Moderators')).toBeNull();
    expect(core.calls.filter((call) => call.method === 'setChannelOverwrite' || call.method === 'deleteChannelOverwrite')).toEqual([]);
  });

  // Fails if the sentence over the controls isn't the desktop's for
  // @everyone, a role or member, and a category.
  it('says whose permissions these are', async () => {
    await seed();
    const first = await openOverwrite(EVERYONE);
    expect(screen.getByText('What everyone may do here, unless a role or member says otherwise.')).toBeTruthy();
    await first.unmount();

    const second = await openOverwrite(JONAS);
    expect(screen.getByText('Allow or deny for Jonas here. Inherit keeps what their roles say.')).toBeTruthy();
    await second.unmount();

    await openOverwrite(MODERATORS, CHANNELS.textCategory);
    expect(
      screen.getByText(
        'These apply to the category itself; the channels in it keep their own. Allow or deny for Moderators here. Inherit keeps what their roles say.',
      ),
    ).toBeTruthy();
  });

  // Fails if Remove doesn't ask, asks with the wrong words or button, or
  // deletes before the answer; or lifting a View channels denial isn't
  // asked with the desktop's words.
  it('remove asks first', async () => {
    const ask = jest.mocked(confirm);
    await seed();
    await existing(GENERAL, MODERATORS, set('SEND_MESSAGES'), none);
    await existing(GENERAL, JONAS, none, set('VIEW_CHANNEL'));

    const first = await openOverwrite(MODERATORS);
    await fireEvent.press(screen.getByText('Remove Moderators'));
    await flush();
    expect(ask).toHaveBeenCalledTimes(1);
    const question = ask.mock.calls[0]?.[0] as ConfirmOptions;
    expect(question).toMatchObject({ title: 'Remove Moderators?', confirmTitle: 'Remove', destructive: true });
    expect(callsOf('deleteChannelOverwrite')).toEqual([]);
    await act(async () => {
      question.onConfirm();
      await settle();
    });
    expect(callsOf('deleteChannelOverwrite')).toEqual([[NIGHT_OWLS, GENERAL, OverwriteTarget.Role, '2001']]);
    expect(storeOverwrite(GENERAL, MODERATORS)).toBeUndefined();
    expect(router.back).toHaveBeenCalledTimes(1);
    await first.unmount();

    await openOverwrite(JONAS);
    await fireEvent.press(screen.getByText('Remove Jonas'));
    await flush();
    expect(ask.mock.calls[1]?.[0]).toMatchObject({
      title: 'Let Jonas see #general?',
      message: 'They will see it and can read its history.',
      confirmTitle: 'Remove',
    });
  });
});

describe('the overwrite list', () => {
  // Fails if @everyone isn't first, a role or member with an overwrite is
  // missing, or a tap doesn't open that one.
  it('lists @everyone first, then roles and members', async () => {
    await seed();
    await existing(GENERAL, JONAS, set('SEND_MESSAGES'), none);
    await existing(GENERAL, MODERATORS, none, set('SEND_MESSAGES'));
    await draw(<ChannelPermissionsPage serverKey={NIGHT_OWLS} channelId={GENERAL} />);

    const labels = screen.getAllByRole('button').map((row) => row.props.accessibilityLabel);
    expect(labels).toEqual(['@everyone', 'Moderators', 'Jonas', 'Add role or member']);
    expect(screen.queryByText('Owner')).toBeNull();

    await fireEvent.press(screen.getByText('Moderators'));
    expect(router.push).toHaveBeenCalledWith(`/server/${NIGHT_OWLS}/settings/channels/${GENERAL}/permissions/role/2001`);
    await fireEvent.press(screen.getByText('Add role or member'));
    expect(router.push).toHaveBeenCalledWith(`/server/${NIGHT_OWLS}/settings/channels/${GENERAL}/permissions/add`);
  });

  // Fails if someone who can't change these is offered Add role or member.
  it('offers no adding without Manage roles', async () => {
    await seed({ ...emptyServerAccess(), manageChannels: true });
    await draw(<ChannelPermissionsPage serverKey={NIGHT_OWLS} channelId={GENERAL} />);
    expect(screen.getByText('@everyone')).toBeTruthy();
    expect(screen.queryByText('Add role or member')).toBeNull();
    expect(screen.getByText('You need Manage roles here to change these.')).toBeTruthy();
  });
});

describe('the picker', () => {
  // Fails if it offers @everyone or a target that has an overwrite here
  // already, its search or empty sentences differ from the desktop's, or a
  // pick doesn't open that target in place of the picker.
  it('finds roles and members without an overwrite here', async () => {
    await seed();
    await existing(GENERAL, MODERATORS, set('SEND_MESSAGES'), none);
    await draw(<OverwriteTargetPicker serverKey={NIGHT_OWLS} channelId={GENERAL} />);

    expect(screen.getByText('Owner')).toBeTruthy();
    expect(screen.getByText('Kai')).toBeTruthy();
    expect(screen.queryByText('@everyone')).toBeNull();
    expect(screen.queryByText('Moderators')).toBeNull();

    await fireEvent.changeText(screen.getByLabelText('Search roles and members'), 'zz');
    expect(screen.getByText('No role or member matches.')).toBeTruthy();

    await fireEvent.changeText(screen.getByLabelText('Search roles and members'), 'KA');
    expect(screen.queryByText('Owner')).toBeNull();
    await fireEvent.press(screen.getByText('Kai'));
    expect(router.replace).toHaveBeenCalledWith(`/server/${NIGHT_OWLS}/settings/channels/${GENERAL}/permissions/member/1001`);
    expect(core.calls.filter((call) => call.method === 'setChannelOverwrite')).toEqual([]);
  });

  it('says so when everyone has permissions here', async () => {
    await seed();
    const channel = snapshot(NIGHT_OWLS).channels.find((entry) => entry.kind === ChannelKind.Text);
    if (!channel) throw new Error('no text channel');
    for (const role of ['2001', '2002']) await existing(channel.id, { kind: OverwriteTarget.Role, id: role }, set('SEND_MESSAGES'), none);
    for (const member of snapshot(NIGHT_OWLS).members) {
      await existing(channel.id, { kind: OverwriteTarget.Member, id: member.user.id }, set('SEND_MESSAGES'), none);
    }
    await draw(<OverwriteTargetPicker serverKey={NIGHT_OWLS} channelId={channel.id} />);
    expect(screen.getByText('Every role and member already has its own permissions here.')).toBeTruthy();
  });
});
