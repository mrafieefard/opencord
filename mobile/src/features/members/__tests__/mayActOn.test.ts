// What the user may do to a member (phone P4, Task 10): a table with a case
// for every branch of the desktop's `_may` that kick, ban and roles use.
import { mayActOn, type ActorContext, type MemberContext } from '../mayActOn';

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
