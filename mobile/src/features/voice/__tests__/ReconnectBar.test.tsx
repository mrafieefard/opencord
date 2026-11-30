// Getting back into a dropped call (phone P5, Task 7): the desktop's three
// causes in its words, offered once; a deliberate leave offers nothing.
import { act, cleanup, fireEvent, render, screen } from '@testing-library/react-native';
import { ConnectionRecord, MobileEvent } from '@opencord/core-native';

import type { FakeCore } from '@/core/fake/FakeCore';
import { CHANNELS, NIGHT_OWLS, SELF_ID, snapshot } from '@/core/fake/world';
import { LAST_CALL_KEY, dismissReconnect, offerClosedCall, reconnect, watchLastCall } from '@/state/actions/rejoin';
import { leaveVoice } from '@/state/actions/voice';
import { onEvents, useAppStore } from '@/state/store';
import { freshStore, settle } from '@/test/store';

import { ReconnectBar } from '../ReconnectBar';

jest.mock('expo-router', () => ({ router: { back: jest.fn(), push: jest.fn() } }));
jest.mock('expo-haptics', () => ({ impactAsync: jest.fn(), ImpactFeedbackStyle: { Medium: 'medium' } }));

let core: FakeCore;
let unwatch: () => void;

const mine = (channelId: string | undefined, thisDevice = true) =>
  new MobileEvent.VoiceStateChanged({
    serverKey: NIGHT_OWLS,
    state: { userId: SELF_ID, channelId, thisDevice, selfMute: false, selfDeaf: false, serverMute: false, serverDeaf: false },
  });

async function ready() {
  onEvents([new MobileEvent.Connection({ serverKey: NIGHT_OWLS, state: new ConnectionRecord.Connected() }), new MobileEvent.Ready({ snapshot: snapshot(NIGHT_OWLS) })]);
  await act(async () => {
    await settle();
  });
}
const calls = (method: string) => core.calls.filter((call) => call.method === method).map((call) => call.args);
const drop = () => useAppStore.getState().reconnect;

beforeEach(() => {
  core = freshStore();
  unwatch = watchLastCall();
});
afterEach(async () => {
  unwatch();
  await cleanup();
});

