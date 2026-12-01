// Phone P6, Task 3: the plugins list and installing a package from Files.
// The review sheet's words are the desktop's (review_dialog.dart), written
// out here so a changed word fails.
import { act, fireEvent, render, screen } from '@testing-library/react-native';
import * as DocumentPicker from 'expo-document-picker';
import { File } from 'expo-file-system';
import { router } from 'expo-router';
import type { ReactElement } from 'react';
import { GestureHandlerRootView } from 'react-native-gesture-handler';
import { ConnectionRecord, MobileError, MobileEvent, PluginConfigKind, type PluginReviewRecord } from '@opencord/core-native';

import { setErrorShower, startEventLoop, type EventLoop } from '@/core';
import type { FakeCore } from '@/core/fake/FakeCore';
import { CHANNELS, emptyServerAccess, NIGHT_OWLS, snapshot } from '@/core/fake/world';
import { openPageKey, serverSheetRows } from '@/features/serverMenu/serverRows';
import { forgetOwnReviews, uploadPackage } from '@/state/actions/plugins';
import { toast } from '@/state/actions/ui';
import { onEvents, useAppStore } from '@/state/store';
import { freshStore, settle } from '@/test/store';

import { PluginsPage, reviewRoute } from '../PluginsPage';
import { ReviewSheet } from '../ReviewSheet';

const mockNavigation = { setOptions: jest.fn(), addListener: jest.fn(() => () => {}) };
jest.mock('expo-router', () => ({
  router: { push: jest.fn(), back: jest.fn(), replace: jest.fn(), dismissTo: jest.fn(), canGoBack: jest.fn(() => true) },
  useNavigation: () => mockNavigation,
}));

const UNSIGNED = 'Unsigned: anyone could have changed this plugin. Install it only if you trust where it came from.';
const MISMATCH = 'GitHub publishes a different key';
const BIG = "This package is over the server's limit of 50 MB.";

let core: FakeCore;
let loop: EventLoop;

const draw = (element: ReactElement) => render(<GestureHandlerRootView style={{ flex: 1 }}>{element}</GestureHandlerRootView>);

async function flush() {
  await act(async () => {
    await settle();
  });
}

async function seed() {
  core = freshStore();
  loop = startEventLoop(core, onEvents);
  onEvents([
    new MobileEvent.Connection({ serverKey: NIGHT_OWLS, state: new ConnectionRecord.Connected() }),
    new MobileEvent.Ready({ snapshot: snapshot(NIGHT_OWLS) }),
  ]);
  await flush();
}

function callsOf(method: string): unknown[][] {
  return core.calls.filter((call) => call.method === method).map((call) => call.args);
}

const storedReviews = () => useAppStore.getState().pluginsAdmin[NIGHT_OWLS]?.reviews ?? [];

/** The page's header button, as the native header would draw it. */
function headerButton(): { label: string; onPress: () => void; disabled?: boolean } {
  const options: { headerRight: () => ReactElement<{ label: string; onPress: () => void; disabled?: boolean }> } = mockNavigation.setOptions.mock.calls.filter((call) => call[0]?.headerRight).at(-1)?.[0];
  return options.headerRight().props;
}

/** The title the review sheet gives its native header. */
const headerTitle = () => mockNavigation.setOptions.mock.calls.filter((call) => call[0]?.title !== undefined).at(-1)?.[0]?.title as string | undefined;

function picks(name: string) {
  (DocumentPicker.getDocumentAsync as jest.Mock).mockResolvedValueOnce({ canceled: false, assets: [{ uri: `file:///cache/${name}`, name, size: 1, mimeType: 'application/zip' }] });
}

/** Opens the list, picks `name` with its header button, and returns the review the upload made. */
async function upload(name: string): Promise<PluginReviewRecord> {
  await draw(<PluginsPage serverKey={NIGHT_OWLS} />);
  await flush();
  picks(name);
  expect(headerButton().label).toBe('Choose a file');
  await act(async () => headerButton().onPress());
  await flush();
  const review = storedReviews().at(-1);
  if (!review) throw new Error('no review');
  expect(router.push).toHaveBeenLastCalledWith(reviewRoute(NIGHT_OWLS, review.reviewId));
  return review;
}

