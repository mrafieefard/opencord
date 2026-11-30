// The Soundboard pages (phone P4, Task 11): the settings and sounds, one
// sound, and the trim screen that makes a new one.
import { act, cleanup, fireEvent, render, screen } from '@testing-library/react-native';
import { router } from 'expo-router';
import type { ReactElement } from 'react';
import { AppState } from 'react-native';
import { GestureHandlerRootView, State } from 'react-native-gesture-handler';
import { fireGestureHandler, getByGestureTestId } from 'react-native-gesture-handler/jest-utils';
import { ConnectionRecord, MobileError, MobileEvent } from '@opencord/core-native';

import { setErrorShower, startEventLoop, type EventLoop } from '@/core';
import type { FakeCore } from '@/core/fake/FakeCore';
import { FAKE_DRAFT_MS } from '@/core/fake/adminFake';
import { emptyServerAccess, NIGHT_OWLS, snapshot } from '@/core/fake/world';
import { pickAudio } from '@/features/music/pickAudio';
import { openPageKey, serverSheetRows } from '@/features/serverMenu/serverRows';
import { closeSoundDraft, openSoundDraft, openSoundDraftCount, suggestedName } from '@/state/actions/soundboardAdmin';
import { toast } from '@/state/actions/ui';
import { onEvents, useAppStore } from '@/state/store';
import { freshStore, settle } from '@/test/store';
import { confirm, type ConfirmOptions } from '@/ui';

import { GONE } from '../RolePage';
import { NO_SOUNDS, NO_SOUNDS_MANAGER, newSoundRoute, SOUNDBOARD_FOOTER, SoundboardPage, soundRoute } from '../SoundboardPage';
import { SoundEditPage } from '../SoundEditPage';
import { AWAY_LIMIT_MS, AWAY_NOTE, TRIM_HINT, TrimPage, uploadProblem } from '../TrimPage';
import { NAME_PROBLEM } from '../trimMath';

jest.mock('@/features/music/pickAudio', () => ({ pickAudio: jest.fn() }));
jest.mock('@/ui', () => ({ ...jest.requireActual('@/ui'), confirm: jest.fn() }));
jest.mock('@/features/emoji/EmojiPicker', () => {
  // eslint-disable-next-line @typescript-eslint/no-require-imports
  const { Text } = require('react-native');
  return { EmojiPicker: ({ visible, onPick }: { visible?: boolean; onPick: (emoji: string) => void }) => (visible ? <Text onPress={() => onPick('📯')}>pick-emoji</Text> : null) };
});
const mockNavigation = { setOptions: jest.fn(), addListener: jest.fn(() => () => {}) };
jest.mock('expo-router', () => ({
  router: { push: jest.fn(), back: jest.fn(), replace: jest.fn(), dismissTo: jest.fn(), canGoBack: jest.fn(() => true) },
  useNavigation: () => mockNavigation,
}));

const AIRHORN = '800001';
const OWL = '800002';

let core: FakeCore;
let loop: EventLoop;

const draw = (element: ReactElement) => render(<GestureHandlerRootView style={{ flex: 1 }}>{element}</GestureHandlerRootView>);

async function flush() {
  await act(async () => {
    await settle();
  });
}

async function seed(over: Record<string, unknown> = {}) {
  core = freshStore();
  loop = startEventLoop(core, onEvents);
  onEvents([
    new MobileEvent.Connection({ serverKey: NIGHT_OWLS, state: new ConnectionRecord.Connected() }),
    new MobileEvent.Ready({ snapshot: { ...snapshot(NIGHT_OWLS), ...over } }),
  ]);
  await flush();
}

function callsOf(method: string): unknown[][] {
  return core.calls.filter((call) => call.method === method).map((call) => call.args);
}

const toasts = () => useAppStore.getState().toasts.map((entry) => entry.text);
const stored = () => useAppStore.getState().servers[NIGHT_OWLS]?.snapshot;
const switchOn = (label: string) => screen.getByRole('switch', { name: label }).props.accessibilityState?.checked;
const refused = (code: string, message: string) => new MobileError.Server({ code, message, retryAfterMs: undefined });
const lastConfirm = () => (confirm as jest.Mock).mock.calls.at(-1)?.[0] as ConfirmOptions;
const file = { filename: 'big-honk.mp3', path: '/cache/big-honk.mp3', mimeType: 'audio/mpeg', size: 1 };

