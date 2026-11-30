// A server's Roles pages (phone P4, Task 9): the list with its drag, and one
// role, its switches and colour saved on touch, its name and upload limit
// with the header's Save.
import { act, cleanup, fireEvent, render, screen } from '@testing-library/react-native';
import { router } from 'expo-router';
import type { ReactElement } from 'react';
import { GestureHandlerRootView, State } from 'react-native-gesture-handler';
import { fireGestureHandler, getByGestureTestId } from 'react-native-gesture-handler/jest-utils';
import { ConnectionRecord, MobileError, MobileEvent, type RoleRecord, type ServerAccess } from '@opencord/core-native';

import { setErrorShower, startEventLoop, type EventLoop } from '@/core';
import type { FakeCore } from '@/core/fake/FakeCore';
import { emptyServerAccess, NIGHT_OWLS, SELF_ID, snapshot } from '@/core/fake/world';
import { openPageKey, serverSheetRows } from '@/features/serverMenu/serverRows';
import { toast } from '@/state/actions/ui';
import { onEvents, useAppStore } from '@/state/store';
import { permissionFunctions, setWithBits } from '@/test/permissionSets';
import { freshStore, settle } from '@/test/store';
import { confirm, type ConfirmOptions } from '@/ui';

import { MB } from '../roleLimit';
import { ADMINISTRATOR_SENTENCE, GONE, HIGHER_ROLE_SENTENCE, NOT_HELD_SENTENCE, pluginRoleSentence, RolePage } from '../RolePage';
import { ROLE_ROW_HEIGHT, roleRoute, RolesPage } from '../RolesPage';

jest.mock('@opencord/core-native', () => ({
  ...jest.requireActual('@opencord/core-native'),
  ...jest.requireActual('@/test/permissionSets').permissionFunctions,
}));

jest.mock('@/ui', () => ({
  ...jest.requireActual('@/ui'),
  confirm: jest.fn(),
}));

// One navigation object, so a test reads the Save the page last put in its header.
const mockNavigation = { setOptions: jest.fn(), addListener: jest.fn(() => () => {}) };
jest.mock('expo-router', () => ({
  router: { push: jest.fn(), back: jest.fn(), replace: jest.fn(), dismissTo: jest.fn(), canGoBack: jest.fn(() => true) },
  useNavigation: () => mockNavigation,
}));

const EVERYONE = '2000';
const MODERATORS = '2001';
const set = (...names: string[]) => permissionFunctions.permissionSet(names);

let core: FakeCore;
let loop: EventLoop;

const draw = (element: ReactElement) => render(<GestureHandlerRootView style={{ flex: 1 }}>{element}</GestureHandlerRootView>);

async function flush() {
  await act(async () => {
    await settle();
  });
}

async function seed(overrides: { ownerId?: string; serverAccess?: ServerAccess } = {}) {
  core = freshStore();
  loop = startEventLoop(core, onEvents);
  onEvents([
    new MobileEvent.Connection({ serverKey: NIGHT_OWLS, state: new ConnectionRecord.Connected() }),
    new MobileEvent.Ready({ snapshot: { ...snapshot(NIGHT_OWLS), ...overrides } }),
  ]);
  await flush();
}

/** Someone else's change on the server: through the fake, so its world and the store agree, then forgotten. */
async function remotely(change: () => unknown) {
  await act(async () => {
    await change();
  });
  await flush();
  core.calls.length = 0;
}

function callsOf(method: string): unknown[][] {
  return core.calls.filter((call) => call.method === method).map((call) => call.args);
}

function storeRole(id: string): RoleRecord | undefined {
  return useAppStore.getState().servers[NIGHT_OWLS]?.snapshot?.roles.find((role) => role.id === id);
}

function toasts(): string[] {
  return useAppStore.getState().toasts.map((entry) => entry.text);
}

function switchState(label: string): boolean | undefined {
  return screen.getByRole('switch', { name: label }).props.accessibilityState?.checked;
}

async function press(label: string) {
  await fireEvent.press(screen.getByRole('switch', { name: label }));
  await flush();
}

