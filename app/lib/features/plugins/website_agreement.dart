import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/avatar.dart';
import 'package:opencord/ui/widgets/badges.dart';
import 'package:opencord/ui/widgets/hoverable.dart';
import 'package:opencord/ui/widgets/oc_button.dart';
import 'package:opencord/ui/widgets/oc_dialog.dart';

/// A plugin's icon in its web app's dialogs.
class PluginWebAppIcon extends StatelessWidget {
  const PluginWebAppIcon({
    super.key,
    required this.pluginId,
    required this.pluginName,
    this.size = 24,
  });

  final String pluginId;
  final String pluginName;
  final double size;

  @override
  Widget build(BuildContext context) => OcAvatar(
    id: pluginId,
    name: pluginName,
    size: size,
    borderRadius: size / 4,
  );
}

/// Asks before a plugin's page may reach websites outside the server: what
/// the plugin is, what that means for the person, and the websites (web
/// apps design §7). Answers true for Open.
Future<bool> askWebsiteAgreement(
  BuildContext context, {
  required WebAppInfo info,
  required bool changed,
  required String serverName,
}) async =>
    await showOcDialog<bool>(
      context: context,
      builder: (_) => WebsiteAgreementDialog(
        info: info,
        changed: changed,
        serverName: serverName,
      ),
    ) ??
    false;

/// Before [pluginId] runs on [server] (an activity starting): true when its
/// websites are agreed to already, or the person agrees now.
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
    case AgreementNeeded(:final info, :final changed):
      if (!context.mounted) return false;
      final serverName =
          container.read(serverProvider(server)).data?.info.name ?? server;
      final agreed = await askWebsiteAgreement(
        context,
        info: info,
        changed: changed,
        serverName: serverName,
      );
      if (!agreed) return false;
      await repository.agreeToWebsites(server, pluginId, info.domains);
      return true;
  }
}

class WebsiteAgreementDialog extends StatefulWidget {
  const WebsiteAgreementDialog({
    super.key,
    required this.info,
    required this.changed,
    required this.serverName,
  });

  final WebAppInfo info;

  /// The websites changed since the person last agreed.
  final bool changed;
  final String serverName;

  @override
  State<WebsiteAgreementDialog> createState() => _WebsiteAgreementDialogState();
}

class _WebsiteAgreementDialogState extends State<WebsiteAgreementDialog> {
  var _expanded = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final info = widget.info;
    final name = info.name;
    final toggle = _expanded
        ? 'Hide the websites'
        : 'Show the websites (${info.domains.length})';
    return OcDialog(
      title: widget.changed
          ? "$name's websites have changed"
          : '$name connects to other websites',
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
            "While it's open, $name talks to websites outside "
            "${widget.serverName}. They'll see your IP address and whatever "
            'the plugin sends them.',
            style: OcText.body.copyWith(color: colors.text),
          ),
          if (_framedText(info.domains) case final framed?) ...[
            const SizedBox(height: OcSpace.s12),
            Text(framed, style: OcText.body.copyWith(color: colors.text)),
          ],
          const SizedBox(height: OcSpace.s12),
          Align(
            alignment: Alignment.centerLeft,
            child: Hoverable(
              onTap: () => setState(() => _expanded = !_expanded),
              semanticLabel: toggle,
              focusRadius: BorderRadius.circular(OcRadius.input),
              builder: (context, state) => Padding(
                padding: const EdgeInsets.symmetric(vertical: OcSpace.s4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      _expanded ? OcIcons.expandLess : OcIcons.expandMore,
                      size: 18,
                      color: state.hovered ? colors.text : colors.textSecondary,
                    ),
                    const SizedBox(width: OcSpace.s4),
                    ExcludeSemantics(
                      child: Text(
                        toggle,
                        style: OcText.small.copyWith(
                          color: state.hovered
                              ? colors.text
                              : colors.textSecondary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (_expanded)
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 220),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final domain in info.domains)
                      _DomainRow(domain: domain),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// What to say about the websites among [domains] shown in a frame: what
/// they load there isn't limited to the list. Null when there are none.
String? _framedText(List<String> domains) {
  final hosts = [
    for (final website in domains.map(websiteOf))
      if (website.framed) website.host,
  ];
  if (hosts.isEmpty) return null;
  final one = hosts.length == 1;
  final names = one
      ? hosts.single
      : '${hosts.sublist(0, hosts.length - 1).join(', ')} and ${hosts.last}';
  return 'It also shows $names inside its screen. '
      '${one ? 'That website runs its' : 'Those websites run their'} own code '
      'there and can load other websites.';
}

/// One website, as the plugin wrote it; a wildcard also says what it
/// reaches, and a framed one that it is.
class _DomainRow extends StatelessWidget {
  const _DomainRow({required this.domain});

  final String domain;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final (:host, :framed) = websiteOf(domain);
    final rest = host.startsWith('*.') ? host.substring(2) : null;
    return Padding(
      padding: const EdgeInsets.only(left: OcSpace.s20, top: OcSpace.s4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(OcIcons.dns, size: 14, color: colors.textSecondary),
          ),
          const SizedBox(width: OcSpace.s6),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  host,
                  style: OcText.mono.copyWith(
                    color: colors.text,
                    fontSize: 12.5,
                  ),
                ),
                if (rest != null)
                  Text(
                    'Any address ending in .$rest',
                    style: OcText.small.copyWith(color: colors.textMuted),
                  ),
                if (framed)
                  Text(
                    framedWebsiteNote,
                    style: OcText.small.copyWith(color: colors.textMuted),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
