import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/model/hosting.dart';
import 'package:opencord/core/model/permissions.dart';
import 'package:opencord/core/providers/hosting_state.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/features/settings/server/hosting/hosting_rows.dart';
import 'package:opencord/features/settings/settings_dialog.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/widgets/inline_error.dart';
import 'package:opencord/ui/widgets/oc_button.dart';
import 'package:opencord/ui/widgets/settings.dart';

/// Where a hosting section sits on its page. The gap is part of the
/// section, so a section that isn't drawn leaves none behind.
enum HostingGap { above, below }

/// What a section's rows hold as the member edits them. A null value is
/// Reset: back to the server's default.
@immutable
class HostingValues {
  const HostingValues(this.byKey);

  final Map<String, String?> byKey;

  HostingValues set(String key, String? value) =>
      HostingValues({...byKey, key: value});

  @override
  bool operator ==(Object other) =>
      other is HostingValues && mapEquals(byKey, other.byKey);

  @override
  int get hashCode => Object.hashAll(
    byKey.entries.map((entry) => Object.hash(entry.key, entry.value)),
  );
}

/// Whether this member's settings for [serverKey] may be read and shown at
/// all: the server has them, and the member owns it or manages it. Music
/// and plugin managers open their pages without that, and the server
/// refuses them the settings.
bool _mayChangeHosting(ServerState state) {
  final data = state.data;
  return data != null &&
      data.hostingSettings &&
      (data.isOwner || data.can(Permissions.manageServer));
}

/// Reads the server's settings once the member may see them and hands them
/// to [builder]; a null from [builder] draws nothing, gap included. The
/// settings are read only when the gate opens, so a member who can't see
/// them causes no request and sees no error.
class HostingGate extends ConsumerWidget {
  const HostingGate({
    super.key,
    required this.serverKey,
    required this.gap,
    required this.builder,
  });

  final String serverKey;
  final HostingGap gap;
  final Widget? Function(BuildContext context, HostingSettings settings)
  builder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final allowed = ref.watch(
      serverProvider(serverKey).select(_mayChangeHosting),
    );
    if (!allowed) return const SizedBox.shrink();
    final hosting = ref.watch(hostingProvider(serverKey));
    // A read again keeps what was read, so a section stays where it is
    // under the person typing in it.
    final Widget? child = switch (hosting.value) {
      final settings? => builder(context, settings),
      null when hosting.hasError => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InlineError(
            hosting.error is RepoException
                ? (hosting.error! as RepoException).message
                : "The server's settings could not be loaded.",
          ),
          const SizedBox(height: OcSpace.s12),
          OcButton(
            label: 'Try again',
            onPressed: () =>
                ref.read(hostingProvider(serverKey).notifier).retry(),
          ),
        ],
      ),
      null => null,
    };
    if (child == null) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (gap == HostingGap.above) const SizedBox(height: OcSpace.s24),
        child,
        if (gap == HostingGap.below) const SizedBox(height: OcSpace.s24),
      ],
    );
  }
}

/// A group of the server's settings on a page, in [rows]' order. A row the
/// server didn't send isn't drawn, and a section without rows isn't either.
/// Changes wait for the save bar, and only the changed settings are sent.
class HostingSection extends StatelessWidget {
  const HostingSection({
    super.key,
    required this.serverKey,
    required this.title,
    required this.rows,
    this.footer,
    this.gap = HostingGap.above,
  });

  final String serverKey;
  final String title;
  final String? footer;
  final List<HostingRow> rows;
  final HostingGap gap;

  @override
  Widget build(BuildContext context) => HostingGate(
    serverKey: serverKey,
    gap: gap,
    builder: (context, settings) => hostingHasRows(settings, rows)
        ? HostingSectionBody(
            serverKey: serverKey,
            settings: settings,
            title: title,
            footer: footer,
            rows: rows,
          )
        : null,
  );
}

/// Whether the server sent any of [rows].
bool hostingHasRows(HostingSettings settings, List<HostingRow> rows) =>
    rows.any((row) => settings[row.key] != null);

/// The section itself, for [settings] already read: [notes] sit above the
/// rows inside it.
class HostingSectionBody extends ConsumerWidget {
  const HostingSectionBody({
    super.key,
    required this.serverKey,
    required this.settings,
    required this.title,
    required this.rows,
    this.footer,
    this.notes = const [],
    this.confirm,
  });

  final String serverKey;
  final HostingSettings settings;
  final String title;
  final String? footer;
  final List<HostingRow> rows;
  final List<Widget> notes;
  final HostingConfirm? confirm;

  Future<void> _save(WidgetRef ref, HostingValues values) {
    final changes = <String, String?>{};
    for (final MapEntry(:key, :value) in values.byKey.entries) {
      final setting = settings[key];
      if (setting == null || setting.lockedBy != null) continue;
      if (value == null
          ? setting.value != setting.defaultValue
          : value != setting.value) {
        // The default typed back is a reset: the server keeps no override,
        // and a later change of the default still reaches this server.
        changes[key] = value == setting.defaultValue ? null : value;
      }
    }
    if (changes.isEmpty) return Future.value();
    return ref.read(hostingProvider(serverKey).notifier).change(changes);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final shown = [
      for (final row in rows)
        if (settings[row.key] case final setting?) (row, setting),
    ];
    return PendingValue<HostingValues>(
      saved: HostingValues({
        for (final (_, setting) in shown) setting.key: setting.value,
      }),
      save: (values) => _save(ref, values),
      builder: (context, values, change) => SettingsSection(
        title: title,
        footer: footer,
        children: [
          ...notes,
          for (final (row, setting) in shown)
            HostingTile(
              key: ValueKey(row.key),
              row: row,
              setting: setting,
              value: values.byKey[row.key] ?? setting.defaultValue,
              onChanged: (value) => change(values.set(row.key, value)),
              onReset: () => change(values.set(row.key, null)),
              confirm: confirm,
              reserveUnit: rows.any((row) => row.unit != null),
            ),
        ],
      ),
    );
  }
}
