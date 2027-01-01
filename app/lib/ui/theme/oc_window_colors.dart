import 'package:flutter/painting.dart';

/// The window's close button, red as Windows 11 draws it, the same on
/// every desktop and in both themes.
abstract final class WindowColors {
  /// Hovered.
  static const closeHover = Color(0xFFC42B1C);

  /// Pressed: a shade darker.
  static const closePressed = Color(0xFFB22B1E);

  /// The glyph on the red.
  static const onClose = Color(0xFFFFFFFF);
}
