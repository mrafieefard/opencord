import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/features/tabs/voice_tabs.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/widgets/key_hint.dart';
import 'package:opencord/ui/widgets/oc_menu.dart';

/// A tab's menu (voice tabs §3.2): Hear in background on a call tab, a
/// check that flips in place, then Close tab. At [at] (global), or under
/// the tab [context] belongs to when it comes from the keyboard.
Future<void> showTabMenu(
  BuildContext context,
  WidgetRef ref,
  int tabId, {
  Offset? at,
}) async {
  final position = at ?? _below(context);
  final hasCall = ref.read(voiceCallsProvider).byTab[tabId] != null;
  await showOcMenu(
    context: context,
    position: position,
    entries: [
      if (hasCall) ...[
        OcMenuCustom(
          (_) => Consumer(
            builder: (context, ref, _) {
              final hear = ref.watch(
                voiceCallsProvider.select((s) => s.byTab[tabId]?.hear),
              );
              return OcMenuToggle(
                label: 'Hear in background',
                icon: OcIcons.headphones,
                checked: hear ?? false,
                onChanged: hear == null
                    ? null
                    : (on) => ref
                          .read(voiceCallsProvider.notifier)
                          .setHear(tabId, on),
              );
            },
          ),
        ),
        const OcMenuDivider(),
      ],
      OcMenuItem(
        label: 'Close tab',
        icon: OcIcons.close,
        shortcut: appShortcut(
          LogicalKeyboardKey.keyW,
          Theme.of(context).platform,
        ),
        onSelected: () => ref.read(voiceTabsProvider.notifier).close(tabId),
      ),
    ],
  );
}

/// Under the tab, 4 px down, from its left edge.
Offset _below(BuildContext context) {
  final box = context.findRenderObject();
  if (box is! RenderBox || !box.hasSize) return Offset.zero;
  return box.localToGlobal(Offset(0, box.size.height + 4));
}