/** Where `text` first appears in what the screen draws. */
function at(text: string): number {
  return JSON.stringify(screen.toJSON()).indexOf(text);
}

beforeEach(() => {
  jest.clearAllMocks();
  forgetOwnReviews();
  setErrorShower((text) => toast(text, 'error'));
});

afterEach(() => {
  loop.stop();
  core.eventsAttach();
});

// Fails if Plugins isn't a row for who has Manage plugins, or the review isn't under its page.
it('the server sheet opens Plugins', async () => {
  await seed();
  const only = serverSheetRows({ ...snapshot(NIGHT_OWLS), serverAccess: { ...emptyServerAccess(), managePlugins: true } });
  expect(only?.find((row) => row.key === 'plugins')?.page.label).toBe('Plugins');
  expect(serverSheetRows({ ...snapshot(NIGHT_OWLS), serverAccess: emptyServerAccess() })?.some((row) => row.key === 'plugins')).toBe(false);
  for (const path of ['plugins', 'plugins/review/review-1']) expect(openPageKey(NIGHT_OWLS, `/server/${NIGHT_OWLS}/settings/${path}`)).toBe('plugins');
});

// Fails if the list doesn't show what's installed (name, version, state) or says nothing when nothing is.
it('the list shows the installed plugins', async () => {
  await seed();
  await draw(<PluginsPage serverKey={NIGHT_OWLS} />);
  await flush();
  expect(screen.getByText('Installed plugins')).toBeTruthy();
  expect(screen.getByText('Tickets')).toBeTruthy();
  expect(screen.getByText('1.2.0 · Running')).toBeTruthy();
  expect(screen.getByText('0.3.1 · Crashed')).toBeTruthy();

  await act(async () => {
    await core.uninstallPlugin(NIGHT_OWLS, '7001', false);
    await core.uninstallPlugin(NIGHT_OWLS, '7002', false);
  });
  await flush();
  expect(screen.getByText('No plugins yet.')).toBeTruthy();
  expect(screen.queryByText('Installed plugins')).toBeNull();
});

// Fails if a failed load is silent, or Retry doesn't load again.
it('a failed load says so, and Retry loads', async () => {
  await seed();
  core.failNext('fetchPlugins', new MobileError.Server({ code: 'forbidden', message: 'You need Manage plugins.', retryAfterMs: undefined }));
  await draw(<PluginsPage serverKey={NIGHT_OWLS} />);
  await flush();
  expect(screen.getByText('You need Manage plugins.')).toBeTruthy();
  await fireEvent.press(screen.getByText('Retry'));
  await flush();
  expect(screen.queryByText('You need Manage plugins.')).toBeNull();
  expect(screen.getByText('Tickets')).toBeTruthy();
});

// Fails if a required setting doesn't block Install until it is set, or the server's refusal of an install isn't shown.
it('a required setting blocks install until it is set', async () => {
  await seed();
  const uploaded = await upload('dice.zip');
  const review: PluginReviewRecord = {
    ...uploaded,
    licenseNeedsAcceptance: false,
    plugin: {
      ...uploaded.plugin,
      configFields: [
        { key: 'welcome_channel', label: 'Welcome channel', kind: PluginConfigKind.Channel, choices: [], required: true },
        { key: 'greeting', label: 'Greeting', kind: PluginConfigKind.Text, choices: [], required: false },
      ],
    },
  };
  onEvents([new MobileEvent.PluginReviewUpserted({ serverKey: NIGHT_OWLS, review })]);
  await flush();
  await draw(<ReviewSheet serverKey={NIGHT_OWLS} reviewId={review.reviewId} />);
  await flush();
  expect(screen.getByText('Configuration')).toBeTruthy();
  expect(screen.getByText('Welcome channel is required')).toBeTruthy();
  await fireEvent.press(screen.getByText('Install'));
  await flush();
  expect(callsOf('confirmPluginReview')).toEqual([]);
  await fireEvent(screen.getByTestId('settings-choice-Welcome channel *'), 'action', CHANNELS.general);
  await flush();
  expect(screen.queryByText('Welcome channel is required')).toBeNull();
  core.failNext('confirmPluginReview', new MobileError.Server({ code: 'invalid_argument', message: 'Welcome channel is not a channel', retryAfterMs: undefined }));
  await fireEvent.press(screen.getByText('Install'));
  await flush();
  expect(screen.getByText('Welcome channel is not a channel')).toBeTruthy();
  expect(callsOf('confirmPluginReview')[0]?.[3]).toEqual([{ key: 'welcome_channel', value: CHANNELS.general, hasValue: true }]);
  // Still open: Cancel discards it.
  await fireEvent.press(screen.getByText('Cancel'));
  await flush();
  expect(callsOf('discardPluginReview')).toEqual([[NIGHT_OWLS, review.reviewId]]);
});

