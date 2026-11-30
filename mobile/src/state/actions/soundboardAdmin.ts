// The server's sounds, changed from the Soundboard pages (phone P4, Task 11).
//
// - A file for a new sound is opened as a draft held by the core; the trim
//   screen closes it on every way out (upload, cancel, back, the app away
//   for long), so a draft never outlives the screen that holds it.
// - Changes to one sound go one after another (inTurn) and each sends only
//   what differs from the sound as the store has it then.
// - The server decides: its refusal is the returned promise's error.
import type { SoundDraftRecord, SoundSelectionRecord, SoundboardSoundChangesRecord, SoundboardSoundRecord } from '@opencord/core-native';

import { getCore, refusalSentence, report } from '@/core';
import { useAppStore } from '@/state/store';
import type { PickedFile } from '@/state/types';

import { inTurn } from './inTurn';

export interface OpenSoundDraft {
  draft: SoundDraftRecord;
  /** The file's name without its extension, cut to a sound name's length. */
  suggestedName: string;
}

const open = new Map<number, OpenSoundDraft>();

/** A sound's name from a file's: no extension, at most 32 characters. */
export function suggestedName(filename: string): string {
  const dot = filename.lastIndexOf('.');
  const base = dot > 0 ? filename.slice(0, dot) : filename;
  return [...base.trim()].slice(0, 32).join('');
}

/** Opens `file` for the trim screen; the draft stays open until `closeSoundDraft`. */
export async function openSoundDraft(file: PickedFile): Promise<number> {
  const draft = await getCore().soundboardOpenDraft(file.path);
  open.set(draft.draftId, { draft, suggestedName: suggestedName(file.filename) });
  return draft.draftId;
}

export function soundDraft(draftId: number): OpenSoundDraft | undefined {
  return open.get(draftId);
}

/** Closes the draft; one already closed is no error. */
export function closeSoundDraft(draftId: number): void {
  if (!open.delete(draftId)) return;
  try {
    getCore().soundboardCloseDraft(draftId);
  } catch (failure) {
    // Called from a screen's unmount, where a throw would take the app down: the failure is shown instead.
    report(Promise.reject(failure), 'close sound draft', refusalSentence);
  }
}

/** How many drafts are open: a test checks it is 0 after every way out. */
export function openSoundDraftCount(): number {
  return open.size;
}

export function previewSoundDraft(selection: SoundSelectionRecord): Promise<void> {
  return getCore().soundboardPreviewDraft(selection);
}

export async function uploadSoundDraft(serverKey: string, selection: SoundSelectionRecord, name: string, emoji: string | undefined): Promise<SoundboardSoundRecord> {
  return getCore().soundboardUpload(serverKey, selection, name.trim(), emoji);
}

function soundOf(serverKey: string, soundId: string): SoundboardSoundRecord | undefined {
  return useAppStore.getState().servers[serverKey]?.snapshot?.soundboardSounds.find((sound) => sound.id === soundId);
}

function writeSound(serverKey: string, sound: SoundboardSoundRecord): void {
  useAppStore.setState((state) => {
    const server = state.servers[serverKey];
    const snapshot = server?.snapshot;
    if (!server || !snapshot) return state;
    const sounds = snapshot.soundboardSounds.some((entry) => entry.id === sound.id) ? snapshot.soundboardSounds.map((entry) => (entry.id === sound.id ? sound : entry)) : [...snapshot.soundboardSounds, sound];
    return { servers: { ...state.servers, [serverKey]: { ...server, snapshot: { ...snapshot, soundboardSounds: sounds } } } };
  });
}

/** Saves the fields given (name, emoji, volume); one already so isn't sent. An empty emoji takes it away. */
export function updateSoundFields(serverKey: string, soundId: string, changes: SoundboardSoundChangesRecord): Promise<void> {
  return inTurn(`sound\n${serverKey}\n${soundId}`, async () => {
    const sound = soundOf(serverKey, soundId);
    if (!sound) return;
    const send: SoundboardSoundChangesRecord = {};
    if (changes.name !== undefined && changes.name !== sound.name) send.name = changes.name;
    if (changes.emoji !== undefined && changes.emoji !== (sound.emoji ?? '')) send.emoji = changes.emoji;
    if (changes.volume !== undefined && changes.volume !== sound.volume) send.volume = changes.volume;
    if (Object.keys(send).length === 0) return;
    writeSound(serverKey, await getCore().updateSoundboardSound(serverKey, soundId, send));
  });
}

export function deleteSound(serverKey: string, soundId: string): Promise<void> {
  return inTurn(`sound\n${serverKey}\n${soundId}`, () => getCore().deleteSoundboardSound(serverKey, soundId));
}

/** Plays the sound on this device only. */
export function previewSound(serverKey: string, sound: SoundboardSoundRecord): Promise<void> {
  return getCore().soundboardPreview(serverKey, `server:${sound.sha256}`);
}
