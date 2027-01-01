import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/format.dart';
import 'package:opencord/core/model/attachment.dart';
import 'package:opencord/features/chat/attachments/download.dart';
import 'package:opencord/features/chat/attachments/file_icon.dart';
import 'package:opencord/features/chat/attachments/numbered_text.dart';
import 'package:opencord/features/chat/code_highlight.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_motion.dart';
import 'package:opencord/ui/theme/oc_syntax_colors.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/oc_dialog.dart';
import 'package:opencord/ui/widgets/oc_icon_button.dart';
import 'package:opencord/ui/widgets/oc_menu.dart';
import 'package:opencord/ui/widgets/popup_route.dart';
import 'package:opencord/ui/widgets/scroll_fade.dart';
import 'package:opencord/ui/widgets/toast.dart';
import 'package:opencord/ui/widgets/text_menu.dart';

/// How wide the preview gets in a large window.
const _maxWidth = 900.0;

/// Code up to this long is highlighted as the dialog opens. A longer file
/// takes seconds: it opens plain and gets its colours from another isolate.
const _highlightAtOnce = 32 * 1024;

InlineSpan? _highlight(String code, String language, OcColors colors) =>
    highlightedCode(
      code,
      language,
      colors,
      syntax: SyntaxColors.of(colors),
      maxLength: maxPreviewBytes,
    );

/// Top level, so that the other isolate is sent these three and no widget.
Future<InlineSpan?> _highlightAside(
  String code,
  String language,
  OcColors colors,
) => Isolate.run(() => _highlight(code, language, colors));

/// [from] is where it opens out of, and goes back into.
Future<void> showTextPreviewDialog(
  BuildContext context, {
  required String serverKey,
  required Attachment attachment,
  required Uint8List bytes,
  Rect? from,
}) {
  return showOcDialog(
    context: context,
    from: from,
    builder: (context) => TextPreviewDialog(
      serverKey: serverKey,
      attachment: attachment,
      bytes: bytes,
    ),
  );
}

/// A whole text file. Unlike other dialogs it has no title row, so that as
/// much of the text as possible shows: the name is in the bar under it.
class TextPreviewDialog extends ConsumerStatefulWidget {
  const TextPreviewDialog({
    super.key,
    required this.serverKey,
    required this.attachment,
    required this.bytes,
  });

  final String serverKey;
  final Attachment attachment;
  final Uint8List bytes;

  @override
  ConsumerState<TextPreviewDialog> createState() => _TextPreviewDialogState();
}

class _TextPreviewDialogState extends ConsumerState<TextPreviewDialog> {
  /// The file as it is, for Copy.
  late final String _content = utf8.decode(widget.bytes, allowMalformed: true);

  /// As it shows: one kind of line break, and tabs as spaces.
  late final String _shown = const LineSplitter()
      .convert(_content)
      .map((line) => line.replaceAll('\t', '    '))
      .join('\n')
      .trimRight();

  late final int _lines = '\n'.allMatches(_shown).length + 1;

  bool _wrap = true;
  final _sideways = ScrollController();

