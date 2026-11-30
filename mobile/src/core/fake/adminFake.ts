// The server-running calls of the fake core (phone P4): each applies its
// call to a copy of the server's snapshot, emits the events the core sends
// after it, and refuses with the server's own words where the server does
// (handlers/roles.rs, members.rs, channels.rs). The fake doesn't check who
// may do what: tests drive a refusal with `failNext`, and the phone hides
// what its user may not do (P0's gates).
import {
  ChannelKind,
  MobileError,
  MobileEvent,
  OverwriteTarget,
  type BanRecord,
  type ChannelChangesRecord,
  type ChannelPositionRecord,
  type ChannelRecord,
  type CommandListRecord,
  type CommandSettingsChangesRecord,
  type MemberRecord,
  type OverwriteRecord,
  type RoleChangesRecord,
  type RoleRecord,
  type ServerChangesRecord,
  type ServerSnapshot,
  type SoundDraftRecord,
  type SoundSelectionRecord,
  type SoundboardSoundChangesRecord,
  type SoundboardSoundRecord,
  type VoiceSettingsChangesRecord,
} from '@opencord/core-native';

import { SELF_ID, snapshot } from './world';

/** The longest sound the server takes, as the trim editor clamps it. */
export const SOUND_MAX_MS = 5_000;
/** How long a file the fake's trim editor opens is. */
export const FAKE_DRAFT_MS = 6_500;


function refuse(code: string, message: string): never {
  throw new MobileError.Server({ code, message, retryAfterMs: undefined });
}

function bits(set: { bits: string }): bigint {
  return BigInt.asIntN(64, BigInt(set.bits));
}

/** One server, as the admin calls change it. */
interface ServerState {
  snap: ServerSnapshot;
  bans: BanRecord[];
}

export class FakeAdmin {
  private servers = new Map<string, ServerState>();
  /** Drafts the trim editor has open: a test checks it is empty after every way out. */
  readonly openDrafts = new Set<number>();
  private draftIds = 0;

  constructor(
    private readonly emit: (...events: MobileEvent[]) => void,
    private readonly newId: () => number,
    private readonly now: () => number,
  ) {}

  private state(serverKey: string): ServerState {
    let state = this.servers.get(serverKey);
    if (!state) {
      state = { snap: snapshot(serverKey), bans: [] };
      this.servers.set(serverKey, state);
    }
    return state;
  }

  /** What a Ready after the admin changed anything carries: the changed copy. */
  overlay(serverKey: string): Partial<ServerSnapshot> {
    const state = this.servers.get(serverKey);
    if (!state) return {};
    const { channels, roles, members, name, description, iconHash, openJoin, voiceSettings, uploadSettings, privateSettings, soundboard, soundboardSounds, commands } = state.snap;
    return { channels, roles, members, name, description, iconHash, openJoin, voiceSettings, uploadSettings, privateSettings, soundboard, soundboardSounds, commands };
  }

  // The server ---------------------------------------------------------

  updateServer(serverKey: string, changes: ServerChangesRecord): void {
    const { snap } = this.state(serverKey);
    if (changes.name !== undefined) {
      if (changes.name.trim() === '') refuse('invalid_argument', 'the server needs a name');
      snap.name = changes.name.trim();
    }
    if (changes.description !== undefined) snap.description = changes.description;
    if (changes.openJoin !== undefined) snap.openJoin = changes.openJoin;
    this.serverInfo(serverKey);
  }

  setServerIcon(serverKey: string, source: string | undefined): void {
    const { snap } = this.state(serverKey);
    snap.iconHash = source === undefined ? undefined : `fake-icon-${source.length}`;
    this.serverInfo(serverKey);
  }

  private serverInfo(serverKey: string): void {
    const { snap } = this.state(serverKey);
    this.emit(
      new MobileEvent.ServerInfoChanged({
        serverKey,
        name: snap.name,
        description: snap.description,
        iconHash: snap.iconHash,
        openJoin: snap.openJoin,
        everyoneRoleId: snap.everyoneRoleId,
      }),
    );
  }

  // Channels -----------------------------------------------------------

  private channel(serverKey: string, channelId: string): ChannelRecord {
    const found = this.state(serverKey).snap.channels.find((channel) => channel.id === channelId);
    if (!found) refuse('not_found', 'channel');
    return found;
  }

  private checkParent(serverKey: string, parentId: string | undefined): string | undefined {
    if (parentId === undefined || parentId === '0') return undefined;
    if (this.channel(serverKey, parentId).kind !== ChannelKind.Category) refuse('invalid_argument', 'the parent must be a category');
    return parentId;
  }

