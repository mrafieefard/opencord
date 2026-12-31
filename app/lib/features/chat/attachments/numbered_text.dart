import 'package:flutter/material.dart';

import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_text.dart';

/// Text with its line numbers beside it. Long lines wrap, a number staying
/// with the first row of its line, or run on and scroll sideways under
/// [sideways]. The numbers stay put and can't be selected.
class NumberedText extends StatefulWidget {
  const NumberedText({
    super.key,
    required this.text,
    this.colored,
    this.sideways,
  });

  /// With `\n` between its lines.
  final String text;

  /// [text] again in its colours, where it has any.
  final InlineSpan? colored;

  /// Null wraps long lines.
  final ScrollController? sideways;

  @override
  State<NumberedText> createState() => _NumberedTextState();
}

class _NumberedTextState extends State<NumberedText> {
  /// The numbers' column as last worked out, and what it was worked out for.
  (InlineSpan, double, TextStyle, TextScaler)? _laidOutFor;
  String _numbers = '';

  String _numbersFor(
    InlineSpan content,
    double width,
    TextStyle style,
    StrutStyle strut,
    TextScaler scaler,
  ) {
    final key = (content, width, style, scaler);
    if (key == _laidOutFor) return _numbers;
    _laidOutFor = key;
    // Laid out as the text is, to see which rows begin a line.
    final painter = TextPainter(
      text: TextSpan(style: style, children: [content]),
      strutStyle: strut,
      textScaler: scaler,
      textDirection: TextDirection.ltr,
    )..layout(minWidth: width, maxWidth: width);
    final numbers = StringBuffer();
    var number = 0;
    var startsLine = true;
    for (final row in painter.computeLineMetrics()) {
      if (number > 0) numbers.write('\n');
      if (startsLine) numbers.write(++number);
      startsLine = row.hardBreak;
    }
    painter.dispose();
    return _numbers = numbers.toString();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final style = DefaultTextStyle.of(
      context,
    ).style.merge(OcText.mono.copyWith(color: colors.text));
    // Every row as tall as the next, whatever font a character needs, so
    // that the numbers stay beside their lines.
    final strut = StrutStyle.fromTextStyle(style, forceStrutHeight: true);
    final scaler = MediaQuery.textScalerOf(context);
    final lines = '\n'.allMatches(widget.text).length + 1;
    final gutter = TextPainter(
      text: TextSpan(text: '0' * '$lines'.length, style: style),
      textScaler: scaler,
      textDirection: TextDirection.ltr,
    )..layout();
    final gutterWidth = gutter.width.ceilToDouble();
    gutter.dispose();

    final content = widget.colored ?? TextSpan(text: widget.text);
    final sideways = widget.sideways;
    Widget body({required bool wraps}) => Text.rich(
      TextSpan(children: [content]),
      softWrap: wraps,
      strutStyle: strut,
      style: style,
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth - gutterWidth - OcSpace.s12;
        final numbers = sideways == null
            ? _numbersFor(content, width, style, strut, scaler)
            // Every line is one row.
            : List.generate(lines, (i) => i + 1).join('\n');
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectionContainer.disabled(
              child: SizedBox(
                width: gutterWidth,
                child: Text(
                  numbers,
                  textAlign: TextAlign.right,
                  strutStyle: strut,
                  style: style.copyWith(color: colors.textMuted),
                ),
              ),
            ),
            const SizedBox(width: OcSpace.s12),
            SizedBox(
              width: width,
              child: sideways == null
                  ? body(wraps: true)
                  : SingleChildScrollView(
                      controller: sideways,
                      scrollDirection: Axis.horizontal,
                      child: body(wraps: false),
                    ),
            ),
          ],
        );
      },
    );
  }
}