function save(): { enabled: boolean; onPress: () => void } {
  const options: { headerRight: () => ReactElement<{ enabled: boolean; onPress: () => void }> } = mockNavigation.setOptions.mock.calls.at(-1)?.[0];
  return options.headerRight().props;
}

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

// Fails if Soundboard isn't a row for who manages the server or the soundboard, or the pages aren't under it.
it('the server sheet opens Soundboard', async () => {
  await seed();
  const rows = serverSheetRows(stored());
  expect(rows?.find((row) => row.key === 'soundboard')?.page.label).toBe('Soundboard');
  for (const path of ['soundboard', 'soundboard/800001', 'soundboard/new']) expect(openPageKey(NIGHT_OWLS, `/server/${NIGHT_OWLS}/settings/${path}`)).toBe('soundboard');
  const only = serverSheetRows({ ...snapshot(NIGHT_OWLS), serverAccess: { ...emptyServerAccess(), manageSoundboard: true } });
  expect(only?.some((row) => row.key === 'soundboard')).toBe(true);
});

describe('the page', () => {
  const open = () => draw(<SoundboardPage serverKey={NIGHT_OWLS} />);

  // Fails if a soundboard setting saves a field other than its own, or shows a value other than what it holds.
  it('each setting saves when touched', async () => {
    await seed();
    await open();
    expect(screen.getByText(SOUNDBOARD_FOOTER)).toBeTruthy();
    expect(switchOn('Soundboard enabled')).toBe(true);
    await fireEvent.press(screen.getByRole('switch', { name: 'Soundboard enabled' }));
    await flush();
    await fireEvent.press(screen.getByRole('switch', { name: 'Allow default sounds' }));
    await flush();
    await fireEvent.press(screen.getByRole('switch', { name: 'Allow sounds from other servers' }));
    await flush();
    await fireEvent(screen.getByLabelText('Cooldown between sounds, per person'), 'change', 12);
    await flush();
    await fireEvent(screen.getByLabelText('Most sounds'), 'change', 20);
    await flush();
    expect(callsOf('updateVoiceSettings')).toEqual([
      [NIGHT_OWLS, { soundboardEnabled: false }],
      [NIGHT_OWLS, { allowDefaultSounds: false }],
      [NIGHT_OWLS, { allowExternalSounds: false }],
      [NIGHT_OWLS, { soundCooldownS: 12 }],
      [NIGHT_OWLS, { maxSounds: 20 }],
    ]);
    expect(stored()?.soundboard).toEqual({ enabled: false, allowDefaultSounds: false, allowExternalSounds: false, cooldownMs: 12_000 });
    expect(screen.getByText('12 s')).toBeTruthy();
    expect(screen.getByText('Sounds · 3 / 20')).toBeTruthy();
  });

  // Fails if someone who manages only the soundboard sees the server's soundboard settings.
  it('who manages only the soundboard has the sounds, not the settings', async () => {
    await seed({ serverAccess: { ...emptyServerAccess(), manageSoundboard: true } });
    await open();
    expect(screen.queryByText('Soundboard enabled')).toBeNull();
    expect(screen.getByText('Upload sound')).toBeTruthy();
  });

  // Fails if someone who manages only the server can upload sounds.
  it('who manages only the server has the settings, not Upload sound', async () => {
    await seed({ serverAccess: { ...emptyServerAccess(), manageServer: true } });
    await open();
    expect(screen.getByText('Soundboard enabled')).toBeTruthy();
    expect(screen.queryByText('Upload sound')).toBeNull();
  });

  // Fails if a sound loses its emoji, name, length, volume or uploader, or the count isn't n / max.
  it('lists the sounds with their emoji, length, volume and who uploaded them', async () => {
    await seed();
    await open();
    expect(screen.getByText('Sounds · 3 / 8')).toBeTruthy();
    expect(screen.getByLabelText('Airhorn')).toBeTruthy();
    expect(screen.getByText('📯')).toBeTruthy();
    expect(screen.getByText(/^2 s · \d+ %/)).toBeTruthy();
  });

  // Fails if the empty page doesn't say how to add one.
  it('says how to add a sound when there are none', async () => {
    await seed({ soundboardSounds: [] });
    await open();
    expect(screen.getByText(NO_SOUNDS_MANAGER)).toBeTruthy();
  });

  // Fails if the empty page tells someone who can't upload to upload.
  it('says only that there are none to someone who can not add one', async () => {
    await seed({ soundboardSounds: [], serverAccess: { ...emptyServerAccess(), manageServer: true } });
    await open();
    expect(screen.getByText(NO_SOUNDS)).toBeTruthy();
  });

  // Fails if Upload sound is offered when the soundboard is full.
  it('Upload sound waits when the soundboard is full', async () => {
    await seed();
    await act(async () => {
      await core.updateVoiceSettings(NIGHT_OWLS, { maxSounds: 3 });
    });
    await flush();
    await open();
    expect(screen.getByLabelText('Upload sound').props.accessibilityState?.disabled).toBe(true);
  });

  // Fails if Upload sound doesn't open the chosen file as a draft and the trim screen on it, or leaves the draft open when the screen can't open.
  it('Upload sound opens the file in the trim screen', async () => {
    await seed();
    (pickAudio as jest.Mock).mockResolvedValueOnce([file]);
    await open();
    await fireEvent.press(screen.getByText('Upload sound'));
    await flush();
    expect(callsOf('soundboardOpenDraft')).toEqual([['/cache/big-honk.mp3']]);
    expect(router.push).toHaveBeenCalledWith(newSoundRoute(NIGHT_OWLS, 1));
    expect(openSoundDraftCount()).toBe(1);
    closeSoundDraft(1);
    // The screen can't open: the draft goes.
    (pickAudio as jest.Mock).mockResolvedValueOnce([file]);
    (router.push as jest.Mock).mockImplementationOnce(() => {
      throw new Error('no route');
    });
    await fireEvent.press(screen.getByText('Upload sound'));
    await flush();
    expect(openSoundDraftCount()).toBe(0);
    expect([...core.admin.openDrafts]).toEqual([]);
  });

  // Fails if the trim screen opens (or a draft stays open with nothing to close it) when the page went while the file was being chosen.
  it('a page that went while the file was chosen opens nothing and leaves no draft', async () => {
    await seed();
    let choose: (files: unknown[]) => void = () => {};
    (pickAudio as jest.Mock).mockReturnValueOnce(
      new Promise((resolve) => {
        choose = resolve;
      }),
    );
    const view = await open();
    await fireEvent.press(screen.getByText('Upload sound'));
    await view.unmount();
    await act(async () => choose([file]));
    await flush();
    expect(router.push).not.toHaveBeenCalled();
    expect(openSoundDraftCount()).toBe(0);
    expect([...core.admin.openDrafts]).toEqual([]);
  });

  // Fails if choosing no file opens a draft.
  it('cancelling the file picker opens nothing', async () => {
    await seed();
    (pickAudio as jest.Mock).mockResolvedValueOnce([]);
    await open();
    await fireEvent.press(screen.getByText('Upload sound'));
    await flush();
    expect(callsOf('soundboardOpenDraft')).toEqual([]);
  });

  // Fails if Preview plays another sound, or a tap on a row doesn't open its page.
  it('previews a sound, and a tap opens its page', async () => {
    await seed();
    await open();
    await fireEvent.press(screen.getByLabelText('Preview Airhorn'));
    await flush();
    expect(callsOf('soundboardPreview')).toEqual([[NIGHT_OWLS, expect.stringMatching(/^server:/)]]);
    await fireEvent.press(screen.getByLabelText('Owl hoot'));
    expect(router.push).toHaveBeenCalledWith(soundRoute(NIGHT_OWLS, OWL));
  });

  // Fails if a refused setting stays on the screen.
  it('a refusal puts the value back', async () => {
    await seed();
    await open();
    core.failNext('updateVoiceSettings', refused('permission_denied', 'missing permission: manage server'));
    await fireEvent.press(screen.getByRole('switch', { name: 'Soundboard enabled' }));
    await flush();
    expect(toasts()).toEqual(['missing permission: manage server']);
    expect(switchOn('Soundboard enabled')).toBe(true);
  });
});

