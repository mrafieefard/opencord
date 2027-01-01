import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/model/attachment.dart';
import 'package:opencord/features/chat/attachments/attachment_bytes.dart';
import 'package:opencord/features/chat/attachments/text_preview_dialog.dart';
import 'package:opencord/features/chat/bubble.dart';
import 'package:opencord/features/chat/code_highlight.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_syntax_colors.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/oc_button.dart';
import 'package:opencord/ui/widgets/popup_route.dart';
import 'package:opencord/ui/widgets/scroll_fade.dart';

/// How many lines of a text file its card shows at once; the rest scroll.
const snippetLines = 6;

/// How much of a file the card holds. A card is laid out as the chat scrolls,
/// so the whole of a large file is left to Expand.
const snippetMaxBytes = 32 * 1024;

/// What a card's preview shows of [bytes], without blank lines at the end,
/// and whether there is more. A long file ends at a whole line.
({String text, bool isCut}) previewText(Uint8List bytes) {
  final isCut = bytes.length > snippetMaxBytes;
  var end = bytes.length;
  if (isCut) {
    final newline = bytes.lastIndexOf(0x0A, snippetMaxBytes - 1);
    end = newline > 0 ? newline : snippetMaxBytes;
  }
  final text = const LineSplitter()
      .convert(
        utf8.decode(Uint8List.sublistView(bytes, 0, end), allowMalformed: true),
      )
      .map((line) => line.replaceAll('\t', '    '))
      .join('\n')
      .trimRight();
  return (text: text, isCut: isCut);
}

/// The start of a text file, then [nameRow], then Download and Expand, which
/// opens the whole.
class TextSnippet extends ConsumerWidget {
  const TextSnippet({
    super.key,
    required this.serverKey,
    required this.attachment,
    required this.nameRow,
    required this.onDownload,
    this.onSelectionChanged,
  });

  final String serverKey;
  final Attachment attachment;

  /// The card's file name and size, between the text and the buttons.
  final Widget nameRow;

  /// Null while the file is already downloading.
  final VoidCallback? onDownload;

  /// Told what is selected in the text.
  final ValueChanged<String?>? onSelectionChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.oc;
    final loaded = ref.watch(
      attachmentBytesProvider((
        server: serverKey,
        id: attachment.id,
        thumbnail: false,
      )),
    );
    final bytes = loaded.value;
    final hasFailed = bytes == null && loaded.hasError;
    final preview = bytes == null ? null : previewText(bytes);
    final style = OcText.mono.copyWith(color: colors.textSecondary);
    final colored = preview == null
        ? null
        : highlightedCode(
            preview.text,
            languageOfFile(attachment.filename),
            colors,
            syntax: SyntaxColors.of(colors),
            maxLength: snippetMaxBytes,
          );
    final height =
        (MediaQuery.textScalerOf(context).scale(style.fontSize!) *
                style.height! *
                snippetLines)
            .ceilToDouble();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (hasFailed) ...[
          Text(
            'The preview couldn’t be loaded',
            style: OcText.small.copyWith(color: colors.textMuted),
          ),
          const SizedBox(height: OcSpace.s8),
        ] else if (preview == null) ...[
          // While it loads, as tall as it will most likely be, so that the
          // messages don't move.
          SizedBox(height: height + OcSpace.s8),
        ] else if (preview.text.isNotEmpty) ...[
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: height),
            child: SelectableMessageText(
              onSelectionChanged: onSelectionChanged ?? (_) {},
              child: ScrollFade(
                extent: style.fontSize! * style.height!,
                child: SingleChildScrollView(
                  // Clear of the scrollbar.
                  padding: const EdgeInsets.only(right: OcSpace.s8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (colored == null)
                        Text(preview.text, style: style)
                      else
                        Text.rich(TextSpan(children: [colored]), style: style),
                      if (preview.isCut)
                        SelectionContainer.disabled(
                          child: Text(
                            'Expand to see the rest',
                            style: OcText.small.copyWith(
                              color: colors.textMuted,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: OcSpace.s8),
        ],
        nameRow,
        const SizedBox(height: OcSpace.s6),
        Row(
          children: [
            Expanded(
              child: _IconAction(
                label: 'Download',
                icon: OcIcons.download,
                onPressed: onDownload,
              ),
            ),
            const SizedBox(width: OcSpace.s8),
            Expanded(
              child: _IconAction(
                label: 'Expand',
                icon: OcIcons.fullscreen,
                onPressed: bytes == null
                    ? null
                    : () => showTextPreviewDialog(
                        context,
                        serverKey: serverKey,
                        attachment: attachment,
                        bytes: bytes,
                        from: globalRectOf(context),
                      ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// A button that is only its icon, named on hover.
class _IconAction extends StatelessWidget {
  const _IconAction({
    required this.label,
    required this.icon,
    required this.onPressed,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: label,
    excludeFromSemantics: true,
    child: OcButton(
      label: label,
      icon: icon,
      iconOnly: true,
      dense: true,
      expand: true,
      onPressed: onPressed,
    ),
  );
}