  private upsertChannel(serverKey: string, channel: ChannelRecord): void {
    const { snap } = this.state(serverKey);
    snap.channels = snap.channels.some((c) => c.id === channel.id)
      ? snap.channels.map((c) => (c.id === channel.id ? channel : c))
      : [...snap.channels, channel];
    this.emit(new MobileEvent.ChannelUpserted({ serverKey, channel }));
  }

  createChannel(serverKey: string, kind: ChannelKind, name: string, topic: string | undefined, parentId: string | undefined): ChannelRecord {
    if (kind === ChannelKind.Plugin) refuse('invalid_argument', 'plugin channels aren\'t made here');
    if (name.trim() === '') refuse('invalid_argument', 'the channel needs a name');
    const parent = kind === ChannelKind.Category ? undefined : this.checkParent(serverKey, parentId);
    const { snap } = this.state(serverKey);
    const channel: ChannelRecord = {
      id: String(this.newId()),
      kind,
      name: name.trim(),
      topic: kind === ChannelKind.Text ? topic : undefined,
      parentId: parent,
      position: Math.max(-1, ...snap.channels.map((c) => c.position)) + 1,
      overwrites: [],
      bitrate: 64_000,
      userLimit: 0,
      textInVoice: false,
      plugin: undefined,
    };
    this.upsertChannel(serverKey, channel);
    return channel;
  }

  updateChannel(serverKey: string, channelId: string, changes: ChannelChangesRecord): void {
    const channel = this.channel(serverKey, channelId);
    const next: ChannelRecord = { ...channel };
    if (changes.name !== undefined) {
      if (changes.name.trim() === '') refuse('invalid_argument', 'the channel needs a name');
      next.name = changes.name.trim();
    }
    if (changes.topic !== undefined) next.topic = changes.topic;
    if (changes.parentId !== undefined) next.parentId = this.checkParent(serverKey, changes.parentId);
    if (changes.bitrate !== undefined) next.bitrate = changes.bitrate;
    if (changes.userLimit !== undefined) next.userLimit = changes.userLimit;
    if (changes.textInVoice !== undefined) next.textInVoice = changes.textInVoice;
    this.upsertChannel(serverKey, next);
  }

  deleteChannel(serverKey: string, channelId: string): void {
    const channel = this.channel(serverKey, channelId);
    const { snap } = this.state(serverKey);
    snap.channels = snap.channels.filter((c) => c.id !== channel.id);
    // What was in a deleted category is out of every category.
    for (const child of snap.channels.filter((c) => c.parentId === channel.id)) this.upsertChannel(serverKey, { ...child, parentId: undefined });
    this.emit(new MobileEvent.ChannelDeleted({ serverKey, channelId }));
  }

  reorderChannels(serverKey: string, positions: ChannelPositionRecord[]): void {
    if (positions.length === 0) refuse('invalid_argument', 'no channels to reorder');
    for (const { channelId, position } of positions) {
      const channel = this.channel(serverKey, channelId);
      if (channel.position !== position) this.upsertChannel(serverKey, { ...channel, position });
    }
  }

  setChannelOverwrite(serverKey: string, channelId: string, overwrite: OverwriteRecord): void {
    const channel = this.channel(serverKey, channelId);
    if ((bits(overwrite.allow) & bits(overwrite.deny)) !== 0n) refuse('invalid_argument', 'a permission can\'t be both allowed and denied');
    const rest = channel.overwrites.filter((o) => !(o.targetKind === overwrite.targetKind && o.targetId === overwrite.targetId));
    this.upsertChannel(serverKey, { ...channel, overwrites: [...rest, overwrite] });
  }

  deleteChannelOverwrite(serverKey: string, channelId: string, targetKind: OverwriteTarget, targetId: string): void {
    const channel = this.channel(serverKey, channelId);
    this.upsertChannel(serverKey, {
      ...channel,
      overwrites: channel.overwrites.filter((o) => !(o.targetKind === targetKind && o.targetId === targetId)),
    });
  }

  // Roles --------------------------------------------------------------

  private role(serverKey: string, roleId: string): RoleRecord {
    const found = this.state(serverKey).snap.roles.find((role) => role.id === roleId);
    if (!found) refuse('not_found', 'role');
    return found;
  }

