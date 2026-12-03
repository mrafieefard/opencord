// The fake world FakeCore serves (plan Task 4): fixed ids, times relative to
// `now`, and every state a screen has to show. Three servers: Night Owls,
// connected, with chat, voice and music; Rust Club, reconnecting; Weekend
// Raid, refused.
import {
  AttachmentKind,
  ChannelKind,
  PluginChannelState,
  PresenceStatus,
  CommandOptionKindRecord,
  MusicPlayState,
  MusicRepeat,
  type ChannelAccess,
  type ChannelRecord,
  type CommandListRecord,
  type CommandOptionRecord,
  type CommandRecord,
  type DefaultSoundRecord,
  type MemberRecord,
  type MessageRecord,
  type MusicQueueItemRecord,
  type MusicSessionRecord,
  type MusicSettingsRecord,
  type MusicTrackRecord,
  type ServerEntry,
  type ServerSnapshot,
  type SoundboardSoundRecord,
  type UserRecord,
  type VoiceStateRecord,
  type ServerAccess,
  type RoleRecord,
  type PresenceRecord,
  ScreenShareResolution,
} from '@opencord/core-native';

import { KAI_PEER, MIRA_PEER } from './privateWorld';


export const SELF_ID = '1000';
export const NIGHT_OWLS = 'fake-night-owls';
export const RUST_CLUB = 'fake-rust-club';
export const WEEKEND_RAID = 'fake-weekend-raid';

export const CHANNELS = {
  general: '10',
  musicRequests: '11',
  textCategory: '30',
  offTopic: '12',
  voiceCategory: '31',
  lounge: '20',
  quiet: '21',
  helpDesk: '13',
  oldBoard: '14',
} as const;

const MINUTE = 60_000;

const people: [string, string][] = [
  [SELF_ID, 'Ava'],
  ['1001', 'Kai'],
  ['1002', 'Mira'],
  ['1003', 'Jonas'],
  ['1004', 'Priya'],
  ['1005', 'Tomás'],
  ['1006', 'Noor'],
  ['1007', 'Leo'],
];


export function user(id: string): UserRecord {
  const name = people.find(([personId]) => personId === id)?.[1] ?? `Person ${id}`;
  let publicKeyHex = `fake-peer-${id}`;
  if (id === '1001') publicKeyHex = KAI_PEER;
  else if (id === '1002') publicKeyHex = MIRA_PEER;
  else if (id === SELF_ID) publicKeyHex = 'self-peer';
  return { id, displayName: name, fingerprint: `FAKE-${id}-0000-0000`, publicKeyHex };
}

export function members(): MemberRecord[] {
  return people.map(([id]) => {
    let roleIds: string[] = [];
    if (id === SELF_ID) roleIds = ['2002'];
    else if (id === '1001') roleIds = ['2001'];
    return { user: user(id), roleIds, joinedAtMs: 1_791_374_400_000 };
  });
}

function channel(
  id: string,
  kind: ChannelKind,
  name: string,
  position: number,
  parentId?: string,
  topic?: string,
): ChannelRecord {
  return { id, kind, name, topic, parentId, position, userLimit: 0, textInVoice: false, plugin: undefined, overwrites: [], bitrate: 64_000 };
}

/** A plugin channel of [typeKey] (plugins M4): available, or its plugin stopped. */
function pluginChannel(id: string, name: string, position: number, parentId: string, typeKey: string, state: PluginChannelState): ChannelRecord {
  return { ...channel(id, ChannelKind.Plugin, name, position, parentId), plugin: { pluginId: typeKey, typeKey, state } };
}

export function fullAccess(channelId: string): ChannelAccess {
  return {
    channelId,
    view: true,
    readHistory: true,
    send: true,
    attach: true,
    connect: true,
    speak: true,
    manageMessages: false,
    musicAdd: true,
    musicControl: true,
    musicManageQueue: true,
    musicManage: false,
    useSoundboard: true,
    useExternalSounds: true,
    sendVoiceMessages: true,
    startActivities: true,
    manageChannel: false,
    muteMembers: true,
    deafenMembers: true,
    moveMembers: true,
    prioritySpeaker: true,
  };
}

function sound(id: string, name: string, emoji: string | undefined, byte: string, durationMs: number): SoundboardSoundRecord {
  return {
    id,
    name,
    emoji,
    volume: 100,
    sha256: byte.repeat(64),
    sizeBytes: 24_000,
    durationMs,
    uploaderId: '1001',
    createdAtMs: 1_761_000_000_000,
  };
}

