import { allPermissions, channelPermissions, permissionGroups, permissionTitle } from '../permissionInfo';

// The facade's own list, written out in crates/opencord-mobile/src/api/permissions.rs
// (EVERY_NAME). A permission added there fails the first test until it is added here.
const EVERY_BITFLAGS_NAME = [
  'VIEW_CHANNEL', 'SEND_MESSAGES', 'READ_HISTORY', 'MANAGE_MESSAGES', 'MANAGE_CHANNELS', 'MANAGE_ROLES',
  'KICK_MEMBERS', 'BAN_MEMBERS', 'CREATE_INVITE', 'MANAGE_SERVER', 'ATTACH_FILES', 'MENTION_EVERYONE',
  'CHANGE_NICKNAME', 'MANAGE_NICKNAMES', 'SEND_VOICE_MESSAGES', 'MANAGE_PLUGINS', 'CONNECT', 'SPEAK',
  'VIDEO', 'SCREENSHARE', 'MUTE_MEMBERS', 'DEAFEN_MEMBERS', 'MOVE_MEMBERS', 'PRIORITY_SPEAKER',
  'USE_VOICE_ACTIVITY', 'USE_SOUNDBOARD', 'USE_EXTERNAL_SOUNDS', 'MANAGE_SOUNDBOARD', 'MUSIC_ADD',
  'MUSIC_CONTROL', 'MUSIC_MANAGE_QUEUE', 'MUSIC_MANAGE', 'MUSIC_ALL_LOCAL_SONGS', 'START_ACTIVITIES',
  'ADMINISTRATOR',
];

describe('permissionInfo', () => {
  // Fails if a bitflags name is missing from the list, listed twice, or the list names one that doesn't exist.
  it('lists every bitflags name exactly once', () => {
    const listed = allPermissions.map((permission) => permission.name);
    expect([...listed].sort()).toEqual([...EVERY_BITFLAGS_NAME].sort());
    expect(new Set(listed).size).toBe(listed.length);
  });

  // Fails if a group is reordered, renamed or dropped from the desktop's order.
  it('has the desktop groups in its order', () => {
    expect(permissionGroups.map((group) => group.title)).toEqual([
      'General', 'Text', 'Members', 'Voice & video', 'Soundboard', 'Music', 'Advanced',
    ]);
    expect(permissionGroups.map((group) => group.permissions.length)).toEqual([8, 6, 2, 10, 3, 5, 1]);
  });

  // Fails if a channel could allow or deny what only a server-wide page may (Administrator, Manage roles ...).
  it('lets a channel set only the per-channel permissions', () => {
    const names = channelPermissions.map((permission) => permission.name);
    for (const serverWide of ['ADMINISTRATOR', 'MANAGE_ROLES', 'MANAGE_SERVER', 'MANAGE_PLUGINS', 'KICK_MEMBERS', 'BAN_MEMBERS', 'CHANGE_NICKNAME', 'MANAGE_NICKNAMES', 'MANAGE_SOUNDBOARD']) {
      expect(names).not.toContain(serverWide);
    }
    expect(names).toContain('VIEW_CHANNEL');
    expect(names).toHaveLength(26);
  });

  // Fails if a "later" permission loses its "(later)" or another gains one.
  it("titles the rows nothing uses yet with '(later)'", () => {
    const speak = allPermissions.find((permission) => permission.name === 'SPEAK');
    const connect = allPermissions.find((permission) => permission.name === 'CONNECT');
    expect(speak && permissionTitle(speak)).toBe('Speak (later)');
    expect(connect && permissionTitle(connect)).toBe('Connect');
  });
});
