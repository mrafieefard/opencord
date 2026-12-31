import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/settings/app_settings.dart';
import 'package:opencord/core/settings/local_prefs.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/widgets/oc_menu.dart';

/// What applies where nothing is chosen.
NotifyLevel defaultNotifyLevel(AppSettings settings) =>
    settings.mentionsOnly ? NotifyLevel.mentions : NotifyLevel.all;

/// The "Notifications" menu of a server, or of one [channel] in it: all
/// messages, only mentions, or nothing.
OcMenuItem notifyMenu(WidgetRef ref, String server, {int? channel}) {
  final prefs = ref.read(notificationPrefsProvider);
  final fallback = defaultNotifyLevel(ref.read(appSettingsProvider));
  final inherited = channel == null
      ? fallback
      : prefs.serverLevel(server, fallback: fallback);
  NotifyLevel levelIn(NotificationPrefs prefs, NotifyLevel fallback) =>
      channel == null
      ? prefs.serverLevel(server, fallback: fallback)
      : prefs.level(server, channel, fallback: fallback);
  final current = levelIn(prefs, fallback);
  final notifier = ref.read(notificationPrefsProvider.notifier);
  return OcMenuItem(
    label: 'Notifications',
    icon: current == NotifyLevel.none
        ? OcIcons.notificationsOff
        : OcIcons.notifications,
    watchIcon: (ref) =>
        levelIn(
              ref.watch(notificationPrefsProvider),
              defaultNotifyLevel(ref.watch(appSettingsProvider)),
            ) ==
            NotifyLevel.none
        ? OcIcons.notificationsOff
        : OcIcons.notifications,
    submenu: [
      for (final level in NotifyLevel.values)
        OcMenuItem(
          label: level.label,
          watchChecked: (ref) =>
              level ==
              levelIn(
                ref.watch(notificationPrefsProvider),
                defaultNotifyLevel(ref.watch(appSettingsProvider)),
              ),
          onSelected: () => channel == null
              ? notifier.setServer(server, level, inherited: inherited)
              : notifier.setChannel(
                  server,
                  channel,
                  level,
                  inherited: inherited,
                ),
        ),
    ],
  );
}