// Review Focus 1: fails if the unsigned or GitHub warning isn't shown before Install, if Install works
// without the licence, or if it sends a permission the user didn't leave on.
it('an unsigned package warns before install', async () => {
  await seed();
  const uploaded = await upload('dice.zip');
  // One more permission left off, and one the plugin holds that the user can't grant: it stays on and is sent, or the server would revoke it.
  const review: PluginReviewRecord = {
    ...uploaded,
    plugin: {
      ...uploaded.plugin,
      permissions: [...uploaded.plugin.permissions, { name: 'channels.manage', granted: false, grantable: true }, { name: 'members.kick', granted: true, grantable: false }],
    },
  };
  onEvents([new MobileEvent.PluginReviewUpserted({ serverKey: NIGHT_OWLS, review })]);
  await flush();

  await draw(<ReviewSheet serverKey={NIGHT_OWLS} reviewId={review.reviewId} />);
  await flush();
  expect(headerTitle()).toBe('Install Dice');
  expect(screen.getByText(UNSIGNED)).toBeTruthy();
  expect(at(UNSIGNED)).toBeGreaterThan(-1);
  expect(at(UNSIGNED)).toBeLessThan(at('"Install"'));
  expect(screen.getByText('Permissions')).toBeTruthy();
  expect(screen.getByText("You don't have this permission yourself")).toBeTruthy();

  // The licence gates Install.
  const install = () => screen.getByRole('button', { name: 'Install' });
  expect(install().props.accessibilityState?.disabled).toBe(true);
  await fireEvent.press(install());
  await flush();
  expect(callsOf('confirmPluginReview')).toHaveLength(0);

  await fireEvent.press(screen.getByRole('switch', { name: 'messages.send' }));
  await fireEvent.press(screen.getByRole('switch', { name: 'I accept the licence' }));
  await flush();
  expect(install().props.accessibilityState?.disabled).toBe(false);
  await fireEvent.press(install());
  await flush();
  expect(callsOf('confirmPluginReview')).toEqual([[NIGHT_OWLS, review.reviewId, ['messages.send', 'members.kick'], [], true]]);
  expect(screen.getByRole('switch', { name: 'members.kick' }).props.accessibilityState?.checked).toBe(true);
  expect(router.back).toHaveBeenCalledTimes(1);

  // A key GitHub doesn't publish warns as well, before Install.
  const mismatched = await upload('mismatch-dice.zip');
  await draw(<ReviewSheet serverKey={NIGHT_OWLS} reviewId={mismatched.reviewId} />);
  await flush();
  expect(screen.getByText(MISMATCH)).toBeTruthy();
  expect(at(MISMATCH)).toBeLessThan(at('"Install"'));
});

// Fails if an update doesn't say what it replaces, or isn't titled and buttoned Update.
it('an update says what it replaces', async () => {
  await seed();
  const review = await upload('update-board.zip');
  await draw(<ReviewSheet serverKey={NIGHT_OWLS} reviewId={review.reviewId} />);
  await flush();
  expect(headerTitle()).toBe('Update Board');
  expect(screen.getByText('This replaces Board 0.3.1 by Kai')).toBeTruthy();
  expect(screen.getByRole('button', { name: 'Update' }).props.accessibilityState?.disabled).toBe(false);
  expect(screen.queryByText('I accept the licence')).toBeNull();
});