  /// The text in its colours, and the theme they were chosen for.
  InlineSpan? _colored;
  OcColors? _coloredFor;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final colors = context.oc;
    if (colors == _coloredFor) return;
    _coloredFor = colors;
    _colored = null;
    final language = languageOfFile(widget.attachment.filename);
    if (language == null) return;
    if (_shown.length <= _highlightAtOnce) {
      _colored = _highlight(_shown, language, colors);
    } else {
      unawaited(_colorLater(_shown, language, colors));
    }
  }

  Future<void> _colorLater(
    String code,
    String language,
    OcColors colors,
  ) async {
    final colored = await _highlightAside(code, language, colors);
    if (mounted && colors == _coloredFor) setState(() => _colored = colored);
  }

  @override
  void dispose() {
    _sideways.dispose();
    super.dispose();
  }

  void _copy() {
    unawaited(Clipboard.setData(ClipboardData(text: _content)));
    showOcToast(context, 'Copied');
  }

  /// The ⋯ menu, over the button it opens from.
  void _showMore(BuildContext button) {
    final rect = globalRectOf(button);
    unawaited(
      showOcMenu(
        context: button,
        position: rect.topRight,
        anchor: rect,
        entries: [
          OcMenuItem(
            label: 'Wrap text',
            checked: _wrap,
            toggle: true,
            onSelected: () => setState(() => _wrap = !_wrap),
          ),
          OcMenuItem(
            label: 'Copy all',
            icon: OcIcons.contentCopy,
            onSelected: _copy,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final attachment = widget.attachment;
    final download = ref.watch(downloadProgressProvider)[attachment.id];
    final isDownloading = download != null && !download.done;

    final bar = Padding(
      padding: const EdgeInsets.all(OcSpace.s8),
      child: Row(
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
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  attachment.filename,
                  style: OcText.bodyStrong.copyWith(color: colors.text),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  '$_lines ${_lines == 1 ? 'line' : 'lines'} · '
                  '${formatFileSize(attachment.sizeBytes)}',
                  style: OcText.small.copyWith(color: colors.textSecondary),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          const SizedBox(width: OcSpace.s8),
          OcIconButton(
            icon: OcIcons.download,
            size: OcIconButtonSize.compact,
            tooltip: 'Download',
            onPressed: isDownloading
                ? null
                : () => saveAttachment(
                    context,
                    ref,
                    widget.serverKey,
                    attachment,
                  ),
          ),
          const SizedBox(width: OcSpace.s4),
          Builder(
            builder: (context) => OcIconButton(
              icon: OcIcons.moreVert,
              size: OcIconButtonSize.compact,
              tooltip: 'More',
              onPressed: () => _showMore(context),
            ),
          ),
        ],
      ),
    );

    return Center(
      child: Padding(
        // Clear of the window's title row above.
        padding: const EdgeInsets.symmetric(
          horizontal: OcSpace.s24,
          vertical: OcFloats.titleBar,
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _maxWidth),
          child: Material(
            type: MaterialType.transparency,
            child: Container(
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: colors.elevated,
                borderRadius: BorderRadius.circular(OcRadius.dialog),
                border: Border.all(color: colors.raised.border),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Flexible(
                    child: _CornerClose(
                      // Room for the × beside even a single line.
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          minHeight: OcSize.hitDefault + OcSpace.s8,
                        ),
                        child: SelectionArea(
                          contextMenuBuilder: ocSelectionMenu,
                          // The sideways bar, along the bottom of what
                          // shows rather than of the whole text.
                          child: Scrollbar(
                            controller: _sideways,
                            thumbVisibility: !_wrap,
                            notificationPredicate: (n) =>
                                n.metrics.axis == Axis.horizontal,
                            child: ScrollFade(
                              child: SingleChildScrollView(
                                padding: const EdgeInsets.all(OcSpace.s8),
                                child: NumberedText(
                                  text: _shown,
                                  colored: _colored,
                                  sideways: _wrap ? null : _sideways,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Divider(height: 1, color: colors.raised.border),
                  bar,
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// How near the top right corner the pointer brings the × in.
const _closeReach = 96.0;

/// [child] with a × in its top right corner that comes in as the pointer
/// nears it, so that it covers no text until it is wanted. The keyboard
/// reaching it brings it in too.
class _CornerClose extends StatefulWidget {
  const _CornerClose({required this.child});

  final Widget child;

  @override
  State<_CornerClose> createState() => _CornerCloseState();
}

class _CornerCloseState extends State<_CornerClose> {
  bool _near = false;
  bool _focused = false;

  void _setNear(bool near) {
    if (near != _near) setState(() => _near = near);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final motion = OcMotion.of(context);
    final isShown = _near || _focused;
    final duration = isShown ? motion.morph : motion.exit;

    final button = DecoratedBox(
      // Solid, to read over whatever line is under it.
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: colors.elevated,
        border: Border.all(color: colors.raised.border),
      ),
      child: OcIconButton(
        icon: OcIcons.close,
        size: OcIconButtonSize.compact,
        tooltip: 'Close',
        onPressed: () => Navigator.maybePop(context),
      ),
    );

    return MouseRegion(
      onHover: (event) {
        final width = this.context.size!.width;
        final at = event.localPosition;
        _setNear(at.dx > width - _closeReach && at.dy < _closeReach);
      },
      onExit: (_) => _setNear(false),
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          widget.child,
          Positioned(
            top: OcSpace.s8,
            // Clear of the scrollbar.
            right: OcSpace.s12,
            child: Focus(
              canRequestFocus: false,
              skipTraversal: true,
              onFocusChange: (focused) => setState(() => _focused = focused),
              child: IgnorePointer(
                ignoring: !isShown,
                child: AnimatedOpacity(
                  opacity: isShown ? 1 : 0,
                  duration: duration,
                  curve: OcMotion.curve,
                  alwaysIncludeSemantics: true,
                  // Out of the corner, a little past and back.
                  child: AnimatedSlide(
                    offset: isShown ? Offset.zero : const Offset(.4, -.4),
                    duration: duration,
                    curve: isShown ? Curves.easeOutBack : OcMotion.curveIn,
                    child: AnimatedScale(
                      scale: isShown ? 1 : .4,
                      duration: duration,
                      curve: isShown ? Curves.easeOutBack : OcMotion.curveIn,
                      child: button,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
