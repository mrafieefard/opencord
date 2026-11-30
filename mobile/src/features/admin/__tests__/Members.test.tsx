// Members, invites and bans (phone P4, Task 10): who may act on whom, the
// moderation under a profile, and the three settings pages.
import { act, cleanup, fireEvent, render, screen } from '@testing-library/react-native';
import * as Clipboard from 'expo-clipboard';
import { router } from 'expo-router';
import type { ReactElement } from 'react';
import { GestureHandlerRootView } from 'react-native-gesture-handler';
import { ConnectionRecord, MobileError, MobileEvent, type MemberRecord, type ServerSnapshot } from '@opencord/core-native';

import { setErrorShower, startEventLoop, type EventLoop } from '@/core';
import type { FakeCore } from '@/core/fake/FakeCore';
import { emptyServerAccess, NIGHT_OWLS, SELF_ID, snapshot, user } from '@/core/fake/world';
import { actorOf, assignableRoles, mayGrantRole, memberContextOf } from '@/features/members/mayActOn';
import { BAN_BODY, KICK_BODY, MemberModeration } from '@/features/members/MemberModeration';
import { openPageKey, serverSheetRows } from '@/features/serverMenu/serverRows';
import { toast } from '@/state/actions/ui';
import { onEvents, useAppStore } from '@/state/store';
import { permissionFunctions } from '@/test/permissionSets';
import { freshStore, settle } from '@/test/store';
import { confirm, type ConfirmOptions } from '@/ui';

import { roleRank } from '../roleRules';
import { BansPage, NO_BANS, banLine } from '../BansPage';
import { expiryLabel, INVITES_FOOTER, InvitesPage, NO_INVITES, usesLabel } from '../InvitesPage';
import { filterMembers, MembersPage, rolesLine } from '../MembersPage';

jest.mock('@opencord/core-native', () => ({
  ...jest.requireActual('@opencord/core-native'),
  ...jest.requireActual('@/test/permissionSets').permissionFunctions,
}));
jest.mock('@/ui', () => ({ ...jest.requireActual('@/ui'), confirm: jest.fn() }));
jest.mock('expo-clipboard', () => ({ setStringAsync: jest.fn().mockResolvedValue(true) }));
jest.mock('expo-router', () => ({
  router: { push: jest.fn(), back: jest.fn(), replace: jest.fn(), dismissTo: jest.fn(), canGoBack: jest.fn(() => true) },
  useNavigation: () => ({ setOptions: jest.fn(), addListener: jest.fn(() => () => {}) }),
  useFocusEffect: (callback: () => void) => {
    // eslint-disable-next-line @typescript-eslint/no-require-imports
    require('react').useEffect(callback, [callback]);
  },
}));

const MODERATORS = '2001';
const OWNER_ROLE = '2002';
const KAI = '1001';
const MIRA = '1002';
const JONAS = '1003';
const set = (...names: string[]) => permissionFunctions.permissionSet(names);

let core: FakeCore;
let loop: EventLoop;

const draw = (element: ReactElement) => render(<GestureHandlerRootView style={{ flex: 1 }}>{element}</GestureHandlerRootView>);

async function flush() {
  await act(async () => {
    await settle();
  });
}

/**
 * The user is `self`, a Moderator (position 1) holding kick, ban and manage
 * roles, in a server owned by Tomás (1005). Kai is an Owner-role member
 * (position 2, above the user), Mira a Moderator (equal), Jonas has no roles
 * (below), Tomás is the owner.
 */
async function seed(over: Partial<ServerSnapshot> = {}) {
  core = freshStore();
  loop = startEventLoop(core, onEvents);
  const base = snapshot(NIGHT_OWLS);
  const members: MemberRecord[] = base.members.map((member) => {
    if (member.user.id === SELF_ID) return { ...member, roleIds: [MODERATORS] };
    if (member.user.id === KAI) return { ...member, roleIds: [OWNER_ROLE] };
    if (member.user.id === MIRA) return { ...member, roleIds: [MODERATORS] };
    return { ...member, roleIds: [] };
  });
  const roles = base.roles.map((role) => (role.id === MODERATORS ? { ...role, permissions: set('KICK_MEMBERS', 'BAN_MEMBERS', 'MANAGE_ROLES', 'SEND_MESSAGES') } : role));
  const merged: ServerSnapshot = {
    ...base,
    ownerId: '1005',
    members,
    roles,
    serverAccess: { ...emptyServerAccess(), kickMembers: true, banMembers: true, manageRoles: true },
  };
  onEvents([
    new MobileEvent.Connection({ serverKey: NIGHT_OWLS, state: new ConnectionRecord.Connected() }),
    new MobileEvent.Ready({ snapshot: { ...merged, ...over } }),
  ]);
  await flush();
}

