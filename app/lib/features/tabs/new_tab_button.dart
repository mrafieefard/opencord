import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/features/tabs/voice_tabs.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/widgets/oc_icon_button.dart';

/// The title row's `+` (voice tabs §3.1): opens a new tab, up to six.
class NewTabButton extends ConsumerWidget {
  const NewTabButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.oc;
    final full = ref.watch(
      voiceTabsProvider.select((tabs) => tabs.tabs.length >= maxTabs),
    );
    return OcIconButton(
      icon: OcIcons.add,
      iconSize: 20,
      tooltip: full ? 'Six tabs is the most' : 'New tab',
      size: OcIconButtonSize.compact,
      color: colors.textSecondary,
      disabledColor: colors.iconDisabled,
      onPressed: full ? null : () => ref.read(voiceTabsProvider.notifier).add(),
    );
  }
}
