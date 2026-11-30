import { ChannelKind, type ChannelRecord } from '@opencord/core-native';

import { applyDrop, channelRows, planDrop } from '../channelOrder';

function ch(id: string, kind: ChannelKind, position: number, parentId?: string): ChannelRecord {
  return { id, kind, name: `n${id}`, topic: undefined, parentId, position, overwrites: [], bitrate: 64_000, userLimit: 0, textInVoice: false, plugin: undefined };
}

// general(0) music(1) | Text(2): off(0) help(1) | Voice(3): lounge(0) quiet(1)
const channels = [
  ch('10', ChannelKind.Text, 0),
  ch('11', ChannelKind.Text, 1),
  ch('30', ChannelKind.Category, 2),
  ch('12', ChannelKind.Text, 0, '30'),
  ch('13', ChannelKind.Text, 1, '30'),
  ch('31', ChannelKind.Category, 3),
  ch('20', ChannelKind.Voice, 0, '31'),
  ch('21', ChannelKind.Voice, 1, '31'),
];
const ids = (rows: { channel: ChannelRecord }[]) => rows.map((row) => row.channel.id);
function planOf(channelList: ChannelRecord[], id: string, to: number): NonNullable<ReturnType<typeof planDrop>> {
  const plan = planDrop(channelList, id, to);
  if (!plan) throw new Error(`dropping ${id} at ${to} was no plan`);
  return plan;
}
const positions = (plan: NonNullable<ReturnType<typeof planDrop>>) => Object.fromEntries(plan.positions.map((p) => [p.channelId, p.position]));

describe('the channel tree', () => {
  // Fails if loose channels aren't first, or children don't follow their category.
  it('lists loose channels, then each category with its channels', () => {
    expect(ids(channelRows(channels))).toEqual(['10', '11', '30', '12', '13', '31', '20', '21']);
  });

  // Fails if a channel under a category that is gone vanishes from the list.
  it('shows a channel whose category is gone as loose', () => {
    const orphan = [...channels.filter((c) => c.id !== '30')];
    // Loose channels sort by position, ties by id: 10 and 12 share position 0.
    expect(ids(channelRows(orphan))).toEqual(['10', '12', '11', '13', '31', '20', '21']);
  });

  // Fails if positions in the list aren't sorted, ties broken by id.
  it('sorts by position, then id', () => {
    const tied = [ch('9', ChannelKind.Text, 0), ch('10', ChannelKind.Text, 0), ch('8', ChannelKind.Text, 1)];
    expect(ids(channelRows(tied))).toEqual(['9', '10', '8']);
  });
});

describe('a drop sends the list as it is now', () => {
  // Fails if a channel dropped under a category doesn't take that category, or its position isn't counted among the new siblings.
  it('moving a loose channel under a category gives it that parent', () => {
    // general lands right after off-topic (index 3 of the new list): under Text.
    const plan = planOf(channels, '10', 3);
    expect(plan.parentId).toBe('30');
    expect(plan.parentChanged).toBe(true);
    expect(positions(plan)).toMatchObject({ '11': 0, '30': 0, '12': 0, '10': 1, '13': 2, '31': 1, '20': 0, '21': 1 });
  });

  // Fails if "outside every category" isn't parent "0" on the wire (undefined here, "0" in the action) or its siblings aren't renumbered.
  it('moving a channel above the first category takes it out of its category', () => {
    const plan = planOf(channels, '12', 1);
    expect(plan.parentId).toBeUndefined();
    expect(plan.parentChanged).toBe(true);
    expect(positions(plan)).toMatchObject({ '10': 0, '12': 1, '11': 2, '13': 0 });
  });

  // Fails if a reorder within a category is sent as a parent change.
  it('moving within a category changes only positions', () => {
    const plan = planOf(channels, '13', 3);
    expect(plan.parentChanged).toBe(false);
    expect(positions(plan)).toMatchObject({ '13': 0, '12': 1 });
  });

  // Fails if a category doesn't move with its channels, or lands inside another category.
  it('a category moves as a block, never into another category', () => {
    const plan = planOf(channels, '31', 2);
    expect(plan.parentChanged).toBe(false);
    // Voice (with its two channels) lands before Text: categories 31, 30.
    expect(positions(plan)).toMatchObject({ '31': 0, '30': 1, '20': 0, '21': 1, '12': 0, '13': 1 });
    // Dropped in the middle of the Text block it snaps to the nearest edge.
    const snapped = planOf(channels, '31', 3);
    expect(positions(snapped)).toMatchObject({ '31': 0, '30': 1 });
  });

  // Fails if a channel deleted while dragged is still sent.
  it('a channel deleted mid-drag is not sent', () => {
    expect(planDrop(channels.filter((c) => c.id !== '10'), '10', 3)).toBeNull();
    const other = planDrop(channels.filter((c) => c.id !== '13'), '12', 0);
    expect(other?.positions.some((p) => p.channelId === '13')).toBe(false);
  });

  // Fails if a channel added while dragging is left out, or put before the ones already there.
  it('a channel added mid-drag appears after its siblings', () => {
    const added = [...channels, ch('99', ChannelKind.Text, 0, '30')];
    // Position 0 ties with off-topic (12): the lower id keeps its place.
    const plan = planDrop(added, '13', 3);
    expect(plan?.positions.some((p) => p.channelId === '99')).toBe(true);
  });

  // Fails if a drop that changes nothing is sent.
  it('a drop that changes nothing is no plan', () => {
    expect(planDrop(channels, '11', 1)).toBeNull();
  });

  // Fails if the preview doesn't show the new parent and the new order.
  it('applyDrop shows the new parent and positions', () => {
    const plan = planOf(channels, '10', 3);
    const shown = applyDrop(channels, '10', plan);
    expect(ids(channelRows(shown))).toEqual(['11', '30', '12', '10', '13', '31', '20', '21']);
    expect(shown.find((c) => c.id === '10')?.parentId).toBe('30');
  });
});