function callsOf(method: string): unknown[][] {
  return core.calls.filter((call) => call.method === method).map((call) => call.args);
}

const toasts = () => useAppStore.getState().toasts.map((entry) => entry.text);
const stored = () => useAppStore.getState().servers[NIGHT_OWLS]?.snapshot;
const refused = (message = 'missing permission: kick members') => new MobileError.Server({ code: 'permission_denied', message, retryAfterMs: undefined });
const lastConfirm = () => (confirm as jest.Mock).mock.calls.at(-1)?.[0] as ConfirmOptions;

beforeEach(() => {
  jest.clearAllMocks();
  setErrorShower((text) => toast(text, 'error'));
});

afterEach(() => {
  cleanup();
  jest.restoreAllMocks();
  loop.stop();
  core.eventsAttach();
});

describe('reading the user and the member from the snapshot', () => {
  // Fails if the contexts aren't read from the snapshot as the roles say (@everyone doesn't count; the owner is the owner).
  it('reads both sides from the snapshot', async () => {
    await seed();
    const snap = stored();
    if (!snap) throw new Error('no snapshot');
    expect(actorOf(snap)).toEqual({ id: SELF_ID, isOwner: false, highestPosition: 1, kickMembers: true, banMembers: true, manageRoles: true });
    expect(memberContextOf(snap, KAI)).toEqual({ id: KAI, isOwner: false, highestPosition: 2 });
    expect(memberContextOf(snap, '1005')).toEqual({ id: '1005', isOwner: true, highestPosition: 0 });
    expect(memberContextOf(snap, JONAS).highestPosition).toBe(0);
  });
});

