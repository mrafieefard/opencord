// Every permission as people read it: a port of the desktop's
// `app/lib/features/settings/server/permission_info.dart` (§8.2): the same
// groups, order, names and sentences. A permission is named by its
// `bitflags` name (`permissionNames` in the facade); JavaScript never does
// bit arithmetic on the set itself.

export interface PermissionInfo {
  /** The `bitflags` name in `crates/opencord-common/src/permissions.rs`. */
  name: string;
  label: string;
  description: string;
  /** Whether a channel can allow or deny it (the desktop's Permissions tab). */
  perChannel: boolean;
  /** Reserved for a later phase: saved, but nothing uses it yet. */
  later: boolean;
}

export interface PermissionGroup {
  title: string;
  permissions: PermissionInfo[];
}

function info(name: string, label: string, description: string, flags: { perChannel?: false; later?: true } = {}): PermissionInfo {
  return { name, label, description, perChannel: flags.perChannel ?? true, later: flags.later ?? false };
}

const NOT_PER_CHANNEL = { perChannel: false } as const;
const LATER = { later: true } as const;

/** General · Text · Members · Voice & video · Soundboard · Music · Advanced. */
export const permissionGroups: readonly PermissionGroup[] = [
  {
    title: 'General',
    permissions: [
      info('VIEW_CHANNEL', 'View channels', 'See channels and what is in them'),
      info('MANAGE_CHANNELS', 'Manage channels', 'Create, edit, reorder and delete channels'),
      info('MANAGE_ROLES', 'Manage roles', 'Create and edit roles below their own, and give them out', NOT_PER_CHANNEL),
      info('CREATE_INVITE', 'Create invites', 'Make invite links to bring people in'),
      info('MANAGE_SERVER', 'Manage server', 'Change the name, description and who may join', NOT_PER_CHANNEL),
      info('MANAGE_PLUGINS', 'Manage plugins', 'Install, configure and remove plugins, and create dev tokens.', NOT_PER_CHANNEL),
      info('CHANGE_NICKNAME', 'Change nickname', 'Pick their own name on this server', NOT_PER_CHANNEL),
      info('MANAGE_NICKNAMES', 'Manage nicknames', "Change other members' nicknames", NOT_PER_CHANNEL),
    ],
  },
  {
    title: 'Text',
    permissions: [
      info('SEND_MESSAGES', 'Send messages', 'Write in text channels'),
      info('READ_HISTORY', 'Read message history', 'Read what was written before they arrived'),
      info('MANAGE_MESSAGES', 'Manage messages', "Delete and pin other people's messages"),
      info('ATTACH_FILES', 'Attach files', 'Send files and images'),
      info('SEND_VOICE_MESSAGES', 'Send voice messages', 'Record and send voice messages'),
      info('MENTION_EVERYONE', 'Mention @everyone', 'Notify everyone who can see the channel at once'),
    ],
  },
  {
    title: 'Members',
    permissions: [
      info('KICK_MEMBERS', 'Kick members', 'Remove members below their own role; they can come back', NOT_PER_CHANNEL),
      info('BAN_MEMBERS', 'Ban members', 'Remove members below their own role for good', NOT_PER_CHANNEL),
    ],
  },
  {
    title: 'Voice & video',
    permissions: [
      info('CONNECT', 'Connect', 'Join voice channels'),
      info('SPEAK', 'Speak', 'Talk in voice channels', LATER),
      info('VIDEO', 'Video', 'Turn on their camera', LATER),
      info('SCREENSHARE', 'Share screen', 'Show their screen in voice channels', LATER),
      info('START_ACTIVITIES', 'Start activities', "Start a plugin's activity in a voice call they're in"),
      info('USE_VOICE_ACTIVITY', 'Use voice activity', 'Talk without holding push-to-talk', LATER),
      info('PRIORITY_SPEAKER', 'Priority speaker', 'Be heard over others', LATER),
      info('MUTE_MEMBERS', 'Mute members', 'Mute others for everyone', LATER),
      info('DEAFEN_MEMBERS', 'Deafen members', 'Deafen others for everyone', LATER),
      info('MOVE_MEMBERS', 'Move members', 'Move or disconnect others, and join full channels', LATER),
    ],
  },
  {
    title: 'Soundboard',
    permissions: [
      info('USE_SOUNDBOARD', 'Use soundboard', 'Play sounds in voice channels', LATER),
      info('USE_EXTERNAL_SOUNDS', 'Use sounds from other servers', "Play sounds this server doesn't have", LATER),
      info('MANAGE_SOUNDBOARD', 'Manage soundboard', "Add, edit and remove this server's sounds", { perChannel: false, later: true }),
    ],
  },
  {
    title: 'Music',
    permissions: [
      info('MUSIC_ADD', 'Add music', 'Search and add tracks; remove or skip their own'),
      info('MUSIC_CONTROL', 'Control playback', 'Pause, resume, seek, skip, repeat and shuffle'),
      info('MUSIC_MANAGE_QUEUE', 'Manage the queue', "Reorder, remove anyone's tracks, clear, play next and play now"),
      info('MUSIC_MANAGE', 'Manage music', 'Stop the player, block members from music, and music settings'),
      info(
        'MUSIC_ALL_LOCAL_SONGS',
        'Access all uploaded songs',
        'Find every song uploaded to this server in music search, not only their own. It does not let them remove other people’s songs.',
      ),
    ],
  },
  {
    title: 'Advanced',
    permissions: [info('ADMINISTRATOR', 'Administrator', 'Every permission everywhere', NOT_PER_CHANNEL)],
  },
];

/** Every permission, in the groups' order. */
export const allPermissions: readonly PermissionInfo[] = permissionGroups.flatMap((group) => group.permissions);

/** What a channel's Permissions page lists: the permissions a channel can allow or deny. */
export const channelPermissions: readonly PermissionInfo[] = allPermissions.filter((permission) => permission.perChannel);

/** The row's title as the desktop writes it: `(later)` after one nothing uses yet. */
export function permissionTitle(permission: PermissionInfo): string {
  return permission.later ? `${permission.label} (later)` : permission.label;
}
