import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:opencord/core/format.dart';
import 'package:opencord/core/model/attachment.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/features/chat/attachments/download.dart';
import 'package:opencord/features/chat/attachments/file_icon.dart';
import 'package:opencord/features/chat/attachments/text_snippet.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/oc_button.dart';

class FileCard extends ConsumerWidget {
  const FileCard({
    super.key,
    required this.serverKey,
    required this.attachment,
    this.onSelectionChanged,
  });

  final String serverKey;
  final Attachment attachment;

  /// Told what is selected in the preview.
  final ValueChanged<String?>? onSelectionChanged;

  bool get _canPreview =>
      textPreviewExtensions.contains(fileExtension(attachment.filename)) &&
      attachment.sizeBytes <= maxPreviewBytes;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.oc;
    final download = ref.watch(downloadProgressProvider)[attachment.id];
    final isDownloading = download != null && !download.done;
    void save() => saveAttachment(context, ref, serverKey, attachment);

    final header = Row(
      children: [
        Icon(
          fileIcon(attachment.filename, kind: attachment.kind),
          size: OcSize.iconButton,
          color: colors.textSecondary,
        ),
        const SizedBox(width: OcSpace.s10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                middleEllipsis(
                  attachment.filename,
                  maxLength: _canPreview ? 40 : 22,
                ),
                style: OcText.bodyStrong.copyWith(color: colors.text),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 2),
              if (isDownloading)
                ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: LinearProgressIndicator(
                    value: download.totalBytes > 0
                        ? download.receivedBytes / download.totalBytes
                        : null,
                    minHeight: 4,
                    backgroundColor: colors.border,
                    valueColor: AlwaysStoppedAnimation<Color>(colors.accent),
                  ),
                )
              else
                Text(
                  formatFileSize(attachment.sizeBytes),
                  style: OcText.small.copyWith(color: colors.textSecondary),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
            ],
          ),
        ),
        const SizedBox(width: OcSpace.s8),
        // A card with a preview has Download below, beside Expand.
        if (isDownloading)
          IconButton(
            icon: const Icon(OcIcons.close, size: OcSize.iconInline),
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            tooltip: 'Cancel',
            onPressed: () => ref
                .read(repositoryProvider)
                .cancelDownload(serverKey, attachment.id),
          )
        else if (!_canPreview)
          OcButton.ghost(label: 'Download', dense: true, onPressed: save),
      ],
    );

    final nameRow = SizedBox(height: 40, child: header);

    return AttachmentTarget(
      attachment: attachment,
      child: Container(
        width: _canPreview ? 440 : 320,
        padding: const EdgeInsets.symmetric(
          horizontal: OcSpace.s12,
          vertical: OcSpace.s8,
        ),
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(OcRadius.bubble),
          border: Border.all(color: colors.border),
        ),
        child: _canPreview
            ? Padding(
                padding: const EdgeInsets.symmetric(vertical: OcSpace.s4),
                child: TextSnippet(
                  serverKey: serverKey,
                  attachment: attachment,
                  nameRow: nameRow,
                  onDownload: isDownloading ? null : save,
                  onSelectionChanged: onSelectionChanged,
                ),
              )
            : nameRow,
      ),
    );
  }
}
