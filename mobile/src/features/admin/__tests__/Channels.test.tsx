// A server's Channels pages (phone P4, Task 7): the list with its drag, the
// editor of one channel, and making a new one.
import { act, cleanup, fireEvent, render, screen } from '@testing-library/react-native';
import { router } from 'expo-router';
import type { ReactElement } from 'react';
import { GestureHandlerRootView, State } from 'react-native-gesture-handler';
import { fireGestureHandler, getByGestureTestId } from 'react-native-gesture-handler/jest-utils';
import { ChannelKind, ConnectionRecord, MobileError, MobileEvent, type ChannelRecord, type ServerAccess } from '@opencord/core-native';

import { setErrorShower, startEventLoop, type EventLoop } from '@/core';
import type { FakeCore } from '@/core/fake/FakeCore';
import { CHANNELS, emptyServerAccess, NIGHT_OWLS, snapshot } from '@/core/fake/world';
import { LOST_ACCESS, openPageKey, serverSheetRows, useOpenPageGuard } from '@/features/serverMenu/serverRows';
import { moveChannel } from '@/state/actions/channels';
import { planDrop } from '../channelOrder';
import { toast } from '@/state/actions/ui';
import { onEvents, useAppStore } from '@/state/store';
import { freshStore, settle } from '@/test/store';
import { confirm, type ConfirmOptions } from '@/ui';

import { CHANNEL_ROW_HEIGHT, channelRoute, CREATE_ACTIONS, ChannelsPage, newChannelRoute, NO_CHANNELS } from '../ChannelsPage';
import { BITRATE_FOOTER, ChannelEditorPage, NAME_REQUIRED, userLimitLabel } from '../ChannelEditorPage';
import { CreateChannelPage } from '../CreateChannelPage';
import { GONE } from '../RolePage';

jest.mock('@/ui', () => ({
  ...jest.requireActual('@/ui'),
  confirm: jest.fn(),
}));

// One navigation object, so a test reads what the page last put in its header.
const mockNavigation = { setOptions: jest.fn(), addListener: jest.fn(() => () => {}) };
jest.mock('expo-router', () => ({
  router: { push: jest.fn(), back: jest.fn(), replace: jest.fn(), dismissTo: jest.fn(), canGoBack: jest.fn(() => true) },
  useNavigation: () => mockNavigation,
}));

const { general, musicRequests, textCategory, offTopic, voiceCategory, lounge } = CHANNELS;

let core: FakeCore;
let loop: EventLoop;

const draw = (element: ReactElement) => render(<GestureHandlerRootView style={{ flex: 1 }}>{element}</GestureHandlerRootView>);

async function flush() {
  await act(async () => {
    await settle();
  });
}