describe('the reconnect bar', () => {
  // Fails if a call the app closed in is not offered, offered in other words, or offered again at the next start.
  it('a call cut by the app closing offers reconnect once', async () => {
    await ready();
    core.settingsSet(LAST_CALL_KEY, JSON.stringify({ serverKey: NIGHT_OWLS, channelId: CHANNELS.lounge }));
    offerClosedCall();
    expect(drop()).toMatchObject({ serverKey: NIGHT_OWLS, channelId: CHANNELS.lounge, reason: 'closed' });
    expect(core.settingsGet(LAST_CALL_KEY)).toBeUndefined();
    await render(<ReconnectBar />);
    expect(screen.getByText('Opencord closed while you were in Lounge.')).toBeTruthy();
    // The next start finds nothing to offer.
    dismissReconnect();
    offerClosedCall();
    expect(drop()).toBeNull();
    await render(<ReconnectBar />);
    expect(screen.queryByText('Reconnect')).toBeNull();
  });

  // Fails if Reconnect doesn't join the call, or Dismiss doesn't forget it.
  it('Reconnect joins the call; Dismiss forgets it', async () => {
    await ready();
    core.settingsSet(LAST_CALL_KEY, JSON.stringify({ serverKey: NIGHT_OWLS, channelId: CHANNELS.lounge }));
    offerClosedCall();
    await render(<ReconnectBar />);
    await fireEvent.press(screen.getByText('Reconnect'));
    await act(async () => {
      await settle();
    });
    expect(calls('voiceJoin')).toEqual([[NIGHT_OWLS, CHANNELS.lounge]]);
    // In the call again (the event the core sends): the offer is gone.
    await act(async () => onEvents([mine(CHANNELS.lounge)]));
    expect(drop()).toBeNull();
    expect(screen.queryByText('Reconnect')).toBeNull();
  });

  it('Dismiss forgets the offer', async () => {
    await ready();
    core.settingsSet(LAST_CALL_KEY, JSON.stringify({ serverKey: NIGHT_OWLS, channelId: CHANNELS.lounge }));
    offerClosedCall();
    await render(<ReconnectBar />);
    await fireEvent.press(screen.getByLabelText('Dismiss'));
    expect(drop()).toBeNull();
    expect(screen.queryByText('Reconnect')).toBeNull();
    expect(calls('voiceJoin')).toEqual([]);
  });

  // Fails if leaving on purpose leaves the call to be offered at the next start, or shows a bar.
  it('a deliberate leave offers nothing', async () => {
    await ready();
    onEvents([mine(CHANNELS.lounge)]);
    expect(JSON.parse(core.settingsGet(LAST_CALL_KEY) ?? 'null')).toEqual({ serverKey: NIGHT_OWLS, channelId: CHANNELS.lounge });
    await act(async () => {
      await leaveVoice();
    });
    onEvents([mine(undefined)]);
    expect(core.settingsGet(LAST_CALL_KEY)).toBeUndefined();
    offerClosedCall();
    expect(drop()).toBeNull();
    await render(<ReconnectBar />);
    expect(screen.queryByText('Reconnect')).toBeNull();
  });

  // Fails if a refused rejoin hides the server's reason, or shows one when there is none.
  it("a rejoin failure shows the core's message", async () => {
    await ready();
    onEvents([mine(CHANNELS.lounge)]);
    onEvents([new MobileEvent.VoiceRejoinFailed({ serverKey: NIGHT_OWLS, channelId: CHANNELS.lounge, message: 'channel is full' }), mine(undefined)]);
    await render(<ReconnectBar />);
    expect(screen.getByText("Couldn't get back into Lounge: channel is full")).toBeTruthy();
    onEvents([new MobileEvent.VoiceRejoinFailed({ serverKey: NIGHT_OWLS, channelId: CHANNELS.lounge, message: '' })]);
    await act(async () => {
      await settle();
    });
    expect(screen.getByText("Couldn't get back into Lounge.")).toBeTruthy();
  });

  // Fails if a call another device took over is not dropped here and offered back: the core sends only the user's state with thisDevice false.
  it('a call moved to another device ends here and offers it back', async () => {
    await ready();
    onEvents([mine(CHANNELS.lounge)]);
    await render(<ReconnectBar />);
    expect(screen.queryByText('Reconnect')).toBeNull();
    // The only event the core sends: the user is in another channel, on another device.
    onEvents([mine(CHANNELS.quiet, false)]);
    await act(async () => {
      await settle();
    });
    expect(useAppStore.getState().myVoice).toBeNull();
    expect(screen.getByText('Your call in Lounge moved to another device.')).toBeTruthy();
    // The call here is over for good: a later start doesn't call it "closed".
    expect(core.settingsGet(LAST_CALL_KEY)).toBeUndefined();
  });

  // Fails if the offer outlives getting back in, to show after a later leave.
  it('reconnecting clears the offer', async () => {
    await ready();
    onEvents([mine(CHANNELS.lounge)]);
    onEvents([mine(CHANNELS.lounge, false)]);
    expect(drop()).toMatchObject({ reason: 'elsewhere' });
    await act(async () => {
      await reconnect();
    });
    expect(drop()).toBeNull();
  });

  // Fails if leaving on purpose leaves the call saved until the server's echo comes: an app killed in between offers it back.
  it('leaving forgets the call at once, before the server says so', async () => {
    await ready();
    onEvents([mine(CHANNELS.lounge)]);
    expect(core.settingsGet(LAST_CALL_KEY)).toBeDefined();
    await act(async () => {
      await leaveVoice();
    });
    expect(core.settingsGet(LAST_CALL_KEY)).toBeUndefined();
  });

  // Fails if a second start during a call turns the live call into a "closed" offer.
  it('a second start during a call offers nothing', async () => {
    await ready();
    onEvents([mine(CHANNELS.lounge)]);
    offerClosedCall();
    expect(drop()).toBeNull();
    expect(core.settingsGet(LAST_CALL_KEY)).toBeDefined();
  });

  // Fails if a channel the phone doesn't know yet shows a bar with no name.
  it('shows nothing for a channel it has no name for', async () => {
    useAppStore.setState({ reconnect: { serverKey: NIGHT_OWLS, channelId: '99999', reason: 'closed' } });
    await render(<ReconnectBar />);
    expect(screen.queryByText('Reconnect')).toBeNull();
  });
});