  private upsertRole(serverKey: string, role: RoleRecord): void {
    const { snap } = this.state(serverKey);
    snap.roles = snap.roles.some((r) => r.id === role.id) ? snap.roles.map((r) => (r.id === role.id ? role : r)) : [...snap.roles, role];
    this.emit(new MobileEvent.RoleUpserted({ serverKey, role }));
  }

  createRole(serverKey: string, name: string, color: number, permissions: { bits: string }, hoist: boolean, mentionable: boolean, maxUploadBytes: number | undefined): RoleRecord {
    if (name.trim() === '') refuse('invalid_argument', 'the role needs a name');
    const { snap } = this.state(serverKey);
    // A new role sits just above @everyone: the others move up one.
    for (const other of snap.roles.filter((r) => r.id !== snap.everyoneRoleId)) this.upsertRole(serverKey, { ...other, position: other.position + 1 });
    const role: RoleRecord = {
      id: String(this.newId()),
      name: name.trim(),
      color,
      position: 1,
      hoist,
      mentionable,
      maxUploadBytes,
      pluginId: undefined,
      permissions,
      access: { ...snap.serverAccess, administrator: false },
    };
    this.upsertRole(serverKey, role);
    return role;
  }

  updateRole(serverKey: string, roleId: string, changes: RoleChangesRecord): void {
    const role = this.role(serverKey, roleId);
    const isEveryone = roleId === this.state(serverKey).snap.everyoneRoleId;
    if (changes.name !== undefined) {
      if (isEveryone) refuse('invalid_argument', '@everyone cannot be renamed');
      if (changes.name.trim() === '') refuse('invalid_argument', 'the role needs a name');
    }
    if (isEveryone && changes.maxUploadBytes === 0) refuse('invalid_argument', '@everyone needs an upload limit');
    this.upsertRole(serverKey, {
      ...role,
      name: changes.name?.trim() ?? role.name,
      color: changes.color ?? role.color,
      permissions: changes.permissions ?? role.permissions,
      hoist: changes.hoist ?? role.hoist,
      mentionable: changes.mentionable ?? role.mentionable,
      // 0 removes the role's own limit.
      maxUploadBytes: changes.maxUploadBytes === undefined ? role.maxUploadBytes : changes.maxUploadBytes === 0 ? undefined : changes.maxUploadBytes,
    });
  }

  deleteRole(serverKey: string, roleId: string): void {
    const role = this.role(serverKey, roleId);
    const { snap } = this.state(serverKey);
    if (role.id === snap.everyoneRoleId) refuse('invalid_argument', '@everyone cannot be deleted');
    snap.roles = snap.roles.filter((r) => r.id !== roleId);
    this.emit(new MobileEvent.RoleDeleted({ serverKey, roleId }));
    for (const member of snap.members.filter((m) => m.roleIds.includes(roleId))) this.upsertMember(serverKey, { ...member, roleIds: member.roleIds.filter((id) => id !== roleId) });
  }

  /** The roles listed, lowest first, swap among the positions they hold. */
  reorderRoles(serverKey: string, roleIds: string[]): void {
    const { snap } = this.state(serverKey);
    const roles = roleIds.map((id) => this.role(serverKey, id));
    if (roles.some((r) => r.id === snap.everyoneRoleId)) refuse('invalid_argument', '@everyone cannot be moved');
    const held = roles.map((r) => r.position).sort((a, b) => a - b);
    roles.forEach((role, index) => {
      const position = held[index];
      if (position !== undefined && position !== role.position) this.upsertRole(serverKey, { ...role, position });
    });
  }

  // Members and bans ---------------------------------------------------

  private member(serverKey: string, userId: string): MemberRecord {
    const found = this.state(serverKey).snap.members.find((m) => m.user.id === userId);
    if (!found) refuse('not_found', 'member');
    return found;
  }

  private upsertMember(serverKey: string, member: MemberRecord): void {
    const { snap } = this.state(serverKey);
    snap.members = snap.members.map((m) => (m.user.id === member.user.id ? member : m));
    this.emit(new MobileEvent.MemberUpserted({ serverKey, member }));
  }

  addMemberRole(serverKey: string, userId: string, roleId: string): void {
    const member = this.member(serverKey, userId);
    this.role(serverKey, roleId);
    if (roleId === this.state(serverKey).snap.everyoneRoleId) refuse('invalid_argument', 'every member has @everyone; it cannot be added or removed');
    if (!member.roleIds.includes(roleId)) this.upsertMember(serverKey, { ...member, roleIds: [...member.roleIds, roleId] });
  }