// Fails if an update starts from blank settings (the package carries none), so required ones and the secret must be retyped.
it('an update starts from the installed settings', async () => {
  await seed();
  const review = await upload('tickets-update.zip');
  await draw(<ReviewSheet serverKey={NIGHT_OWLS} reviewId={review.reviewId} />);
  await flush();
  expect(headerTitle()).toBe('Update Tickets');
  expect(screen.queryByText('Title is required')).toBeNull();
  expect(screen.queryByText('API token is required')).toBeNull();
  expect(screen.getByDisplayValue('Help desk')).toBeTruthy();
  expect(screen.getByText('••••••')).toBeTruthy();
  expect(screen.getByRole('button', { name: 'Update' }).props.accessibilityState?.disabled).toBe(false);
  await fireEvent.press(screen.getByRole('button', { name: 'Update' }));
  await flush();
  // Nothing was changed, so nothing is sent: the server keeps what it has.
  expect(callsOf('confirmPluginReview')[0]?.[3]).toEqual([]);
});

// Fails if a Choice nobody set is shown as its first option but not sent, so a required one is refused by the server.
it('a choice left on its first option is sent', async () => {
  await seed();
  const uploaded = await upload('dice.zip');
  const review: PluginReviewRecord = {
    ...uploaded,
    licenseNeedsAcceptance: false,
    plugin: { ...uploaded.plugin, configFields: [{ key: 'mode', label: 'Mode', kind: PluginConfigKind.Choice, choices: ['strict', 'relaxed'], required: true }] },
  };
  onEvents([new MobileEvent.PluginReviewUpserted({ serverKey: NIGHT_OWLS, review })]);
  await flush();
  await draw(<ReviewSheet serverKey={NIGHT_OWLS} reviewId={review.reviewId} />);
  await flush();
  await fireEvent.press(screen.getByRole('button', { name: 'Install' }));
  await flush();
  expect(callsOf('confirmPluginReview')[0]?.[3]).toEqual([{ key: 'mode', value: 'strict', hasValue: true }]);
});

