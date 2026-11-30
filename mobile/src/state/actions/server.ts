// The server's own settings, changed from the Overview page (phone P4,
// Task 4).
//
// - Everything on one server goes to it one after another (inTurn), each
//   worked out when it is sent from the server as the store has it then;
//   only the fields that differ are sent (`ServerChangesRecord`), so
//   someone else's change to another field isn't undone.
// - A saved name, description or open-join is written into the store at
//   once, as the ServerInfoChanged after it will say, so the next touch
//   starts from it. The icon's new hash only comes with that event.
// - The server decides: its refusal is the returned promise's error and
//   nothing is written.
import type { ServerChangesRecord } from '@opencord/core-native';

import { getCore } from '@/core';
import { useAppStore } from '@/state/store';

import { inTurn } from './inTurn';

function inServerTurn(serverKey: string, work: () => Promise<void>): Promise<void> {
  return inTurn(`server\n${serverKey}`, work);
}

/** Saves the fields given (name, description, open to anyone); a field already so isn't sent. */
export function updateServerFields(serverKey: string, changes: ServerChangesRecord): Promise<void> {
  return inServerTurn(serverKey, async () => {
    const server = useAppStore.getState().servers[serverKey];
    const snapshot = server?.snapshot;
    if (!server || !snapshot) return;
    const send: ServerChangesRecord = {};
    if (changes.name !== undefined && changes.name !== snapshot.name) send.name = changes.name;
    if (changes.description !== undefined && changes.description !== snapshot.description) send.description = changes.description;
    if (changes.openJoin !== undefined && changes.openJoin !== snapshot.openJoin) send.openJoin = changes.openJoin;
    if (Object.keys(send).length === 0) return;
    await getCore().updateServer(serverKey, send);
    useAppStore.setState((state) => {
      const current = state.servers[serverKey];
      const now = current?.snapshot;
      if (!current || !now) return state;
      const entry = send.name === undefined ? current.entry : { ...current.entry, name: send.name };
      const next = { ...now, name: send.name ?? now.name, description: send.description ?? now.description, openJoin: send.openJoin ?? now.openJoin };
      return { servers: { ...state.servers, [serverKey]: { ...current, entry, snapshot: next } } };
    });
  });
}

/** The server's icon, made from the picture at `source`; undefined takes it away. */
export function setServerIcon(serverKey: string, source: string | undefined): Promise<void> {
  return inServerTurn(serverKey, () => getCore().setServerIcon(serverKey, source));
}