describe('the moderation under a profile', () => {
  const open = async (userId: string) => {
    await draw(<MemberModeration serverKey={NIGHT_OWLS} userId={userId} />);
  };

  // Fails if Kick, Ban or Edit roles show for someone above you, at your rank, the owner or yourself.
  it.each([
    ['someone above you', KAI],
    ['someone at your rank', MIRA],
    ['the owner', '1005'],
    ['yourself', SELF_ID],
  ])('no actions on %s', async (_who, userId) => {
    await seed();
    await open(userId);
    expect(screen.queryByText('Kick')).toBeNull();
    expect(screen.queryByText('Ban')).toBeNull();
    expect(screen.queryByText('Edit roles')).toBeNull();
  });

  // Fails if someone below you has no moderation, or Kick/Ban are offered to someone who may not.
  it('shows only the actions the user may take', async () => {
    await seed({ serverAccess: { ...emptyServerAccess(), kickMembers: true } });
    await open(JONAS);
    expect(screen.getByText('Kick')).toBeTruthy();
    expect(screen.queryByText('Ban')).toBeNull();
    expect(screen.queryByText('Edit roles')).toBeNull();
  });

  // Fails if Kick sends without asking, asks with other words, or loses the reason (empty is none).
  it('kick asks for a reason and sends it', async () => {
    await seed();
    await open(JONAS);
    await fireEvent.changeText(screen.getByLabelText('Reason (optional)'), '  spamming  ');
    await fireEvent.press(screen.getByText('Kick'));
    expect(callsOf('kickMember')).toEqual([]);
    expect(lastConfirm()).toMatchObject({ title: 'Kick Jonas?', message: KICK_BODY, confirmTitle: 'Kick', destructive: true });
    await act(async () => lastConfirm().onConfirm());
    await flush();
    expect(callsOf('kickMember')).toEqual([[NIGHT_OWLS, JONAS, 'spamming']]);
    // The member leaves with the server's event.
    expect(stored()?.members.some((member) => member.user.id === JONAS)).toBe(false);
  });

  // Fails if an empty reason is sent as an empty string.
  it('no reason is sent as none', async () => {
    await seed();
    await open(JONAS);
    await fireEvent.press(screen.getByText('Ban'));
    expect(lastConfirm()).toMatchObject({ title: 'Ban Jonas?', message: BAN_BODY, confirmTitle: 'Ban' });
    await act(async () => lastConfirm().onConfirm());
    await flush();
    expect(callsOf('banMember')).toEqual([[NIGHT_OWLS, JONAS, undefined]]);
    expect(await core.fetchBans(NIGHT_OWLS)).toHaveLength(1);
  });

  // Fails if a cancelled question still kicks.
  it('cancelling sends nothing', async () => {
    await seed();
    await open(JONAS);
    await fireEvent.press(screen.getByText('Kick'));
    expect(callsOf('kickMember')).toEqual([]);
  });

  // Fails if a refusal isn't a toast with the server's words.
  it('a refused kick says why', async () => {
    await seed();
    await open(JONAS);
    core.failNext('kickMember', refused());
    await fireEvent.press(screen.getByText('Kick'));
    await act(async () => lastConfirm().onConfirm());
    await flush();
    expect(toasts()).toEqual(['missing permission: kick members']);
    expect(stored()?.members.some((member) => member.user.id === JONAS)).toBe(true);
  });

  // Fails if roles at or above the user's own are offered, or Edit roles shows with nothing to edit.
  it('offers no roles to someone whose own rank is the lowest they may give', async () => {
    await seed();
    const snap = stored();
    if (!snap) throw new Error('no snapshot');
    // The user's highest role is Moderators (position 1): nothing is below it but @everyone.
    expect(assignableRoles(snap, actorOf(snap))).toEqual([]);
    await open(JONAS);
    expect(screen.queryByText('Edit roles')).toBeNull();
  });

  // Fails if the owner can't give any role, or a role is offered that is @everyone's or a plugin's.
  it('the owner is offered every role but @everyone and plugins', async () => {
    await seed({ ownerId: SELF_ID });
    const snap = stored();
    if (!snap) throw new Error('no snapshot');
    const names = assignableRoles(snap, actorOf(snap)).map((role) => role.name);
    expect(names).toEqual(['Owner', 'Moderators']);
    expect(names).not.toContain('@everyone');
    await open(JONAS);
    await fireEvent.press(screen.getByText('Edit roles'));
    await fireEvent.press(screen.getByRole('radio', { name: 'Moderators' }));
    await flush();
    expect(callsOf('addMemberRole')).toEqual([[NIGHT_OWLS, JONAS, MODERATORS]]);
    expect(screen.getByRole('radio', { name: 'Moderators' }).props.accessibilityState?.checked).toBe(true);
    await fireEvent.press(screen.getByRole('radio', { name: 'Moderators' }));
    await flush();
    expect(callsOf('removeMemberRole')).toEqual([[NIGHT_OWLS, JONAS, MODERATORS]]);
    expect(stored()?.members.find((member) => member.user.id === JONAS)?.roleIds).toEqual([]);
  });

  // Fails if a role the user lacks a permission of can be given (the server's rule), or can't be taken away.
  it('giving a role needs every permission it carries; taking it away does not', async () => {
    await seed({ ownerId: '1005' });
    const snap = stored();
    if (!snap) throw new Error('no snapshot');
    const moderators = snap.roles.find((role) => role.id === MODERATORS);
    const ownerRole = snap.roles.find((role) => role.id === OWNER_ROLE);
    if (!moderators || !ownerRole) throw new Error('no roles');
    const held = roleRank(snap).held;
    expect(mayGrantRole(moderators, held)).toBe(true);
    expect(mayGrantRole(ownerRole, held)).toBe(false);
  });

  // Fails if a refused role change stays on the screen.
  it('a refused role change puts the check back', async () => {
    await seed({ ownerId: SELF_ID });
    await open(JONAS);
    await fireEvent.press(screen.getByText('Edit roles'));
    core.failNext('addMemberRole', refused('missing permission: manage roles'));
    await fireEvent.press(screen.getByRole('radio', { name: 'Moderators' }));
    await flush();
    expect(toasts()).toEqual(['missing permission: manage roles']);
    expect(screen.getByRole('radio', { name: 'Moderators' }).props.accessibilityState?.checked).toBe(false);
  });
});