// Review Focus 2: fails if a review closed any way but Install stays on the server, is discarded twice,
// or is discarded after it installed.
describe('closing the review discards it', () => {
  it('on Cancel, once', async () => {
    await seed();
    const review = await upload('dice.zip');
    const sheet = await draw(<ReviewSheet serverKey={NIGHT_OWLS} reviewId={review.reviewId} />);
    await flush();
    await fireEvent.press(screen.getByRole('button', { name: 'Cancel' }));
    await flush();
    expect(callsOf('discardPluginReview')).toEqual([[NIGHT_OWLS, review.reviewId]]);
    expect(router.back).toHaveBeenCalledTimes(1);
    await sheet.unmount();
    await flush();
    expect(callsOf('discardPluginReview')).toHaveLength(1);
    expect(storedReviews()).toEqual([]);
  });

  it('on back, swipe down or anything else that takes the sheet away', async () => {
    await seed();
    const review = await upload('dice.zip');
    const sheet = await draw(<ReviewSheet serverKey={NIGHT_OWLS} reviewId={review.reviewId} />);
    await flush();
    await sheet.unmount();
    await flush();
    expect(callsOf('discardPluginReview')).toEqual([[NIGHT_OWLS, review.reviewId]]);
    expect(core.plugins.discarded).toEqual([review.reviewId]);
  });

  it('never after Install, even while Install is on its way', async () => {
    await seed();
    const review = await upload('update-board.zip');
    const sheet = await draw(<ReviewSheet serverKey={NIGHT_OWLS} reviewId={review.reviewId} />);
    await flush();
    await fireEvent.press(screen.getByText('Update'));
    await flush();
    expect(callsOf('confirmPluginReview')).toHaveLength(1);
    expect(router.back).toHaveBeenCalledTimes(1);
    await sheet.unmount();
    await flush();
    expect(callsOf('discardPluginReview')).toHaveLength(0);

    // Back pressed while the confirm is still on its way: it may yet install.
    const next = await upload('update-board.zip');
    let finish: (value: unknown) => void = () => {};
    jest.spyOn(core, 'confirmPluginReview').mockReturnValueOnce(new Promise((resolve) => (finish = resolve)) as never);
    const again = await draw(<ReviewSheet serverKey={NIGHT_OWLS} reviewId={next.reviewId} />);
    await flush();
    await fireEvent.press(screen.getByText('Update'));
    await again.unmount();
    await flush();
    expect(callsOf('discardPluginReview')).toHaveLength(0);
    await act(async () => finish(next.plugin));
    await flush();
    expect(callsOf('discardPluginReview')).toHaveLength(0);
  });

  it('after an Install that failed once the sheet had gone', async () => {
    await seed();
    const review = await upload('update-board.zip');
    let fail: (error: unknown) => void = () => {};
    jest.spyOn(core, 'confirmPluginReview').mockReturnValueOnce(new Promise((_resolve, reject) => (fail = reject)));
    const sheet = await draw(<ReviewSheet serverKey={NIGHT_OWLS} reviewId={review.reviewId} />);
    await flush();
    await fireEvent.press(screen.getByText('Update'));
    await sheet.unmount();
    await flush();
    expect(callsOf('discardPluginReview')).toHaveLength(0);
    await act(async () => fail(new Error('refused')));
    await flush();
    expect(callsOf('discardPluginReview')).toEqual([[NIGHT_OWLS, review.reviewId]]);
  });

  it('not when the review went by itself (expired, or installed elsewhere)', async () => {
    await seed();
    const review = await upload('dice.zip');
    const sheet = await draw(<ReviewSheet serverKey={NIGHT_OWLS} reviewId={review.reviewId} />);
    await flush();
    onEvents([new MobileEvent.PluginReviewRemoved({ serverKey: NIGHT_OWLS, reviewId: review.reviewId })]);
    await flush();
    expect(router.back).toHaveBeenCalledTimes(1);
    await sheet.unmount();
    await flush();
    expect(callsOf('discardPluginReview')).toHaveLength(0);
  });

  // Fails if backing out of someone else's review (another admin's on the desktop, a dev push) throws it away, or Cancel doesn't.
  it("a review this app didn't upload is left alone when the page goes, and discarded by Cancel", async () => {
    await seed();
    const theirs = await core.uploadPluginPackageFile(NIGHT_OWLS, '/files/dice.zip');
    onEvents([new MobileEvent.PluginReviewUpserted({ serverKey: NIGHT_OWLS, review: theirs })]);
    await flush();
    const sheet = await draw(<ReviewSheet serverKey={NIGHT_OWLS} reviewId={theirs.reviewId} />);
    await flush();
    await act(async () => sheet.unmount());
    expect(callsOf('discardPluginReview')).toEqual([]);
    await draw(<ReviewSheet serverKey={NIGHT_OWLS} reviewId={theirs.reviewId} />);
    await flush();
    await fireEvent.press(screen.getByRole('button', { name: 'Cancel' }));
    await flush();
    expect(callsOf('discardPluginReview')).toEqual([[NIGHT_OWLS, theirs.reviewId]]);
  });

  it('a review left over (the app was killed) shows in the list with Review and Retry', async () => {
    await seed();
    await act(async () => {
      await core.uploadPluginPackageFile(NIGHT_OWLS, '/cache/dice.zip');
    });
    const [left] = await core.fetchPluginReviews(NIGHT_OWLS);
    if (!left) throw new Error('no review');
    await draw(<PluginsPage serverKey={NIGHT_OWLS} />);
    await flush();
    expect(screen.getByText('Dice 1.0.0')).toBeTruthy();
    await fireEvent.press(screen.getByRole('button', { name: 'Review' }));
    expect(router.push).toHaveBeenLastCalledWith(reviewRoute(NIGHT_OWLS, left.reviewId));

    // Retry throws the old one away and picks the file again.
    picks('dice.zip');
    await fireEvent.press(screen.getByRole('button', { name: 'Retry' }));
    await flush();
    expect(callsOf('discardPluginReview')).toEqual([[NIGHT_OWLS, left.reviewId]]);
    expect(storedReviews()).toHaveLength(1);
    expect(storedReviews()[0]?.reviewId).not.toBe(left.reviewId);
    expect(router.push).toHaveBeenLastCalledWith(reviewRoute(NIGHT_OWLS, storedReviews()[0]?.reviewId ?? ''));
  });
});

