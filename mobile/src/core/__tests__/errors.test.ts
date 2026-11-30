import { FailureKind, MobileError } from '@opencord/core-native';

import { describeError, describePrivateError } from '../errors';

const server = (code: string, message = 'the server said so') =>
  new MobileError.Server({ code, message, retryAfterMs: undefined });

describe('error sentences', () => {
  it.each([
    [new MobileError.NotInitialized(), "Opencord couldn't start. Close it and open it again."],
    [new MobileError.NoIdentity(), 'No identity is loaded.'],
    [new MobileError.UnknownServer(), "That server isn't in your list any more."],
    [new MobileError.NotConnected(), 'Not connected to this server right now.'],
    [new MobileError.Timeout(), "The server didn't answer in time."],
    [new MobileError.InvalidInput({ message: 'display name must not be empty' }), 'display name must not be empty'],
    [server('forbidden'), "You don't have permission to do that."],
    [server('not_found'), "That's gone. It may have been deleted."],
    [server('rate_limited'), 'Slow down a little and try again.'],
    [server('voice_channel_full'), 'This channel is full.'],
    [server('file_too_large'), 'That file is bigger than this server allows.'],
    [server('file_type_blocked'), "This server doesn't take that kind of file."],
    [server('storage_full'), "The server can't store files right now."],
    [server('storage_unavailable'), "The server can't store files right now."],
    [server('music_queue_full', 'The queue is full.'), 'The queue is full.'],
    [server('conflict'), 'The server refused that.'],
    [
      new MobileError.FingerprintMismatch({ expected: 'a', presented: 'b' }),
      "This server's certificate changed. If you didn't expect that, don't trust it.",
    ],
    [
      new MobileError.Rejected({ reason: FailureKind.FingerprintChanged, message: '' }),
      "Another certificate answered for this server, so Opencord didn't connect. Usually your network is in the way; it keeps trying.",
    ],
    [new MobileError.Rejected({ reason: FailureKind.Kicked, message: '' }), 'You were kicked from this server.'],
    [new MobileError.Rejected({ reason: FailureKind.Banned, message: '' }), "You're banned from this server."],
    [
      new MobileError.Rejected({ reason: FailureKind.Rejected, message: '' }),
      "This server didn't let you in. The invite may be used up or wrong.",
    ],
    [
      new MobileError.Rejected({ reason: FailureKind.Incompatible, message: '' }),
      'This server runs a different version of Opencord.',
    ],
    [new MobileError.Connection({ message: 'refused' }), "Couldn't connect. Check your connection and try again."],
    [new MobileError.Storage({ message: 'full' }), "Couldn't save on this phone. It may be out of space."],
    [new MobileError.Cancelled(), 'Cancelled.'],
    [new MobileError.Other({ message: 'camera' }), 'Something went wrong.'],
    [new Error('not ours'), 'Something went wrong.'],
  ])('%#: reads as its sentence', (error, sentence) => {
    expect(describeError(error)).toBe(sentence);
  });
});

describe('private error sentences', () => {
  it.each([
    [
      server('message_requests_closed'),
      { name: 'Charlie', action: 'message' as const },
      'Charlie only accepts messages from friends.',
    ],
    [
      server('undeliverable'),
      { name: 'Charlie', action: 'message' as const },
      "Your message couldn't be delivered.",
    ],
    [
      server('friends_only'),
      { name: 'Charlie', server: 'Server One', action: 'message' as const },
      'Server One only carries private messages between friends. Add Charlie as a friend, or use another server you share.',
    ],
    [
      server('friends_only'),
      { name: 'Charlie', action: 'message' as const },
      'This server only carries private messages between friends. Add Charlie as a friend, or use another server you share.',
    ],
    [
      server('keys_not_accepted'),
      { name: 'Charlie', action: 'message' as const },
      "Charlie's keys changed. Compare the words, or use the new keys, to write to them.",
    ],
    [
      server('private_messages_unavailable'),
      { name: 'Charlie', server: 'Server One', action: 'message' as const },
      "Charlie can't get private messages through Server One. Try another server you share.",
    ],
    [
      server('private_messages_unavailable'),
      { name: 'Charlie', action: 'message' as const },
      "Charlie can't get private messages through this server. Try another server you share.",
    ],
    [
      server('private_messages_unavailable'),
      { name: 'Charlie', server: 'Server One', action: 'move' as const },
      "Couldn't move the chat: Charlie can't get private messages through Server One.",
    ],
    [
      server('friend_requests_closed'),
      { name: 'Charlie', action: 'friendRequest' as const },
      "Charlie isn't accepting friend requests.",
    ],
    [
      server('undeliverable'),
      { name: 'Charlie', action: 'friendRequest' as const },
      "Your friend request couldn't be sent.",
    ],
    [
      server('private_messages_unavailable'),
      { name: 'Charlie', server: 'Server One', action: 'friendRequest' as const },
      "Charlie can't get private messages through Server One.",
    ],
    [
      new MobileError.Timeout(),
      { name: 'Charlie', action: 'message' as const },
      "The server didn't answer in time.",
    ],
  ])('%#: reads as its private sentence', (error, context, sentence) => {
    expect(describePrivateError(error, context)).toBe(sentence);
  });
});