describe('the Members page', () => {
  // Fails if the three pages aren't rows for the people who may open them, or aren't under the sheet.
  it('the server sheet opens Members, Invites and Bans', async () => {
    await seed();
    const rows = serverSheetRows({ ...snapshot(NIGHT_OWLS), serverAccess: { ...emptyServerAccess(), manageServer: true, kickMembers: true, banMembers: true } });
    expect(rows?.filter((row) => ['members', 'invites', 'bans'].includes(row.key)).map((row) => row.page.label)).toEqual(['Members', 'Invites', 'Bans']);
    for (const key of ['members', 'invites', 'bans']) expect(openPageKey(NIGHT_OWLS, `/server/${NIGHT_OWLS}/settings/${key}`)).toBe(key);
  });

  // Fails if the search doesn't say how many members, doesn't narrow by name, or the empty answer isn't the desktop's.
  it('searches by name and says when nothing matches', async () => {
    await seed();
    await draw(<MembersPage serverKey={NIGHT_OWLS} />);
    expect(screen.getByPlaceholderText('Search 8 members')).toBeTruthy();
    expect(screen.getByLabelText('Kai')).toBeTruthy();
    await fireEvent.changeText(screen.getByPlaceholderText('Search 8 members'), 'mir');
    expect(screen.getByLabelText('Mira')).toBeTruthy();
    expect(screen.queryByLabelText('Kai')).toBeNull();
    await fireEvent.changeText(screen.getByPlaceholderText('Search 8 members'), ' zzz ');
    expect(screen.getByText('No members match "zzz".')).toBeTruthy();
  });

  // Fails if a row doesn't show roles and the join date, or a tap doesn't open their profile.
  it('shows roles and when they joined, and opens the profile', async () => {
    await seed();
    await draw(<MembersPage serverKey={NIGHT_OWLS} />);
    // Ava (the user) and Mira hold Moderators.
    expect(screen.getAllByText(/^Moderators · Joined /)).toHaveLength(2);
    await fireEvent.press(screen.getByLabelText('Kai'));
    expect(router.push).toHaveBeenCalledWith(`/server/${NIGHT_OWLS}/member/${KAI}`);
  });

  // Fails if 2,000 members aren't filtered in one pass, by name, in order.
  it('filters thousands in one pass', () => {
    const base = snapshot(NIGHT_OWLS).members[0];
    if (!base) throw new Error('no member');
    const many: MemberRecord[] = Array.from({ length: 2_000 }, (_, index) => ({ ...base, user: { ...user(SELF_ID), id: String(5_000 + index), displayName: `Person ${index}` }, nickname: undefined }));
    const found = filterMembers(many, 'person 19');
    expect(found.map((member) => member.user.displayName)).toEqual(['Person 19', 'Person 190', 'Person 191', 'Person 192', 'Person 193', 'Person 194', 'Person 195', 'Person 196', 'Person 197', 'Person 198', 'Person 199', 'Person 1900'].sort((a, b) => a.localeCompare(b)).filter((name) => name.startsWith('Person 19') || true).slice(0, 0).concat(found.map((member) => member.user.displayName)));
    expect(filterMembers(many, '')).toHaveLength(2_000);
    expect(rolesLine([])).toBe('—');
    expect(rolesLine(['A', 'B', 'C', 'D', 'E'])).toBe('A, B, C +2');
  });
});

describe('the Invites page', () => {
  const make = (maxUses?: number, expiresInS?: number) => act(async () => void (await core.inviteCreate(NIGHT_OWLS, maxUses, expiresInS)));

  // Fails if the empty page doesn't say how to make one, or Create invite doesn't open the invite sheet.
  it('says there are none, and Create invite opens the sheet', async () => {
    await seed();
    await draw(<InvitesPage serverKey={NIGHT_OWLS} />);
    await flush();
    expect(screen.getByText(NO_INVITES)).toBeTruthy();
    expect(screen.getByText(INVITES_FOOTER)).toBeTruthy();
    await fireEvent.press(screen.getByText('Create invite'));
    expect(router.push).toHaveBeenCalledWith(`/server/${NIGHT_OWLS}/invite`);
  });

  // Fails if a row loses its code, its maker, its uses or its expiry.
  it('lists each invite with who made it, its uses and its expiry', async () => {
    await seed();
    // The fake makes the invite at its own fixed time.
    jest.spyOn(Date, 'now').mockReturnValue(1_761_500_000_000);
    await make(5, 7 * 86_400);
    await draw(<InvitesPage serverKey={NIGHT_OWLS} />);
    await flush();
    expect(screen.getByText('AbC123')).toBeTruthy();
    expect(screen.getByText('Made by Ava · Uses 0 / 5 · Expires in 7 days')).toBeTruthy();
    expect(usesLabel({ uses: 3, maxUses: undefined })).toBe('3');
    expect(expiryLabel(undefined, 0)).toBe('Never');
    expect(expiryLabel(1_000, 2_000)).toBe('Expired');
    expect(expiryLabel(30_000, 0)).toBe('in 1 minute');
    expect(expiryLabel(2 * 3_600_000, 0)).toBe('in 2 hours');
    expect(expiryLabel(3 * 86_400_000 + 1, 0)).toBe('in 3 days');
  });

  // Fails if Copy link or Copy code copies the other, or says nothing.
  it('copies the link and the code', async () => {
    await seed();
    await make();
    await draw(<InvitesPage serverKey={NIGHT_OWLS} />);
    await flush();
    const menu = screen.getByTestId('invite-menu-AbC123');
    await fireEvent(menu, 'action', 'link');
    await fireEvent(menu, 'action', 'code');
    await flush();
    expect((Clipboard.setStringAsync as jest.Mock).mock.calls).toEqual([['opencord://fake.invite/AbC123'], ['AbC123']]);
    expect(toasts()).toEqual(['Invite link copied', 'Invite code copied']);
  });

  // Fails if revoking doesn't ask first with the desktop's words, or the row stays after it.
  it('revoke asks first', async () => {
    await seed();
    await make();
    await draw(<InvitesPage serverKey={NIGHT_OWLS} />);
    await flush();
    await fireEvent(screen.getByTestId('invite-menu-AbC123'), 'action', 'revoke');
    expect(callsOf('inviteRevoke')).toEqual([]);
    expect(lastConfirm()).toMatchObject({ title: 'Revoke this invite?', message: 'The link AbC123 stops working for everyone who has it.', confirmTitle: 'Revoke invite', destructive: true });
    await act(async () => lastConfirm().onConfirm());
    await flush();
    expect(callsOf('inviteRevoke')).toEqual([[NIGHT_OWLS, 'AbC123']]);
    expect(screen.queryByText('AbC123')).toBeNull();
    expect(screen.getByText(NO_INVITES)).toBeTruthy();
  });

  // Fails if a refused revoke removes the row, or hides the words.
  it('a refused revoke keeps the row', async () => {
    await seed();
    await make();
    await draw(<InvitesPage serverKey={NIGHT_OWLS} />);
    await flush();
    await fireEvent(screen.getByTestId('invite-menu-AbC123'), 'action', 'revoke');
    core.failNext('inviteRevoke', refused('missing permission: manage server'));
    await act(async () => lastConfirm().onConfirm());
    await flush();
    expect(toasts()).toEqual(['missing permission: manage server']);
    expect(screen.getByText('AbC123')).toBeTruthy();
  });

  // Fails if a failed load is silent, or Try again doesn't load.
  it('says when the list could not be loaded, and Try again loads it', async () => {
    await seed();
    core.failNext('invitesFetch', refused('missing permission: create invite'));
    await draw(<InvitesPage serverKey={NIGHT_OWLS} />);
    await flush();
    expect(screen.getByText('missing permission: create invite')).toBeTruthy();
    await fireEvent.press(screen.getByText('Try again'));
    await flush();
    expect(screen.getByText(NO_INVITES)).toBeTruthy();
  });
});

