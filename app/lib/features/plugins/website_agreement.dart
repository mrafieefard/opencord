import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/features/members/member_avatar.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/avatar.dart';
import 'package:opencord/ui/widgets/badges.dart';
import 'package:opencord/ui/widgets/oc_button.dart';
import 'package:opencord/ui/widgets/oc_dialog.dart';

/// A plugin's icon in its web app's dialogs: its profile picture on
/// [server], or its initials when it has none.
class PluginWebAppIcon extends ConsumerWidget {
  const PluginWebAppIcon({
    super.key,
    required this.server,
    required this.pluginId,
    required this.pluginName,
    this.size = 24,
  });

  final String server;
  final String pluginId;
  final String pluginName;
  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hash = ref.watch(
      serverProvider(server).select((state) {
        for (final user
            in state.data?.pluginUsers.values ?? const <PluginUser>[]) {
          if (user.pluginId == pluginId && user.installed) {
            return user.avatarHash.isEmpty ? null : user.avatarHash;
          }
        }
        return null;
      }),
    );
    return OcAvatar(
      id: pluginId,
      name: pluginName,
      size: size,
      borderRadius: size / 4,
      image: avatarImage(ref, server, hash),
    );
  }
}

/// Asks before a plugin's page first opens: who made it, and that it can
/// reach other websites (web apps design §7). Answers true for Open.
Future<bool> askWebsiteAgreement(
  BuildContext context, {
  required String server,
  required WebAppInfo info,
}) async =>
    await showOcDialog<bool>(
      context: context,
      builder: (_) => WebsiteAgreementDialog(server: server, info: info),
    ) ??
    false;

/// Before [pluginId] runs on [server] (an activity starting): true when its
/// screen is agreed to already, or the person agrees now.
Future<bool> agreeToWebsitesFirst(
  BuildContext context,
  ProviderContainer container, {
  required String server,
  required String pluginId,
}) async {
  final repository = container.read(repositoryProvider);
  final state = await repository.websiteAgreement(server, pluginId);
  switch (state) {
    case AgreementCovered():
      return true;
    case AgreementNeeded(:final info):
      if (!context.mounted) return false;
      final agreed = await askWebsiteAgreement(
        context,
        server: server,
        info: info,
      );
      if (!agreed) return false;
      await repository.agreeToWebsites(server, pluginId);
      return true;
  }
}

class WebsiteAgreementDialog extends StatelessWidget {
  const WebsiteAgreementDialog({
    super.key,
    required this.server,
    required this.info,
  });

  final String server;
  final WebAppInfo info;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final name = info.name;
    return OcDialog(
      title: 'Open $name?',
      actions: [
        OcButton(
          label: 'Cancel',
          onPressed: () => Navigator.pop(context, false),
        ),
        OcButton.primary(
          label: 'Open',
          autofocus: true,
          onPressed: () => Navigator.pop(context, true),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              PluginWebAppIcon(
                server: server,
                pluginId: info.pluginId,
                pluginName: name,
                size: 40,
              ),
              const SizedBox(width: OcSpace.s12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            name,
                            overflow: TextOverflow.ellipsis,
                            style: OcText.bodyStrong.copyWith(
                              color: colors.text,
                            ),
                          ),
                        ),
                        if (info.verified) ...[
                          const SizedBox(width: OcSpace.s6),
                          const PluginSignatureBadge(
                            signature: PluginSignature.signed,
                            githubCheck: GithubCheck.verified,
                          ),
                        ],
                      ],
                    ),
                    if (info.author.isNotEmpty)
                      Text(
                        info.author,
                        overflow: TextOverflow.ellipsis,
                        style: OcText.small.copyWith(
                          color: colors.textSecondary,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: OcSpace.s16),
          Text(
            'While it is open, $name can contact other websites and run code '
            'from them.',
            style: OcText.body.copyWith(color: colors.text),
          ),
          const SizedBox(height: OcSpace.s12),
          Text(
            'Those websites can see your IP address, and the plugin can send '
            'them what you do in it.',
            style: OcText.body.copyWith(color: colors.text),
          ),
        ],
      ),
    );
  }
}
