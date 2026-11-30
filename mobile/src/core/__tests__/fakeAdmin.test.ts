import { ChannelKind, MobileEvent, OverwriteTarget, ScreenShareResolution } from '@opencord/core-native';

import { FAKE_DRAFT_MS, SOUND_MAX_MS } from '../fake/adminFake';
import { FakeCore } from '../fake/FakeCore';
import { CHANNELS, NIGHT_OWLS, RUST_CLUB, SELF_ID } from '../fake/world';

async function drain(core: FakeCore): Promise<MobileEvent[]> {
  const generation = core.eventsAttach();
  const seen: MobileEvent[] = [];
  for (;;) {
    const batch = await Promise.race([
      core.nextEvents(generation, 256),
      new Promise<MobileEvent[]>((resolve) => setTimeout(() => resolve([]), 0)),
    ]);
    if (batch.length === 0) return seen;
    seen.push(...batch);
  }
}

async function refusal(promise: Promise<unknown>): Promise<string> {
  try {
    await promise;
  } catch (error) {
    return (error as { inner?: { message?: string } }).inner?.message ?? String(error);
  }
  throw new Error('the call was not refused');
}

const EVERYONE = '2000';
const MODERATORS = '2001';
const OWNER_ROLE = '2002';
const KAI = '1001';