/** Night Owls has three sounds, Rust Club one; the others none. */
export function soundboardSounds(serverKey: string): SoundboardSoundRecord[] {
  if (serverKey === NIGHT_OWLS) {
    return [
      sound('800001', 'Airhorn', '📯', 'a', 1_800),
      sound('800002', 'Owl hoot', '🦉', 'b', 1_200),
      sound('800003', 'Rimshot', undefined, 'c', 900),
    ];
  }
  if (serverKey === RUST_CLUB) return [sound('800101', 'Ferris', '🦀', 'd', 1_000)];
  return [];
}

/** The defaults every client has (opencord-common's DEFAULT_SOUNDS, in part). */
export const defaultSounds: DefaultSoundRecord[] = [
  { id: 'chime', name: 'Chime', emoji: '🔔', durationMs: 1_400 },
  { id: 'tada', name: 'Ta-da', emoji: '🎉', durationMs: 1_600 },
  { id: 'air-horn', name: 'Air horn', emoji: '📯', durationMs: 1_750 },
  { id: 'applause', name: 'Applause', emoji: '👏', durationMs: 3_000 },
];

function nightOwlsChannels(): ChannelRecord[] {
  return [
    channel(CHANNELS.general, ChannelKind.Text, 'general', 0, undefined, 'The usual chatter'),
    channel(CHANNELS.musicRequests, ChannelKind.Text, 'music-requests', 1),
    channel(CHANNELS.textCategory, ChannelKind.Category, 'Text', 2),
    channel(CHANNELS.offTopic, ChannelKind.Text, 'off-topic', 0, CHANNELS.textCategory),
    pluginChannel(CHANNELS.helpDesk, 'help-desk', 1, CHANNELS.textCategory, 'tickets', PluginChannelState.Available),
    pluginChannel(CHANNELS.oldBoard, 'old-board', 2, CHANNELS.textCategory, 'board', PluginChannelState.PluginStopped),
    channel(CHANNELS.voiceCategory, ChannelKind.Category, 'Voice', 3),
    { ...channel(CHANNELS.lounge, ChannelKind.Voice, 'Lounge', 0, CHANNELS.voiceCategory), textInVoice: true },
    channel(CHANNELS.quiet, ChannelKind.Voice, 'Quiet room', 1, CHANNELS.voiceCategory),
  ];
}

function voiceState(userId: string, channelId: string, selfMute = false): VoiceStateRecord {
  return {
    userId,
    channelId,
    thisDevice: false,
    selfMute,
    selfDeaf: false,
    serverMute: false,
    serverDeaf: false,
  };
}

export function emptyServerAccess(): ServerAccess {
  return {
    manageServer: false,
    manageChannels: false,
    manageRoles: false,
    kickMembers: false,
    banMembers: false,
    createInvite: false,
    manageNicknames: false,
    changeNickname: false,
    manageMessages: false,
    mentionEveryone: false,
    managePlugins: false,
    manageSoundboard: false,
    musicManage: false,
    muteMembers: false,
    deafenMembers: false,
    moveMembers: false,
    prioritySpeaker: false,
    video: false,
    screenshare: false,
    administrator: false,
  };
}

export function nightOwlsRoles(): RoleRecord[] {
  return [
    {
      // The role every member has; id is the snapshot's everyoneRoleId.
      id: '2000',
      name: '@everyone',
      color: 0,
      position: 0,
      hoist: false,
      mentionable: false,
      maxUploadBytes: 50_000_000,
      pluginId: undefined,
      // VIEW_CHANNEL, SEND_MESSAGES, READ_HISTORY, ATTACH_FILES, CONNECT.
      permissions: { bits: '66567' },
      access: { ...emptyServerAccess() },
    },
    {
      id: '2001',
      name: 'Moderators',
      color: 0x5865f2,
      position: 1,
      hoist: true,
      mentionable: true,
      maxUploadBytes: undefined,
      pluginId: undefined,
      permissions: { bits: '0' },
      access: {
        ...emptyServerAccess(),
        kickMembers: true,
        manageMessages: true,
      },
    },
    {
      id: '2002',
      name: 'Owner',
      color: 0,
      position: 2,
      hoist: true,
      mentionable: true,
      maxUploadBytes: undefined,
      pluginId: undefined,
      // ADMINISTRATOR is bit 63, the core's i64 minimum.
      permissions: { bits: '-9223372036854775808' },
      access: {
        manageServer: true,
        manageChannels: true,
        manageRoles: true,
        kickMembers: true,
        banMembers: true,
        createInvite: true,
        manageNicknames: true,
        changeNickname: true,
        manageMessages: true,
        mentionEveryone: true,
        managePlugins: true,
        manageSoundboard: true,
        musicManage: true,
        muteMembers: true,
        deafenMembers: true,
        moveMembers: true,
        prioritySpeaker: true,
        video: true,
        screenshare: true,
        administrator: true,
      },
    },
  ];
}

