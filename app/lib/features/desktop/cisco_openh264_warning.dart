import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:opencord/features/desktop/cisco_openh264.dart';
import 'package:opencord/src/rust/api/client.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/oc_button.dart';
import 'package:opencord/ui/widgets/toast.dart';

/// The yellow warning that Cisco's OpenH264 could not be downloaded (D100),
/// and the ways to get it.
class CiscoOpenH264Warning extends ConsumerWidget {
  const CiscoOpenH264Warning({super.key});

  Future<void> _choose(BuildContext context, WidgetRef ref) async {
    final toast = ocToaster(context);
    final codec = ref.read(ciscoOpenH264Provider);
    final file = await openFile();
    if (file == null) return;
    final installed = await codec.installFile(file.path);
    toast(
      installed
          ? 'The video codec is installed.'
          : "That isn't the file from Cisco.",
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(ciscoOpenH264StatusProvider).value;
    if (status == null || status.download != CiscoOpenH264Download.failed) {
      return const SizedBox.shrink();
    }
    final colors = context.oc;
    final codec = ref.read(ciscoOpenH264Provider);
    final url = codec.url;
    return Container(
      padding: const EdgeInsets.all(OcSpace.s12),
      decoration: BoxDecoration(
        color: colors.warning.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.warning),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(OcIcons.warning, size: 18, color: colors.warning),
              const SizedBox(width: OcSpace.s8),
              Expanded(
                child: Semantics(
                  container: true,
                  liveRegion: true,
                  child: Text(
                    status.noEncoder
                        ? "Others can't see your video. Download the OpenH264 "
                              'codec from Cisco to fix it.'
                        : "OpenH264, the backup video codec, couldn't be "
                              'downloaded.',
                    style: OcText.small.copyWith(color: colors.text),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: OcSpace.s8),
          Wrap(
            spacing: OcSpace.s8,
            runSpacing: OcSpace.s8,
            children: [
              OcButton(label: 'Try again', dense: true, onPressed: codec.retry),
              if (url != null)
                OcButton(
                  label: 'Download in browser',
                  dense: true,
                  onPressed: () => launchUrl(
                    Uri.parse(url),
                    mode: LaunchMode.externalApplication,
                  ),
                ),
              OcButton(
                label: 'Choose file',
                dense: true,
                onPressed: () => _choose(context, ref),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
