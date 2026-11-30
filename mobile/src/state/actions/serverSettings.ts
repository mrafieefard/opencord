// The server's voice, upload and private-message settings, changed from
// their pages (phone P4, Task 5).
//
// - A setting goes to the server when it is touched; touches on one
//   server's settings go one after another (inTurn), each worked out when
//   it is sent from the settings as the store has them then, and only the
//   fields that differ are sent, so someone else's change to another field
//   isn't undone.
// - A saved change is written into the store at once, as the event the
//   server sends after it will say, so the next touch starts from it.
// - The server decides: its refusal is the returned promise's error and
//   nothing is written.
import type { PrivateSettingsRecord, ServerSnapshot, UploadSettingsRecord, VoiceSettingsChangesRecord, VoiceSettingsRecord } from '@opencord/core-native';

import { getCore } from '@/core';
import { useAppStore } from '@/state/store';

import { inTurn } from './inTurn';

function snapshotOf(serverKey: string): ServerSnapshot | null | undefined {
  return useAppStore.getState().servers[serverKey]?.snapshot;
}

function writeSnapshot(serverKey: string, change: (snapshot: ServerSnapshot) => Partial<ServerSnapshot>): void {
  useAppStore.setState((state) => {
    const server = state.servers[serverKey];
    const snapshot = server?.snapshot;
    if (!server || !snapshot) return state;
    return { servers: { ...state.servers, [serverKey]: { ...server, snapshot: { ...snapshot, ...change(snapshot) } } } };
  });
}

function inSettingsTurn(serverKey: string, work: () => Promise<void>): Promise<void> {
  return inTurn(`settings\n${serverKey}`, work);
}

/** `changes` without the fields that already hold in `current` ("0" is no AFK channel). */
export function voiceChangesToSend(current: VoiceSettingsRecord, changes: VoiceSettingsChangesRecord): VoiceSettingsChangesRecord {
  const out: VoiceSettingsChangesRecord = {};
  for (const [key, value] of Object.entries(changes)) {
    if (value === undefined) continue;
    const held = key === 'afkChannelId' ? (current.afkChannelId ?? '0') : current[key as keyof VoiceSettingsRecord];
    if (held !== value) Object.assign(out, { [key]: value });
  }
  return out;
}

/** `current` with `sent` applied as the server applies it. */
function voiceApplied(current: VoiceSettingsRecord, sent: VoiceSettingsChangesRecord): VoiceSettingsRecord {
  const { afkChannelId, ...rest } = sent;
  return {
    ...current,
    ...Object.fromEntries(Object.entries(rest).filter(([, value]) => value !== undefined)),
    afkChannelId: afkChannelId === undefined ? current.afkChannelId : afkChannelId === '0' ? undefined : afkChannelId,
  };
}

/** Saves the voice settings given; one already so isn't sent. */
export function updateVoiceFields(serverKey: string, changes: VoiceSettingsChangesRecord): Promise<void> {
  return inSettingsTurn(serverKey, async () => {
    const snapshot = snapshotOf(serverKey);
    if (!snapshot) return;
    const send = voiceChangesToSend(snapshot.voiceSettings, changes);
    if (Object.keys(send).length === 0) return;
    await getCore().updateVoiceSettings(serverKey, send);
    writeSnapshot(serverKey, (now) => {
      const voiceSettings = voiceApplied(now.voiceSettings, send);
      return {
        voiceSettings,
        soundboard: {
          enabled: voiceSettings.soundboardEnabled,
          allowDefaultSounds: voiceSettings.allowDefaultSounds,
          allowExternalSounds: voiceSettings.allowExternalSounds,
          cooldownMs: voiceSettings.soundCooldownS * 1000,
        },
      };
    });
  });
}

/** Makes the blocked extensions `next(current list)`; a list that comes out the same isn't sent. */
export function changeBlockedExtensions(serverKey: string, next: (current: readonly string[]) => string[]): Promise<void> {
  return inSettingsTurn(serverKey, async () => {
    const snapshot = snapshotOf(serverKey);
    if (!snapshot) return;
    const current = snapshot.uploadSettings.blockedExtensions;
    const list = next(current);
    if (list.length === current.length && list.every((extension, index) => extension === current[index])) return;
    await getCore().updateUploadSettings(serverKey, list);
    writeSnapshot(serverKey, (now): { uploadSettings: UploadSettingsRecord } => ({ uploadSettings: { ...now.uploadSettings, blockedExtensions: list } }));
  });
}

/** Saves the private message settings given; one already so isn't sent. */
export function updatePrivateFields(serverKey: string, changes: { enabled?: boolean; friendsOnly?: boolean }): Promise<void> {
  return inSettingsTurn(serverKey, async () => {
    const snapshot = snapshotOf(serverKey);
    if (!snapshot) return;
    const current = snapshot.privateSettings;
    const enabled = changes.enabled !== undefined && changes.enabled !== current.enabled ? changes.enabled : undefined;
    const friendsOnly = changes.friendsOnly !== undefined && changes.friendsOnly !== current.friendsOnly ? changes.friendsOnly : undefined;
    if (enabled === undefined && friendsOnly === undefined) return;
    await getCore().updatePrivateSettings(serverKey, enabled, friendsOnly);
    writeSnapshot(serverKey, (now): { privateSettings: PrivateSettingsRecord } => ({
      privateSettings: { ...now.privateSettings, enabled: enabled ?? now.privateSettings.enabled, friendsOnly: friendsOnly ?? now.privateSettings.friendsOnly },
    }));
  });
}