export function memberPresences(): PresenceRecord[] {
  const statuses = [
    PresenceStatus.Online,
    PresenceStatus.Idle,
    PresenceStatus.Dnd,
    PresenceStatus.Offline,
  ];
  return people.map(([id], idx) => ({
    userId: id,
    status: statuses[idx % statuses.length] ?? PresenceStatus.Offline,
  }));
}

export function snapshot(serverKey: string): ServerSnapshot {
  const channels = serverKey === NIGHT_OWLS ? nightOwlsChannels() : [];
  return {
    serverKey,
    selfUser: user(SELF_ID),
    name: entries().find((entry) => entry.key === serverKey)?.name ?? serverKey,
    description: '',
    ownerId: serverKey === NIGHT_OWLS ? SELF_ID : '1001',
    channels,
    access: channels.map((entry) => fullAccess(entry.id)),
    roles: serverKey === NIGHT_OWLS ? nightOwlsRoles() : [],
    presences: memberPresences(),
    serverAccess:
      serverKey === NIGHT_OWLS
        ? {
            manageServer: true,
            manageChannels: true,
            manageRoles: true,
            kickMembers: true,
            banMembers: true,
            createInvite: true,
            manageNicknames: true,
            changeNickname: true,
            manageMessages: true,
            mentionEveryone: true,
            managePlugins: true,
            manageSoundboard: true,
            musicManage: true,
            muteMembers: true,
            deafenMembers: true,
            moveMembers: true,
            prioritySpeaker: true,
            video: true,
            screenshare: true,
            administrator: true,
          }
        : emptyServerAccess(),
    members: members(),
    voiceStates:
      serverKey === NIGHT_OWLS
        ? [voiceState('1001', CHANNELS.lounge), voiceState('1002', CHANNELS.lounge, true)]
        : [],
    streams:
      serverKey === NIGHT_OWLS
        ? [{ streamKey: `stream:${CHANNELS.lounge}:1001`, channelId: CHANNELS.lounge, userId: '1001', fps: 30, hasAudio: true, viewerCount: 1 }]
        : [],
    voiceEnabled: true,
    soundboard: { enabled: true, allowDefaultSounds: true, allowExternalSounds: true, cooldownMs: 3_000 },
    soundboardSounds: soundboardSounds(serverKey),
    voiceMessageMaxSeconds: 300,
    openJoin: false,
    everyoneRoleId: '2000',
    voiceSettings: {
      screenShareMaxResolution: ScreenShareResolution.P1080,
      screenShareMaxFps: 30,
      maxStreamViewers: 10,
      cameraAllowed: true,
      maxCameraParticipants: 8,
      maxVoiceBitrate: 96_000,
      afkChannelId: undefined,
      afkTimeoutS: 300,
      soundboardEnabled: true,
      allowDefaultSounds: true,
      allowExternalSounds: true,
      soundCooldownS: 3,
      maxSounds: 8,
    },
    uploadSettings: { blockedExtensions: [], voiceMessageMaxSeconds: 300, maxFileBytes: 50_000_000, maxAttachments: 10 },
    privateSettings: { enabled: true, friendsOnly: false, allowedByConfig: true },
    pluginUsers:
      serverKey === NIGHT_OWLS
        ? [
            {
              userId: '9002',
              pluginId: 'ticket-bot',
              name: 'Ticket Bot',
              avatarHash: undefined,
            },
          ]
        : [],
    commands: serverKey === NIGHT_OWLS ? nightOwlsCommands() : { commands: [], resultsPublic: true },
    // One plugin channel type and one activity; no activity runs in a call.
    pluginChannelTypes:
      serverKey === NIGHT_OWLS
        ? [
            {
              pluginId: 'tickets',
              typeKey: 'tickets',
              name: 'Tickets',
              description: 'Open and track support tickets',
              icon: 'assets/ticket.png',
              pluginName: 'Tickets',
            },
          ]
        : [],
    pluginActivities:
      serverKey === NIGHT_OWLS
        ? [
            {
              pluginId: 'paint',
              activityKey: 'paint',
              name: 'Paint together',
              description: 'Draw with everyone in the call',
              icon: 'assets/icon.png',
              pluginName: 'Shared Paint',
            },
          ]
        : [],
    activitySessions: [],
  };
}

