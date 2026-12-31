import 'package:flutter/foundation.dart';

import 'package:opencord/core/model/attachment.dart';
import 'package:opencord/core/model/message.dart';
import 'package:opencord/core/repository/repository.dart';

/// The loaded part of one channel's history plus messages still being sent.
@immutable
class ChannelMessages {
  const ChannelMessages({
    this.messages = const [],
    this.pending = const [],
    this.hasOlder = true,
    this.loaded = false,
    this.loadingOlder = false,
    this.loadError,
  });

  static const initial = ChannelMessages();

  /// Confirmed messages, oldest first.
  final List<Message> messages;

  /// Optimistic sends, oldest first; always after [messages].
  final List<Message> pending;
  final bool hasOlder;

  /// Whether the newest page has arrived.
  final bool loaded;
  final bool loadingOlder;

  /// Why the newest page did not load; it is tried again when the server
  /// is back or says when to.
  final RepoException? loadError;

  List<Message> get all =>
      pending.isEmpty ? messages : [...messages, ...pending];

  static const _keep = Object();

  /// [loadError] is kept unless given, null included.
  ChannelMessages copyWith({
    List<Message>? messages,
    List<Message>? pending,
    bool? hasOlder,
    bool? loaded,
    bool? loadingOlder,
    Object? loadError = _keep,
  }) => ChannelMessages(
    messages: messages ?? this.messages,
    pending: pending ?? this.pending,
    hasOlder: hasOlder ?? this.hasOlder,
    loaded: loaded ?? this.loaded,
    loadingOlder: loadingOlder ?? this.loadingOlder,
    loadError: identical(loadError, _keep)
        ? this.loadError
        : loadError as RepoException?,
  );
}

/// [messages] with [message] inserted by id (or replacing the same id).
List<Message> _insert(List<Message> messages, Message message) {
  var index = messages.length;
  while (index > 0 && messages[index - 1].id >= message.id) {
    index--;
  }
  final replaces = index < messages.length && messages[index].id == message.id;
  return [
    ...messages.sublist(0, index),
    message,
    ...messages.sublist(replaces ? index + 1 : index),
  ];
}

/// Adds a fetched page. Pages are older history unless nothing is loaded
/// yet; [limit] is what was asked for, so a short page means the start of
/// the channel.
ChannelMessages withPage(
  ChannelMessages state,
  List<Message> page, {
  required int limit,
}) {
  var messages = state.messages;
  for (final message in page) {
    messages = _insert(messages, message);
  }
  return state.copyWith(
    messages: messages,
    hasOlder: page.length >= limit,
    loaded: true,
    loadingOlder: false,
    loadError: null,
  );
}

/// The newest page, fetched again after a new session, merged into what
/// the reader already has: kept below the page where the two meet,
/// replaced where messages may be missing between them. Messages deleted
/// meanwhile go, edits come in.
ChannelMessages withNewestPage(
  ChannelMessages state,
  List<Message> page, {
  required int limit,
}) {
  if (page.length < limit) {
    // The whole channel.
    return state.copyWith(
      messages: page,
      hasOlder: false,
      loaded: true,
      loadingOlder: false,
      loadError: null,
    );
  }
  final first = page.first.id;
  final meets = state.messages.isNotEmpty && state.messages.last.id >= first;
  final kept = [
    if (meets)
      for (final message in state.messages)
        if (message.id < first) message,
  ];
  return state.copyWith(
    messages: [...kept, ...page],
    hasOlder: kept.isEmpty || state.hasOlder,
    loaded: true,
    loadingOlder: false,
    loadError: null,
  );
}

ChannelMessages withPending(ChannelMessages state, Message pending) =>
    state.copyWith(
      pending: [
        for (final message in state.pending)
          if (message.nonce != pending.nonce) message,
        pending,
      ],
    );

/// The server confirmed a send (as a response or as the event, whichever
/// came first).
ChannelMessages resolvePending(ChannelMessages state, Message sent) =>
    state.copyWith(
      messages: _insert(state.messages, sent),
      pending: [
        for (final message in state.pending)
          if (sent.nonce == null || message.nonce != sent.nonce) message,
      ],
    );

ChannelMessages failPending(ChannelMessages state, String nonce) =>
    state.copyWith(
      pending: [
        for (final message in state.pending)
          message.nonce == nonce
              ? message.copyWith(sendState: SendState.failed)
              : message,
      ],
    );

ChannelMessages removePending(ChannelMessages state, String nonce) =>
    state.copyWith(
      pending: [
        for (final message in state.pending)
          if (message.nonce != nonce) message,
      ],
    );

ChannelMessages updatePendingUploads(
  ChannelMessages state,
  String nonce,
  int fileIndex,
  PendingUpload upload,
) => state.copyWith(
  pending: [
    for (final message in state.pending)
      if (message.nonce == nonce)
        message.copyWith(
          uploads: [
            for (var i = 0; i < message.uploads.length; i++)
              if (i == fileIndex) upload else message.uploads[i],
          ],
        )
      else
        message,
  ],
);

ChannelMessages _changeMessage(
  ChannelMessages state,
  int messageId,
  Message Function(Message) change,
) {
  if (!state.messages.any((m) => m.id == messageId)) return state;
  return state.copyWith(
    messages: [
      for (final message in state.messages)
        message.id == messageId ? change(message) : message,
    ],
  );
}

/// Applies a message event for this channel.
ChannelMessages reduceMessages(ChannelMessages state, RepoEvent event) {
  switch (event) {
    case MessageCreated(:final message):
      return resolvePending(state, message);
    case MessageUpdated(:final message):
      if (!state.messages.any((m) => m.id == message.id)) return state;
      return state.copyWith(messages: _insert(state.messages, message));
    case MessageReactionsChanged(:final messageId, :final reactions):
      return _changeMessage(
        state,
        messageId,
        (message) => message.copyWith(reactions: reactions),
      );
    case MessagePinChanged(:final messageId, :final pinned):
      return _changeMessage(
        state,
        messageId,
        (message) => message.copyWith(pinned: pinned),
      );
    case MessageDeleted(:final messageId):
      if (!state.messages.any((m) => m.id == messageId)) return state;
      return state.copyWith(
        messages: [
          for (final message in state.messages)
            if (message.id != messageId) message,
        ],
      );
    case UploadProgressEvent(
      :final nonce,
      :final fileIndex,
      :final sentBytes,
      :final totalBytes,
      :final phase,
      :final error,
    ):
      final pendingMsg = state.pending
          .where((m) => m.nonce == nonce)
          .firstOrNull;
      if (pendingMsg == null || fileIndex >= pendingMsg.uploads.length) {
        return state;
      }
      final currentUpload = pendingMsg.uploads[fileIndex];
      final updatedUpload = currentUpload.copyWith(
        sent: sentBytes,
        size: totalBytes > 0 ? totalBytes : currentUpload.size,
        phase: phase,
        error: () => error,
      );
      return updatePendingUploads(state, nonce, fileIndex, updatedUpload);
    default:
      return state;
  }
}
