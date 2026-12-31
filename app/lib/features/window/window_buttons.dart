import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/features/window/native_window.dart';
import 'package:opencord/features/window/window_mode.dart';
import 'package:opencord/features/window/window_providers.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/widgets/hoverable.dart';

enum ButtonSide { left, right }

/// GNOME-style window buttons (§3.1): round 24 px buttons in the header,
/// in the order and on the side the user's button layout says.
class LinuxWindowButtons extends ConsumerWidget {
  const LinuxWindowButtons({
    super.key,
    required this.side,
    this.extent = defaultExtent,
    this.height,
  });

  final ButtonSide side;
  final double extent;

  /// The buttons' height when it is not [extent]: the title bar's, so they
  /// reach its top.
  final double? height;

  /// The hit area of one button: the square, with no room around it.
  static const double defaultExtent = windowButtonSize;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final layout = ref.watch(buttonLayoutProvider);
    final buttons = side == ButtonSide.left ? layout.left : layout.right;
    if (buttons.isEmpty) return const SizedBox.shrink();
    final maximized = ref.watch(
      windowStatusProvider.select((status) => status.maximized),
    );
    final window = ref.watch(nativeWindowProvider);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final button in buttons)
          GnomeWindowButton(
            extent: extent,
            slot: height == null ? null : Size(extent, height!),
            glyph: switch (button) {
              WindowButton.minimize => WindowGlyph.minimize,
              WindowButton.maximize =>
                maximized ? WindowGlyph.restore : WindowGlyph.maximize,
              WindowButton.close => WindowGlyph.close,
            },
            onPressed: switch (button) {
              WindowButton.minimize => window.minimize,
              WindowButton.maximize => window.toggleMaximize,
              WindowButton.close => window.close,
            },
          ),
      ],
    );
  }
}

/// Minimize and maximize for the window, and a close that calls [onClose]
/// instead of closing it: for a layer over the whole window that hides the
/// header's controls (the media viewer). Minimize and maximize show only
/// where the app draws the window's frame, as the header's do.
class OverlayWindowButtons extends ConsumerWidget {
  const OverlayWindowButtons({super.key, required this.onClose});

  final VoidCallback onClose;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final custom = ref.watch(windowChromeProvider) == WindowChrome.custom;
    final status = ref.watch(windowStatusProvider);
    final platform = Theme.of(context).platform;
    final window = ref.watch(nativeWindowProvider);
    final frameButtons =
        custom &&
        !status.fullscreen &&
        (platform == TargetPlatform.linux ||
            platform == TargetPlatform.windows);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (frameButtons) ...[
          GnomeWindowButton(
            glyph: WindowGlyph.minimize,
            onPressed: window.minimize,
          ),
          GnomeWindowButton(
            glyph: status.maximized
                ? WindowGlyph.restore
                : WindowGlyph.maximize,
            onPressed: window.toggleMaximize,
          ),
        ],
        GnomeWindowButton(glyph: WindowGlyph.close, onPressed: onClose),
      ],
    );
  }
}

/// The window buttons' glyphs, and what they say to a screen reader.
enum WindowGlyph {
  minimize('Minimize'),
  maximize('Maximize'),
  restore('Restore'),
  close('Close');

  const WindowGlyph(this.label);

  final String label;
}

/// A window button's side: its hover square fills all of it, so buttons
/// touch, the same on every desktop.
const double windowButtonSize = 32;

/// One window button: its glyph alone, and a square filling its
/// whole [extent] behind it, on hover and press, on Linux and on Windows
/// alike (§3.1). [extent] is its hit area on Linux; Windows gives it a [slot] of its own, where the runner
/// knows the maximize button's place, and reports its hover as [native].
class GnomeWindowButton extends StatelessWidget {
  const GnomeWindowButton({
    super.key,
    required this.glyph,
    required this.onPressed,
    this.extent = LinuxWindowButtons.defaultExtent,
    this.slot,
    this.cursor = SystemMouseCursors.click,
    this.native = CaptionHover.none,
    this.focused = true,
  });

  final WindowGlyph glyph;
  final VoidCallback onPressed;
  final double extent;

  /// The hit area when it is not a square of [extent].
  final Size? slot;

  final MouseCursor cursor;

  /// Windows 11's close button: #C42B1C on hover, a shade lighter pressed.
  static const Color _closeHover = Color(0xFFC42B1C);
  static const Color _closePressed = Color(0xFFB22B1E);

