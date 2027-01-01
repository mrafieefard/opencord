import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/features/shell/shell_keys.dart';
import 'package:opencord/features/tabs/tab_layout.dart';
import 'package:opencord/features/updates/update_button.dart';
import 'package:opencord/features/window/drag_area.dart';
import 'package:opencord/features/window/window_buttons.dart';
import 'package:opencord/features/window/window_mode.dart';
import 'package:opencord/features/window/window_providers.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';

/// The one row fixed to the window's top (floating UI §5.1): flush, on the
/// ground's colour, no border. Its empty space drags the window, and it
/// hosts the window controls in the platform's style. In fullscreen it
/// stays, without them.
class AppTitleBar extends ConsumerWidget {
  const AppTitleBar({
    super.key,
    this.leading,
    this.center,
    this.strip,
    this.plus,
  });

  /// At the row's start, after any left-hand window buttons: the arrows.
  final Widget? leading;

  /// At the window's true centre, whatever the sides hold: the crumb. It
  /// ignores the pointer, so the row drags through it.
  final Widget? center;

  /// The tab strip, given where it may draw (voice tabs §3.1). It fills
  /// the row; its empty space lets the row drag through.
  final Widget Function(StripBounds bounds)? strip;

  /// The new-tab button, at the row's right end: left of a divider before
  /// window buttons on that side, else 8 px from the edge.
  final Widget? plus;

  /// A Linux button's side: the squares touch.
  static const double _linuxButtonExtent = windowButtonSize;

  /// The row's padding beside Linux buttons: none, the outermost square
  /// is against the window's edge, as high as the bar.
  static const double _linuxButtonInset = 0;

  /// The room for macOS's traffic lights: `bandWidth` in
  /// `MainFlutterWindow.swift`.
  static const double _lightsWidth = 78;

  static const double _centerWidthFactor = 0.56;

  /// Between the `+` and the update button.
  static const double _updateGap = 4;

  /// The divider's gap to the window buttons on its right: Windows' caption
  /// buttons, or the Linux buttons' area.
  static const double _windowsDividerGap = 8, _linuxDividerGap = 7;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final custom = ref.watch(windowChromeProvider) == WindowChrome.custom;
    final fullscreen = ref.watch(
      windowStatusProvider.select((status) => status.fullscreen),
    );
    final layout = ref.watch(buttonLayoutProvider);
    final platform = Theme.of(context).platform;
    final controls = custom && !fullscreen;
    final linux = controls && platform == TargetPlatform.linux;
    final caption = controls && platform == TargetPlatform.windows;
    final lights = platform == TargetPlatform.macOS && !fullscreen;
    final left = lights
        ? _lightsWidth
        : linux && layout.left.isNotEmpty
        ? _linuxButtonInset
        : OcFloats.gap;
    final right = linux && layout.right.isNotEmpty
        ? _linuxButtonInset
        : OcFloats.gap;
    final updateShown = updateButtonShown(ref);
    final rightButtons = linux ? layout.right.length : 0;
    final arrowsLeft =
        left + (linux ? layout.left.length * _linuxButtonExtent : 0);
    return ColoredBox(
      key: ShellKeys.titlebar,
      color: context.oc.rail,
      child: SizedBox(
        height: OcFloats.titleBar,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final dividerX = caption
                ? width - WindowsCaptionButtons.reserved - _windowsDividerGap
                : rightButtons > 0
                ? width -
                      right -
                      rightButtons * _linuxButtonExtent -
                      _linuxDividerGap
                : null;
            final bounds = stripBounds(
              width: width,
              arrowsLeft: arrowsLeft,
              dividerX: dividerX,
              trailing: plus != null && updateShown
                  ? plusWidth + _updateGap
                  : 0,
            );
            return _row(
              context,
              left,
              right,
              linux,
              caption,
              bounds,
              dividerX,
              updateShown,
            );
          },
        ),
      ),
    );
  }

  Widget _row(
    BuildContext context,
    double left,
    double right,
    bool linux,
    bool caption,
    StripBounds bounds,
    double? dividerX,
    bool updateShown,
  ) => Stack(
    children: [
      const Positioned.fill(child: WindowDragArea()),
      if (center != null)
        Positioned.fill(
          child: IgnorePointer(
            child: FractionallySizedBox(
              widthFactor: _centerWidthFactor,
              child: Center(child: center),
            ),
          ),
        ),
      Positioned.fill(
        child: Padding(
          padding: EdgeInsets.only(left: left, right: right),
          child: Row(
            children: [
              if (linux)
                const Align(
                  alignment: Alignment.center,
                  child: LinuxWindowButtons(
                    side: ButtonSide.left,
                    extent: _linuxButtonExtent,
                    height: OcFloats.titleBar,
                  ),
                ),
              Expanded(
                child: Align(alignment: Alignment.centerLeft, child: leading),
              ),
              if (linux)
                const Align(
                  alignment: Alignment.center,
                  child: LinuxWindowButtons(
                    side: ButtonSide.right,
                    extent: _linuxButtonExtent,
                    height: OcFloats.titleBar,
                  ),
                ),
            ],
          ),
        ),
      ),
      if (strip case final strip?) Positioned.fill(child: strip(bounds)),
      if (plus != null && dividerX != null)
        Positioned(
          key: ShellKeys.tabDivider,
          left: dividerX,
          top: 12,
          width: 1,
          height: 16,
          child: ColoredBox(color: context.oc.border),
        ),
      if (plus case final plus?)
        Positioned(
          key: ShellKeys.newTab,
          left: bounds.plusX,
          top: 6,
          child: plus,
        ),
      if (plus != null && updateShown)
        Positioned(
          left: bounds.plusX + plusWidth + _updateGap,
          top: 6,
          child: const UpdateButton(),
        ),
      if (caption)
        const Positioned(top: 0, right: 0, child: WindowsCaptionButtons()),
    ],
  );
}
