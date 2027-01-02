import 'package:flutter/material.dart';

import 'package:opencord/features/voice/voice_dock.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_motion.dart';
import 'package:opencord/ui/theme/oc_theme.dart';
import 'package:opencord/ui/web_area_cover.dart';
import 'package:opencord/ui/widgets/hoverable.dart';

/// Hides the others under the tile shown large, and brings them back. It
/// comes and goes with the dock.
class StripToggle extends StatefulWidget {
  const StripToggle({super.key, required this.hidden, required this.onPressed});

  static const double height = 28;

  /// The others are hidden now.
  final bool hidden;
  final VoidCallback onPressed;

  @override
  State<StripToggle> createState() => _StripToggleState();
}

class _StripToggleState extends State<StripToggle> {
  VoiceDockActivityNotifier? _activity;
  bool _hovered = false;
  bool _focused = false;

  @override
  void dispose() {
    // Gone from under the pointer or the focus, it hears of neither.
    final activity = _activity;
    final (hovered, focused) = (_hovered, _focused);
    if (activity != null && (hovered || focused)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (hovered) activity.setPointerOnDock(false);
        if (focused) activity.setDockFocused(false);
      });
    }
    super.dispose();
  }

  /// The dock and this stay while the pointer rests on it.
  void _hover(bool on) {
    _hovered = on;
    _activity?.setPointerOnDock(on);
  }

  /// Reached by the keyboard, they come back, as the dock does.
  void _focus(bool on) {
    _focused = on;
    _activity?.setDockFocused(on);
  }

  @override
  Widget build(BuildContext context) {
    _activity = VoiceDockActivity.of(context);
    final visible = _activity?.visible ?? true;
    final motion = OcMotion.of(context);
    final label = widget.hidden ? 'Show members' : 'Hide members';
    // The pointer's place on the toggle counts even while it is hidden: it is
    // never over what lies under it, an opened activity, whose quiet zone
    // would keep the dock and this away. Reaching it brings them back.
    // Over an activity's page (and the others' previews of pages), the page
    // hides behind a picture of itself while the button shows.
    return Center(
      child: WebAreaCover(
        enabled: visible,
        child: MouseRegion(
          hitTestBehavior: HitTestBehavior.opaque,
          onEnter: (_) => _hover(true),
          onExit: (_) => _hover(false),
          child: IgnorePointer(
            ignoring: !visible,
            child: AnimatedOpacity(
              opacity: visible ? 1 : 0,
              duration: motion.fadeQuick,
              curve: OcMotion.curve,
              child: Focus(
                canRequestFocus: false,
                skipTraversal: true,
                onFocusChange: _focus,
                child: OcRaised(
                  child: Builder(
                    builder: (context) {
                      final colors = context.oc;
                      return Tooltip(
                        message: label,
                        excludeFromSemantics: true,
                        child: Hoverable(
                          onTap: widget.onPressed,
                          semanticLabel: label,
                          focusRadius: BorderRadius.circular(
                            StripToggle.height / 2,
                          ),
                          builder: (context, state) => AnimatedContainer(
                            duration: motion.hover,
                            height: StripToggle.height,
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            decoration: BoxDecoration(
                              color: state.active
                                  ? colors.selected
                                  : colors.elevated,
                              borderRadius: BorderRadius.circular(
                                StripToggle.height / 2,
                              ),
                              border: Border.all(color: colors.border),
                              boxShadow: OcShadows.menu(colors),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              spacing: 4,
                              children: [
                                Icon(
                                  OcIcons.group,
                                  size: 16,
                                  color: colors.text,
                                ),
                                AnimatedRotation(
                                  // Down to hide them, up to bring them back.
                                  turns: widget.hidden ? 0.5 : 0,
                                  duration: motion.hover,
                                  curve: OcMotion.curve,
                                  child: Icon(
                                    OcIcons.expandMore,
                                    size: 16,
                                    color: colors.text,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The shade along the page's bottom while the dock lies over a tile, shown
/// with the dock.
class DockShade extends StatelessWidget {
  const DockShade({super.key, required this.shown});

  static const double height = 160;
  static const shadeKey = Key('dock-shade');

  /// A tile reaches under the dock.
  final bool shown;

  @override
  Widget build(BuildContext context) {
    final visible = VoiceDockActivity.of(context)?.visible ?? true;
    final shade = context.oc.scrim;
    return IgnorePointer(
      child: AnimatedOpacity(
        key: shadeKey,
        opacity: shown && visible ? 1 : 0,
        duration: OcMotion.of(context).fadeQuick,
        curve: OcMotion.curve,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [shade.withValues(alpha: 0), shade],
            ),
          ),
        ),
      ),
    );
  }
}