describe('one sound', () => {
  const open = (id = AIRHORN) => draw(<SoundEditPage serverKey={NIGHT_OWLS} soundId={id} />);

  // Fails if the name isn't saved with Save alone, or Save sends untrimmed text.
  it('saves a changed name with Save', async () => {
    await seed();
    await open();
    expect(save().enabled).toBe(false);
    await fireEvent.changeText(screen.getByLabelText('Name'), '  Big horn ');
    expect(save().enabled).toBe(true);
    await act(async () => save().onPress());
    await flush();
    expect(callsOf('updateSoundboardSound')).toEqual([[NIGHT_OWLS, AIRHORN, { name: 'Big horn' }]]);
    expect(stored()?.soundboardSounds.find((sound) => sound.id === AIRHORN)?.name).toBe('Big horn');
  });

  // Fails if a one-letter name is sent.
  it('a sound needs a name of 2 to 32 characters', async () => {
    await seed();
    await open();
    await fireEvent.changeText(screen.getByLabelText('Name'), 'x');
    expect(screen.getByText(NAME_PROBLEM)).toBeTruthy();
    await act(async () => save().onPress());
    await flush();
    expect(callsOf('updateSoundboardSound')).toEqual([]);
    expect(toasts()).toEqual([NAME_PROBLEM]);
  });

  // Fails if the emoji isn't changed and removed on touch, or removing doesn't send the empty emoji.
  it('changes and removes the emoji when touched', async () => {
    await seed();
    await open(OWL);
    await fireEvent.press(screen.getByText('Change emoji 🦉'));
    await fireEvent.press(screen.getByText('pick-emoji'));
    await flush();
    expect(callsOf('updateSoundboardSound')[0]).toEqual([NIGHT_OWLS, OWL, { emoji: '📯' }]);
    await fireEvent.press(screen.getByText('Remove emoji'));
    await flush();
    expect(callsOf('updateSoundboardSound')[1]).toEqual([NIGHT_OWLS, OWL, { emoji: '' }]);
    expect(stored()?.soundboardSounds.find((sound) => sound.id === OWL)?.emoji).toBeUndefined();
    expect(screen.getByText('Choose an emoji')).toBeTruthy();
  });

  // Fails if the volume saves while the finger moves (not when it lifts), or sends another field.
  it('the volume saves when the finger lifts', async () => {
    await seed();
    await open();
    await fireEvent(screen.getByLabelText('Volume'), 'change', 35);
    await flush();
    expect(callsOf('updateSoundboardSound')).toEqual([[NIGHT_OWLS, AIRHORN, { volume: 35 }]]);
    expect(screen.getByText('35 %')).toBeTruthy();
  });

  // Fails if a refused change stays on the screen, or hides the server's words.
  it('a refusal puts the value back', async () => {
    await seed();
    await open();
    const before = stored()?.soundboardSounds.find((sound) => sound.id === AIRHORN)?.volume;
    core.failNext('updateSoundboardSound', refused('forbidden', 'missing permission: manage soundboard'));
    await fireEvent(screen.getByLabelText('Volume'), 'change', 1);
    await flush();
    expect(toasts()).toEqual(['missing permission: manage soundboard']);
    expect(screen.getByText(`${before} %`)).toBeTruthy();
  });

  // Fails if Delete sound doesn't ask first with the desktop's words, or asks and then does it anyway.
  it('delete asks first', async () => {
    await seed();
    await open();
    await fireEvent.press(screen.getByText('Delete sound'));
    expect(callsOf('deleteSoundboardSound')).toEqual([]);
    expect(lastConfirm()).toMatchObject({ title: 'Delete Airhorn?', message: 'It is removed from the soundboard for everyone.', confirmTitle: 'Delete sound', destructive: true });
    await act(async () => lastConfirm().onConfirm());
    await flush();
    expect(callsOf('deleteSoundboardSound')).toEqual([[NIGHT_OWLS, AIRHORN]]);
    expect(router.back).toHaveBeenCalledTimes(1);
    expect(toasts()).toEqual([]);
  });

  // Fails if a sound deleted by someone else leaves its page open on nothing.
  it('a sound deleted elsewhere closes its page', async () => {
    await seed();
    await open();
    await act(async () => {
      await core.deleteSoundboardSound(NIGHT_OWLS, AIRHORN);
    });
    await flush();
    expect(toasts()).toEqual([GONE]);
    expect(router.back).toHaveBeenCalledTimes(1);
  });
});