function command(name: string, description: string, feature: string, more: Partial<CommandRecord> = {}): CommandRecord {
  return {
    name,
    description,
    options: [],
    feature,
    source: feature.startsWith('plugin:') ? feature : '',
    permissionSummary: '',
    aliases: [],
    needs: [],
    enabled: true,
    channelIds: [],
    ...more,
  };
}

function textOption(name: string, description: string, more: Partial<CommandOptionRecord> = {}): CommandOptionRecord {
  return {
    name,
    description,
    kind: CommandOptionKindRecord.Text,
    required: false,
    autocomplete: false,
    choices: [],
    min: 0,
    max: 0,
    ...more,
  };
}

function nightOwlsCommands(): CommandListRecord {
  return {
    resultsPublic: true,
    commands: [
      command('play', 'Play a song or playlist', 'music', {
        options: [textOption('query', 'A song, or a link', { required: true, autocomplete: true })],
        needs: ['musicAdd'],
        permissionSummary: 'Add music',
      }),
      command('skip', 'Skip this song', 'music', { needs: ['musicControl'], permissionSummary: 'Control playback' }),
      command('roll', 'Roll a raffle ticket', 'plugin:ticket-bot'),
      command('ticket', 'Open a support ticket', 'plugin:ticket-bot', {
        options: [textOption('topic', 'What it is about', { required: true }), textOption('note', 'Anything to know')],
      }),
    ],
  };
}

export function entries(): ServerEntry[] {
  return [
    { key: NIGHT_OWLS, name: 'Night Owls', host: 'night-owls.example', port: 7710, userId: SELF_ID },
    { key: RUST_CLUB, name: 'Rust Club', host: 'rust.example', port: 7710, userId: SELF_ID },
    { key: WEEKEND_RAID, name: 'Weekend Raid', host: 'raid.example', port: 7710 },
  ];
}

const lines: [string, string][] = [
  ['1001', 'evening all'],
  ['1002', 'hey **Kai**, did you see the new build?'],
  ['1001', 'yes! the queue finally keeps its order'],
  ['1003', '> the queue finally keeps its order\nabout time'],
  ['1004', 'anyone up for a round later?'],
  [SELF_ID, 'I am, after dinner'],
  ['1005', 'here is the config I use:\n```\nbitrate = 96000\nchannels = 2\n```'],
  ['1002', 'thanks <@1005>, trying it now'],
  ['1006', 'the release notes are at https://example.com/notes'],
  ['1001', 'I put a few songs in the queue in <#20>'],
  ['1007', '_quietly_ joins'],
  ['9002', 'Welcome! Ticket bot is active in this channel.'],
  ['1003', 'did the ~~old~~ new mic arrive?'],
];