/** The header's Save as the page last set it. */
function save(): { enabled: boolean; onPress: () => void } {
  const options: { headerRight: () => ReactElement<{ enabled: boolean; onPress: () => void }> } = mockNavigation.setOptions.mock.calls.at(-1)?.[0];
  return options.headerRight().props;
}

async function pressSave() {
  await act(async () => save().onPress());
  await flush();
}

/** The role names in the list, top to bottom. */
function listed(): string[] {
  return screen.getAllByLabelText(/, \d+ members$/).map((row) => String(row.props.accessibilityLabel).replace(/, \d+ members$/, ''));
}

/** Drags the role's handle by `rows` rows, through several moves, and lifts. */
async function drag(roleId: string, rows: number) {
  const dy = rows * ROLE_ROW_HEIGHT;
  await act(async () =>
    fireGestureHandler(getByGestureTestId(`drag-${roleId}`), [
      { state: State.BEGAN, translationY: 0 },
      { state: State.ACTIVE, translationY: dy / 4 },
      { translationY: dy / 2 },
      { translationY: dy },
      { state: State.END, translationY: dy },
    ]),
  );
  await flush();
}

const openRole = (roleId: string) => draw(<RolePage serverKey={NIGHT_OWLS} roleId={roleId} />);
const openList = () => draw(<RolesPage serverKey={NIGHT_OWLS} />);

/**
 * A server where the user isn't the owner: they hold Leads, with Manage
 * roles and Send messages, and an upload limit of 20 MB (@everyone's is
 * 10 MB). Highest first: Owner 6, Moderators 5, Leads 4,
 * Helpers 3, Bots 2 (a plugin's), Members 1, @everyone 0. They may move
 * Helpers and Members, with the plugin's role between them.
 */
async function hierarchy() {
  await seed({ ownerId: '1001', serverAccess: { ...emptyServerAccess(), manageRoles: true } });
  const ids: Record<'leads' | 'helpers' | 'bots' | 'members', string> = { leads: '', helpers: '', bots: '', members: '' };
  await remotely(async () => {
    ids.leads = (await core.createRole(NIGHT_OWLS, 'Leads', 0, set('MANAGE_ROLES', 'SEND_MESSAGES'), false, false, 20 * MB)).id;
    ids.helpers = (await core.createRole(NIGHT_OWLS, 'Helpers', 0, set('SEND_MESSAGES'), false, false, undefined)).id;
    ids.bots = (await core.createRole(NIGHT_OWLS, 'Bots', 0, set('SEND_MESSAGES'), false, false, undefined)).id;
    ids.members = (await core.createRole(NIGHT_OWLS, 'Members', 0, set(), false, false, undefined)).id;
    await core.removeMemberRole(NIGHT_OWLS, SELF_ID, '2002');
    await core.addMemberRole(NIGHT_OWLS, SELF_ID, ids.leads);
    await core.updateRole(NIGHT_OWLS, EVERYONE, { maxUploadBytes: 10 * MB });
  });
  const bots = storeRole(ids.bots);
  if (!bots) throw new Error('no Bots role');
  // A plugin's role: the server gives it to the plugin's bot.
  await remotely(() => core.emit(new MobileEvent.RoleUpserted({ serverKey: NIGHT_OWLS, role: { ...bots, pluginId: 'ticket-bot' } })));
  return ids;
}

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

// Fails if Roles isn't a row of the server sheet for someone with Manage
// roles, or a role's page isn't under it (so losing the permission closes it).
it('the server sheet opens Roles, and its pages are under it', async () => {
  await seed();
  const rows = serverSheetRows(useAppStore.getState().servers[NIGHT_OWLS]?.snapshot);
  expect(rows?.find((row) => row.key === 'roles')?.page.label).toBe('Roles');
  expect(openPageKey(NIGHT_OWLS, String(roleRoute(NIGHT_OWLS, MODERATORS)))).toBe('roles');
  const without = serverSheetRows({ ...snapshot(NIGHT_OWLS), serverAccess: { ...emptyServerAccess(), manageServer: true } });
  expect(without?.some((row) => row.key === 'roles')).toBe(false);
});

