// What the user may do to a member (phone P4, Task 10): a table with a case
// for every branch of the desktop's `_may` that kick, ban and roles use.
import { ChannelKind, type ServerSnapshot } from '@opencord/core-native';

import { mayActInVoice, mayActOn, voiceInputsOf, type VoiceInputs, type ActorContext, type MemberContext } from '../mayActOn';

describe('mayActOn', () => {
  const actor = (over: Partial<ActorContext> = {}): ActorContext => ({ id: 'me', isOwner: false, highestPosition: 5, kickMembers: true, banMembers: true, manageRoles: true, ...over });
  const target = (over: Partial<MemberContext> = {}): MemberContext => ({ id: 'them', isOwner: false, highestPosition: 2, ...over });
  const all = { kick: true, ban: true, roles: true };
  const none = { kick: false, ban: false, roles: false };

  // Fails if someone may act on themselves.
  it('never on yourself', () => {
    expect(mayActOn(actor({ isOwner: true }), target({ id: 'me', highestPosition: 0 }))).toEqual(none);
    expect(mayActOn(actor(), target({ id: 'me', highestPosition: 0 }))).toEqual(none);
  });

  // Fails if the owner can be acted on, even by someone with every permission (or by an administrator).
  it('never on the owner', () => {
    expect(mayActOn(actor({ highestPosition: 99 }), target({ isOwner: true, highestPosition: 0 }))).toEqual(none);
  });

  // Fails if the owner can't act on someone with a high role, or position decides for them.
  it('the owner may act on anyone else, whatever their role', () => {
    expect(mayActOn(actor({ isOwner: true, highestPosition: 0 }), target({ highestPosition: 50 }))).toEqual(all);
  });

  // Fails if someone above is not refused (the `no actions on someone above you` rule).
  it('not on someone whose highest role is above yours', () => {
    expect(mayActOn(actor({ highestPosition: 2 }), target({ highestPosition: 3 }))).toEqual(none);
  });

  // Fails if an equal rank can be acted on.
  it('not on someone at your own rank', () => {
    expect(mayActOn(actor({ highestPosition: 2 }), target({ highestPosition: 2 }))).toEqual(none);
  });

  // Fails if a lower rank can't be acted on.
  it('on someone below you', () => {
    expect(mayActOn(actor({ highestPosition: 3 }), target({ highestPosition: 2 }))).toEqual(all);
    expect(mayActOn(actor({ highestPosition: 1 }), target({ highestPosition: 0 }))).toEqual(all);
  });

  // Fails if one action can be taken without its permission, or a permission opens another action.
  it('each action needs its own permission', () => {
    expect(mayActOn(actor({ kickMembers: false }), target())).toEqual({ kick: false, ban: true, roles: true });
    expect(mayActOn(actor({ banMembers: false }), target())).toEqual({ kick: true, ban: false, roles: true });
    expect(mayActOn(actor({ manageRoles: false }), target())).toEqual({ kick: true, ban: true, roles: false });
    expect(mayActOn(actor({ kickMembers: false, banMembers: false, manageRoles: false }), target())).toEqual(none);
  });
});

