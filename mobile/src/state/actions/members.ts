// Moderating a member and the server's bans (phone P4, Task 10).
//
// - A member's roles change one touch after another (inTurn), each worked out
//   when it is sent from the member as the store has it then; a role already
//   so isn't sent. A saved change is written into the store at once, as the
//   MemberUpserted after it will say.
// - Kick and ban send the reason typed, or none when it is empty. The member
//   leaves with the MemberLeft the server sends; nothing is written here.
// - The server decides: its refusal is the returned promise's error.
import { getCore } from '@/core';
import { useAppStore } from '@/state/store';

import { inTurn } from './inTurn';

/** Gives or takes a role from a member. */
export function setMemberRole(serverKey: string, userId: string, roleId: string, on: boolean): Promise<void> {
  return inTurn(`member\n${serverKey}\n${userId}`, async () => {
    const member = useAppStore.getState().servers[serverKey]?.snapshot?.members.find((entry) => entry.user.id === userId);
    // Gone meanwhile, or already so: nothing to send.
    if (!member || member.roleIds.includes(roleId) === on) return;
    const core = getCore();
    if (on) await core.addMemberRole(serverKey, userId, roleId);
    else await core.removeMemberRole(serverKey, userId, roleId);
    useAppStore.setState((state) => {
      const server = state.servers[serverKey];
      const snapshot = server?.snapshot;
      if (!server || !snapshot) return state;
      const members = snapshot.members.map((entry) =>
        entry.user.id === userId ? { ...entry, roleIds: on ? (entry.roleIds.includes(roleId) ? entry.roleIds : [...entry.roleIds, roleId]) : entry.roleIds.filter((id) => id !== roleId) } : entry,
      );
      return { servers: { ...state.servers, [serverKey]: { ...server, snapshot: { ...snapshot, members } } } };
    });
  });
}

const reasonOf = (reason: string): string | undefined => (reason.trim() === '' ? undefined : reason.trim());

export function kickMember(serverKey: string, userId: string, reason: string): Promise<void> {
  return getCore().kickMember(serverKey, userId, reasonOf(reason));
}

export function banMember(serverKey: string, userId: string, reason: string): Promise<void> {
  return getCore().banMember(serverKey, userId, reasonOf(reason));
}
