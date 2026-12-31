import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/format.dart';
import 'package:opencord/core/mention_tokens.dart';
import 'package:opencord/core/model/attachment.dart';
import 'package:opencord/core/model/message.dart';
import 'package:opencord/core/model/permissions.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/settings/local_prefs.dart';
import 'package:opencord/features/channels/channel_row.dart';
import 'package:opencord/features/chat/attachments/download.dart';
import 'package:opencord/features/chat/attachments/file_icon.dart';
import 'package:opencord/features/chat/attachments/summary.dart';
import 'package:opencord/features/chat/chat_controller.dart';
import 'package:opencord/features/chat/composer_state.dart';
import 'package:opencord/features/chat/reaction_pill.dart';
import 'package:opencord/features/members/member_avatar.dart';
import 'package:opencord/ui/emoji/emoji.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/oc_button.dart';
import 'package:opencord/ui/widgets/oc_dialog.dart';
import 'package:opencord/ui/widgets/oc_menu.dart';
import 'package:opencord/ui/widgets/toast.dart';

/// `opencord://host:port/c/<channel>/<message>`.
String messageLink(String serverKey, int channelId, int messageId) =>
    '${channelLink(serverKey, channelId)}/$messageId';

/// A message as copied: markdown kept, mentions written out by name.
String copyableText(
  String content, {
  required String? Function(int id) user,
  required String? Function(int id) channel,
  String? Function(int id)? role,
}) => replaceMentionTokens(
  content,
  user: (id, _) => '@${user(id) ?? 'unknown'}',
  channel: (id, _) => '#${channel(id) ?? 'unknown'}',
  role: (id, _) => '@${role?.call(id) ?? 'unknown'}',
);

/// What can be done to a message and doing it: the context menu, the hover
/// bar and double-click all go through here (§4.5).
class MessageActions {
  const MessageActions({
    required this.context,
    required this.ref,
    required this.channel,
    required this.controller,
  });

  final BuildContext context;
  final WidgetRef ref;
  final ChannelRef channel;
  final ChatController controller;

  ServerData? get _data => ref.read(serverProvider(channel.server)).data;

  RepoCapabilities get _capabilities =>
      ref.read(repositoryProvider).capabilities;

  Permissions get _held =>
      _data?.permissionsIn(channel.channel) ?? Permissions.none;

  bool _own(Message message) => message.authorId == _data?.self.id;

  bool _sent(Message message) => message.sendState == SendState.sent;

  bool canReply(Message message) =>
      _capabilities.replies &&
      _sent(message) &&
      !message.isSystem &&
      _held.has(Permissions.sendMessages);

  bool canReact(Message message) =>
      _capabilities.reactions && _sent(message) && !message.isSystem;

  bool canEdit(Message message) =>
      _own(message) && _sent(message) && !message.isSystem;

  bool canPin(Message message) =>
      _capabilities.pins &&
      _sent(message) &&
      !message.isSystem &&
      _held.has(Permissions.manageMessages);

  bool canDelete(Message message) =>
      _sent(message) &&
      (_own(message) || _held.has(Permissions.manageMessages));

  ComposerNotifier get _composer =>
      ref.read(composerProvider(channel).notifier);

  ChannelMessagesNotifier get _messages =>
      ref.read(channelMessagesProvider(channel).notifier);

  void _toast(String text) {
    if (context.mounted) showOcToast(context, text);
  }

  Future<void> _guard(Future<void> Function() action) async {
    try {
      await action();
    } on RepoException catch (error) {
      _toast(error.message);
    }
  }

  void reply(Message message) {
    _composer.reply(message);
    controller.focusComposer();
  }

  void edit(Message message) {
    _composer.edit(message);
    controller.focusComposer();
  }

  /// Opens the quick reactions by [anchor] and toggles what is chosen.
  Future<void> react(Message message, {required Rect anchor}) => pickReaction(
    context,
    anchor: anchor,
    onPicked: (emoji) {
      if (context.mounted) toggleReaction(_latest(message), emoji);
    },
  );

  /// [message] as it is now: it changes while the picker stays open.
  Message _latest(Message message) =>
      ref
          .read(channelMessagesProvider(channel))
          .messages
          .where((other) => other.id == message.id)
          .firstOrNull ??
      message;

  /// The hover bar's one-click reactions.
  List<String> recentReactions() => [
    for (final emoji in recentEmoji(ref.read(emojiUsageProvider)))
      tonedChar(emoji, ref.read(skinToneProvider)),
  ];

  void quickReact(Message message, String emoji) {
    ref.read(emojiUsageProvider.notifier).use(baseChar(emoji));
    toggleReaction(message, emoji);
  }

  /// Adding a reaction is immediate; taking your own away offers Undo
  /// (§16).
  Future<void> toggleReaction(Message message, String emoji) =>
      _guard(() async {
        final messages = _messages;
        final mine = message.reactions.any((r) => r.emoji == emoji && r.me);
        await messages.toggleReaction(message.id, emoji);
        if (!mine || !context.mounted) return;
        showOcToast(
          context,
          'Reaction removed',
          actions: [
            ToastAction(
              icon: OcIcons.undo,
              label: 'Undo',
              onPressed: () => messages.toggleReaction(message.id, emoji),
            ),
          ],
        );
      });

