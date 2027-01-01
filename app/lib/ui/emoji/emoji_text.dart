import 'package:flutter/widgets.dart';

import 'package:opencord/ui/theme/oc_text.dart';

/// Whole emoji, joined and skin-toned ones included, so that none is cut in
/// two between styles: pictographs joined by U+200D, keycaps, and ⬜.
final _emoji = RegExp(
  // A false alarm: the pattern compiles, `unicode` and all.
  // ignore: valid_regexps
  r'[#*0-9]\uFE0F?\u20E3'
  r'|\p{Extended_Pictographic}[\uFE0F\p{Emoji_Modifier}]*'
  r'(?:\u200D\p{Extended_Pictographic}[\uFE0F\p{Emoji_Modifier}]*)*'
  r'|\u2B1C',
  unicode: true,
);

/// The ones the text font would draw itself, in black: those that ask for
/// their colour form with U+FE0F, like ❤️ and ⚠️, and ⬜.
bool _needsEmojiFont(String emoji) =>
    emoji.contains('\u{FE0F}') || emoji == '\u{2B1C}';

/// [text] in [style], with the emoji the text font would take drawn in the
/// emoji font. The rest of the emoji reach it as a fallback already.
TextSpan emojiSpan(String text, [TextStyle? style]) {
  final children = <TextSpan>[];
  var done = 0;
  for (final match in _emoji.allMatches(text)) {
    final emoji = match[0]!;
    if (!_needsEmojiFont(emoji)) continue;
    if (match.start > done) {
      children.add(TextSpan(text: text.substring(done, match.start)));
    }
    children.add(
      TextSpan(
        text: emoji,
        style: const TextStyle(fontFamily: OcText.emojiFamily),
      ),
    );
    done = match.end;
  }
  if (children.isEmpty) return TextSpan(text: text, style: style);
  if (done < text.length) {
    children.add(TextSpan(text: text.substring(done)));
  }
  return TextSpan(style: style, children: children);
}

/// A field's text with its emoji drawn as [emojiSpan] does.
class EmojiTextController extends TextEditingController {
  EmojiTextController({super.text});

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    // While an input method composes, its underline wins.
    if (withComposing && value.isComposingRangeValid) {
      return super.buildTextSpan(
        context: context,
        style: style,
        withComposing: withComposing,
      );
    }
    return emojiSpan(text, style);
  }
}