describe('the list', () => {
  // Fails if the list isn't highest first with @everyone last, or the
  // counts don't count who holds each role (everyone for @everyone).
  it('lists the roles by position with their member counts', async () => {
    await seed();
    await openList();
    expect(listed()).toEqual(['Owner', 'Moderators', '@everyone']);
    expect(screen.getByLabelText('Owner, 1 members')).toBeTruthy();
    expect(screen.getByLabelText('Moderators, 1 members')).toBeTruthy();
    expect(screen.getByLabelText('@everyone, 8 members')).toBeTruthy();

    // A role given to two more people counts them.
    await remotely(async () => {
      await core.addMemberRole(NIGHT_OWLS, '1002', MODERATORS);
      await core.addMemberRole(NIGHT_OWLS, '1003', MODERATORS);
    });
    expect(screen.getByLabelText('Moderators, 3 members')).toBeTruthy();
  });

  // Fails if @everyone gets a handle, or a drop sends its id.
  it("everyone can't be moved or deleted", async () => {
    await seed();
    await openList();
    expect(() => getByGestureTestId(`drag-${EVERYONE}`)).toThrow();
    expect(screen.queryByLabelText('Move @everyone')).toBeNull();

    // Dragged far past the bottom, Moderators lands above @everyone, which stays out of the call.
    await drag(MODERATORS, 10);
    expect(callsOf('reorderRoles')).toEqual([]);
    await drag('2002', 10);
    expect(callsOf('reorderRoles')).toEqual([[NIGHT_OWLS, ['2002', MODERATORS]]]);
    expect(listed()).toEqual(['Moderators', 'Owner', '@everyone']);

    await cleanup();
    await openRole(EVERYONE);
    expect(screen.queryByLabelText('Delete role')).toBeNull();
    // Its upload limit can't be turned off.
    expect(screen.queryByRole('switch', { name: 'Not set' })).toBeNull();
  });

  // Fails if a role at or above the user's own, or a plugin's role, can be
  // dragged; if the drop sends roles the user may not move, or in the
  // wrong order; or if it's sent on a move rather than once on release.
  it('only roles below yours can be dragged', async () => {
    const ids = await hierarchy();
    await openList();
    expect(listed()).toEqual(['Owner', 'Moderators', 'Leads', 'Helpers', 'Bots', 'Members', '@everyone']);
    for (const id of ['2002', MODERATORS, ids.leads, ids.bots, EVERYONE]) expect(() => getByGestureTestId(`drag-${id}`)).toThrow();

    // Helpers down two rows, past the plugin's role and Members.
    await drag(ids.helpers, 2);
    expect(callsOf('reorderRoles')).toEqual([[NIGHT_OWLS, [ids.helpers, ids.members]]]);
    // The server swapped the two; the plugin's role kept its place.
    expect(listed()).toEqual(['Owner', 'Moderators', 'Leads', 'Members', 'Bots', 'Helpers', '@everyone']);

    // Up again: a second drag sends its own call.
    await drag(ids.helpers, -5);
    expect(callsOf('reorderRoles')).toEqual([
      [NIGHT_OWLS, [ids.helpers, ids.members]],
      [NIGHT_OWLS, [ids.members, ids.helpers]],
    ]);
    expect(listed()).toEqual(['Owner', 'Moderators', 'Leads', 'Helpers', 'Bots', 'Members', '@everyone']);
  });

  // Fails if the new order isn't in the store once the server says yes, so
  // the list snaps back until its events arrive and a drag right after
  // starts from the old order.
  it("a drop shows the new order before the server's events", async () => {
    await seed();
    await openList();
    // The server's RoleUpserted events don't arrive.
    loop.stop();
    await drag('2002', 1);
    expect(callsOf('reorderRoles')).toEqual([[NIGHT_OWLS, ['2002', MODERATORS]]]);
    expect(listed()).toEqual(['Moderators', 'Owner', '@everyone']);
    expect([storeRole(MODERATORS)?.position, storeRole('2002')?.position]).toEqual([2, 1]);

    // A drag right after starts from it.
    await drag('2002', -1);
    expect(callsOf('reorderRoles')[1]).toEqual([NIGHT_OWLS, [MODERATORS, '2002']]);
    expect(listed()).toEqual(['Owner', 'Moderators', '@everyone']);
  });

  // Fails if a refused reorder leaves the new order showing, or shows other words.
  it('a refused reorder puts the list back', async () => {
    await seed();
    await openList();
    core.failNext('reorderRoles', new MobileError.Server({ code: 'forbidden', message: 'You can only move roles below your own.', retryAfterMs: undefined }));
    await drag('2002', 1);
    expect(toasts()).toEqual(['You can only move roles below your own.']);
    expect(listed()).toEqual(['Owner', 'Moderators', '@everyone']);
  });

  // Fails if a role someone else adds, changes or deletes doesn't show while the list is open.
  it('follows changes made elsewhere', async () => {
    await seed();
    await openList();
    await remotely(() => core.createRole(NIGHT_OWLS, 'Artists', 0, set(), false, false, undefined));
    expect(listed()).toEqual(['Owner', 'Moderators', 'Artists', '@everyone']);
    await remotely(() => core.updateRole(NIGHT_OWLS, MODERATORS, { name: 'Mods' }));
    await remotely(() => core.deleteRole(NIGHT_OWLS, '2002'));
    expect(listed()).toEqual(['Mods', 'Artists', '@everyone']);
  });

  // Fails if Create role sends other than the desktop's new role, or doesn't open it.
  it('create role makes a New role and opens it', async () => {
    await seed();
    await openList();
    await fireEvent.press(screen.getByLabelText('Create role'));
    await flush();
    expect(callsOf('createRole')).toEqual([[NIGHT_OWLS, 'New role', 0, { bits: '0' }, false, false, undefined]]);
    const created = useAppStore.getState().servers[NIGHT_OWLS]?.snapshot?.roles.find((role) => role.name === 'New role');
    expect(created).toBeDefined();
    expect(router.push).toHaveBeenCalledWith(roleRoute(NIGHT_OWLS, created?.id ?? ''));
    expect(listed()).toContain('New role');

    // A refusal is the server's words.
    core.failNext('createRole', new MobileError.Server({ code: 'forbidden', message: 'You need Manage roles.', retryAfterMs: undefined }));
    await fireEvent.press(screen.getByLabelText('Create role'));
    await flush();
    expect(toasts()).toEqual(['You need Manage roles.']);
  });
});

