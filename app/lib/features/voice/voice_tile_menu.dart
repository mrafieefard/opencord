import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/model/stream.dart';
import 'package:opencord/core/model/user.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/features/members/member_actions.dart';
import 'package:opencord/features/popout/popout_session.dart';
import 'package:opencord/features/voice/user_audio_controls.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/widgets/oc_menu.dart';
import 'package:opencord/ui/widgets/toast.dart';

/// The right-click menu of a tile in a call, opened at the pointer: a watched
/// stream's sound and stopping (§10.5), or the member's own menu. Without
/// [inWindow], it starts with opening the tile in a window of its own.
/// Null for a tile with nothing to offer.
ValueChanged<Offset>? voiceTileMenu({
  required BuildContext context,
  required WidgetRef ref,
  required String server,
  required int channel,
  required int userId,
  required String name,
  required bool screen,
  required Member? member,
  required LiveStream? stream,
  required bool watched,
  bool inWindow = false,
  VoidCallback? stoppedWatching,
}) {
  if (member == null) return null;
  final request = PopoutRequest(
    server: server,
    channel: channel,
    userId: userId,
    name: name,
    screen: screen,
  );
  final poppedOut = ref.read(popoutProvider).containsKey(request.windowId);
  final popOut = [
    if (!inWindow) ...[
      OcMenuItem(
        // Opening it again brings it forward.
        label: poppedOut ? 'Show its window' : 'Open in new window',
        icon: OcIcons.openInNew,
        onSelected: () => openInWindow(context, ref, request),
      ),
      if (poppedOut)
        OcMenuItem(
          label: 'Close its window',
          icon: OcIcons.close,
          onSelected: () =>
              ref.read(popoutProvider.notifier).close(request.windowId),
        ),
      const OcMenuDivider(),
    ],
  ];
  if (screen && watched && stream != null) {
    return (position) => showOcMenu(
      context: context,
      position: position,
      entries: [
        ...popOut,
        if (stream.hasAudio) ...[
          OcMenuCustom(
            (_) => StreamAudioControls(serverKey: server, userId: userId),
          ),
          const OcMenuDivider(),
        ],
        OcMenuItem(
          label: 'Stop watching',
          icon: OcIcons.visibilityOff,
          onSelected: () {
            stoppedWatching?.call();
            ref.read(watchingProvider.notifier).unwatch(stream.key);
          },
        ),
      ],
    );
  }
  return (position) => showOcMenu(
    context: context,
    position: position,
    entries: [
      ...popOut,
      ...MemberActions(
        context: context,
        ref: ref,
        serverKey: server,
      ).menu(member),
    ],
  );
}

/// Opens [request] in a window of its own, or says there are none here.
Future<void> openInWindow(
  BuildContext context,
  WidgetRef ref,
  PopoutRequest request,
) async {
  final toast = ocToaster(context);
  final opened = await ref.read(popoutProvider.notifier).open(request);
  if (!opened) toast("This system can't open a window for it yet.");
}