/** `count` messages in `channelId`, oldest first, ending a few minutes before `now`. */
export function history(channelId: string, count: number, now: number, firstId: number): MessageRecord[] {
  return Array.from({ length: count }, (_, index) => {
    const [authorId, content] = lines[index % lines.length] ?? ['1001', 'hi'];
    const message: MessageRecord = {
      id: String(firstId + index),
      channelId,
      authorId,
      content,
      createdAtMs: now - (count - index) * 7 * MINUTE,
      attachments: [],
    };
    if (index === count - 20) {
      message.content = '';
      message.attachments = [
        {
          id: String(firstId + index + 50_000),
          filename: 'sunset.jpg',
          contentType: 'image/jpeg',
          sizeBytes: 812_000,
          kind: AttachmentKind.Image,
          width: 1600,
          height: 1200,
          hasThumbnail: true,
          thumbnailWidth: 400,
          thumbnailHeight: 300,
          animated: false,
          waveform: [],
        },
      ];
    }
    if (index === count - 6) {
      message.authorId = '1002';
      message.content = '';
      message.attachments = [
        {
          id: String(firstId + index + 50_000),
          filename: 'voice-message.ogg',
          contentType: 'audio/ogg',
          sizeBytes: 52_000,
          kind: AttachmentKind.VoiceMessage,
          durationMs: 13_000,
          hasThumbnail: false,
          animated: false,
          waveform: Array.from({ length: 128 }, (_, at) => Math.round(40 + 200 * Math.abs(Math.sin(at / 5)) * (at % 9 === 0 ? 0.3 : 1))),
        },
      ];
    }
    if (index === count - 3) {
      message.content = 'Check out these photos and the project spec:';
      message.attachments = [
        {
          id: String(firstId + index + 50_000),
          filename: 'sunset.jpg',
          contentType: 'image/jpeg',
          sizeBytes: 812_000,
          kind: AttachmentKind.Image,
          width: 1600,
          height: 1200,
          hasThumbnail: true,
          thumbnailWidth: 400,
          thumbnailHeight: 300,
          animated: false,
          waveform: [],
        },
        {
          id: String(firstId + index + 50_001),
          filename: 'aurora.png',
          contentType: 'image/png',
          sizeBytes: 1_240_000,
          kind: AttachmentKind.Image,
          width: 1200,
          height: 800,
          hasThumbnail: true,
          thumbnailWidth: 400,
          thumbnailHeight: 266,
          animated: false,
          waveform: [],
        },
        {
          id: String(firstId + index + 50_002),
          filename: 'client-spec.pdf',
          contentType: 'application/pdf',
          sizeBytes: 2_450_000,
          kind: AttachmentKind.File,
          hasThumbnail: false,
          animated: false,
          waveform: [],
        },
      ];
    }
    if (index === count - 1) {
      message.authorId = '1001';
      message.content = 'Here are the media files from the demo:';
      message.attachments = [
        {
          id: '50010',
          filename: 'intro.mp4',
          contentType: 'video/mp4',
          sizeBytes: 30_567,
          kind: AttachmentKind.Video,
          width: 640,
          height: 360,
          durationMs: 5_000,
          hasThumbnail: false,
          animated: true,
          waveform: [],
        },
        {
          id: '50011',
          filename: 'song.mp3',
          contentType: 'audio/mpeg',
          sizeBytes: 6_430,
          kind: AttachmentKind.Audio,
          durationMs: 4_000,
          hasThumbnail: false,
          animated: false,
          waveform: [],
        },
        {
          id: '50012',
          filename: 'notes.txt',
          contentType: 'text/plain',
          sizeBytes: 39,
          kind: AttachmentKind.File,
          hasThumbnail: false,
          animated: false,
          waveform: [],
        },
      ];
    }
    return message;
  });
}

export function track(title: string, artist: string, durationMs: number, local = false): MusicTrackRecord {
  return {
    title,
    artist,
    durationMs,
    isStream: false,
    isSeekable: true,
    source: local ? 'local' : 'youtube',
    sourceDisplayName: local ? 'Local' : 'YouTube',
    uri: local ? '' : `https://music.example/${encodeURIComponent(title)}`,
    artworkId: local ? '' : `art-${title}`,
    localSongId: local ? `7${title.length}` : undefined,
    removable: local,
  };
}

export const catalogue: MusicTrackRecord[] = [
  track('Midnight City', 'M83', 243_000),
  track('Night Owl', 'Galimatias', 210_000),
  track('Breathe', 'Télépopmusik', 280_000),
  track('Holocene', 'Bon Iver', 337_000),
  track('Our dinner theme', 'Ava', 95_000, true),
  track('Weightless', 'Marconi Union', 480_000),
  track('Intro', 'The xx', 128_000),
  track('Teardrop', 'Massive Attack', 330_000),
];

let nextItem = 1;
export function item(trackRecord: MusicTrackRecord, requesterId: string, addedAtMs: number): MusicQueueItemRecord {
  nextItem += 1;
  return { itemId: `item-${nextItem}`, track: trackRecord, requesterId, addedAtMs };
}

export function session(channelId: string, now: number): MusicSessionRecord {
  const playing = channelId === CHANNELS.lounge;
  const [first, ...rest] = catalogue;
  return {
    channelId,
    version: 1,
    state: playing ? MusicPlayState.Playing : MusicPlayState.Idle,
    nowPlaying: playing && first ? item(first, '1001', now - 2 * MINUTE) : undefined,
    queue: playing ? rest.slice(0, 6).map((entry) => item(entry, '1002', now - MINUTE)) : [],
    history: playing
      ? [...catalogue, ...catalogue].slice(0, 10).map((entry) => item(entry, '1003', now - 30 * MINUTE))
      : [],
    positionMs: playing ? 72_000 : 0,
    anchorMs: now,
    repeat: MusicRepeat.Off,
    shuffle: false,
    waitingForNode: false,
    pausedEmpty: false,
    skipVotes: [],
    skipVotesNeeded: 2,
  };
}

export function musicSettings(): MusicSettingsRecord {
  return {
    supported: true,
    enabled: true,
    configured: true,
    hasNodes: true,
    localSongs: true,
    availableSources: ['youtube', 'soundcloud'],
    defaultSource: 'youtube',
    allowLinks: true,
    voteSkip: true,
  };
}