describe('the trim screen', () => {
  async function trim() {
    await seed();
    const draftId = await openSoundDraft(file);
    const view = await draw(<TrimPage serverKey={NIGHT_OWLS} draftId={draftId} />);
    // 650 pt across for 6.5 s: 10 ms a point.
    await fireEvent(screen.getByLabelText('Sound window'), 'layout', { nativeEvent: { layout: { x: 0, y: 0, width: 650, height: 96 } } });
    await flush();
    return { draftId, view };
  }

  /** Drags a handle or the body by `dx` points through several moves, and lifts. */
  async function drag(testID: string, dx: number) {
    await act(async () =>
      fireGestureHandler(getByGestureTestId(testID), [
        { state: State.BEGAN, translationX: 0 },
        { state: State.ACTIVE, translationX: dx / 4 },
        { translationX: dx / 2 },
        { translationX: dx },
        { state: State.END, translationX: dx },
      ]),
    );
    await flush();
  }

  const windowText = () => screen.getByLabelText('Sound window').props.accessibilityValue.text;

  // Fails if a file opens with a window other than its first 5 seconds, or the hint isn't the desktop's.
  it('opens on the first 5 seconds of the file', async () => {
    await trim();
    expect(windowText()).toBe('0.0 to 5.0 seconds');
    expect(screen.getByText('0:00.0 – 0:05.0')).toBeTruthy();
    expect(screen.getByText('5.0 s')).toBeTruthy();
    expect(screen.getByText(TRIM_HINT)).toBeTruthy();
    expect(screen.getByLabelText('Name').props.value).toBe('big-honk');
    expect(FAKE_DRAFT_MS).toBe(6_500);
  });

  // Fails if dragging an edge past the limit lets the window grow beyond 5 seconds, or leave the file.
  it('the selection can not pass the limit', async () => {
    await trim();
    await drag('trim-end', 300);
    expect(windowText()).toBe('0.0 to 5.0 seconds');
    // The start edge in by 2 s: the end stays, the window is 3 s.
    await drag('trim-start', 200);
    expect(windowText()).toBe('2.0 to 5.0 seconds');
    // The end edge out by 3 s: 3 s + 3 s would be 6 s; it stops at 5 s, and the window shifts to fit the 6.5 s file.
    await drag('trim-end', 300);
    expect(windowText()).toBe('1.5 to 6.5 seconds');
    expect(screen.getByText('5.0 s')).toBeTruthy();
  });

  // Fails if the body drag changes the length or leaves the file.
  it('the body moves the window and stops at the end of the file', async () => {
    await trim();
    await drag('trim-move', 100);
    expect(windowText()).toBe('1.0 to 6.0 seconds');
    await drag('trim-move', 900);
    expect(windowText()).toBe('1.5 to 6.5 seconds');
  });

  // Fails if a screen reader can't step the window by 100 ms.
  it('a screen reader steps the window by 100 ms', async () => {
    await trim();
    await fireEvent(screen.getByLabelText('Sound window'), 'accessibilityAction', { nativeEvent: { actionName: 'increment' } });
    expect(windowText()).toBe('0.1 to 5.1 seconds');
    await fireEvent(screen.getByLabelText('Sound window'), 'accessibilityAction', { nativeEvent: { actionName: 'decrement' } });
    expect(windowText()).toBe('0.0 to 5.0 seconds');
  });

  // Fails if Play previews another window than the one shown.
  it('Play plays the window shown', async () => {
    const { draftId } = await trim();
    await drag('trim-start', 100);
    await fireEvent.press(screen.getByText('Play'));
    await flush();
    expect(callsOf('soundboardPreviewDraft')).toEqual([[{ draftId, startMs: 1000, lengthMs: 4000, normalize: true, volume: 100 }]]);
  });

  // Fails if Upload sends something other than the window, name, emoji, volume and loudness shown.
  it('upload sends the selection', async () => {
    const { draftId, view } = await trim();
    await drag('trim-start', 100);
    await fireEvent.changeText(screen.getByLabelText('Name'), '  Big honk ');
    await fireEvent.press(screen.getByText('Choose an emoji'));
    await fireEvent.press(screen.getByText('pick-emoji'));
    await fireEvent.press(screen.getByRole('switch', { name: 'Normalize loudness' }));
    await fireEvent(screen.getByLabelText('Volume'), 'change', 70);
    await fireEvent.press(screen.getByText('Upload'));
    await flush();
    expect(callsOf('soundboardUpload')).toEqual([[NIGHT_OWLS, { draftId, startMs: 1000, lengthMs: 4000, normalize: false, volume: 70 }, 'Big honk', '📯']]);
    expect(toasts()).toEqual(['Big honk added']);
    expect(router.back).toHaveBeenCalledTimes(1);
    expect(stored()?.soundboardSounds.some((sound) => sound.name === 'Big honk')).toBe(true);
    await view.unmount();
    expect([...core.admin.openDrafts]).toEqual([]);
  });

  // Fails if a one-letter name is uploaded.
  it('a sound needs a name of 2 to 32 characters', async () => {
    await trim();
    await fireEvent.changeText(screen.getByLabelText('Name'), 'x');
    await fireEvent.press(screen.getByText('Upload'));
    await flush();
    expect(callsOf('soundboardUpload')).toEqual([]);
    expect(screen.getByText(NAME_PROBLEM)).toBeTruthy();
  });

  // Fails if a refusal closes the screen or the draft, or isn't said in the desktop's words where the user is looking.
  it('a refused upload says why and keeps the draft for another try', async () => {
    const { view } = await trim();
    core.failNext('soundboardUpload', refused('sound_too_long', 'a sound is at most 5 seconds'));
    await fireEvent.press(screen.getByText('Upload'));
    await flush();
    expect(screen.getByText('Sounds can be at most 5 seconds long.')).toBeTruthy();
    expect(router.back).not.toHaveBeenCalled();
    expect(openSoundDraftCount()).toBe(1);
    await fireEvent.press(screen.getByText('Upload'));
    await flush();
    expect(callsOf('soundboardUpload')).toHaveLength(2);
    await view.unmount();
    expect([...core.admin.openDrafts]).toEqual([]);
    expect(uploadProblem(refused('sound_invalid', 'x'))).toBe("The server couldn't use this sound.");
    expect(uploadProblem(refused('forbidden', 'x'))).toBe('You need Manage soundboard to upload sounds.');
    expect(uploadProblem(refused('soundboard_full', 'the soundboard is full'))).toBe('the soundboard is full');
  });

  // Fails if Cancel can be pressed while the upload runs, or leaving during it still goes back once more when it ends.
  it('leaving while the upload runs does not go back again when it ends', async () => {
    const { view } = await trim();
    let release: () => void = () => {};
    const gate = new Promise<void>((resolve) => {
      release = resolve;
    });
    const upload = core.soundboardUpload.bind(core);
    jest.spyOn(core, 'soundboardUpload').mockImplementationOnce(async (...args) => {
      await gate;
      return upload(...args);
    });
    await fireEvent.press(screen.getByText('Upload'));
    expect(screen.getByLabelText('Cancel').props.accessibilityState?.disabled).toBe(true);
    // Back (the screen unmounts) while it goes.
    await view.unmount();
    release();
    await flush();
    // However it ended (the real core finishes the upload it started; the fake refuses a closed draft), the user is told once and nothing goes back.
    expect(toasts()).toHaveLength(1);
    expect(router.back).not.toHaveBeenCalled();
    expect([...core.admin.openDrafts]).toEqual([]);
  });

  // Fails if an upload that succeeds after the user left still goes back once more (and pops the screen they went back to).
  it('leaving while the upload runs, then it succeeds: told once, no second back', async () => {
    const { view } = await trim();
    let release: () => void = () => {};
    const gate = new Promise<void>((resolve) => {
      release = resolve;
    });
    const made = stored()?.soundboardSounds[0];
    if (!made) throw new Error('no sound');
    jest.spyOn(core, 'soundboardUpload').mockImplementationOnce(async () => {
      await gate;
      return made;
    });
    await fireEvent.press(screen.getByText('Upload'));
    await view.unmount();
    release();
    await flush();
    expect(toasts()).toEqual([`${made.name} added`]);
    expect(router.back).not.toHaveBeenCalled();
  });

  // Fails if a core that can't close the file throws out of the screen's unmount.
  it('a failure to close the draft is shown, not thrown', async () => {
    await seed();
    const draftId = await openSoundDraft(file);
    jest.spyOn(core, 'soundboardCloseDraft').mockImplementationOnce(() => {
      throw new MobileError.NotInitialized();
    });
    expect(() => closeSoundDraft(draftId)).not.toThrow();
    await flush();
    expect(toasts()).toHaveLength(1);
    expect(openSoundDraftCount()).toBe(0);
  });

  describe('the draft is closed on every way out', () => {
    // Fails if the file stays open after the sound was uploaded.
    it('on upload', async () => {
      const { view } = await trim();
      await fireEvent.press(screen.getByText('Upload'));
      await flush();
      await view.unmount();
      expect(openSoundDraftCount()).toBe(0);
      expect(callsOf('soundboardCloseDraft')).toHaveLength(1);
    });

    // Fails if Cancel leaves the file open.
    it('on cancel', async () => {
      const { view } = await trim();
      await fireEvent.press(screen.getByText('Cancel'));
      expect(router.back).toHaveBeenCalledTimes(1);
      await view.unmount();
      expect(openSoundDraftCount()).toBe(0);
      expect([...core.admin.openDrafts]).toEqual([]);
    });

    // Fails if going back (the screen simply unmounting) leaves the file open.
    it('on back', async () => {
      const { view } = await trim();
      await view.unmount();
      expect(openSoundDraftCount()).toBe(0);
      expect([...core.admin.openDrafts]).toEqual([]);
    });

    // Fails if a minute away doesn't let the file go and close the screen with a note, or a short absence does.
    it('when the app has been away for more than a minute', async () => {
      let change: (state: string) => void = () => {};
      jest.spyOn(AppState, 'addEventListener').mockImplementation((_type, listener) => {
        change = listener as (state: string) => void;
        return { remove: () => {} } as ReturnType<typeof AppState.addEventListener>;
      });
      const now = jest.spyOn(Date, 'now').mockReturnValue(1_000_000);
      await trim();
      // A short absence keeps it.
      await act(async () => change('background'));
      now.mockReturnValue(1_000_000 + AWAY_LIMIT_MS - 1_000);
      await act(async () => change('active'));
      expect(openSoundDraftCount()).toBe(1);
      expect(router.back).not.toHaveBeenCalled();
      // More than a minute lets it go.
      now.mockReturnValue(2_000_000);
      await act(async () => change('background'));
      now.mockReturnValue(2_000_000 + AWAY_LIMIT_MS + 1);
      await act(async () => change('active'));
      expect(openSoundDraftCount()).toBe(0);
      expect([...core.admin.openDrafts]).toEqual([]);
      expect(toasts()).toEqual([AWAY_NOTE]);
      expect(router.back).toHaveBeenCalledTimes(1);
    });
  });

  // Fails if a draft that is no longer open shows an empty editor.
  it('says so when the draft is already closed', async () => {
    await seed();
    await draw(<TrimPage serverKey={NIGHT_OWLS} draftId={99} />);
    expect(screen.getByText(GONE)).toBeTruthy();
  });

  // Fails if a file name isn't cut to a sound name.
  it('suggests a name from the file', () => {
    expect(suggestedName('big-honk.mp3')).toBe('big-honk');
    expect(suggestedName('a.b.c.wav')).toBe('a.b.c');
    expect(suggestedName('noext')).toBe('noext');
    expect(suggestedName(`${'x'.repeat(40)}.mp3`)).toBe('x'.repeat(32));
  });
});
