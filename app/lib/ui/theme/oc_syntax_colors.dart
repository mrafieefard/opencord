import 'package:flutter/painting.dart';

import 'package:opencord/ui/theme/oc_colors.dart';

/// The colours of code in a file preview: the one place text has a hue of
/// its own (D109). GitHub's dark and light syntax colours.
enum SyntaxColors {
  dark(
    keyword: Color(0xFFFF7B72),
    definition: Color(0xFFD2A8FF),
    type: Color(0xFFFFA657),
    string: Color(0xFFA5D6FF),
    constant: Color(0xFF79C0FF),
    tag: Color(0xFF7EE787),
    comment: Color(0xFF8B949E),
  ),
  light(
    keyword: Color(0xFFCF222E),
    definition: Color(0xFF8250DF),
    type: Color(0xFF953800),
    string: Color(0xFF0A3069),
    constant: Color(0xFF0550AE),
    tag: Color(0xFF116329),
    comment: Color(0xFF6E7781),
  );

  const SyntaxColors({
    required this.keyword,
    required this.definition,
    required this.type,
    required this.string,
    required this.constant,
    required this.tag,
    required this.comment,
  });

  factory SyntaxColors.of(OcColors colors) => colors.isDark ? dark : light;

  final Color keyword;

  /// The names of functions, classes and headings where they are defined.
  final Color definition;

  /// Types and built-ins.
  final Color type;
  final Color string;

  /// Numbers, literals and attributes.
  final Color constant;

  /// Markup's tags.
  final Color tag;
  final Color comment;
}