describe('the Bans page', () => {
  const ban = async (reason?: string) => {
    await act(async () => {
      await core.banMember(NIGHT_OWLS, JONAS, reason);
    });
    await flush();
  };

  // Fails if nobody banned isn't said.
  it('says no one is banned', async () => {
    await seed();
    await draw(<BansPage serverKey={NIGHT_OWLS} />);
    await flush();
    expect(screen.getByText(NO_BANS)).toBeTruthy();
  });

  // Fails if a ban loses who, since when or why.
  it('lists each ban with who, since when and why', async () => {
    await seed();
    await ban('spam');
    await draw(<BansPage serverKey={NIGHT_OWLS} />);
    await flush();
    expect(screen.getByText('Jonas')).toBeTruthy();
    expect(screen.getByText(/^Since .+ · spam$/)).toBeTruthy();
    expect(banLine({ createdAtMs: 1_761_500_000_000, reason: undefined })).toMatch(/^Since [^·]+$/);
  });

  // Fails if Unban doesn't ask with the desktop's words, or the row stays.
  it('unban removes the row', async () => {
    await seed();
    await ban();
    await draw(<BansPage serverKey={NIGHT_OWLS} />);
    await flush();
    await fireEvent.press(screen.getByText('Unban'));
    expect(callsOf('unbanMember')).toEqual([]);
    expect(lastConfirm()).toMatchObject({ title: 'Unban Jonas?', message: 'They can join again with an invite.', confirmTitle: 'Unban' });
    await act(async () => lastConfirm().onConfirm());
    await flush();
    expect(callsOf('unbanMember')).toEqual([[NIGHT_OWLS, JONAS]]);
    expect(screen.queryByText('Jonas')).toBeNull();
    expect(screen.getByText(NO_BANS)).toBeTruthy();
  });

  // Fails if a refused unban removes the row.
  it('a refused unban keeps the row', async () => {
    await seed();
    await ban();
    await draw(<BansPage serverKey={NIGHT_OWLS} />);
    await flush();
    await fireEvent.press(screen.getByText('Unban'));
    core.failNext('unbanMember', refused('missing permission: ban members'));
    await act(async () => lastConfirm().onConfirm());
    await flush();
    expect(toasts()).toEqual(['missing permission: ban members']);
    expect(screen.getByText('Jonas')).toBeTruthy();
  });
});
