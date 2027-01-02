import 'package:flutter/widgets.dart';

import 'package:opencord/features/settings/server/hosting/hosting_rows.dart';
import 'package:opencord/features/settings/server/hosting/hosting_section.dart';

/// Domains & network: the address in invite links.
class InviteAddressSection extends StatelessWidget {
  const InviteAddressSection({super.key, required this.serverKey});

  final String serverKey;

  @override
  Widget build(BuildContext context) => HostingSection(
    serverKey: serverKey,
    title: 'Invite address',
    gap: HostingGap.below,
    rows: const [
      HostingRow(
        key: 'server.public_host',
        title: 'Host name or IP',
        subtitle:
            'Used in invite links. People already here keep the address they '
            'added',
      ),
      HostingRow(
        key: 'server.public_port',
        title: 'Port',
        subtitle: 'Only when it differs from the main port',
      ),
    ],
  );
}

/// Domains & network: how many apps may sign in, how often they check in
/// and what the server logs.
class ConnectionsSection extends StatelessWidget {
  const ConnectionsSection({super.key, required this.serverKey});

  final String serverKey;

  @override
  Widget build(BuildContext context) => HostingSection(
    serverKey: serverKey,
    title: 'Connections and logs',
    rows: const [
      HostingRow(
        key: 'gateway.identify_per_minute',
        title: 'Sign-ins per minute from one address',
        subtitle: 'Raise it when many people share an address',
      ),
      HostingRow(
        key: 'gateway.heartbeat_interval_ms',
        title: 'Heartbeat',
        unit: 'ms',
      ),
      HostingRow(
        key: 'log.filter',
        title: 'Log filter',
        subtitle: 'For example info, or opencord_server=debug',
      ),
    ],
  );
}

/// Music: the UDP port Lavalink sends audio to.
class MusicPortSection extends StatelessWidget {
  const MusicPortSection({super.key, required this.serverKey});

  final String serverKey;

  @override
  Widget build(BuildContext context) => HostingSection(
    serverKey: serverKey,
    title: 'Music port',
    rows: const [
      HostingRow(
        key: 'music.audio_udp_port',
        title: 'Music port (UDP)',
        subtitle: 'Lavalink on another machine must reach it',
      ),
    ],
  );
}

/// Upload settings: the biggest file.
class LargestFileSection extends StatelessWidget {
  const LargestFileSection({super.key, required this.serverKey});

  final String serverKey;

  @override
  Widget build(BuildContext context) => HostingSection(
    serverKey: serverKey,
    title: 'Largest file',
    rows: const [
      HostingRow(
        key: 'uploads.max_file_mb',
        title: 'Largest file',
        subtitle: 'The limit for the owner, and the most any role can get',
        unit: 'MB',
      ),
    ],
  );
}

/// Private messages: how long the server holds what nobody has fetched.
class WaitingMessagesSection extends StatelessWidget {
  const WaitingMessagesSection({super.key, required this.serverKey});

  final String serverKey;

  @override
  Widget build(BuildContext context) => HostingSection(
    serverKey: serverKey,
    title: 'Waiting messages',
    rows: const [
      HostingRow(
        key: 'private_messages.undelivered_days',
        title: 'Keep undelivered messages',
        unit: 'days',
      ),
      HostingRow(
        key: 'private_messages.max_pending_per_device',
        title: 'Most waiting for one device',
      ),
      HostingRow(
        key: 'private_messages.device_expiry_days',
        title: 'Forget a device after',
        unit: 'days',
      ),
    ],
  );
}

/// Plugins: what each plugin may use.
class PluginLimitsSection extends StatelessWidget {
  const PluginLimitsSection({super.key, required this.serverKey});

  final String serverKey;

  @override
  Widget build(BuildContext context) => HostingSection(
    serverKey: serverKey,
    title: 'Limits for plugins',
    rows: const [
      HostingRow(key: 'plugins.enabled', title: 'Run plugins'),
      HostingRow(key: 'plugins.max_plugins', title: 'Most plugins'),
      HostingRow(
        key: 'plugins.max_package_mb',
        title: 'Largest plugin file',
        unit: 'MB',
      ),
      HostingRow(
        key: 'plugins.memory_mb',
        title: 'Memory for each',
        unit: 'MB',
      ),
      HostingRow(
        key: 'plugins.handler_ms',
        title: 'Time for one event',
        unit: 'ms',
      ),
      HostingRow(
        key: 'plugins.database_mb',
        title: 'Database for each',
        unit: 'MB',
      ),
      HostingRow(key: 'plugins.files_mb', title: 'Files for each', unit: 'MB'),
      HostingRow(
        key: 'plugins.thinking_secs',
        title: 'Time to answer a command',
        unit: 'seconds',
      ),
    ],
  );
}