async function seed(overrides: { serverAccess?: ServerAccess } = {}) {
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

function storeChannel(id: string): ChannelRecord | undefined {
  return useAppStore.getState().servers[NIGHT_OWLS]?.snapshot?.channels.find((channel) => channel.id === id);
}

const toasts = () => useAppStore.getState().toasts.map((entry) => entry.text);

function switchState(label: string): boolean | undefined {
  return screen.getByRole('switch', { name: label }).props.accessibilityState?.checked;
}

/** The header's right side as the page last set it. */
function headerRight(): ReactElement<{ enabled?: boolean; onPress?: () => void; onAction?: (id: string) => void }> {
  const options: { headerRight: () => ReactElement<{ enabled?: boolean; onPress?: () => void; onAction?: (id: string) => void }> } = mockNavigation.setOptions.mock.calls.at(-1)?.[0];
  return options.headerRight();
}

async function pressSave() {
  await act(async () => headerRight().props.onPress?.());
  await flush();
}

/** Drags the channel's handle by `rows` rows (negative: up), through several moves, and lifts. */
async function drag(channelId: string, rows: number) {
  const dy = rows * CHANNEL_ROW_HEIGHT;
  await act(async () =>
    fireGestureHandler(getByGestureTestId(`drag-${channelId}`), [
      { state: State.BEGAN, translationY: 0 },
      { state: State.ACTIVE, translationY: dy / 4 },
      { translationY: dy / 2 },
      { translationY: dy },
      { state: State.END, translationY: dy },
    ]),
  );
  await flush();
}

const openList = () => draw(<ChannelsPage serverKey={NIGHT_OWLS} />);
const openEditor = (channelId: string) => draw(<ChannelEditorPage serverKey={NIGHT_OWLS} channelId={channelId} />);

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

// Fails if Channels isn't a row of the server sheet for someone with Manage
// channels, or its pages aren't under it (so losing the permission closes them).
it('the server sheet opens Channels, and its pages are under it', async () => {
  await seed();
  const rows = serverSheetRows(useAppStore.getState().servers[NIGHT_OWLS]?.snapshot);
  expect(rows?.find((row) => row.key === 'channels')?.page.label).toBe('Channels');
  for (const path of [channelRoute(NIGHT_OWLS, general), newChannelRoute(NIGHT_OWLS, 'channel'), `/server/${NIGHT_OWLS}/settings/channels/${general}/permissions`]) {
    expect(openPageKey(NIGHT_OWLS, String(path).split('?')[0] ?? '')).toBe('channels');
  }
  const without = serverSheetRows({ ...snapshot(NIGHT_OWLS), serverAccess: { ...emptyServerAccess(), manageServer: true } });
  expect(without?.some((row) => row.key === 'channels')).toBe(false);
});

describe('the list', () => {
  // Fails if the list isn't loose channels first, then each category with its channels.
  it('lists every channel and category as the channel list draws them', async () => {
    await seed();
    await openList();
    expect(screen.getAllByLabelText(/^Move /).map((handle) => handle.props.accessibilityLabel)).toEqual([
      'Move general',
      'Move music-requests',
      'Move Text',
      'Move off-topic',
      'Move help-desk',
      'Move old-board',
      'Move Voice',
      'Move Lounge',
      'Move Quiet room',
    ]);
    expect(screen.getByLabelText('Text category')).toBeTruthy();
    expect(screen.getByLabelText('Quiet room')).toBeTruthy();
  });

  // Fails if a tap doesn't open the channel's editor.
  it('a tap opens the editor', async () => {
    await seed();
    await openList();
    await fireEvent.press(screen.getByLabelText('off-topic'));
    expect(router.push).toHaveBeenCalledWith(channelRoute(NIGHT_OWLS, offTopic));
  });

  // Fails if the header's + isn't a menu with Create channel and Create category going to the right page.
  it('the + in the header makes a channel or a category', async () => {
    await seed();
    await openList();
    const menu = headerRight();
    expect(menu.props.onAction).toBeDefined();
    expect(CREATE_ACTIONS.map((action) => action.title)).toEqual(['Create channel', 'Create category']);
    menu.props.onAction?.('channel');
    menu.props.onAction?.('category');
    expect((router.push as jest.Mock).mock.calls).toEqual([[newChannelRoute(NIGHT_OWLS, 'channel')], [newChannelRoute(NIGHT_OWLS, 'category')]]);
  });

  // Fails if an empty server doesn't say so, or hides how to make the first channel.
  it('says so when there are no channels', async () => {
    await seed();
    await remotely(async () => {
      for (const id of [lounge, CHANNELS.quiet, voiceCategory, offTopic, CHANNELS.helpDesk, CHANNELS.oldBoard, textCategory, general, musicRequests]) await core.deleteChannel(NIGHT_OWLS, id);
    });
    await openList();
    expect(screen.getByText(NO_CHANNELS)).toBeTruthy();
    await fireEvent.press(screen.getByText('Create channel'));
    expect(router.push).toHaveBeenCalledWith(newChannelRoute(NIGHT_OWLS, 'channel'));
  });

  // Fails if a drop under another category doesn't move the channel there first
  // and then send every channel's position, or sends them without waiting.
  it('a drop sends the list as it is now', async () => {
    await seed();
    await openList();
    // general (row 0) down three rows: right after off-topic, under Text.
    await drag(general, 3);
    const calls = core.calls.filter((call) => call.method === 'updateChannel' || call.method === 'reorderChannels');
    expect(calls.map((call) => call.method)).toEqual(['updateChannel', 'reorderChannels']);
    expect(calls[0]?.args).toEqual([NIGHT_OWLS, general, { parentId: textCategory }]);
    expect(calls[1]?.args).toEqual([
      NIGHT_OWLS,
      [
        { channelId: musicRequests, position: 0 },
        { channelId: textCategory, position: 0 },
        { channelId: offTopic, position: 0 },
        { channelId: general, position: 1 },
        { channelId: CHANNELS.helpDesk, position: 2 },
        { channelId: CHANNELS.oldBoard, position: 3 },
        { channelId: voiceCategory, position: 1 },
        { channelId: lounge, position: 0 },
        { channelId: CHANNELS.quiet, position: 1 },
      ],
    ]);
    expect(storeChannel(general)?.parentId).toBe(textCategory);
    expect(toasts()).toEqual([]);
  });

  // Fails if a channel dragged above every category isn't sent with parent "0".
  it('a drop above every category takes the channel out of its category', async () => {
    await seed();
    await openList();
    await drag(offTopic, -3);
    expect(callsOf('updateChannel')).toEqual([[NIGHT_OWLS, offTopic, { parentId: '0' }]]);
    expect(storeChannel(offTopic)?.parentId).toBeUndefined();
  });

  // Fails if a reorder within one category is sent as a parent change.
  it('a drop within a category sends positions only', async () => {
    await seed();
    await openList();
    await drag(CHANNELS.helpDesk, 1);
    expect(callsOf('updateChannel')).toEqual([]);
    expect(callsOf('reorderChannels')).toHaveLength(1);
  });

  // Fails if a drop that lands where it started sends anything.
  it('a drop where it started sends nothing', async () => {
    await seed();
    await openList();
    await drag(general, 0);
    expect(core.calls.filter((call) => call.method === 'updateChannel' || call.method === 'reorderChannels')).toEqual([]);
  });

  // Fails if the list doesn't show the new order before the server answers, or doesn't go back when it refuses.
  it('shows the new order while it is sent, and puts the list back when the server refuses', async () => {
    await seed();
    await openList();
    core.failNext('reorderChannels', new MobileError.Server({ code: 'permission_denied', message: 'missing permission: manage channels', retryAfterMs: undefined }));
    await drag(musicRequests, -1);
    expect(toasts()).toEqual(['missing permission: manage channels']);
    expect(screen.getAllByLabelText(/^Move /).map((handle) => handle.props.accessibilityLabel).slice(0, 2)).toEqual(['Move general', 'Move music-requests']);
  });

  // Fails if a category doesn't move with its channels, or lands inside another category.
  it('a category moves as a block', async () => {
    await seed();
    await openList();
    await drag(voiceCategory, -6);
    expect(callsOf('updateChannel')).toEqual([]);
    const sent = callsOf('reorderChannels')[0]?.[1] as { channelId: string; position: number }[];
    expect(sent.find((entry) => entry.channelId === voiceCategory)?.position).toBe(0);
    expect(sent.find((entry) => entry.channelId === textCategory)?.position).toBe(1);
    expect(sent.find((entry) => entry.channelId === lounge)?.position).toBe(0);
  });
});

describe('a drop is worked out when it is sent', () => {
  /** What the page works out from the list it shows when a finger lifts. */
  function dropOf(channelId: string, to: number) {
    const plan = planDrop(useAppStore.getState().servers[NIGHT_OWLS]?.snapshot?.channels ?? [], channelId, to);
    if (!plan) throw new Error(`dropping ${channelId} at ${to} was no plan`);
    return plan;
  }

  // Fails if a channel deleted since the list was drawn is still sent (the server would refuse the whole drop).
  it('a channel deleted mid-drag is not sent', async () => {
    await seed();
    const drop = dropOf(general, 3);
    await remotely(() => core.deleteChannel(NIGHT_OWLS, musicRequests));
    await moveChannel(NIGHT_OWLS, general, drop);
    const sent = callsOf('reorderChannels')[0]?.[1] as { channelId: string }[];
    expect(sent.map((entry) => entry.channelId)).not.toContain(musicRequests);
    expect(sent.map((entry) => entry.channelId)).toContain(general);
  });

  // Fails if a drop is applied by its index to a list that changed since: the channel then lands under another category than the one chosen.
  it('a channel lands where it was dropped when the list changed meanwhile', async () => {
    await seed();
    // Lounge (in Voice) dropped between music-requests and the Text category: loose.
    const drop = dropOf(lounge, 2);
    expect(drop.parentId).toBeUndefined();
    // general, the row above, is deleted before the drop is sent: the same index would now be under Text.
    await remotely(() => core.deleteChannel(NIGHT_OWLS, general));
    await moveChannel(NIGHT_OWLS, lounge, drop);
    expect(callsOf('updateChannel')).toEqual([[NIGHT_OWLS, lounge, { parentId: '0' }]]);
    expect(storeChannel(lounge)?.parentId).toBeUndefined();
    const sent = callsOf('reorderChannels')[0]?.[1] as { channelId: string; position: number }[];
    expect(sent.map((entry) => entry.channelId)).not.toContain(general);
    // Loose channels in order: music-requests, then lounge.
    expect(sent.find((entry) => entry.channelId === musicRequests)?.position).toBe(0);
    expect(sent.find((entry) => entry.channelId === lounge)?.position).toBe(1);
  });

  // Fails if a drop under a category that is deleted before it is sent goes under another category instead of out of every one.
  it('a drop under a category that is gone takes the channel out of every category', async () => {
    await seed();
    const drop = dropOf(general, 3);
    expect(drop.parentId).toBe(textCategory);
    await remotely(() => core.deleteChannel(NIGHT_OWLS, textCategory));
    await moveChannel(NIGHT_OWLS, general, drop);
    expect(storeChannel(general)?.parentId).toBeUndefined();
  });

  // Fails if a channel deleted while the parent change is on its way is still
  // sent with the positions (the server would refuse the whole list).
  it('a channel deleted while the parent change is on its way is not sent', async () => {
    await seed();
    const update = core.updateChannel.bind(core);
    jest.spyOn(core, 'updateChannel').mockImplementationOnce(async (...args) => {
      await update(...args);
      await core.deleteChannel(NIGHT_OWLS, musicRequests);
      await settle();
    });
    await moveChannel(NIGHT_OWLS, general, dropOf(general, 3));
    expect(storeChannel(musicRequests)).toBeUndefined();
    const sent = callsOf('reorderChannels')[0]?.[1] as { channelId: string }[];
    expect(sent.map((entry) => entry.channelId)).not.toContain(musicRequests);
    expect(sent.map((entry) => entry.channelId)).toContain(general);
  });

  // Fails if a channel added since the list was drawn is left out, or put before the channels already in its category.
  it('a channel added mid-drag is in the list, after its siblings', async () => {
    await seed();
    const drop = dropOf(general, 3);
    let added = '';
    await remotely(async () => {
      added = (await core.createChannel(NIGHT_OWLS, ChannelKind.Text, 'added', undefined, textCategory)).id;
    });
    await moveChannel(NIGHT_OWLS, general, drop);
    const sent = callsOf('reorderChannels')[0]?.[1] as { channelId: string; position: number }[];
    // off-topic 0, general 1, help-desk 2, old-board 3, then the new one.
    expect(sent.find((entry) => entry.channelId === added)?.position).toBe(4);
  });

  // Fails if a second drop is worked out from the list as it was drawn, not as the first left it.
  it('two drops in a row each start from the one before', async () => {
    await seed();
    const first = dropOf(general, 3);
    const second = dropOf(musicRequests, 3);
    await act(async () => {
      await Promise.all([moveChannel(NIGHT_OWLS, general, first), moveChannel(NIGHT_OWLS, musicRequests, second)]);
    });
    await flush();
    const lists = callsOf('reorderChannels').map((args) => args[1] as { channelId: string; position: number }[]);
    expect(lists).toHaveLength(2);
    expect(lists[1]?.find((entry) => entry.channelId === general)?.position).toBeDefined();
    expect(storeChannel(general)?.parentId).toBe(textCategory);
    expect(storeChannel(musicRequests)?.parentId).toBe(textCategory);
  });
});

describe('the editor', () => {
  // Fails if a text channel's name isn't kebab-cased as typed, or Save sends anything but what changed.
  it('saves a changed name and topic with Save, and only those', async () => {
    await seed();
    await openEditor(general);
    expect(headerRight().props.enabled).toBe(false);
    await fireEvent.changeText(screen.getByLabelText('Channel name'), 'Release Notes!');
    expect(screen.getByLabelText('Channel name').props.value).toBe('release-notes');
    await fireEvent.changeText(screen.getByLabelText('Channel topic'), '  All the news ');
    expect(headerRight().props.enabled).toBe(true);
    await pressSave();
    expect(callsOf('updateChannel')).toEqual([[NIGHT_OWLS, general, { name: 'release-notes', topic: 'All the news' }]]);
    expect(storeChannel(general)).toMatchObject({ name: 'release-notes', topic: 'All the news' });
    expect(headerRight().props.enabled).toBe(false);
  });

  // Fails if an empty name is sent, or its sentence isn't the desktop's.
  it('the channel needs a name', async () => {
    await seed();
    await openEditor(general);
    await fireEvent.changeText(screen.getByLabelText('Channel name'), '  !! ');
    expect(screen.getByText(NAME_REQUIRED)).toBeTruthy();
    await pressSave();
    expect(callsOf('updateChannel')).toEqual([]);
    expect(toasts()).toEqual([NAME_REQUIRED]);
  });

  // Fails if a category has a topic, a category field or voice fields.
  it('a category shows its name only', async () => {
    await seed();
    await openEditor(textCategory);
    expect(screen.getByLabelText('Category name')).toBeTruthy();
    expect(screen.queryByLabelText('Channel topic')).toBeNull();
    expect(screen.queryByLabelText('Bitrate')).toBeNull();
    expect(screen.queryByTestId('settings-choice-Category')).toBeNull();
    expect(screen.getByText('Delete category')).toBeTruthy();
  });

  // Fails if a text channel has the voice fields.
  it('a text channel shows no voice fields', async () => {
    await seed();
    await openEditor(general);
    expect(screen.queryByLabelText('Bitrate')).toBeNull();
    expect(screen.getByText('Delete channel')).toBeTruthy();
  });

  // Fails if a voice channel's slider, switch or category don't each save their own field on touch.
  it('each control does what it shows', async () => {
    await seed();
    await openEditor(lounge);
    expect(screen.getByText('64 kbps')).toBeTruthy();
    expect(screen.getByText('No limit')).toBeTruthy();
    expect(screen.getByText(BITRATE_FOOTER(96))).toBeTruthy();
    expect(switchState('Text chat in this channel')).toBe(true);

    await fireEvent(screen.getByLabelText('Bitrate'), 'change', 88);
    await flush();
    await fireEvent(screen.getByLabelText('User limit'), 'change', 5);
    await flush();
    await fireEvent.press(screen.getByRole('switch', { name: 'Text chat in this channel' }));
    await flush();
    await fireEvent(screen.getByTestId('settings-choice-Category'), 'action', textCategory);
    await flush();
    expect(callsOf('updateChannel')).toEqual([
      [NIGHT_OWLS, lounge, { bitrate: 88_000 }],
      [NIGHT_OWLS, lounge, { userLimit: 5 }],
      [NIGHT_OWLS, lounge, { textInVoice: false }],
      [NIGHT_OWLS, lounge, { parentId: textCategory }],
    ]);
    expect(storeChannel(lounge)).toMatchObject({ bitrate: 88_000, userLimit: 5, textInVoice: false, parentId: textCategory });
    expect(screen.getByText('5 people')).toBeTruthy();
    await fireEvent(screen.getByTestId('settings-choice-Category'), 'action', '0');
    await flush();
    expect(callsOf('updateChannel')[4]).toEqual([NIGHT_OWLS, lounge, { parentId: '0' }]);
    expect(userLimitLabel(1)).toBe('1 person');
  });

  // Fails if a refused touch leaves the control where it was put, or hides the server's words.
  it('a refusal puts the value back', async () => {
    await seed();
    await openEditor(lounge);
    core.failNext('updateChannel', new MobileError.Server({ code: 'permission_denied', message: 'missing permission: manage channels', retryAfterMs: undefined }));
    await fireEvent.press(screen.getByRole('switch', { name: 'Text chat in this channel' }));
    await flush();
    expect(toasts()).toEqual(['missing permission: manage channels']);
    expect(switchState('Text chat in this channel')).toBe(true);
    expect(storeChannel(lounge)?.textInVoice).toBe(true);
  });

  // Fails if someone else's change to the channel drops what the user is typing, or isn't shown in a field they haven't touched.
  it('a remote change keeps the local edit', async () => {
    await seed();
    await openEditor(general);
    await fireEvent.changeText(screen.getByLabelText('Channel name'), 'my-edit');
    await remotely(() => core.updateChannel(NIGHT_OWLS, general, { topic: 'Changed elsewhere' }));
    expect(screen.getByLabelText('Channel name').props.value).toBe('my-edit');
    expect(screen.getByLabelText('Channel topic').props.value).toBe('Changed elsewhere');
    await pressSave();
    // Only the name: the topic was never the user's change.
    expect(callsOf('updateChannel')).toEqual([[NIGHT_OWLS, general, { name: 'my-edit' }]]);
  });

  // Fails if a channel deleted by someone else leaves its page open on nothing.
  it('a channel deleted elsewhere closes its page', async () => {
    await seed();
    await openEditor(general);
    await remotely(() => core.deleteChannel(NIGHT_OWLS, general));
    expect(toasts()).toEqual([GONE]);
    expect(router.back).toHaveBeenCalledTimes(1);
  });

  // Fails if a delete doesn't ask first with the desktop's words, or asks and then does it anyway.
  it('delete asks first', async () => {
    await seed();
    await openEditor(general);
    await fireEvent.press(screen.getByText('Delete channel'));
    expect(confirm).toHaveBeenCalledTimes(1);
    const options = (confirm as jest.Mock).mock.calls[0]?.[0] as ConfirmOptions;
    expect(options).toMatchObject({ title: 'Delete #general?', message: 'This deletes #general and its messages for everyone.', confirmTitle: 'Delete channel', destructive: true });
    expect(callsOf('deleteChannel')).toEqual([]);
    await act(async () => options.onConfirm());
    await flush();
    expect(callsOf('deleteChannel')).toEqual([[NIGHT_OWLS, general]]);
    expect(router.back).toHaveBeenCalledTimes(1);
    expect(toasts()).toEqual([]);
  });

  // Fails if deleting a category doesn't say its channels stay.
  it('deleting a category says its channels stay', async () => {
    await seed();
    await openEditor(textCategory);
    await fireEvent.press(screen.getByText('Delete category'));
    expect((confirm as jest.Mock).mock.calls[0]?.[0]).toMatchObject({
      title: 'Delete the Text category?',
      message: 'Its channels stay, outside any category.',
      confirmTitle: 'Delete category',
    });
  });

  // Fails if a refused delete still goes back, or leaves the page thinking it deleted.
  it('a refused delete stays and says why', async () => {
    await seed();
    await openEditor(general);
    await fireEvent.press(screen.getByText('Delete channel'));
    core.failNext('deleteChannel', new MobileError.Server({ code: 'permission_denied', message: 'missing permission: manage channels', retryAfterMs: undefined }));
    await act(async () => (confirm as jest.Mock).mock.calls[0]?.[0].onConfirm());
    await flush();
    expect(router.back).not.toHaveBeenCalled();
    expect(toasts()).toEqual(['missing permission: manage channels']);
  });

  // Fails if Permissions doesn't open the channel's permissions page.
  it('Permissions opens the channel permissions', async () => {
    await seed();
    await openEditor(general);
    await fireEvent.press(screen.getByLabelText('Permissions'));
    expect(router.push).toHaveBeenCalledWith(`/server/${NIGHT_OWLS}/settings/channels/${general}/permissions`);
  });

  // Fails if losing Manage channels leaves the editor open, or an unsaved edit is sent after it closes.
  it('losing manage channels closes the editor', async () => {
    await seed();
    function Open() {
      useOpenPageGuard(NIGHT_OWLS, String(channelRoute(NIGHT_OWLS, general)));
      return <ChannelEditorPage serverKey={NIGHT_OWLS} channelId={general} />;
    }
    await draw(<Open />);
    await fireEvent.changeText(screen.getByLabelText('Channel name'), 'unsaved');
    const base = snapshot(NIGHT_OWLS);
    await act(async () => {
      onEvents([new MobileEvent.AccessChanged({ serverKey: NIGHT_OWLS, access: base.access, serverAccess: { ...base.serverAccess, manageChannels: false, manageServer: true } })]);
    });
    await flush();
    expect(toasts()).toEqual([LOST_ACCESS]);
    expect(router.dismissTo).toHaveBeenCalledWith(`/server/${NIGHT_OWLS}/settings`);
    // Closed with the edit unsent.
    expect(callsOf('updateChannel')).toEqual([]);
  });
});

describe('making a channel', () => {
  const create = async (kind: 'channel' | 'category') => draw(<CreateChannelPage serverKey={NIGHT_OWLS} kind={kind} />);

  // Fails if the kind, the cleaned name, the topic or the category isn't what is sent, or Create goes back before the server said yes.
  it('create sends kind, name and parent', async () => {
    await seed();
    await create('channel');
    expect(screen.getByText('Create channel')).toBeTruthy();
    await fireEvent.changeText(screen.getByLabelText('Channel name'), ' Release Notes! ');
    // As typed, the way the desktop's field does: a space is a dash so the next word can follow; the dashes at the ends go when it is sent.
    expect(screen.getByLabelText('Channel name').props.value).toBe('-release-notes-');
    await fireEvent.changeText(screen.getByLabelText('Channel topic'), ' News ');
    await fireEvent(screen.getByTestId('settings-choice-Category'), 'action', textCategory);
    await fireEvent.press(screen.getByText('Create channel'));
    await flush();
    expect(callsOf('createChannel')).toEqual([[NIGHT_OWLS, ChannelKind.Text, 'release-notes', 'News', textCategory]]);
    expect(router.back).toHaveBeenCalledTimes(1);
    expect(useAppStore.getState().servers[NIGHT_OWLS]?.snapshot?.channels.some((channel) => channel.name === 'release-notes' && channel.parentId === textCategory)).toBe(true);
  });

  // Fails if a voice channel keeps the text rules, sends a topic, or "No category" isn't no parent.
  it('a voice channel keeps its name as typed, has no topic, and no category is no parent', async () => {
    await seed();
    await create('channel');
    await fireEvent.press(screen.getByLabelText('Voice'));
    expect(screen.queryByLabelText('Channel topic')).toBeNull();
    await fireEvent.changeText(screen.getByLabelText('Channel name'), 'Game Night');
    await fireEvent.press(screen.getByText('Create channel'));
    await flush();
    expect(callsOf('createChannel')).toEqual([[NIGHT_OWLS, ChannelKind.Voice, 'Game Night', undefined, undefined]]);
  });

  // Fails if a category is made with a parent, a topic or the channel's words.
  it('a category has a name only', async () => {
    await seed();
    await create('category');
    expect(screen.queryByLabelText('Channel topic')).toBeNull();
    expect(screen.queryByTestId('settings-choice-Category')).toBeNull();
    await fireEvent.changeText(screen.getByLabelText('Category name'), 'Games');
    await fireEvent.press(screen.getByText('Create category'));
    await flush();
    expect(callsOf('createChannel')).toEqual([[NIGHT_OWLS, ChannelKind.Category, 'Games', undefined, undefined]]);
  });

  // Fails if a plugin's channel type isn't offered, or choosing it makes a text channel instead of going through the plugin.
  it('a plugin channel type creates through the plugin', async () => {
    await seed();
    await create('channel');
    // The fake world's Night Owls has one type: Tickets.
    expect(screen.getByText('Tickets')).toBeTruthy();
    await fireEvent.press(screen.getByText('Tickets'));
    // A plugin channel has no topic.
    expect(screen.queryByLabelText('Channel topic')).toBeNull();
    await fireEvent.changeText(screen.getByLabelText('Channel name'), 'Help Desk 2');
    await fireEvent.press(screen.getByText('Create channel'));
    await flush();
    expect(callsOf('createChannel')).toEqual([]);
    expect(callsOf('createPluginChannel')).toEqual([[NIGHT_OWLS, 'tickets', 'tickets', 'help-desk-2', undefined, undefined]]);
    expect(router.back).toHaveBeenCalledTimes(1);
    expect(useAppStore.getState().servers[NIGHT_OWLS]?.snapshot?.channels.some((channel) => channel.name === 'help-desk-2' && channel.kind === ChannelKind.Plugin)).toBe(true);
  });

  // Fails if choosing Text again after a plugin type still sends the plugin's call.
  it('choosing Text again drops the plugin type', async () => {
    await seed();
    await create('channel');
    await fireEvent.press(screen.getByText('Tickets'));
    await fireEvent.press(screen.getByText('Text'));
    await fireEvent.changeText(screen.getByLabelText('Channel name'), 'plain');
    await fireEvent.press(screen.getByText('Create channel'));
    await flush();
    expect(callsOf('createPluginChannel')).toEqual([]);
    expect(callsOf('createChannel')).toHaveLength(1);
  });

  // Fails if Create can be pressed with no name, or a refusal closes the form.
  it('Create needs a name, and a refusal stays on the form', async () => {
    await seed();
    await create('channel');
    await fireEvent.press(screen.getByText('Create channel'));
    expect(callsOf('createChannel')).toEqual([]);
    await fireEvent.changeText(screen.getByLabelText('Channel name'), 'ok');
    core.failNext('createChannel', new MobileError.Server({ code: 'permission_denied', message: 'missing permission: manage channels', retryAfterMs: undefined }));
    await fireEvent.press(screen.getByText('Create channel'));
    await flush();
    expect(toasts()).toEqual(['missing permission: manage channels']);
    expect(router.back).not.toHaveBeenCalled();
    expect(screen.getByLabelText('Channel name').props.value).toBe('ok');
  });
});