  removeMemberRole(serverKey: string, userId: string, roleId: string): void {
    const member = this.member(serverKey, userId);
    if (roleId === this.state(serverKey).snap.everyoneRoleId) refuse('invalid_argument', 'every member has @everyone; it cannot be added or removed');
    this.upsertMember(serverKey, { ...member, roleIds: member.roleIds.filter((id) => id !== roleId) });
  }

  private mayRemove(serverKey: string, userId: string): MemberRecord {
    const member = this.member(serverKey, userId);
    if (userId === SELF_ID) refuse('invalid_argument', 'you cannot do that to yourself');
    if (userId === this.state(serverKey).snap.ownerId) refuse('permission_denied', 'you cannot do that to the owner');
    return member;
  }

  kickMember(serverKey: string, userId: string, _reason: string | undefined): void {
    this.mayRemove(serverKey, userId);
    this.removeMember(serverKey, userId);
  }

  banMember(serverKey: string, userId: string, reason: string | undefined): void {
    const member = this.mayRemove(serverKey, userId);
    const state = this.state(serverKey);
    state.bans = [...state.bans, { user: member.user, reason, bannedBy: SELF_ID, createdAtMs: this.now() }];
    this.removeMember(serverKey, userId);
  }

  private removeMember(serverKey: string, userId: string): void {
    const { snap } = this.state(serverKey);
    snap.members = snap.members.filter((m) => m.user.id !== userId);
    this.emit(new MobileEvent.MemberLeft({ serverKey, userId }));
  }

  unbanMember(serverKey: string, userId: string): void {
    const state = this.state(serverKey);
    if (!state.bans.some((ban) => ban.user.id === userId)) refuse('not_found', 'ban');
    state.bans = state.bans.filter((ban) => ban.user.id !== userId);
  }

  fetchBans(serverKey: string): BanRecord[] {
    return [...this.state(serverKey).bans];
  }

  // Settings -----------------------------------------------------------

  updateVoiceSettings(serverKey: string, changes: VoiceSettingsChangesRecord): void {
    const { snap } = this.state(serverKey);
    const { afkChannelId, ...rest } = changes;
    const set = Object.fromEntries(Object.entries(rest).filter(([, value]) => value !== undefined));
    snap.voiceSettings = {
      ...snap.voiceSettings,
      ...set,
      // "0" clears the AFK channel.
      afkChannelId: afkChannelId === undefined ? snap.voiceSettings.afkChannelId : afkChannelId === '0' ? undefined : afkChannelId,
    };
    const v = snap.voiceSettings;
    snap.soundboard = { enabled: v.soundboardEnabled, allowDefaultSounds: v.allowDefaultSounds, allowExternalSounds: v.allowExternalSounds, cooldownMs: v.soundCooldownS * 1000 };
    this.emit(
      new MobileEvent.SoundboardSettingsChanged({ serverKey, settings: snap.soundboard }),
      new MobileEvent.VoiceSettingsChanged({ serverKey, settings: v }),
    );
  }

  updateUploadSettings(serverKey: string, blocked: string[] | undefined): void {
    const { snap } = this.state(serverKey);
    if (blocked !== undefined) {
      const clean = blocked.map((extension) => extension.trim().toLowerCase().replace(/^\./, ''));
      if (clean.some((extension) => !/^[a-z0-9.]{1,20}$/.test(extension))) refuse('invalid_argument', 'not a file extension');
      snap.uploadSettings = { ...snap.uploadSettings, blockedExtensions: [...new Set(clean)] };
    }
    this.emit(new MobileEvent.UploadSettingsChanged({ serverKey, settings: snap.uploadSettings }));
  }

  updatePrivateSettings(serverKey: string, enabled: boolean | undefined, friendsOnly: boolean | undefined): void {
    const { snap } = this.state(serverKey);
    if (enabled && !snap.privateSettings.allowedByConfig) refuse('invalid_argument', 'private messages are turned off in the server\'s config');
    snap.privateSettings = { ...snap.privateSettings, enabled: enabled ?? snap.privateSettings.enabled, friendsOnly: friendsOnly ?? snap.privateSettings.friendsOnly };
    this.emit(new MobileEvent.PrivateSettingsChanged({ serverKey, settings: snap.privateSettings }));
  }

  commandSettings(serverKey: string): CommandListRecord {
    return this.state(serverKey).snap.commands;
  }