// Fails if a package over the server's limit is sent on as a review, or the refusal isn't shown.
// The facade refuses it before reading the file (crates/opencord-mobile's
// Fails if the picker's copy of the package stays in the cache after it was sent or refused.
it('the picked copy is deleted once sent or refused', async () => {
  await seed();
  const removed = jest.spyOn(File.prototype, 'delete');
  await upload('dice.zip');
  expect(removed).toHaveBeenCalledTimes(1);
  removed.mockClear();
  const failing = await uploadPackage(NIGHT_OWLS, '/cache/big-one.zip');
  expect('error' in failing).toBe(true);
  expect(removed).toHaveBeenCalledTimes(1);
  removed.mockRestore();
});

// a_package_is_read_from_its_path covers the reading); the phone shows its words.
it('a big file is refused before reading', async () => {
  await seed();
  await draw(<PluginsPage serverKey={NIGHT_OWLS} />);
  await flush();
  picks('big-plugin.zip');
  await act(async () => headerButton().onPress());
  await flush();
  expect(callsOf('uploadPluginPackageFile')).toEqual([[NIGHT_OWLS, '/cache/big-plugin.zip']]);
  expect(screen.getByText(BIG)).toBeTruthy();
  expect(storedReviews()).toEqual([]);
  expect(await core.fetchPluginReviews(NIGHT_OWLS)).toEqual([]);
  expect(router.push).not.toHaveBeenCalled();
  expect(screen.queryByText('Inspecting plugin package...')).toBeNull();
});

// Fails if the list says nothing while the package is read and inspected.
it('the list says it is inspecting the package', async () => {
  await seed();
  await draw(<PluginsPage serverKey={NIGHT_OWLS} />);
  await flush();
  let fail: (error: unknown) => void = () => {};
  const upload = jest.spyOn(core, 'uploadPluginPackageFile').mockReturnValueOnce(new Promise((_resolve, reject) => (fail = reject)));
  picks('dice.zip');
  await act(async () => headerButton().onPress());
  await flush();
  expect(upload).toHaveBeenCalledWith(NIGHT_OWLS, '/cache/dice.zip');
  expect(screen.getByText('Inspecting plugin package...')).toBeTruthy();
  expect(headerButton().disabled).toBe(true);
  await act(async () => fail(new Error('gone')));
  await flush();
  expect(screen.queryByText('Inspecting plugin package...')).toBeNull();
  expect(screen.getByText('Something went wrong.')).toBeTruthy();
  expect(router.push).not.toHaveBeenCalled();
});

// Fails if a cancelled pick sends anything.
it('a cancelled pick uploads nothing', async () => {
  await seed();
  await draw(<PluginsPage serverKey={NIGHT_OWLS} />);
  await flush();
  await act(async () => headerButton().onPress());
  await flush();
  expect(callsOf('uploadPluginPackageFile')).toHaveLength(0);
  expect(DocumentPicker.getDocumentAsync).toHaveBeenCalledWith(expect.objectContaining({ type: '*/*', copyToCacheDirectory: true }));
});

// Fails if the page left while the package was inspected leaves its review on the server.
it('a review that comes back after the page left is discarded', async () => {
  await seed();
  const page = await draw(<PluginsPage serverKey={NIGHT_OWLS} />);
  await flush();
  let finish: (review: PluginReviewRecord) => void = () => {};
  jest.spyOn(core, 'uploadPluginPackageFile').mockReturnValueOnce(new Promise((resolve) => (finish = resolve)));
  picks('dice.zip');
  await act(async () => headerButton().onPress());
  await flush();
  await page.unmount();
  const review = await core.plugins.uploadPluginPackageFile(NIGHT_OWLS, '/cache/dice.zip');
  await act(async () => finish(review));
  await flush();
  expect(callsOf('discardPluginReview')).toEqual([[NIGHT_OWLS, review.reviewId]]);
  expect(router.push).not.toHaveBeenCalled();
});
