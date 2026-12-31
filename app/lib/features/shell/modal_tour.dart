import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/model/attachment.dart';
import 'package:opencord/core/model/channel_kind.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/features/chat/attachments/text_preview_dialog.dart';
import 'package:opencord/features/dialogs/add_server_dialog.dart';
import 'package:opencord/features/dialogs/create_channel_dialog.dart';
import 'package:opencord/features/dialogs/identity_changed_dialog.dart';
import 'package:opencord/features/dialogs/invite_dialog.dart';
import 'package:opencord/features/home/encryption_dialog.dart';
import 'package:opencord/features/members/member_profile.dart';
import 'package:opencord/features/plugins/activity_picker.dart';
import 'package:opencord/features/settings/channel_settings.dart';
import 'package:opencord/features/settings/server_settings.dart';
import 'package:opencord/features/settings/user_settings.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/features/switcher/quick_switcher.dart';
import 'package:opencord/features/voice/screenshare_picker.dart';
import 'package:opencord/features/voice/sound_from.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/confirm_dialog.dart';
import 'package:opencord/ui/widgets/oc_button.dart';
import 'package:opencord/ui/widgets/oc_dialog.dart';
import 'package:opencord/ui/widgets/oc_float.dart';

/// One modal the tour can open.
/// What the text preview shows on the tour.
final _sampleLog = List.generate(
  60,
  (i) => i % 9 == 4
      ? '14:02:${'$i'.padLeft(2, '0')}  WARN  jitter buffer dropped a late '
            'packet from a member far away; asking for it to be sent again '
            'would only make it later, so it is concealed instead'
      : '14:02:${'$i'.padLeft(2, '0')}  INFO  voice packet $i played',
).join('\n');

class _Stop {
  const _Stop(this.name, this.open);

  final String name;
  final Future<void> Function(BuildContext context, WidgetRef ref) open;
}

/// The modals that open from one call, then every page of the user's and
/// the server's settings: the debug menu's tour of them.
List<_Stop> _stops(BuildContext context, WidgetRef ref) {
  final server = ref.read(currentServerProvider);
  final data = server == null ? null : ref.read(serverProvider(server)).data;
  final member = data?.members.values.firstOrNull;
  final platform = Theme.of(context).platform;
  return [
    _Stop('Add a server', (c, r) => showAddServer(c)),
    if (server != null) ...[
      _Stop('Invite people', (c, r) => showInvitePeople(c, serverKey: server)),
      _Stop(
        'Create a text channel',
        (c, r) => showCreateChannel(c, serverKey: server),
      ),
      _Stop(
        'Create a voice channel',
        (c, r) =>
            showCreateChannel(c, serverKey: server, kind: ChannelKind.voice),
      ),
      _Stop(
        'Create a category',
        (c, r) => showCreateCategory(c, serverKey: server),
      ),
      _Stop(
        'Identity changed',
        (c, r) => showOcDialog<void>(
          context: c,
          builder: (_) => IdentityChangedDialog(
            serverKey: server,
            name: data?.info.name ?? 'Server',
            expected: 'a1b2 c3d4 e5f6 0718',
            presented: '9f8e 7d6c 5b4a 3921',
          ),
        ),
      ),
      if (member != null) ...[
        _Stop(
          'Member profile',
          (c, r) =>
              showMemberProfile(c, serverKey: server, userId: member.user.id),
        ),
        _Stop(
          'Private messages: encryption',
          (c, r) => showEncryptionDialog(
            c,
            r,
            peer: member.user.publicKeyHex,
            name: member.displayName,
          ),
        ),
        _Stop(
          'Private messages: new keys',
          (c, r) => showEncryptionDialog(
            c,
            r,
            peer: member.user.publicKeyHex,
            name: member.displayName,
            newKeys: true,
          ),
        ),
      ],
    ],
    _Stop(
      'Pairing: offering',
      (c, r) => showPairingDialog(c, r, deviceId: 'device-1', offering: true),
    ),
    _Stop(
      'Pairing: asking',
      (c, r) => showPairingDialog(c, r, deviceId: 'device-1', offering: false),
    ),
    _Stop(
      'Confirm (a question)',
      (c, r) => confirmAction(
        c,
        title: 'Delete this message?',
        message: 'This cannot be undone.',
        action: 'Delete',
      ),
    ),
    _Stop(
      'Block someone',
      (c, r) => confirmAction(
        c,
        title: 'Block Sam?',
        message:
            "They won't be able to send you messages or friend requests, and you won't see them in servers you share.",
        action: 'Block',
      ),
    ),
    _Stop(
      'Text file preview',
      (c, r) => showTextPreviewDialog(
        c,
        serverKey: server ?? '',
        attachment: Attachment(
          id: 1,
          filename: 'voice.log',
          contentType: 'text/plain',
          sizeBytes: _sampleLog.length,
          kind: AttachmentKind.file,
        ),
        bytes: utf8.encode(_sampleLog),
      ),
    ),
    if (server != null) ...[
      _Stop(
        'Share your screen',
        (c, r) => showScreenshareDialog(c, serverKey: server),
      ),
      _Stop(
        'Change the share',
        (c, r) => showScreenshareDialog(c, serverKey: server, changing: true),
      ),
      _Stop(
        'Pick what to share',
        (c, r) =>
            showScreenshareDialog(c, serverKey: server, pickingSource: true),
      ),
    ],
    _Stop('Sound from…', (c, r) => chooseSoundFrom(c)),
    _Stop('Activities', (c, r) => showActivityPicker(c)),
    _Stop('Quick switcher', (c, r) => showQuickSwitcher(c, r)),
    for (final page in userSettingsPages(platform))
      _Stop(
        'Settings · ${page.group} · ${page.label}',
        (c, r) => showUserSettings(c, page: page.id),
      ),
    if (server != null && data != null)
      for (final page in serverSettingsPages(data, server))
        _Stop(
          'Server settings · ${page.group} · ${page.label}',
          (c, r) => showServerSettings(c, r, serverKey: server, page: page.id),
        ),
    if (server != null && data != null)
      for (final channel in [
        data.channels.values.where((c) => c.kind.isTextLike).firstOrNull,
        data.channels.values.where((c) => c.isCategory).firstOrNull,
      ].nonNulls)
        _Stop(
          channel.isCategory ? 'Category settings' : 'Channel settings',
          (c, r) => openChannelSettings(c, r, server, channel.id),
        ),
  ];
}