  updateCommandSettings(serverKey: string, changes: CommandSettingsChangesRecord): CommandListRecord {
    const { snap } = this.state(serverKey);
    if (!snap.commands.commands.some((c) => c.name === changes.name && c.source === changes.source)) refuse('not_found', 'command');
    snap.commands = {
      ...snap.commands,
      commands: snap.commands.commands.map((c) =>
        c.name === changes.name && c.source === changes.source ? { ...c, enabled: changes.enabled ?? c.enabled } : c,
      ),
    };
    this.emit(new MobileEvent.CommandsUpdated({ serverKey, commands: snap.commands }));
    return snap.commands;
  }

  // Soundboard sounds --------------------------------------------------

  private sound(serverKey: string, soundId: string): SoundboardSoundRecord {
    const found = this.state(serverKey).snap.soundboardSounds.find((sound) => sound.id === soundId);
    if (!found) refuse('not_found', 'sound');
    return found;
  }

  updateSoundboardSound(serverKey: string, soundId: string, changes: SoundboardSoundChangesRecord): SoundboardSoundRecord {
    const sound = this.sound(serverKey, soundId);
    if (changes.name !== undefined && changes.name.trim() === '') refuse('invalid_argument', 'the sound needs a name');
    const next: SoundboardSoundRecord = {
      ...sound,
      name: changes.name?.trim() ?? sound.name,
      // An empty emoji clears it.
      emoji: changes.emoji === undefined ? sound.emoji : changes.emoji === '' ? undefined : changes.emoji,
      volume: changes.volume ?? sound.volume,
    };
    this.putSound(serverKey, next);
    return next;
  }

  private putSound(serverKey: string, sound: SoundboardSoundRecord): void {
    const { snap } = this.state(serverKey);
    snap.soundboardSounds = snap.soundboardSounds.some((s) => s.id === sound.id)
      ? snap.soundboardSounds.map((s) => (s.id === sound.id ? sound : s))
      : [...snap.soundboardSounds, sound];
    this.emit(new MobileEvent.SoundboardSoundUpserted({ serverKey, sound }));
  }

  deleteSoundboardSound(serverKey: string, soundId: string): void {
    this.sound(serverKey, soundId);
    const { snap } = this.state(serverKey);
    snap.soundboardSounds = snap.soundboardSounds.filter((s) => s.id !== soundId);
    this.emit(new MobileEvent.SoundboardSoundDeleted({ serverKey, soundId }));
  }

  soundboardOpenDraft(path: string): SoundDraftRecord {
    if (path === '') refuse('invalid_argument', 'no file');
    this.draftIds += 1;
    this.openDrafts.add(this.draftIds);
    return {
      draftId: this.draftIds,
      durationMs: FAKE_DRAFT_MS,
      waveform: Array.from({ length: 96 }, (_, index) => Math.abs(Math.sin(index / 7)) * (index % 5 === 0 ? 0.5 : 1)),
    };
  }

  private checkSelection(selection: SoundSelectionRecord): void {
    if (!this.openDrafts.has(selection.draftId)) refuse('not_found', 'the draft is closed');
    if (selection.lengthMs === 0 || selection.lengthMs > SOUND_MAX_MS) refuse('invalid_argument', 'a sound is at most 5 seconds');
    if (selection.startMs + selection.lengthMs > FAKE_DRAFT_MS) refuse('invalid_argument', 'the selection runs past the end of the file');
  }

  soundboardPreviewDraft(selection: SoundSelectionRecord): void {
    this.checkSelection(selection);
  }

  soundboardUpload(serverKey: string, selection: SoundSelectionRecord, name: string, emoji: string | undefined): SoundboardSoundRecord {
    this.checkSelection(selection);
    if (name.trim() === '') refuse('invalid_argument', 'the sound needs a name');
    const { snap } = this.state(serverKey);
    if (snap.soundboardSounds.length >= snap.voiceSettings.maxSounds) refuse('invalid_argument', 'the soundboard is full');
    const id = String(this.newId());
    const sound: SoundboardSoundRecord = {
      id,
      name: name.trim(),
      emoji: emoji === '' ? undefined : emoji,
      volume: selection.volume,
      sha256: id.padStart(64, '0'),
      sizeBytes: selection.lengthMs * 16,
      durationMs: selection.lengthMs,
      uploaderId: SELF_ID,
      createdAtMs: this.now(),
    };
    this.putSound(serverKey, sound);
    return sound;
  }

  soundboardCloseDraft(draftId: number): void {
    this.openDrafts.delete(draftId);
  }
}

