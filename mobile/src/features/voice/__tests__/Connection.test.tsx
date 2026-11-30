// The Connection sheet (phone P5, Task 6): its words as the desktop's, the
// first measurement, and the header's signal button.
import { act, cleanup, render, screen } from '@testing-library/react-native';
import { MobileEvent, type VoiceStatsRecord } from '@opencord/core-native';

import { NIGHT_OWLS, SELF_ID } from '@/core/fake/world';
import { onEvents } from '@/state/store';
import { signalIconOf } from '@/state/voiceStats';
import { freshStore } from '@/test/store';

import { ConnectionSheet, pingCaption, WAITING } from '../ConnectionSheet';
import { columnsOf, niceTop } from '../Sparkline';

jest.mock('expo-router', () => ({ router: { back: jest.fn() } }));

const stats = (over: Partial<VoiceStatsRecord> = {}): VoiceStatsRecord => ({
  pingMs: 40,
  jitterMs: 2.4,
  lossInPercent: 0.5,
  lossOutPercent: 1.26,
  bitrateIn: 1,
  bitrateOut: 1,
  voiceNode: 'voice.example:7000',
  ...over,
});
const join = new MobileEvent.VoiceStateChanged({
  serverKey: NIGHT_OWLS,
  state: { userId: SELF_ID, channelId: '20', thisDevice: true, selfMute: false, selfDeaf: false, serverMute: false, serverDeaf: false },
});
const sample = (over: Partial<VoiceStatsRecord> = {}) => new MobileEvent.ConnectionStats({ serverKey: NIGHT_OWLS, channelId: '20', stats: stats(over) });

beforeEach(() => {
  freshStore();
});
afterEach(() => cleanup());

describe('the Connection sheet', () => {
  // Fails if the sheet shows numbers before the first report, or its waiting words change.
  it('waits for the first measurement, in a new call', async () => {
    await render(<ConnectionSheet />);
    expect(screen.getByText('Connection')).toBeTruthy();
    expect(screen.getByText(WAITING)).toBeTruthy();
    expect(WAITING).toBe('Waiting for the first measurement.');
    // Reports from a call this device isn't in say nothing.
    await act(async () => onEvents([sample()]));
    expect(screen.getByText(WAITING)).toBeTruthy();
  });

  // Fails if a row loses its label or value, or the caption stops saying the last ping whole.
  it("shows the desktop's rows and caption", async () => {
    await render(<ConnectionSheet />);
    await act(async () => onEvents([join, sample({ pingMs: 30 }), sample({ pingMs: 50 })]));
    expect(screen.getByText('Average ping')).toBeTruthy();
    expect(screen.getByText('40 ms')).toBeTruthy();
    expect(screen.getByText('Last ping')).toBeTruthy();
    expect(screen.getByText('50 ms')).toBeTruthy();
    expect(screen.getByText('Packet loss rate')).toBeTruthy();
    expect(screen.getByText('1.3%')).toBeTruthy();
    expect(screen.getByText('Jitter')).toBeTruthy();
    expect(screen.getByText('2 ms')).toBeTruthy();
    expect(screen.getByText('voice.example:7000')).toBeTruthy();
    expect(screen.getAllByLabelText('Ping over the last five minutes, last 50 ms').length).toBeGreaterThan(0);
    expect(pingCaption(undefined)).toBe('Ping over the last five minutes, last – ms');
  });

  // Fails if unknown values show as zero.
  it('shows a dash for what is not known', async () => {
    await render(<ConnectionSheet />);
    await act(async () => onEvents([join, sample({ pingMs: undefined, jitterMs: undefined, lossInPercent: undefined, lossOutPercent: undefined })]));
    expect(screen.getAllByText('–').length).toBe(4);
  });
});

describe('the sparkline', () => {
  // Fails if the scale stops being a round number a little above the highest ping, or goes under 10.
  it.each([
    [0, 10],
    [8, 10],
    [9, 20],
    [40, 50],
    [90, 200],
    [160, 200],
    [170, 500],
  ])('the top for a highest ping of %i is %i', (highest, top) => {
    expect(niceTop(highest)).toBe(top);
  });

  // Fails if five minutes of samples are not shrunk into a fixed number of columns, or a column shows other than its highest ping.
  it('a column is its highest ping, as a share of the top', () => {
    const at = (pingMs: number | undefined) => ({ atMs: 0, stats: stats({ pingMs }) });
    expect(columnsOf([at(10), at(20), at(undefined)], 20)).toEqual([0.5, 1, 0]);
    const many = Array.from({ length: 300 }, (_, index) => at(index === 299 ? 100 : 1));
    const columns = columnsOf(many, 100);
    expect(columns).toHaveLength(60);
    expect(columns.at(-1)).toBe(1);
  });

  // Fails if the header's icon doesn't follow the bars.
  it('the header icon follows the bars', () => {
    expect(signalIconOf(undefined)).toBe('signalGood');
    expect(signalIconOf(stats({ pingMs: 200 }))).toBe('signalFair');
    expect(signalIconOf(stats({ pingMs: 300 }))).toBe('signalPoor');
  });
});