describe('one role', () => {
  // Fails if a permission touch sends a set rebuilt from the names the page
  // shows (bit 40 has no name and is lost), or a JavaScript number.
  it("saving a role keeps bits the page doesn't show", async () => {
    await seed();
    // ADMINISTRATOR (63), an unnamed bit (40), START_ACTIVITIES (33) and SEND_MESSAGES (1).
    await remotely(() => core.updateRole(NIGHT_OWLS, MODERATORS, { permissions: setWithBits(63, 40, 33, 1) }));
    await openRole(MODERATORS);
    expect(switchState('Mention @everyone')).toBe(false);

    await press('Mention @everyone');
    expect(callsOf('updateRole')).toEqual([[NIGHT_OWLS, MODERATORS, { permissions: setWithBits(63, 40, 33, 1, 11) }]]);
    expect(typeof storeRole(MODERATORS)?.permissions.bits).toBe('string');
    expect(switchState('Mention @everyone')).toBe(true);

    await press('Send messages');
    expect(callsOf('updateRole')[1]).toEqual([NIGHT_OWLS, MODERATORS, { permissions: setWithBits(63, 40, 33, 11) }]);
    expect(storeRole(MODERATORS)?.permissions).toEqual(setWithBits(63, 40, 33, 11));

    // The same switch again: back off, every other bit kept.
    await press('Mention @everyone');
    expect(callsOf('updateRole')[2]).toEqual([NIGHT_OWLS, MODERATORS, { permissions: setWithBits(63, 40, 33) }]);
    expect(switchState('Mention @everyone')).toBe(false);
  });

  // Fails if someone else's change while the page is open drops the
  // user's unsaved name, doesn't show in the fields the user didn't touch,
  // or if Save sends more than the name.
  it('a remote change keeps the local edit', async () => {
    await seed();
    await openRole(MODERATORS);
    // Untouched, the name follows the server.
    await remotely(() => core.updateRole(NIGHT_OWLS, MODERATORS, { name: 'Mod squad' }));
    expect(screen.getByLabelText('Role name').props.value).toBe('Mod squad');
    expect(save().enabled).toBe(false);

    await fireEvent.changeText(screen.getByLabelText('Role name'), 'Night watch');
    expect(save().enabled).toBe(true);
    await remotely(() => core.updateRole(NIGHT_OWLS, MODERATORS, { name: 'Moderation', hoist: false, color: 0x2ecc71 }));
    expect(screen.getByLabelText('Role name').props.value).toBe('Night watch');
    expect(switchState('Display separately')).toBe(false);
    expect(screen.getByRole('radio', { name: 'Green' }).props.accessibilityState).toMatchObject({ selected: true });

    await pressSave();
    expect(callsOf('updateRole')).toEqual([[NIGHT_OWLS, MODERATORS, { name: 'Night watch' }]]);
    expect(storeRole(MODERATORS)).toMatchObject({ name: 'Night watch', hoist: false, color: 0x2ecc71 });
    expect(save().enabled).toBe(false);
    // Saved, it follows the server again.
    await remotely(() => core.updateRole(NIGHT_OWLS, MODERATORS, { name: 'Watch' }));
    expect(screen.getByLabelText('Role name').props.value).toBe('Watch');
  });

  // Fails if a switch sends anything but its own field, or a second touch doesn't send again.
  it('display separately and mention save on touch, alone', async () => {
    await seed();
    await openRole(MODERATORS);
    expect(switchState('Display separately')).toBe(true);
    await press('Display separately');
    await press('Display separately');
    await press('Allow anyone to @mention it');
    await press('Allow anyone to @mention it');
    expect(callsOf('updateRole')).toEqual([
      [NIGHT_OWLS, MODERATORS, { hoist: false }],
      [NIGHT_OWLS, MODERATORS, { hoist: true }],
      [NIGHT_OWLS, MODERATORS, { mentionable: false }],
      [NIGHT_OWLS, MODERATORS, { mentionable: true }],
    ]);
    expect(switchState('Display separately')).toBe(true);
  });

  // Fails if a swatch doesn't send its colour alone, or the chosen one isn't checked.
  it('a colour saves on touch', async () => {
    await seed();
    await openRole(MODERATORS);
    expect(screen.getByRole('radio', { name: 'Indigo' }).props.accessibilityState).toMatchObject({ selected: true });
    await fireEvent.press(screen.getByRole('radio', { name: 'Teal' }));
    await flush();
    await fireEvent.press(screen.getByRole('radio', { name: 'No colour' }));
    await flush();
    expect(callsOf('updateRole')).toEqual([
      [NIGHT_OWLS, MODERATORS, { color: 0x1abc9c }],
      [NIGHT_OWLS, MODERATORS, { color: 0 }],
    ]);
    expect(screen.getByRole('radio', { name: 'No colour' }).props.accessibilityState).toMatchObject({ selected: true });
  });

  // Fails if a refusal leaves the control on what was touched, writes the
  // store, shows other words than the server's, or keeps the control from working.
  it('a refusal puts the value back', async () => {
    await seed();
    await openRole(MODERATORS);
    core.failNext('updateRole', new MobileError.Server({ code: 'forbidden', message: 'You can only change roles below your own.', retryAfterMs: undefined }));
    await press('Display separately');
    expect(toasts()).toEqual(['You can only change roles below your own.']);
    expect(switchState('Display separately')).toBe(true);
    expect(storeRole(MODERATORS)?.hoist).toBe(true);

    await press('Display separately');
    expect(switchState('Display separately')).toBe(false);
    expect(storeRole(MODERATORS)?.hoist).toBe(false);
  });

  // Fails if the size or its unit isn't sent in bytes with Save, Not set
  // doesn't send 0, or anything else goes with it.
  it('the maximum file size saves with Save', async () => {
    await seed();
    await openRole(MODERATORS);
    expect(switchState('Not set')).toBe(true);
    expect(screen.getByLabelText('Maximum file size, No limit of its own')).toBeTruthy();

    await press('Not set');
    await fireEvent.changeText(screen.getByLabelText('Maximum file size'), '2a0');
    expect(screen.getByLabelText('Maximum file size').props.value).toBe('20');
    await pressSave();
    expect(callsOf('updateRole')).toEqual([[NIGHT_OWLS, MODERATORS, { maxUploadBytes: 20 * MB }]]);
    expect(storeRole(MODERATORS)?.maxUploadBytes).toBe(20 * MB);

    await press('Not set');
    await pressSave();
    expect(callsOf('updateRole')[1]).toEqual([NIGHT_OWLS, MODERATORS, { maxUploadBytes: 0 }]);
    expect(storeRole(MODERATORS)?.maxUploadBytes).toBeUndefined();
  });

  // Fails if a wrong size is sent, or its message isn't the desktop's.
  it('the maximum file size says what is wrong', async () => {
    await seed();
    await openRole(MODERATORS);
    await press('Not set');
    const field = () => screen.getByLabelText('Maximum file size');
    await fireEvent.changeText(field(), '');
    expect(screen.getByText('Enter a number')).toBeTruthy();
    await fireEvent.changeText(field(), '0');
    expect(screen.getByText('Enter a valid positive number')).toBeTruthy();
    // The fake's ceiling is 50,000,000 bytes.
    await fireEvent.changeText(field(), '60');
    expect(screen.getByText('Cannot exceed server maximum (47.7 MB)')).toBeTruthy();
    await pressSave();
    expect(callsOf('updateRole')).toEqual([]);
    expect(toasts()).toEqual(['Cannot exceed server maximum (47.7 MB)']);
  });

  // Fails if @everyone's limit can be left without one, or its size isn't checked.
  it('a limit is required for @everyone', async () => {
    await seed();
    await openRole(EVERYONE);
    expect(screen.queryByRole('switch', { name: 'Not set' })).toBeNull();
    expect(screen.queryByLabelText('Role name')).toBeNull();
    expect(screen.getByLabelText('Role name, @everyone')).toBeTruthy();
    await fireEvent.changeText(screen.getByLabelText('Maximum file size'), '10');
    await pressSave();
    expect(callsOf('updateRole')).toEqual([[NIGHT_OWLS, EVERYONE, { maxUploadBytes: 10 * MB }]]);
  });

  // Fails if an empty name is sent, or its message isn't the desktop's.
  it('the role needs a name', async () => {
    await seed();
    await openRole(MODERATORS);
    await fireEvent.changeText(screen.getByLabelText('Role name'), '   ');
    expect(screen.getByText('The role needs a name.')).toBeTruthy();
    await pressSave();
    expect(callsOf('updateRole')).toEqual([]);
    expect(toasts()).toEqual(['The role needs a name.']);
  });

  // Fails if Copy role ID copies anything but the id, or says other words.
  it('copy role ID', async () => {
    const Clipboard = jest.requireMock<{ getStringAsync: () => Promise<string> }>('expo-clipboard');
    await seed();
    await openRole(MODERATORS);
    await fireEvent.press(screen.getByLabelText('Copy role ID'));
    await flush();
    expect(await Clipboard.getStringAsync()).toBe(MODERATORS);
    await fireEvent.press(screen.getByLabelText('Copy role ID'));
    await flush();
    expect(toasts()).toEqual(['Role ID copied', 'Role ID copied']);
  });

  // Fails if Delete role doesn't ask first in the desktop's words, sends
  // without the answer, or closes the page with the not-found sentence.
  it('delete role asks first, then deletes', async () => {
    await seed();
    await openRole(MODERATORS);
    await fireEvent.press(screen.getByLabelText('Delete role'));
    expect(callsOf('deleteRole')).toEqual([]);
    const asked: ConfirmOptions | undefined = jest.mocked(confirm).mock.calls[0]?.[0];
    expect(asked).toMatchObject({ title: 'Delete Moderators?', message: 'Everyone who has this role loses it.', confirmTitle: 'Delete role', destructive: true });

    // Its own RoleDeleted may come before the reply, or after: here, never.
    loop.stop();
    await act(async () => asked?.onConfirm());
    await flush();
    expect(callsOf('deleteRole')).toEqual([[NIGHT_OWLS, MODERATORS]]);
    expect(storeRole(MODERATORS)).toBeUndefined();
    expect(useAppStore.getState().servers[NIGHT_OWLS]?.snapshot?.members.find((member) => member.user.id === '1001')?.roleIds).toEqual([]);
    expect(router.back).toHaveBeenCalledTimes(1);
    expect(toasts()).toEqual([]);
  });

  // Fails if the page stays open on a role someone else deleted, or closes twice.
  it('a role deleted elsewhere closes its page', async () => {
    await seed();
    await openRole(MODERATORS);
    await remotely(() => core.deleteRole(NIGHT_OWLS, MODERATORS));
    expect(toasts()).toEqual([GONE]);
    expect(router.back).toHaveBeenCalledTimes(1);
    await remotely(() => core.updateRole(NIGHT_OWLS, '2002', { name: 'Founders' }));
    expect(router.back).toHaveBeenCalledTimes(1);
  });

  // Fails if a plugin's role offers controls, or its sentence isn't the desktop's with the plugin's name.
  it("a plugin's role is read-only", async () => {
    const ids = await hierarchy();
    await openRole(ids.bots);
    expect(screen.getByText(pluginRoleSentence('Ticket Bot'))).toBeTruthy();
    expect(screen.queryAllByRole('switch')).toEqual([]);
    expect(screen.queryAllByRole('radio')).toEqual([]);
    expect(screen.queryByLabelText('Delete role')).toBeNull();
    // Its permissions follow the plugin's: none shown as its own.
    expect(screen.getByLabelText('Send messages, Off')).toBeTruthy();
  });

  // Fails if a role at or above the user's own offers controls, or the user's own role does.
  it('a role at or above yours is read-only', async () => {
    const ids = await hierarchy();
    await openRole(MODERATORS);
    expect(screen.getByText(HIGHER_ROLE_SENTENCE)).toBeTruthy();
    expect(screen.queryAllByRole('switch')).toEqual([]);
    expect(screen.getByLabelText('Display separately, On')).toBeTruthy();
    expect(screen.getByLabelText('Role name, Moderators')).toBeTruthy();
    expect(save().enabled).toBe(false);

    await cleanup();
    await openRole(ids.leads);
    expect(screen.getByText(HIGHER_ROLE_SENTENCE)).toBeTruthy();
    expect(screen.getByLabelText('Send messages, On')).toBeTruthy();
  });

  // Fails if a permission the user doesn't hold can be switched (the
  // server refuses every bit that changes), or their own limit isn't checked.
  it('below yours: only the permissions you hold, up to your own limit', async () => {
    const ids = await hierarchy();
    await openRole(ids.helpers);
    expect(screen.queryByText(HIGHER_ROLE_SENTENCE)).toBeNull();
    const sendMessages = screen.getByRole('switch', { name: 'Send messages' });
    expect(sendMessages.props.accessibilityState).toMatchObject({ checked: true, disabled: false });
    expect(screen.getByRole('switch', { name: 'Kick members' }).props.accessibilityState).toMatchObject({ disabled: true });
    expect(screen.getAllByText(new RegExp(NOT_HELD_SENTENCE)).length).toBeGreaterThan(0);

    await press('Send messages');
    expect(callsOf('updateRole')).toEqual([[NIGHT_OWLS, ids.helpers, { permissions: set() }]]);

    // Leads allows 20 MB, @everyone 10 MB: theirs is 20 MB, under the server's ceiling.
    await press('Not set');
    await fireEvent.changeText(screen.getByLabelText('Maximum file size'), '21');
    expect(screen.getByText("You can't set more than your own limit (20.0 MB)")).toBeTruthy();
  });

  // Fails if the Advanced group loses the desktop's sentence about Administrator.
  it('administrator comes with its sentence', async () => {
    await seed();
    await openRole(MODERATORS);
    expect(screen.getByText(ADMINISTRATOR_SENTENCE)).toBeTruthy();
    expect(screen.getByRole('switch', { name: 'Administrator' })).toBeTruthy();
  });
});
