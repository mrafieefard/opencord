import {
  MobileEvent,
  MusicAction,
  MusicPlayState,
  PresenceStatus,
  UploadPhaseRecord,
  UploadPhaseRecord_Tags,
  VoiceLinkState,
} from '@opencord/core-native';

import { FakeCore } from '../fake/FakeCore';
import { CHANNELS, NIGHT_OWLS, RUST_CLUB, SELF_ID, snapshot } from '../fake/world';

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

describe('FakeCore answers as the core does', () => {
  it('a send echoes MessageCreated with its nonce and returns the same message', async () => {
    const core = new FakeCore();
    const sent = await core.messageSend(NIGHT_OWLS, CHANNELS.general, ' hello ', 'n1');
    const events = await drain(core);
    const echo = events.find(MobileEvent.MessageCreated.instanceOf);
    expect(sent.content).toBe('hello');
    expect(echo?.inner.message).toEqual(sent);
    expect(echo?.inner.message.nonce).toBe('n1');
  });

  it('fetch pages newest first, before an id', async () => {
    const core = new FakeCore();
    const newest = await core.messagesFetch(NIGHT_OWLS, CHANNELS.general, undefined, 3);
    expect(newest.map((message) => message.id)).toEqual(['100119', '100118', '100117']);
    const older = await core.messagesFetch(NIGHT_OWLS, CHANNELS.general, '100117', 2);
    expect(older.map((message) => message.id)).toEqual(['100116', '100115']);
  });

  it('uploads move through their phases, and fail.mp3 fails', async () => {
    jest.useFakeTimers();
    try {
      const core = new FakeCore({ uploadStepMs: 10 });
      const done = core.musicUploadSong(NIGHT_OWLS, CHANNELS.lounge, 'u1', '/cache/song.mp3', false);
      const failed = core.musicUploadSong(NIGHT_OWLS, CHANNELS.lounge, 'u2', '/cache/fail.mp3', false);
      failed.catch(() => {});
      await jest.advanceTimersByTimeAsync(100);
      await expect(done).resolves.toBeUndefined();
      await expect(failed).rejects.toMatchObject({ tag: 'Server' });
      jest.useRealTimers();
      const phases = (await drain(core))
        .filter(MobileEvent.MusicUpload.instanceOf)
        .map((event) => `${event.inner.uploadId}:${event.inner.phase.tag}`);
      expect(phases.filter((phase) => phase.startsWith('u1'))).toEqual([
        `u1:${UploadPhaseRecord_Tags.Preparing}`,
        `u1:${UploadPhaseRecord_Tags.Uploading}`,
        `u1:${UploadPhaseRecord_Tags.Uploading}`,
        `u1:${UploadPhaseRecord_Tags.Uploading}`,
        `u1:${UploadPhaseRecord_Tags.Processing}`,
        `u1:${UploadPhaseRecord_Tags.Done}`,
      ]);
      expect(phases.at(-1)).toBe(`u2:${new UploadPhaseRecord.Failed({ message: '' }).tag}`);
    } finally {
      jest.useRealTimers();
    }
  });

  it('playback changes the session and raises its version', async () => {
    const core = new FakeCore();
    const before = await core.musicSubscribe(NIGHT_OWLS, CHANNELS.lounge);
    const paused = await core.musicPlayback(NIGHT_OWLS, CHANNELS.lounge, MusicAction.Pause, undefined, undefined);
    expect(paused.state).toBe(MusicPlayState.Paused);
    expect(paused.version).toBe(before.version + 1);
    const sessions = (await drain(core)).filter(MobileEvent.MusicSession.instanceOf);
    expect(sessions.at(-1)?.inner.session).toEqual(paused);
  });

  it('joining voice sends VoiceStateChanged and VoiceLink Connected', async () => {
    const core = new FakeCore();
    await core.voiceJoin(NIGHT_OWLS, CHANNELS.lounge);
    const events = await drain(core);
    const state = events.find(MobileEvent.VoiceStateChanged.instanceOf);
    expect(state?.inner.state).toMatchObject({ thisDevice: true, channelId: CHANNELS.lounge });
    const links = events.filter(MobileEvent.VoiceLink.instanceOf).map((event) => event.inner.state.tag);
    expect(links.at(-1)).toBe(new VoiceLinkState.Connected().tag);
  });

  // Fails if presenceUpdate does not emit a PresenceChanged event for the caller's self user.
  it('the fake sends presence changes as events', async () => {
    const core = new FakeCore();
    await core.presenceUpdate(NIGHT_OWLS, 'Idle');
    const events = await drain(core);
    const presence = events.find(MobileEvent.PresenceChanged.instanceOf);
    expect(presence).toBeDefined();
    expect(presence?.inner.serverKey).toBe(NIGHT_OWLS);
    expect(presence?.inner.presence.userId).toBe(SELF_ID);
    expect(presence?.inner.presence.status).toBe(PresenceStatus.Idle);
  });

  // Fails if the fake world does not provide roles/owner on the first server or leaks them to the second.
  it('the fake world has roles and an owner on its first server only', () => {
    const first = snapshot(NIGHT_OWLS);
    expect(first.ownerId).toBe(SELF_ID);
    // @everyone, as the server sends it, then Moderators and Owner.
    expect(first.roles.map((r) => r.name)).toEqual(['@everyone', 'Moderators', 'Owner']);
    expect(first.roles.find((r) => r.id === first.everyoneRoleId)?.name).toBe('@everyone');

    const mods = first.roles.find((r) => r.name === 'Moderators');
    expect(mods).toBeDefined();
    expect(mods?.hoist).toBe(true);
    expect(mods?.color).toBe(0x5865f2);
    expect(mods?.access.kickMembers).toBe(true);
    expect(mods?.access.manageMessages).toBe(true);
    expect(mods?.access.administrator).toBe(false);

    const owner = first.roles.find((r) => r.name === 'Owner');
    expect(owner).toBeDefined();
    expect(owner?.hoist).toBe(true);
    expect(owner?.access.administrator).toBe(true);

    expect(first.presences).toHaveLength(first.members.length);
    const statuses = new Set(first.presences.map((p) => p.status));
    expect(statuses.has(PresenceStatus.Online)).toBe(true);
    expect(statuses.has(PresenceStatus.Idle)).toBe(true);
    expect(statuses.has(PresenceStatus.Dnd)).toBe(true);
    expect(statuses.has(PresenceStatus.Offline)).toBe(true);

    const second = snapshot(RUST_CLUB);
    expect(second.ownerId).not.toBe(SELF_ID);
    expect(second.roles).toHaveLength(0);
  });

  // Fails if input level runs when either mic test or level meter is off, or does not emit within [-60, -10] dBFS.
  it("the fake's level runs only while the meter is on", async () => {
    jest.useFakeTimers();
    try {
      const core = new FakeCore();
      // Neither on
      await jest.advanceTimersByTimeAsync(200);
      jest.useRealTimers();
      let events = await drain(core);
      expect(events.filter(MobileEvent.InputLevel.instanceOf)).toHaveLength(0);

      // Only mic test on
      jest.useFakeTimers();
      await core.micTestSet(true);
      await jest.advanceTimersByTimeAsync(200);
      jest.useRealTimers();
      events = await drain(core);
      expect(events.filter(MobileEvent.InputLevel.instanceOf)).toHaveLength(0);

      // Both on -> emits InputLevel every 100ms
      jest.useFakeTimers();
      core.levelMeterSet(true);
      await jest.advanceTimersByTimeAsync(400);
      jest.useRealTimers();
      events = await drain(core);
      const levels = events.filter(MobileEvent.InputLevel.instanceOf);
      expect(levels.length).toBeGreaterThanOrEqual(3);
      for (const level of levels) {
        expect(level.inner.dbfs).toBeGreaterThanOrEqual(-60);
        expect(level.inner.dbfs).toBeLessThanOrEqual(-10);
      }

      // Turn level meter off -> stops emitting
      jest.useFakeTimers();
      core.levelMeterSet(false);
      await jest.advanceTimersByTimeAsync(200);
      jest.useRealTimers();
      events = await drain(core);
      expect(events.filter(MobileEvent.InputLevel.instanceOf)).toHaveLength(0);

      // Level meter back on, mic test off -> stops emitting
      jest.useFakeTimers();
      core.levelMeterSet(true);
      await core.micTestSet(false);
      await jest.advanceTimersByTimeAsync(200);
      jest.useRealTimers();
      events = await drain(core);
      expect(events.filter(MobileEvent.InputLevel.instanceOf)).toHaveLength(0);
    } finally {
      jest.useRealTimers();
    }
  });

  // Fails if cacheSize does not report 42 MB initially or is not cleared to 0 by cacheClear.
  it("the fake's cache clears", async () => {
    const core = new FakeCore();
    const initial = await core.cacheSize();
    expect(initial).toBe(42 * 1024 * 1024);
    await core.cacheClear();
    const after = await core.cacheSize();
    expect(after).toBe(0);
  });

  // Fails if avatarSet does not persist avatar file/hash or does not emit MemberUpserted for self on every server.
  it('avatarSet stores the path and emits MemberUpserted on every server', async () => {
    const core = new FakeCore();
    const hash = core.avatarSet('/path/to/avatar.png');
    expect(hash).toBeDefined();
    const own = core.ownAvatar();
    expect(own.file).toBe('/path/to/avatar.png');
    expect(own.hash).toBe(hash);

    const events = await drain(core);
    const memberEvents = events.filter(MobileEvent.MemberUpserted.instanceOf);
    expect(memberEvents.length).toBeGreaterThanOrEqual(core.serversList().length);
    for (const event of memberEvents) {
      if (event.inner.member.user.id === SELF_ID) {
        expect(event.inner.member.user.avatarHash).toBe(hash);
      }
    }
  });

  // Fails if inviteCreate does not return the expected link or does not add to the invites list.
  it('the fake returns an invite link and keeps a list of invites', async () => {
    const core = new FakeCore();
    const created = await core.inviteCreate(NIGHT_OWLS, 5, 86400);
    expect(created.link).toBe('opencord://fake.invite/AbC123');
    expect(created.code).toBe('AbC123');
    expect(created.maxUses).toBe(5);
    expect(created.uses).toBe(0);
    expect(created.expiresAtMs).toBeGreaterThan(created.createdAtMs);

    const list = await core.invitesFetch(NIGHT_OWLS);
    expect(list).toHaveLength(1);
    expect(list[0]).toEqual(created);

    await core.inviteRevoke(NIGHT_OWLS, 'AbC123');
    const afterRevoke = await core.invitesFetch(NIGHT_OWLS);
    expect(afterRevoke).toHaveLength(0);
  });

  // Fails if a moderation call stops changing the fake's voice states, or
  // stops sending the change as an event as the core does.
  it("the fake's moderation changes voice states", async () => {
    const core = new FakeCore();
    await core.serverMute(NIGHT_OWLS, '1001', true);
    await core.serverDeafen(NIGHT_OWLS, '1001', true);
    await core.moveMember(NIGHT_OWLS, '1001', CHANNELS.quiet);
    await core.disconnectMember(NIGHT_OWLS, '1001');
    const states = (await drain(core)).filter(MobileEvent.VoiceStateChanged.instanceOf).map((event) => event.inner.state);
    expect(states).toMatchObject([
      { userId: '1001', serverMute: true },
      { userId: '1001', serverDeaf: true },
      { userId: '1001', channelId: CHANNELS.quiet, serverMute: true, serverDeaf: true },
      { userId: '1001', channelId: undefined },
    ]);
    await core.serverMute(NIGHT_OWLS, '1001', false).then(
      () => {
        throw new Error('someone not in voice was muted');
      },
      (error) => expect(error).toMatchObject({ tag: 'Server' }),
    );
  });

  // Fails if blocking from music stops returning the list after, or an
  // unblock leaves the person in it.
  it('the fake blocks and unblocks from music', async () => {
    const core = new FakeCore();
    expect(await core.musicBlocks(NIGHT_OWLS)).toEqual([]);
    const blocked = await core.blockFromMusic(NIGHT_OWLS, '1001', true, 'spam');
    expect(blocked).toHaveLength(1);
    expect(blocked[0]).toMatchObject({ userId: '1001', reason: 'spam', blockedBy: SELF_ID });
    expect(await core.blockFromMusic(NIGHT_OWLS, '1001', false, '')).toEqual([]);
  });

  // Fails if the call stops sending its numbers once a second, or the ping
  // leaves 30–90 ms, or numbers go on after leaving.
  it('a call sends connection stats once a second, until it is left', async () => {
    jest.useFakeTimers();
    try {
      const core = new FakeCore({ statsMs: 1000 });
      await core.voiceJoin(NIGHT_OWLS, CHANNELS.lounge);
      await jest.advanceTimersByTimeAsync(3000);
      await core.voiceLeave();
      await jest.advanceTimersByTimeAsync(3000);
      jest.useRealTimers();
      const stats = (await drain(core)).filter(MobileEvent.ConnectionStats.instanceOf);
      expect(stats).toHaveLength(3);
      for (const event of stats) {
        expect(event.inner.channelId).toBe(CHANNELS.lounge);
        expect(event.inner.stats.pingMs).toBeGreaterThanOrEqual(30);
        expect(event.inner.stats.pingMs).toBeLessThanOrEqual(90);
      }
    } finally {
      jest.useRealTimers();
    }
  });
});