describe('FakeCore admin calls', () => {
  describe('the server', () => {
    // Fails if a rename doesn't reach the store as ServerInfoChanged, or leaves the description behind.
    it('renames and describes the server, and says so', async () => {
      const core = new FakeCore();
      await core.updateServer(NIGHT_OWLS, { name: ' Owls ', description: 'Late', openJoin: true });
      const event = (await drain(core)).find(MobileEvent.ServerInfoChanged.instanceOf);
      expect(event?.inner).toMatchObject({ serverKey: NIGHT_OWLS, name: 'Owls', description: 'Late', openJoin: true, everyoneRoleId: EVERYONE });
    });

    // Fails if a field left out is reset.
    it('leaves fields left out as they are', async () => {
      const core = new FakeCore();
      await core.updateServer(NIGHT_OWLS, { description: 'One' });
      await core.updateServer(NIGHT_OWLS, { name: 'Two' });
      const events = (await drain(core)).filter(MobileEvent.ServerInfoChanged.instanceOf);
      expect(events.at(-1)?.inner).toMatchObject({ name: 'Two', description: 'One' });
    });

    it('refuses an empty name with the server\'s words', async () => {
      const core = new FakeCore();
      expect(await refusal(core.updateServer(NIGHT_OWLS, { name: '  ' }))).toBe('the server needs a name');
    });

    // Fails if the icon is set and not removed again.
    it('sets and removes the icon', async () => {
      const core = new FakeCore();
      await core.setServerIcon(NIGHT_OWLS, '/cache/pic.png');
      await core.setServerIcon(NIGHT_OWLS, undefined);
      const events = (await drain(core)).filter(MobileEvent.ServerInfoChanged.instanceOf);
      expect(events.map((e) => e.inner.iconHash !== undefined)).toEqual([true, false]);
    });
  });

  describe('channels', () => {
    // Fails if a new channel isn't returned and announced, or lands outside its category.
    it('creates a channel under a category', async () => {
      const core = new FakeCore();
      const made = await core.createChannel(NIGHT_OWLS, ChannelKind.Text, ' new ', 'About', CHANNELS.textCategory);
      expect(made).toMatchObject({ name: 'new', topic: 'About', parentId: CHANNELS.textCategory, kind: ChannelKind.Text });
      const event = (await drain(core)).find(MobileEvent.ChannelUpserted.instanceOf);
      expect(event?.inner.channel.id).toBe(made.id);
    });

    // Fails if a channel can be put under a text channel.
    it('refuses a parent that is not a category', async () => {
      const core = new FakeCore();
      expect(await refusal(core.createChannel(NIGHT_OWLS, ChannelKind.Text, 'x', undefined, CHANNELS.general))).toBe('the parent must be a category');
    });

    // Fails if "0" doesn't take a channel out of its category.
    it("parent '0' leaves the category", async () => {
      const core = new FakeCore();
      await core.updateChannel(NIGHT_OWLS, CHANNELS.offTopic, { parentId: '0' });
      const event = (await drain(core)).find(MobileEvent.ChannelUpserted.instanceOf);
      expect(event?.inner.channel.parentId).toBeUndefined();
    });

    // Fails if a rename drops the fields left out.
    it('keeps what a channel change leaves out', async () => {
      const core = new FakeCore();
      await core.updateChannel(NIGHT_OWLS, CHANNELS.lounge, { userLimit: 5 });
      const event = (await drain(core)).find(MobileEvent.ChannelUpserted.instanceOf);
      expect(event?.inner.channel).toMatchObject({ name: 'Lounge', userLimit: 5, textInVoice: true, parentId: CHANNELS.voiceCategory });
    });

    // Fails if deleting a category deletes or leaves its channels pointing at it.
    it('deleting a category frees its channels', async () => {
      const core = new FakeCore();
      await core.deleteChannel(NIGHT_OWLS, CHANNELS.voiceCategory);
      const events = await drain(core);
      expect(events.find(MobileEvent.ChannelDeleted.instanceOf)?.inner.channelId).toBe(CHANNELS.voiceCategory);
      const freed = events.filter(MobileEvent.ChannelUpserted.instanceOf).map((e) => [e.inner.channel.id, e.inner.channel.parentId]);
      expect(freed).toEqual([[CHANNELS.lounge, undefined], [CHANNELS.quiet, undefined]]);
    });

    // Fails if only changed positions aren't announced, or none are applied.
    it('a reorder announces the channels that moved', async () => {
      const core = new FakeCore();
      await core.reorderChannels(NIGHT_OWLS, [
        { channelId: CHANNELS.general, position: 0 },
        { channelId: CHANNELS.musicRequests, position: 5 },
      ]);
      const moved = (await drain(core)).filter(MobileEvent.ChannelUpserted.instanceOf);
      expect(moved.map((e) => [e.inner.channel.id, e.inner.channel.position])).toEqual([[CHANNELS.musicRequests, 5]]);
      expect(await refusal(core.reorderChannels(NIGHT_OWLS, []))).toBe('no channels to reorder');
    });

    // Fails if setting an overwrite twice keeps two, or removing one leaves it.
    it('sets, replaces and removes an overwrite', async () => {
      const core = new FakeCore();
      const target = { targetKind: OverwriteTarget.Role, targetId: EVERYONE };
      await core.setChannelOverwrite(NIGHT_OWLS, CHANNELS.general, { ...target, allow: { bits: '1' }, deny: { bits: '0' } });
      await core.setChannelOverwrite(NIGHT_OWLS, CHANNELS.general, { ...target, allow: { bits: '0' }, deny: { bits: '2' } });
      await core.deleteChannelOverwrite(NIGHT_OWLS, CHANNELS.general, OverwriteTarget.Role, EVERYONE);
      const lists = (await drain(core)).filter(MobileEvent.ChannelUpserted.instanceOf).map((e) => e.inner.channel.overwrites);
      expect(lists.map((list) => list.length)).toEqual([1, 1, 0]);
      expect(lists[1]?.[0]?.deny.bits).toBe('2');
    });

    // Fails if a permission can be allowed and denied at once.
    it('refuses an overwrite that allows and denies a bit', async () => {
      const core = new FakeCore();
      const bad = { targetKind: OverwriteTarget.Role, targetId: EVERYONE, allow: { bits: '3' }, deny: { bits: '2' } };
      expect(await refusal(core.setChannelOverwrite(NIGHT_OWLS, CHANNELS.general, bad))).toMatch(/both allowed and denied/);
    });
  });

  describe('roles', () => {
    // Fails if a new role doesn't keep the bits it was given (bit 63 and 33 among them).
    it('creates a role with its exact bits', async () => {
      const core = new FakeCore();
      const bits = '-9223372036854775808';
      const role = await core.createRole(NIGHT_OWLS, ' Crew ', 0xff0000, { bits }, true, false, undefined);
      expect(role).toMatchObject({ name: 'Crew', permissions: { bits }, hoist: true, position: 1 });
      const events = await drain(core);
      expect(events.filter(MobileEvent.RoleUpserted.instanceOf).some((e) => e.inner.role.id === role.id)).toBe(true);
    });

    // Fails if a change drops the permission set when only the name changes.
    it('keeps what a role change leaves out', async () => {
      const core = new FakeCore();
      await core.updateRole(NIGHT_OWLS, OWNER_ROLE, { name: 'Boss' });
      const event = (await drain(core)).find(MobileEvent.RoleUpserted.instanceOf);
      expect(event?.inner.role).toMatchObject({ name: 'Boss', permissions: { bits: '-9223372036854775808' } });
    });

    // Fails if @everyone can be renamed, deleted, moved, or lose its upload limit.
    it('protects @everyone as the server does', async () => {
      const core = new FakeCore();
      expect(await refusal(core.updateRole(NIGHT_OWLS, EVERYONE, { name: 'all' }))).toBe('@everyone cannot be renamed');
      expect(await refusal(core.deleteRole(NIGHT_OWLS, EVERYONE))).toBe('@everyone cannot be deleted');
      expect(await refusal(core.reorderRoles(NIGHT_OWLS, [EVERYONE, MODERATORS]))).toBe('@everyone cannot be moved');
      expect(await refusal(core.updateRole(NIGHT_OWLS, EVERYONE, { maxUploadBytes: 0 }))).toBe('@everyone needs an upload limit');
      expect(await refusal(core.addMemberRole(NIGHT_OWLS, KAI, EVERYONE))).toMatch(/cannot be added or removed/);
    });

    // Fails if deleting a role leaves it on the members who held it.
    it('deleting a role takes it off its members', async () => {
      const core = new FakeCore();
      await core.deleteRole(NIGHT_OWLS, MODERATORS);
      const events = await drain(core);
      expect(events.find(MobileEvent.RoleDeleted.instanceOf)?.inner.roleId).toBe(MODERATORS);
      const kai = events.filter(MobileEvent.MemberUpserted.instanceOf).find((e) => e.inner.member.user.id === KAI);
      expect(kai?.inner.member.roleIds).toEqual([]);
    });

    // Fails if a reorder doesn't swap the listed roles among the positions they hold.
    it('a reorder swaps roles among the positions they held', async () => {
      const core = new FakeCore();
      await core.reorderRoles(NIGHT_OWLS, [OWNER_ROLE, MODERATORS]);
      const moved = (await drain(core)).filter(MobileEvent.RoleUpserted.instanceOf).map((e) => [e.inner.role.id, e.inner.role.position]);
      expect(moved).toEqual([[OWNER_ROLE, 1], [MODERATORS, 2]]);
    });

    // Fails if a role is not added to, and removed from, the member.
    it('gives a role to a member and takes it away', async () => {
      const core = new FakeCore();
      await core.addMemberRole(NIGHT_OWLS, KAI, OWNER_ROLE);
      await core.removeMemberRole(NIGHT_OWLS, KAI, MODERATORS);
      const members = (await drain(core)).filter(MobileEvent.MemberUpserted.instanceOf).map((e) => e.inner.member.roleIds);
      expect(members).toEqual([[MODERATORS, OWNER_ROLE], [OWNER_ROLE]]);
    });
  });

  describe('members and bans', () => {
    // Fails if a kick doesn't remove the member, or can be done to yourself.
    it('kicks someone, never yourself', async () => {
      const core = new FakeCore();
      await core.kickMember(NIGHT_OWLS, KAI, 'spam');
      expect((await drain(core)).find(MobileEvent.MemberLeft.instanceOf)?.inner.userId).toBe(KAI);
      expect(await refusal(core.kickMember(NIGHT_OWLS, SELF_ID, undefined))).toBe('you cannot do that to yourself');
    });

    // Fails if the owner can be banned.
    it('never bans the owner', async () => {
      const core = new FakeCore();
      expect(await refusal(core.banMember(RUST_CLUB, KAI, undefined))).toBe('you cannot do that to the owner');
    });

    // Fails if a ban loses its reason or who did it, or unban leaves the row.
    it('bans with a reason, lists the ban, and unbans', async () => {
      const core = new FakeCore();
      await core.banMember(NIGHT_OWLS, KAI, 'spam');
      const bans = await core.fetchBans(NIGHT_OWLS);
      expect(bans).toHaveLength(1);
      expect(bans[0]).toMatchObject({ reason: 'spam', bannedBy: SELF_ID });
      expect(bans[0]?.user.id).toBe(KAI);
      await core.unbanMember(NIGHT_OWLS, KAI);
      expect(await core.fetchBans(NIGHT_OWLS)).toEqual([]);
      expect(await refusal(core.unbanMember(NIGHT_OWLS, KAI))).toBe('ban');
    });
  });

  describe('settings', () => {
    // Fails if the AFK channel can't be cleared with "0", or a left-out setting changes.
    it('changes voice settings and announces the soundboard part too', async () => {
      const core = new FakeCore();
      await core.updateVoiceSettings(NIGHT_OWLS, { afkChannelId: CHANNELS.quiet, screenShareMaxResolution: ScreenShareResolution.P720, soundCooldownS: 7 });
      await core.updateVoiceSettings(NIGHT_OWLS, { afkChannelId: '0' });
      const events = await drain(core);
      const voice = events.filter(MobileEvent.VoiceSettingsChanged.instanceOf).map((e) => e.inner.settings);
      expect(voice[0]).toMatchObject({ afkChannelId: CHANNELS.quiet, screenShareMaxResolution: ScreenShareResolution.P720, soundCooldownS: 7, maxVoiceBitrate: 96_000 });
      expect(voice[1]).toMatchObject({ afkChannelId: undefined, soundCooldownS: 7 });
      expect(events.filter(MobileEvent.SoundboardSettingsChanged.instanceOf)[0]?.inner.settings.cooldownMs).toBe(7000);
    });

    // Fails if extensions aren't cleaned, or a bad one is accepted.
    it('blocks extensions, lowercase without the dot', async () => {
      const core = new FakeCore();
      await core.updateUploadSettings(NIGHT_OWLS, ['.EXE', 'sh', 'tar.gz']);
      const event = (await drain(core)).find(MobileEvent.UploadSettingsChanged.instanceOf);
      expect(event?.inner.settings.blockedExtensions).toEqual(['exe', 'sh', 'tar.gz']);
      expect(await refusal(core.updateUploadSettings(NIGHT_OWLS, ['no spaces']))).toBe('not a file extension');
    });

    // Fails if one private setting resets the other.
    it('changes one private message setting at a time', async () => {
      const core = new FakeCore();
      await core.updatePrivateSettings(NIGHT_OWLS, undefined, true);
      await core.updatePrivateSettings(NIGHT_OWLS, false, undefined);
      const settings = (await drain(core)).filter(MobileEvent.PrivateSettingsChanged.instanceOf).map((e) => e.inner.settings);
      expect(settings[0]).toMatchObject({ enabled: true, friendsOnly: true });
      expect(settings[1]).toMatchObject({ enabled: false, friendsOnly: true });
    });

    // Fails if a command switch changes another command, or isn't announced.
    it('switches one command off', async () => {
      const core = new FakeCore();
      const list = await core.updateCommandSettings(NIGHT_OWLS, { source: 'plugin:ticket-bot', name: 'roll', enabled: false });
      expect(list.commands.filter((c) => !c.enabled).map((c) => c.name)).toEqual(['roll']);
      expect((await drain(core)).find(MobileEvent.CommandsUpdated.instanceOf)).toBeDefined();
      expect((await core.commandSettings(NIGHT_OWLS)).commands.find((c) => c.name === 'ticket')?.enabled).toBe(true);
    });

    // Fails if the admin's change is lost when the server connects again.
    it('keeps changes across a reconnect', async () => {
      const core = new FakeCore();
      await core.updateServer(NIGHT_OWLS, { name: 'Changed' });
      expect(core.admin.overlay(NIGHT_OWLS).name).toBe('Changed');
      expect(core.admin.overlay(RUST_CLUB)).toEqual({});
    });
  });

  describe('soundboard sounds and the trim draft', () => {
    const selection = (draftId: number, startMs = 0, lengthMs = 3000) => ({ draftId, startMs, lengthMs, normalize: true, volume: 80 });

    // Fails if an upload doesn't return the sound with the chosen window's length, or isn't announced.
    it('uploads a selection as a sound', async () => {
      const core = new FakeCore();
      const draft = await core.soundboardOpenDraft('/cache/clip.mp3');
      expect(draft.durationMs).toBe(FAKE_DRAFT_MS);
      const sound = await core.soundboardUpload(NIGHT_OWLS, selection(draft.draftId, 500, 2000), ' Airhorn ', '📯');
      expect(sound).toMatchObject({ name: 'Airhorn', emoji: '📯', durationMs: 2000, volume: 80 });
      expect((await drain(core)).find(MobileEvent.SoundboardSoundUpserted.instanceOf)?.inner.sound.id).toBe(sound.id);
    });

    // Fails if a selection past the limit or past the file is accepted.
    it('refuses a selection past the limit or the end', async () => {
      const core = new FakeCore();
      const draft = await core.soundboardOpenDraft('/cache/clip.mp3');
      expect(await refusal(core.soundboardPreviewDraft(selection(draft.draftId, 0, SOUND_MAX_MS + 1)))).toBe('a sound is at most 5 seconds');
      expect(await refusal(core.soundboardPreviewDraft(selection(draft.draftId, FAKE_DRAFT_MS - 100, 500)))).toMatch(/past the end/);
      await core.soundboardPreviewDraft(selection(draft.draftId, 1000, SOUND_MAX_MS));
    });

    // Fails if a closed draft can still be used, or closing doesn't empty the open set.
    it('a closed draft is gone', async () => {
      const core = new FakeCore();
      const draft = await core.soundboardOpenDraft('/cache/clip.mp3');
      expect([...core.admin.openDrafts]).toEqual([draft.draftId]);
      core.soundboardCloseDraft(draft.draftId);
      expect([...core.admin.openDrafts]).toEqual([]);
      expect(await refusal(core.soundboardUpload(NIGHT_OWLS, selection(draft.draftId), 'x', undefined))).toBe('the draft is closed');
    });

    // Fails if an empty emoji doesn't clear the emoji, or a rename drops the volume.
    it('edits a sound and deletes it', async () => {
      const core = new FakeCore();
      const draft = await core.soundboardOpenDraft('/cache/clip.mp3');
      const sound = await core.soundboardUpload(NIGHT_OWLS, selection(draft.draftId), 'Horn', '📯');
      const edited = await core.updateSoundboardSound(NIGHT_OWLS, sound.id, { emoji: '', name: 'Honk' });
      expect(edited).toMatchObject({ name: 'Honk', emoji: undefined, volume: 80 });
      await core.deleteSoundboardSound(NIGHT_OWLS, sound.id);
      const events = await drain(core);
      expect(events.find(MobileEvent.SoundboardSoundDeleted.instanceOf)?.inner.soundId).toBe(sound.id);
      expect(await refusal(core.deleteSoundboardSound(NIGHT_OWLS, sound.id))).toBe('sound');
    });
  });
});