  void copyText(Message message, {String? selection}) {
    final data = _data;
    Clipboard.setData(
      ClipboardData(
        text:
            selection ??
            copyableText(
              message.content,
              user: (id) => data?.authorOf(id).name,
              channel: (id) => data?.channels[id]?.name,
              role: (id) => data?.roles[id]?.name,
            ),
      ),
    );
    _toast('Copied');
  }

  void copyLink(Message message) {
    Clipboard.setData(
      ClipboardData(
        text: messageLink(channel.server, channel.channel, message.id),
      ),
    );
    _toast('Link copied');
  }

  void copyId(Message message) {
    Clipboard.setData(ClipboardData(text: '${message.id}'));
    _toast('ID copied');
  }

  /// Pins straight away; unpinning offers Undo (§16).
  Future<void> togglePin(Message message) => _guard(() async {
    final repository = ref.read(repositoryProvider);
    await repository.setPinned(
      channel.server,
      channel.channel,
      message.id,
      pinned: !message.pinned,
    );
    if (!message.pinned || !context.mounted) return;
    showOcToast(
      context,
      'Message unpinned',
      actions: [
        ToastAction(
          icon: OcIcons.undo,
          label: 'Undo',
          onPressed: () => repository.setPinned(
            channel.server,
            channel.channel,
            message.id,
            pinned: true,
          ),
        ),
      ],
    );
  });

  void retry(Message message) {
    if (message.nonce case final nonce?) _messages.retry(nonce);
  }

  /// A failed send never reached anyone, so it goes without asking.
  void discard(Message message) {
    if (message.nonce case final nonce?) _messages.discard(nonce);
  }

  /// Asks first, for your own messages too (§4.5).
  Future<void> delete(Message message) async {
    final data = _data;
    final confirmed = await showOcDialog<bool>(
      context: context,
      builder: (context) => _DeleteDialog(
        serverKey: channel.server,
        authorId: message.authorId,
        sentAt: message.createdAt,
        author: data?.authorOf(message.authorId).name ?? 'Unknown user',
        text: previewText(
          messageSummary(message),
          user: (id) => data?.authorOf(id).name,
          channel: (id) => data?.channels[id]?.name,
          role: (id) => data?.roles[id]?.name,
        ),
        own: _own(message),
      ),
    );
    if (confirmed != true) return;
    await _guard(() => _messages.delete(message.id));
  }

  /// What a message's files offer, above the rest of its menu, as in
  /// Telegram: copy and save the one right-clicked ([attachment]), or the
  /// only one; with more than one, a Download submenu to save each or all.
  List<OcMenuEntry> _attachmentEntries(
    Message message,
    Attachment? attachment,
  ) {
    final files = message.attachments;
    if (files.isEmpty || !_sent(message)) return const [];
    final server = channel.server;
    final one = attachment ?? (files.length == 1 ? files.single : null);
    return [
      if (one != null && one.kind == AttachmentKind.image)
        OcMenuItem(
          label: 'Copy image',
          icon: OcIcons.contentCopy,
          onSelected: () => copyAttachmentImage(context, ref, server, one),
        ),
      if (one != null)
        OcMenuItem(
          label: 'Save ${_noun(one.kind)} as…',
          icon: OcIcons.download,
          onSelected: () => saveAttachment(context, ref, server, one),
        ),
      if (files.length > 1)
        OcMenuItem(
          label: 'Download',
          icon: OcIcons.folder,
          submenu: [
            OcMenuItem(
              label: 'All ${files.length} files…',
              icon: OcIcons.download,
              onSelected: () =>
                  saveAttachmentsToFolder(context, ref, server, files),
            ),
            const OcMenuDivider(),
            for (final file in files)
              OcMenuItem(
                label: file.filename,
                icon: fileIcon(file.filename, kind: file.kind),
                onSelected: () => saveAttachment(context, ref, server, file),
              ),
          ],
        ),
      const OcMenuDivider(),
    ];
  }

  /// What is selected comes first, apart from the rest of the menu.
  List<OcMenuEntry> _selectionEntries(Message message, String? selection) {
    if (selection == null || selection.isEmpty) return const [];
    final apple = defaultTargetPlatform == TargetPlatform.macOS;
    return [
      OcMenuItem(
        label: 'Copy selection',
        icon: OcIcons.contentCopy,
        shortcut: SingleActivator(
          LogicalKeyboardKey.keyC,
          control: !apple,
          meta: apple,
        ),
        onSelected: () => copyText(message, selection: selection),
      ),
      const OcMenuDivider(),
    ];
  }

  static String _noun(AttachmentKind kind) => switch (kind) {
    AttachmentKind.image => 'image',
    AttachmentKind.video => 'video',
    AttachmentKind.audio => 'audio',
    AttachmentKind.voiceMessage => 'voice message',
    AttachmentKind.file => 'file',
  };