  /// Hover and press as the runner reports them (Windows' maximize button).
  final CaptionHover native;

  /// Whether the window has focus; the glyph dims when it has not.
  final bool focused;

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    return Tooltip(
      message: glyph.label,
      excludeFromSemantics: true,
      child: Hoverable(
        onTap: onPressed,
        semanticLabel: glyph.label,
        cursor: cursor,
        focusRadius: BorderRadius.zero,
        builder: (context, state) {
          final pressed = state.pressed || native == CaptionHover.pressed;
          final hovered = state.hovered || native == CaptionHover.hover;
          // Closing goes Windows' red, the same on every desktop.
          final close = glyph == WindowGlyph.close;
          final background = pressed
              ? (close ? _closePressed : colors.accent)
              : hovered
              ? (close ? _closeHover : colors.hover)
              : null;
          return SizedBox(
            width: slot?.width ?? extent,
            height: slot?.height ?? extent,
            child: Container(
              color: background,
              child: CustomPaint(
                painter: _GlyphPainter(
                  glyph,
                  close && (pressed || hovered)
                      ? const Color(0xFFFFFFFF)
                      : pressed
                      ? colors.onAccent
                      : focused
                      ? colors.text
                      : colors.textSecondary,
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// The window icons, drawn about the centre of the square: each fits the
/// same 9 px box, so a minus, a box and a cross sit in the same place.
class _GlyphPainter extends CustomPainter {
  const _GlyphPainter(this.glyph, this.color);

  final WindowGlyph glyph;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.2
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    final c = size.center(Offset.zero);
    const half = 4.5;
    switch (glyph) {
      case WindowGlyph.minimize:
        canvas.drawLine(
          c + const Offset(-half, 0),
          c + const Offset(half, 0),
          paint,
        );
      case WindowGlyph.maximize:
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCenter(center: c, width: half * 2, height: half * 2),
            const Radius.circular(1.5),
          ),
          paint,
        );
      case WindowGlyph.restore:
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(c.dx - half, c.dy - half + 2.5, 6.5, 6.5),
            const Radius.circular(1.2),
          ),
          paint,
        );
        canvas.drawPath(
          Path()
            ..moveTo(c.dx - half + 2.5, c.dy - half + 0.5)
            ..lineTo(c.dx - half + 2.5, c.dy - half)
            ..lineTo(c.dx + half, c.dy - half)
            ..lineTo(c.dx + half, c.dy + half - 2.5)
            ..lineTo(c.dx + half - 0.5, c.dy + half - 2.5),
          paint,
        );
      case WindowGlyph.close:
        const d = half - 0.5;
        canvas.drawLine(
          c + const Offset(-d, -d),
          c + const Offset(d, d),
          paint,
        );
        canvas.drawLine(
          c + const Offset(d, -d),
          c + const Offset(-d, d),
          paint,
        );
    }
  }

  @override
  bool shouldRepaint(_GlyphPainter old) =>
      old.glyph != glyph || old.color != color;
}

/// Windows' caption buttons (§3.1): three 32 px wide buttons as high as the
/// title bar, flush with the top right corner, where the runner answers for the maximize button (snap
/// layouts), each with the same square button as Linux's. Closing hovers like
/// the others.
class WindowsCaptionButtons extends ConsumerWidget {
  const WindowsCaptionButtons({super.key});

  /// Space a header keeps free for the buttons.
  static const double reserved = 3 * windowButtonSize;

  static const Size slot = Size(windowButtonSize, OcFloats.titleBar);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(windowStatusProvider);
    final window = ref.watch(nativeWindowProvider);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        GnomeWindowButton(
          glyph: WindowGlyph.minimize,
          slot: slot,
          cursor: SystemMouseCursors.basic,
          focused: status.focused,
          onPressed: window.minimize,
        ),
        GnomeWindowButton(
          glyph: status.maximized ? WindowGlyph.restore : WindowGlyph.maximize,
          slot: slot,
          cursor: SystemMouseCursors.basic,
          focused: status.focused,
          native: ref.watch(maximizeHoverProvider),
          onPressed: window.toggleMaximize,
        ),
        GnomeWindowButton(
          glyph: WindowGlyph.close,
          slot: slot,
          cursor: SystemMouseCursors.basic,
          focused: status.focused,
          onPressed: window.close,
        ),
      ],
    );
  }
}
