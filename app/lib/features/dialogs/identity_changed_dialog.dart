import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/format.dart';
import 'package:opencord/core/model/server.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/oc_button.dart';
import 'package:opencord/ui/widgets/oc_dialog.dart';
import 'package:opencord/ui/widgets/section_label.dart';
import 'package:opencord/ui/widgets/text_menu.dart';
import 'package:opencord/ui/widgets/toast.dart';

/// Servers where a certificate other than the trusted one answered (§4.11),
/// with the status that says so. The connection keeps trying meanwhile.
final identityChangesProvider = Provider<Map<String, ConnectionStatus>>((ref) {
  return {
    for (final server in ref.watch(serverListProvider))
      if (ref.watch(serverProvider(server.key).select((s) => s.connection))
          case final status
          when status.failure == FailureReason.fingerprintChanged)
        server.key: status,
  };
});

/// The "Couldn't reach the server safely" dialog (§4.11): both
/// fingerprints, Keep trying, and Trust new certificate for when the owner
/// replaced it. It closes by itself once the server is reached again.
Future<void> showIdentityChanged(
  BuildContext context, {
  required String serverKey,
  required String name,
  required ConnectionStatus status,
}) => showOcDialog<void>(
  context: context,
  builder: (context) => IdentityChangedDialog(
    serverKey: serverKey,
    name: name,
    expected: status.expectedFingerprint,
    presented: status.presentedFingerprint,
  ),
);

class IdentityChangedDialog extends ConsumerWidget {
  const IdentityChangedDialog({
    super.key,
    required this.serverKey,
    required this.name,
    this.expected,
    this.presented,
  });

  final String serverKey;
  final String name;
  final String? expected;
  final String? presented;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.oc;
    // Reached again: what was in the way is gone, and so is the question.
    ref.listen(
      serverProvider(serverKey).select((s) => s.connection.failure),
      (_, failure) {
        if (failure != FailureReason.fingerprintChanged && context.mounted) {
          Navigator.maybePop(context);
        }
      },
    );
    Widget fingerprint(String label, String? hex) => Padding(
      padding: const EdgeInsets.only(top: OcSpace.s16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SectionLabel(label),
          const SizedBox(height: OcSpace.s6),
          Container(
            padding: const EdgeInsets.all(OcSpace.s10),
            decoration: BoxDecoration(
              color: colors.chat,
              borderRadius: BorderRadius.circular(OcRadius.input),
              border: Border.all(color: colors.border),
            ),
            child: SelectableText(
              hex == null ? 'Not known' : groupedFingerprint(hex),
              style: OcText.mono.copyWith(color: colors.text),
              contextMenuBuilder: ocTextMenu,
            ),
          ),
        ],
      ),
    );
    final presented = this.presented;
    return OcDialog(
      title: "Couldn't reach $name safely",
      width: 520,
      actions: [
        if (presented != null)
          OcButton(
            label: 'Trust new certificate',
            onPressed: () async {
              final repository = ref.read(repositoryProvider);
              try {
                await repository.trustFingerprint(serverKey, presented);
                await repository.retryNow(serverKey);
              } on RepoException catch (error) {
                if (context.mounted) showOcToast(context, error.message);
              }
              if (context.mounted) Navigator.maybePop(context);
            },
          ),
        OcButton.primary(
          label: 'Keep trying',
          onPressed: () => Navigator.pop(context),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            "A certificate other than the one you trusted answered for $name, "
            "so Opencord didn't connect. Usually something on your network "
            'is in the way, like a Wi-Fi sign-in page or a filter. Opencord '
            'keeps trying, and connects by itself once $name answers again.',
          ),
          const SizedBox(height: OcSpace.s10),
          Text(
            "If $name's owner says they replaced its certificate, check that "
            'the new fingerprint below is the one they see, then trust it.',
            style: OcText.small.copyWith(color: colors.textSecondary),
          ),
          fingerprint('Trusted fingerprint', expected),
          fingerprint('Fingerprint shown now', presented),
        ],
      ),
    );
  }
}