/// The debug menu's tour of every modal: opens them one after another with
/// Previous and Next above them, so each can be looked at in turn. Modals
/// that only open from inside a page (a confirmation on a button there) are
/// not on it.
void showModalTour(BuildContext context, WidgetRef ref) {
  final navigator = Navigator.of(context, rootNavigator: true);
  final overlay = navigator.overlay;
  if (overlay == null) return;
  final stops = _stops(context, ref);
  if (stops.isEmpty) return;
  final index = ValueNotifier<int>(-1);
  final failure = ValueNotifier<String?>(null);
  late final OverlayEntry entry;

  Future<void> go(int to) async {
    index.value = to.clamp(0, stops.length - 1);
    failure.value = null;
    navigator.popUntil((route) => route.isFirst);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    if (!entry.mounted || !context.mounted) return;
    try {
      // Not awaited: the dialog stays until the next stop closes it.
      unawaited(
        stops[index.value].open(context, ref).catchError((Object error) {
          failure.value = "Couldn't open: $error";
        }),
      );
    } on Object catch (error) {
      failure.value = "Couldn't open: $error";
    }
  }

  void end() {
    navigator.popUntil((route) => route.isFirst);
    entry.remove();
    entry.dispose();
    index.dispose();
    failure.dispose();
  }

  entry = OverlayEntry(
    builder: (_) => _TourBar(
      names: [for (final stop in stops) stop.name],
      index: index,
      failure: failure,
      onGo: go,
      onEnd: end,
    ),
  );
  overlay.insert(entry);
  unawaited(go(0));
}

class _TourBar extends StatelessWidget {
  const _TourBar({
    required this.names,
    required this.index,
    required this.failure,
    required this.onGo,
    required this.onEnd,
  });

  final List<String> names;
  final ValueNotifier<int> index;
  final ValueNotifier<String?> failure;
  final void Function(int to) onGo;
  final VoidCallback onEnd;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    return Positioned(
      top: OcFloats.gap,
      left: 0,
      right: 0,
      child: Center(
        child: Material(
          type: MaterialType.transparency,
          child: OcFloat(
            color: colors.elevated,
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: OcSpace.s12,
                vertical: OcSpace.s8,
              ),
              child: ListenableBuilder(
                listenable: Listenable.merge([index, failure]),
                builder: (context, _) {
                  final at = index.value.clamp(0, names.length - 1);
                  return Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      OcButton(
                        label: 'Previous',
                        dense: true,
                        onPressed: at == 0 ? null : () => onGo(at - 1),
                      ),
                      const SizedBox(width: OcSpace.s12),
                      ConstrainedBox(
                        constraints: const BoxConstraints(
                          minWidth: 260,
                          maxWidth: 420,
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '${at + 1} of ${names.length}',
                              style: OcText.meta.copyWith(
                                color: colors.textMuted,
                              ),
                            ),
                            Text(
                              names[at],
                              textAlign: TextAlign.center,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: OcText.bodyStrong.copyWith(
                                color: colors.text,
                              ),
                            ),
                            if (failure.value case final problem?)
                              Text(
                                problem,
                                textAlign: TextAlign.center,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: OcText.small.copyWith(
                                  color: colors.recording,
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: OcSpace.s12),
                      OcButton.primary(
                        label: 'Next',
                        dense: true,
                        onPressed: at == names.length - 1
                            ? null
                            : () => onGo(at + 1),
                      ),
                      const SizedBox(width: OcSpace.s8),
                      OcButton.ghost(
                        label: 'End',
                        dense: true,
                        onPressed: onEnd,
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