// The voice branches of the desktop's `_may` (phone P5, Task 3): the same
// rank rules, with the permission read in the member's own channel, and
// `Move to` offering voice channels. Named after the branch each pins.
describe('mayActInVoice', () => {
  const actor = (over: Partial<ActorContext> = {}): ActorContext => ({ id: 'me', isOwner: false, highestPosition: 5, kickMembers: false, banMembers: false, manageRoles: false, ...over });
  const target = (over: Partial<MemberContext> = {}): MemberContext => ({ id: 'them', isOwner: false, highestPosition: 2, ...over });
  const here = { muteMembers: true, deafenMembers: true, moveMembers: true };
  const voice = (over: Partial<VoiceInputs> = {}): VoiceInputs => ({
    voiceEnabled: true,
    channelId: '20',
    here,
    moveTargets: ['21', '22'],
    musicManage: true,
    ...over,
  });
  const allOn = { serverMute: true, serverDeafen: true, move: ['21', '22'], disconnect: true, blockFromMusic: true };
  const allOff = { serverMute: false, serverDeafen: false, move: [], disconnect: false, blockFromMusic: false };

  // Fails if a member below the user, in a channel where they hold everything, is refused any action.
  it('everything on someone below you in a channel where you hold it all', () => {
    expect(mayActInVoice(actor(), target(), voice())).toEqual(allOn);
  });

  // Fails if the owner can be moderated, music block included.
  it('never on the owner', () => {
    expect(mayActInVoice(actor({ highestPosition: 99 }), target({ isOwner: true, highestPosition: 0 }), voice())).toEqual(allOff);
  });

  // Fails if the owner is refused someone with a higher role, or if position decides for them.
  it('the owner may act on anyone else', () => {
    expect(mayActInVoice(actor({ isOwner: true, highestPosition: 0 }), target({ highestPosition: 50 }), voice())).toEqual(allOn);
  });

  // Fails if a higher or equal rank can be moderated.
  it.each([2, 3])('not on someone at or above your rank (%i against 2)', (position) => {
    expect(mayActInVoice(actor({ highestPosition: 2 }), target({ highestPosition: position }), voice())).toEqual(allOff);
  });

  // Fails if the desktop's rule for yourself is lost: voice moderation may be used on yourself (never the music block, which has no channel).
  it('on yourself: the voice actions, with the permission in your channel; not the music block', () => {
    expect(mayActInVoice(actor(), target({ id: 'me', highestPosition: 9 }), voice())).toEqual({ ...allOn, blockFromMusic: false });
  });

  // Fails if the owner can't moderate themselves in voice: the desktop checks yourself before the owner.
  it('the owner on themselves: the voice actions', () => {
    expect(mayActInVoice(actor({ isOwner: true }), target({ id: 'me', isOwner: true }), voice())).toEqual({ ...allOn, blockFromMusic: false });
  });

  // Fails if someone not in a voice channel gets the channel actions, or loses the music block they have outside voice.
  it('someone not in voice: no channel action, the music block stays', () => {
    expect(mayActInVoice(actor(), target(), voice({ channelId: undefined, here: undefined, moveTargets: [] }))).toEqual({ ...allOff, blockFromMusic: true });
  });

  // Fails if one voice permission opens another action.
  it.each([
    ['muteMembers', { serverMute: false }],
    ['deafenMembers', { serverDeafen: false }],
    ['moveMembers', { move: [], disconnect: false }],
  ] as const)('%s in their channel is needed for its action only', (name, off) => {
    expect(mayActInVoice(actor(), target(), voice({ here: { ...here, [name]: false } }))).toEqual({ ...allOn, ...off });
  });

  // Fails if Move to is offered with no channel to move to, or Disconnect needs one.
  it('Move to is empty without another channel; Disconnect stays', () => {
    expect(mayActInVoice(actor(), target(), voice({ moveTargets: [] }))).toEqual({ ...allOn, move: [] });
  });

  // Fails if the music block is offered with voice off, or without Manage music.
  it('the music block needs voice on the server and Manage music', () => {
    expect(mayActInVoice(actor(), target(), voice({ voiceEnabled: false })).blockFromMusic).toBe(false);
    expect(mayActInVoice(actor(), target(), voice({ musicManage: false })).blockFromMusic).toBe(false);
  });
});

describe('voiceInputsOf', () => {
  // Fails if Move to offers the member's own channel, a text channel, a channel the user may not move into, or the wrong order.
  it("offers voice channels the user may move into, except the member's own, by position", () => {
    const access = (channelId: string, moveMembers: boolean) => ({ channelId, muteMembers: true, deafenMembers: true, moveMembers });
    const channel = (id: string, kind: ChannelKind, position: number) => ({ id, kind, position });
    const snapshot = {
      voiceEnabled: true,
      serverAccess: { musicManage: true },
      access: [access('20', true), access('21', true), access('22', false), access('23', true), access('10', true)],
      channels: [channel('23', ChannelKind.Voice, 3), channel('20', ChannelKind.Voice, 0), channel('21', ChannelKind.Voice, 1), channel('22', ChannelKind.Voice, 2), channel('10', ChannelKind.Text, 0)],
    } as unknown as ServerSnapshot;
    const inputs = voiceInputsOf(snapshot, '20');
    expect(inputs.channelId).toBe('20');
    expect(inputs.moveTargets).toEqual(['21', '23']);
    expect(inputs.here).toEqual({ muteMembers: true, deafenMembers: true, moveMembers: true });
    expect(voiceInputsOf(snapshot, undefined)).toMatchObject({ channelId: undefined, here: undefined, moveTargets: [] });
  });
});
