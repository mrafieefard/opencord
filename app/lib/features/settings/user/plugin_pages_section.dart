import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:opencord/core/providers/plugin_views.dart';
import 'package:opencord/core/settings/app_settings.dart';
import 'package:opencord/features/settings/user/settings_draft.dart';
import 'package:opencord/ui/widgets/settings.dart';
import 'package:opencord_web_area/opencord_web_area.dart';

const _usable =
    'Menus open over a live page. Wayland sessions only. Not yet: input '
    'methods (typing Chinese or Japanese, for example) and dropping files on '
    'a page. Pages may look soft at 125% and 150% display scale, and use '
    'more memory. Applies to plugins you open from now on.';

/// For an answer that says no without saying why.
const _noReason = "this build of Opencord doesn't include it.";

/// Windows & behavior → Plugin pages (Linux): whether plugin pages are drawn
/// inside Opencord. Like the page's other switches, it waits for the save bar.
class PluginPagesSection extends ConsumerStatefulWidget {
  const PluginPagesSection({super.key});

  @override
  ConsumerState<PluginPagesSection> createState() => _PluginPagesSectionState();
}

class _PluginPagesSectionState extends ConsumerState<PluginPagesSection> {
  WebAreaInsideStatus? _status;

  @override
  void initState() {
    super.initState();
    _ask();
  }

  Future<void> _ask() async {
    final platform = ref.read(webAppsEnvironmentProvider).platform;
    final status = await platform.insideStatus();
    if (mounted) setState(() => _status = status);
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;
    final shown = ref.watch(shownAppSettingsProvider).pluginPagesInside;
    final saved = ref.watch(appSettingsProvider).pluginPagesInside;
    final update = ref.read(clientSettingsDraftProvider.notifier).updateApp;
    // Where it can't work it can only be turned off; until that is saved it
    // stays pressable, so the press can be taken back.
    final pressable = status != null && (status.available || shown || saved);
    return SettingsSection(
      title: 'Plugin pages',
      children: [
        SettingsSwitchRow(
          title: 'Draw plugin pages inside Opencord (experimental)',
          subtitle: switch (status) {
            null => 'Checking…',
            WebAreaInsideStatus(available: true, reason: null) => _usable,
            // Switched off, pages float by choice. An unsaved press hasn't
            // changed that yet, so the saved value decides.
            WebAreaInsideStatus(available: true) when !saved => _usable,
            WebAreaInsideStatus(available: true, :final reason) =>
              'Some plugin pages float for now: $reason '
                  'Restart Opencord to try again.',
            WebAreaInsideStatus(:final reason) =>
              'Not available here: ${reason ?? _noReason}',
          },
          value: shown,
          onChanged: pressable
              ? (value) => update((s) => s.copyWith(pluginPagesInside: value))
              : null,
        ),
      ],
    );
  }
}
