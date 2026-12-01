import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/model/server.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/features/dialogs/identity_changed_dialog.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/oc_button.dart';

/// Whether the chat shows the last cached state greyed out with the
/// banner (§4.13): while reconnecting, after a failure, and while another
/// certificate than the trusted one answers (§4.11), which keeps trying.
bool serverUnreachable(ConnectionStatus status) => switch (status.phase) {
  ConnectionPhase.reconnecting || ConnectionPhase.failed => true,
  ConnectionPhase.connecting || ConnectionPhase.connected => false,
};

bool _otherCertificate(ConnectionStatus status) =>
    status.failure == FailureReason.fingerprintChanged;

/// "Can't reach server · Retrying in 8 s" and Retry now (§4.13).
class ConnectionBanner extends ConsumerStatefulWidget {
  const ConnectionBanner({super.key, required this.serverKey});

  final String serverKey;

  @override
  ConsumerState<ConnectionBanner> createState() => _ConnectionBannerState();
}

class _ConnectionBannerState extends ConsumerState<ConnectionBanner> {
  Timer? _tick;

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  /// Ticks once a second while there is a countdown to show.
  void _countDown(bool counting) {
    if (!counting) {
      _tick?.cancel();
      _tick = null;
    } else {
      _tick ??= Timer.periodic(
        const Duration(seconds: 1),
        (_) => setState(() {}),
      );
    }
  }

  String _headline(ConnectionStatus status) => switch (status) {
    _ when _otherCertificate(status) =>
      "Can't reach server safely · Another certificate answered · Retrying…",
    ConnectionStatus(phase: ConnectionPhase.failed) =>
      "Can't connect · ${status.message ?? 'The server refused.'}",
    _ => "Can't reach server",
  };

  /// The countdown, kept out of the live region: screen readers would
  /// announce it every second.
  String? _countdown(ConnectionStatus status) {
    final retryAt = status.retryAt;
    if (status.phase == ConnectionPhase.failed || retryAt == null) return null;
    final left = retryAt.difference(clock.now()).inMilliseconds;
    if (left <= 0) return ' · Retrying…';
    return ' · Retrying in ${(left / 1000).ceil()} s';
  }

  @override
  Widget build(BuildContext context) {
    final status = ref.watch(
      serverProvider(widget.serverKey).select((state) => state.connection),
    );
    final shown = serverUnreachable(status);
    _countDown(shown && status.retryAt != null);
    if (!shown) return const SizedBox.shrink();
    final colors = context.oc;
    final retry =
        status.phase == ConnectionPhase.reconnecting ||
        status.failure == FailureReason.incompatible ||
        _otherCertificate(status);
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: OcSpace.s16,
        vertical: OcSpace.s8,
      ),
      decoration: BoxDecoration(
        color: colors.hover,
        border: Border(bottom: BorderSide(color: colors.border)),
      ),
      child: Row(
        children: [
          Icon(OcIcons.cloudOff, size: OcSize.iconRow, color: colors.text),
          const SizedBox(width: OcSpace.s10),
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: Semantics(
                    // Its own node: merged up, it would carry everything
                    // around it, countdown included.
                    container: true,
                    liveRegion: true,
                    child: Text(
                      _headline(status),
                      style: OcText.body.copyWith(color: colors.text),
                    ),
                  ),
                ),
                if (_countdown(status) case final countdown?)
                  Text(
                    countdown,
                    style: OcText.body.copyWith(color: colors.text),
                  ),
              ],
            ),
          ),
          if (_otherCertificate(status)) ...[
            const SizedBox(width: OcSpace.s12),
            OcButton(
              label: 'Details',
              dense: true,
              onPressed: () => showIdentityChanged(
                context,
                serverKey: widget.serverKey,
                name:
                    ref
                        .read(serverProvider(widget.serverKey))
                        .data
                        ?.info
                        .name ??
                    widget.serverKey,
                status: status,
              ),
            ),
          ],
          if (retry) ...[
            const SizedBox(width: OcSpace.s12),
            OcButton(
              label: 'Retry now',
              dense: true,
              onPressed: () =>
                  ref.read(repositoryProvider).retryNow(widget.serverKey),
            ),
          ],
        ],
      ),
    );
  }
}
