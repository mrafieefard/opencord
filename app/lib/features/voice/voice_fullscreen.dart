import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/features/voice/voice_dock.dart';
import 'package:opencord/features/window/window_providers.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_motion.dart';
import 'package:opencord/ui/theme/oc_theme.dart';
import 'package:opencord/ui/web_area_cover.dart';
import 'package:opencord/ui/widgets/hoverable.dart';

/// Whether the voice view has the whole window: the window is fullscreen and
/// nothing but the voice view is in it (the title bar, the rail, the lists and
/// the channel's header are out of sight). The shell reads this; the button
/// in the voice view and Escape switch it.
class VoiceFullscreenNotifier extends Notifier<bool> {
  /// The window went fullscreen because of this, so leaving puts it back. One
  /// that already was (F11) stays.
  bool _madeFullscreen = false;

  @override
  bool build() => false;

  void enter() {
    if (state) return;
    _madeFullscreen = !ref.read(windowStatusProvider).fullscreen;
    state = true;
    if (_madeFullscreen) ref.read(nativeWindowProvider).setFullscreen(true);
  }

  void exit() {
    if (!state) return;
    state = false;
    if (_madeFullscreen) ref.read(nativeWindowProvider).setFullscreen(false);
    _madeFullscreen = false;
  }

  /// The window left fullscreen by itself (F11, the system's own way): the
  /// voice view goes back to its place without asking the window again.
  void windowLeft() {
    _madeFullscreen = false;
    state = false;
  }

  void toggle() => state ? exit() : enter();
}

final voiceFullscreenProvider = NotifierProvider<VoiceFullscreenNotifier, bool>(
  VoiceFullscreenNotifier.new,
);

/// The button at the voice view's bottom right that gives it the whole
/// window, and takes it back. It comes and goes with the dock.
class VoiceFullscreenButton extends ConsumerStatefulWidget {
  const VoiceFullscreenButton({super.key});

  static const double size = 40;

  @override
  ConsumerState<VoiceFullscreenButton> createState() =>
      _VoiceFullscreenButtonState();
}

class _VoiceFullscreenButtonState extends ConsumerState<VoiceFullscreenButton> {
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

  @override
  Widget build(BuildContext context) {
    _activity = VoiceDockActivity.of(context);
    final visible = _activity?.visible ?? true;
    final motion = OcMotion.of(context);
    final on = ref.watch(voiceFullscreenProvider);
    final label = on ? 'Exit fullscreen' : 'Fullscreen';
    // Over an activity's page, the page hides behind a picture of itself
    // while the button shows.
    return WebAreaCover(
      enabled: visible,
      child: MouseRegion(
        // Its place counts while it is hidden: reaching it brings the dock back.
        hitTestBehavior: HitTestBehavior.opaque,
        onEnter: (_) {
          _hovered = true;
          _activity?.setPointerOnDock(true);
        },
        onExit: (_) {
          _hovered = false;
          _activity?.setPointerOnDock(false);
        },
        child: IgnorePointer(
          ignoring: !visible,
          child: AnimatedOpacity(
            opacity: visible ? 1 : 0,
            duration: motion.fadeQuick,
            curve: OcMotion.curve,
            child: Focus(
              canRequestFocus: false,
              skipTraversal: true,
              onFocusChange: (focused) {
                _focused = focused;
                _activity?.setDockFocused(focused);
              },
              child: OcRaised(
                child: Builder(
                  builder: (context) {
                    final colors = context.oc;
                    return Tooltip(
                      message: label,
                      excludeFromSemantics: true,
                      child: Hoverable(
                        onTap: ref
                            .read(voiceFullscreenProvider.notifier)
                            .toggle,
                        semanticLabel: label,
                        focusRadius: BorderRadius.circular(
                          VoiceFullscreenButton.size / 2,
                        ),
                        builder: (context, state) => AnimatedContainer(
                          duration: motion.hover,
                          width: VoiceFullscreenButton.size,
                          height: VoiceFullscreenButton.size,
                          decoration: BoxDecoration(
                            color: state.active
                                ? colors.selected
                                : colors.elevated,
                            shape: BoxShape.circle,
                            border: Border.all(color: colors.border),
                            boxShadow: OcShadows.menu(colors),
                          ),
                          child: Icon(
                            on ? OcIcons.fullscreenExit : OcIcons.fullscreen,
                            size: 20,
                            color: colors.text,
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
    );
  }
}
