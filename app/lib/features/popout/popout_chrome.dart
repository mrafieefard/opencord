import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/features/popout/popout_session.dart';
import 'package:opencord/features/popout/popout_window_service.dart';
import 'package:opencord/features/window/native_window.dart';
import 'package:opencord/features/window/window_buttons.dart';
import 'package:opencord/features/window/window_frame.dart';
import 'package:opencord/features/window/window_mode.dart';
import 'package:opencord/features/window/window_providers.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';

/// A pop-out window's frame and title bar, drawn by the app as the main
/// window's are (floating UI §5.1): on Linux rounded corners, an outline,
/// a shadow and resize handles around the window; Windows' caption buttons
/// or the desktop's own layout of buttons; macOS keeps its traffic lights.
/// The title bar shows the window's title, and its empty space drags it.
class PopoutChrome extends ConsumerStatefulWidget {
  const PopoutChrome({super.key, required this.session, required this.child});

  final PopoutSession session;
  final Widget child;

  @override
  ConsumerState<PopoutChrome> createState() => _PopoutChromeState();
}

class _PopoutChromeState extends ConsumerState<PopoutChrome> {
  late WindowStatus _status = widget.session.opened.status;
  StreamSubscription<void>? _subscription;

  String get _id => widget.session.id;

  @override
  void initState() {
    super.initState();
    _subscription = ref
        .read(popoutWindowServiceProvider)
        .statuses
        .where((event) => event.id == _id)
        .listen((event) => setState(() => _status = event.status));
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final window = ref.watch(popoutWindowServiceProvider);
    final body = Column(
      children: [
        _PopoutTitleBar(
          session: widget.session,
          status: _status,
          window: window,
        ),
        Expanded(child: widget.child),
      ],
    );
    final linux = Theme.of(context).platform == TargetPlatform.linux;
    if (!linux || !_status.floating) return body;
    return WindowFrameLayout(
      margin: widget.session.opened.frameMargin,
      onResize: (edge) => window.startResize(_id, edge),
      child: body,
    );
  }
}

class _PopoutTitleBar extends ConsumerWidget {
  const _PopoutTitleBar({
    required this.session,
    required this.status,
    required this.window,
  });

  final PopoutSession session;
  final WindowStatus status;
  final PopoutWindowService window;

  /// The room for macOS's traffic lights, as the main window keeps.
  static const double _lightsWidth = 78;

  String get _id => session.id;

  void _close(WidgetRef ref) => ref.read(popoutProvider.notifier).close(_id);

  Widget _linuxButtons(WidgetRef ref, ButtonSide side) {
    final layout = ref.watch(buttonLayoutProvider);
    final buttons = side == ButtonSide.left ? layout.left : layout.right;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final button in buttons)
          GnomeWindowButton(
            slot: const Size(windowButtonSize, OcFloats.titleBar),
            focused: status.focused,
            glyph: switch (button) {
              WindowButton.minimize => WindowGlyph.minimize,
              WindowButton.maximize =>
                status.maximized ? WindowGlyph.restore : WindowGlyph.maximize,
              WindowButton.close => WindowGlyph.close,
            },
            onPressed: switch (button) {
              WindowButton.minimize => () => window.minimize(_id),
              WindowButton.maximize => () => window.toggleMaximize(_id),
              WindowButton.close => () => _close(ref),
            },
          ),
      ],
    );
  }

  Widget _captionButtons(WidgetRef ref) {
    const slot = Size(windowButtonSize, OcFloats.titleBar);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        GnomeWindowButton(
          glyph: WindowGlyph.minimize,
          slot: slot,
          cursor: SystemMouseCursors.basic,
          focused: status.focused,
          onPressed: () => window.minimize(_id),
        ),
        GnomeWindowButton(
          glyph: status.maximized ? WindowGlyph.restore : WindowGlyph.maximize,
          slot: slot,
          cursor: SystemMouseCursors.basic,
          focused: status.focused,
          onPressed: () => window.toggleMaximize(_id),
        ),
        GnomeWindowButton(
          glyph: WindowGlyph.close,
          slot: slot,
          cursor: SystemMouseCursors.basic,
          focused: status.focused,
          onPressed: () => _close(ref),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.oc;
    final platform = Theme.of(context).platform;
    final linux = platform == TargetPlatform.linux;
    final windows = platform == TargetPlatform.windows;
    final lights = platform == TargetPlatform.macOS && !status.fullscreen;
    final layout = linux ? ref.watch(buttonLayoutProvider) : null;
    final left = lights
        ? _lightsWidth
        : linux
        ? layout!.left.length * windowButtonSize
        : 0.0;
    final right = windows
        ? WindowsCaptionButtons.reserved
        : linux
        ? layout!.right.length * windowButtonSize
        : 0.0;
    // The title sits clear of the buttons on both sides, so it never
    // slips under them; the same room each side keeps it centred.
    final room = left > right ? left : right;
    return Material(
      color: colors.rail,
      child: SizedBox(
        height: OcFloats.titleBar,
        child: Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanStart: (_) => window.startDrag(_id),
                onDoubleTap: () => window.toggleMaximize(_id),
                onSecondaryTapUp: (_) => window.showWindowMenu(_id),
              ),
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: room + OcSpace.s8),
                  child: Center(
                    child: Text(
                      session.request.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: status.focused
                            ? colors.text
                            : colors.textSecondary,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (linux)
              Positioned(
                left: 0,
                top: 0,
                child: _linuxButtons(ref, ButtonSide.left),
              ),
            if (linux)
              Positioned(
                right: 0,
                top: 0,
                child: _linuxButtons(ref, ButtonSide.right),
              ),
            if (windows)
              Positioned(right: 0, top: 0, child: _captionButtons(ref)),
          ],
        ),
      ),
    );
  }
}