  /// The context menu (§4.5): Copy selection · — · what the message's files
  /// offer, then Reply · Add reaction · Edit · Copy text · Pin · Copy message
  /// link · Copy message ID · — · Delete, each only when it applies.
  /// [selection] is text selected inside the message; [attachment] the file
  /// right-clicked.
  List<OcMenuEntry> menu(
    Message message, {
    required Rect anchor,
    String? selection,
    Attachment? attachment,
  }) {
    if (message.sendState == SendState.failed) {
      return [
        ..._selectionEntries(message, selection),
        OcMenuItem(
          label: 'Retry',
          icon: OcIcons.refresh,
          onSelected: () => retry(message),
        ),
        OcMenuItem(
          label: 'Copy text',
          icon: OcIcons.contentCopy,
          onSelected: () => copyText(message),
        ),
        const OcMenuDivider(),
        OcMenuItem(
          label: 'Delete',
          icon: OcIcons.delete,
          onSelected: () => discard(message),
        ),
      ];
    }
    final sent = _sent(message);
    return [
      ..._selectionEntries(message, selection),
      ..._attachmentEntries(message, attachment),
      if (canReply(message))
        OcMenuItem(
          label: 'Reply',
          icon: OcIcons.reply,
          onSelected: () => reply(message),
        ),
      if (canReact(message))
        OcMenuItem(
          label: 'Add reaction',
          icon: OcIcons.addReaction,
          onSelected: () => react(message, anchor: anchor),
        ),
      if (canEdit(message))
        OcMenuItem(
          label: 'Edit',
          icon: OcIcons.edit,
          onSelected: () => edit(message),
        ),
      if (!message.isSystem && message.content.isNotEmpty)
        OcMenuItem(
          label: 'Copy text',
          icon: OcIcons.contentCopy,
          onSelected: () => copyText(message),
        ),
      if (canPin(message))
        OcMenuItem(
          label: message.pinned ? 'Unpin' : 'Pin',
          icon: OcIcons.pushPin,
          onSelected: () => togglePin(message),
        ),
      if (sent) ...[
        OcMenuItem(
          label: 'Copy message link',
          icon: OcIcons.link,
          onSelected: () => copyLink(message),
        ),
        OcMenuItem(
          label: 'Copy message ID',
          icon: OcIcons.badge,
          onSelected: () => copyId(message),
        ),
      ],
      if (canDelete(message)) ...[
        const OcMenuDivider(),
        OcMenuItem(
          label: 'Delete',
          icon: OcIcons.delete,
          onSelected: () => delete(message),
        ),
      ],
    ];
  }

  Future<void> showMenu(
    Message message, {
    required Offset position,
    String? selection,
    Attachment? attachment,
  }) {
    final entries = menu(
      message,
      anchor: Rect.fromCenter(center: position, width: 1, height: 1),
      selection: selection,
      attachment: attachment,
    );
    if (entries.isEmpty) return Future.value();
    return showOcMenu(
      context: context,
      position: position,
      entries: entries,
      keepFocus: selection == null ? null : FocusManager.instance.primaryFocus,
    );
  }
}

class _DeleteDialog extends StatelessWidget {
  const _DeleteDialog({
    required this.serverKey,
    required this.authorId,
    required this.sentAt,
    required this.author,
    required this.text,
    required this.own,
  });

  final String serverKey;
  final int authorId;
  final DateTime sentAt;
  final String author;
  final String text;
  final bool own;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    return OcDialog(
      title: 'Delete message?',
      actions: [
        OcButton(
          label: 'Cancel',
          onPressed: () => Navigator.pop(context, false),
        ),
        OcButton.primary(
          label: 'Delete',
          autofocus: true,
          onPressed: () => Navigator.pop(context, true),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            own
                ? 'This deletes your message for everyone.'
                : 'This deletes $author’s message for everyone.',
          ),
          const SizedBox(height: OcSpace.s12),
          // The message as the list shows it: who, when, what.
          Container(
            padding: const EdgeInsets.all(OcSpace.s12),
            decoration: BoxDecoration(
              color: colors.chat,
              borderRadius: BorderRadius.circular(OcRadius.section),
              border: Border.all(color: colors.border),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: OcSpace.s12,
              children: [
                MemberAvatar(
                  serverKey: serverKey,
                  userId: authorId,
                  name: author,
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: OcSpace.s2,
                    children: [
                      Row(
                        spacing: OcSpace.s8,
                        children: [
                          Flexible(
                            child: Text(
                              author,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: OcText.bodyStrong.copyWith(
                                color: colors.text,
                              ),
                            ),
                          ),
                          Text(
                            fullTimestamp(sentAt),
                            style: OcText.meta.copyWith(
                              color: colors.textMuted,
                            ),
                          ),
                        ],
                      ),
                      Text(
                        text,
                        maxLines: 4,
                        overflow: TextOverflow.ellipsis,
                        style: OcText.body.copyWith(
                          color: colors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
