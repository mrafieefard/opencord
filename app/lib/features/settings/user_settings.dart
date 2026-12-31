import 'package:flutter/material.dart';

import 'package:opencord/features/settings/settings_dialog.dart';
import 'package:opencord/features/settings/user/app_pages.dart';
import 'package:opencord/features/settings/user/keybinds_page.dart';
import 'package:opencord/features/settings/user/appearance_page.dart';
import 'package:opencord/features/settings/user/plugin_data_sections.dart';
import 'package:opencord/features/settings/user/plugin_pages_section.dart';
import 'package:opencord/features/settings/user/privacy_page.dart';
import 'package:opencord/features/settings/user/profile_pages.dart';
import 'package:opencord/features/settings/user/settings_draft.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';

/// The user settings pages (§8.1). Video, screen share, join and leave sounds
/// and voice diagnostics join when the rest of §17 arrives.
List<SettingsPage> userSettingsPages(TargetPlatform platform) {
  final desktop =
      platform == TargetPlatform.linux ||
      platform == TargetPlatform.windows ||
      platform == TargetPlatform.macOS;
  return [
    SettingsPage(
      id: 'profile',
      label: 'My profile',
      icon: OcIcons.person,
      group: 'You',
      builder: (_) => const ProfilePage(),
    ),
    SettingsPage(
      id: 'identity',
      label: 'Security',
      icon: OcIcons.key,
      group: 'You',
      builder: (_) => const Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          IdentityPage(),
          SizedBox(height: OcSpace.s24),
          TrustedServersSection(),
        ],
      ),
    ),
    SettingsPage(
      id: 'privacy',
      label: 'Privacy',
      icon: OcIcons.lock,
      group: 'You',
      builder: (_) => const PrivacyPage(),
    ),
    SettingsPage(
      id: 'appearance',
      label: 'General',
      icon: OcIcons.palette,
      group: 'App',
      builder: (context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const AppearancePage(),
          if (desktop) ...[
            const SizedBox(height: OcSpace.s24),
            const WindowSection(),
            // Only Linux has two ways to draw a plugin's page.
            if (Theme.of(context).platform == TargetPlatform.linux) ...[
              const SizedBox(height: OcSpace.s24),
              const PluginPagesSection(),
            ],
            const SizedBox(height: OcSpace.s24),
            const PluginStorageSection(),
            const SizedBox(height: OcSpace.s24),
            const UpdatesSection(),
          ],
        ],
      ),
    ),
    SettingsPage(
      id: 'voice',
      label: 'Voice & Video',
      icon: OcIcons.graphicEq,
      group: 'App',
      builder: (_) => const VoicePage(),
    ),
    SettingsPage(
      id: 'notifications',
      label: 'Notifications',
      icon: OcIcons.notifications,
      group: 'App',
      builder: (_) => const NotificationsPage(),
    ),
    SettingsPage(
      id: 'keybinds',
      label: 'Keybinds',
      icon: OcIcons.keyboard,
      group: 'App',
      builder: (_) => const KeybindsPage(),
    ),
    SettingsPage(
      id: 'about',
      label: 'About',
      icon: OcIcons.info,
      group: 'Opencord',
      builder: (_) => const AboutPage(),
    ),
  ];
}

Future<void> showUserSettings(BuildContext context, {String? page}) =>
    showSettingsDialog(
      context,
      title: 'Settings',
      pages: userSettingsPages(Theme.of(context).platform),
      initialPage: page,
      binding: const ClientSettingsBinding(),
    );
