import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/ui/motion/oc_spring.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_motion.dart';

/// Whether the open channel's page has the channel list's room: a double
/// click on its header switches it.
class PageExpandedNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void toggle() => state = !state;
}

final pageExpandedProvider = NotifierProvider<PageExpandedNotifier, bool>(
  PageExpandedNotifier.new,
);

/// The left column while the page is expanded, out of sight until asked for.
/// The pointer at the window's left edge slides all of it in from the left; at the
/// bottom, on the handle there, only the voice and user panels rise. Either
/// stays while the pointer is on it. Fills the shell's stack.
class AutoHideColumn extends StatefulWidget {
  const AutoHideColumn({
    super.key,
    required this.left,
    required this.width,
    required this.list,
    required this.panels,
    this.raised = false,
  });

  /// Where the left column stood, and how wide it was.
  final double left;
  final double width;

  /// The server's name and its channels, and what sits under them.
  final Widget list;
  final Widget panels;

  /// The page has just been expanded: the panels start where they were, so
  /// they are seen leaving. Otherwise only the pointer brings them up.
  final bool raised;

  static const listHandleKey = Key('auto-hide-list-handle');
  static const panelsHandleKey = Key('auto-hide-panels-handle');

  /// How long they stay after the pointer leaves.
  static const wait = Duration(milliseconds: 350);

  /// How far past the gap a handle is felt. It is seen through, so what is
  /// there still takes its clicks.
  static const _reach = 10.0;

  /// The left handle's width: the gap before the rail, and its border.
  static const _edge = OcFloats.gap + 2;

  @override
  State<AutoHideColumn> createState() => _AutoHideColumnState();
}

class _AutoHideColumnState extends State<AutoHideColumn> {
  bool _listShown = false;

  late bool _panelsShown = widget.raised;

  /// What of the column and its handles the pointer is on.
  final _on = <Object>{};
  Timer? _hide;

  static const _listHandle = #listHandle;
  static const _panelsHandle = #panelsHandle;
  static const _list = #list;
  static const _panels = #panels;

  @override
  void initState() {
    super.initState();
    _scheduleHide();
  }

  @override
  void dispose() {
    _hide?.cancel();
    super.dispose();
  }

  void _enter(Object part) {
    _on.add(part);
    _hide?.cancel();
    final list = _listShown || part == _listHandle;
    final panels = _panelsShown || part == _panelsHandle;
    if (list != _listShown || panels != _panelsShown) {
      setState(() {
        _listShown = list;
        _panelsShown = panels;
      });
    }
  }

  void _exit(Object part) {
    _on.remove(part);
    _scheduleHide();
  }

  void _scheduleHide() {
    _hide?.cancel();
    if (_on.isNotEmpty) return;
    _hide = Timer(AutoHideColumn.wait, () {
      if (!mounted) return;
      // A menu opened from here is up: it all stays under it.
      if (ModalRoute.of(context)?.isCurrent == false) {
        _scheduleHide();
      } else {
        setState(() => _listShown = _panelsShown = false);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final reduced = OcMotion.of(context).reduced;
    return Stack(
      children: [
        Positioned(
          left: widget.left,
          top: 0,
          bottom: OcFloats.gap,
          width: widget.width,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                // Out from beside the rail, never across it.
                child: ClipRect(
                  clipper: const _BesideRail(),
                  child: _part(
                    _list,
                    shown: _listShown,
                    away: const Offset(-1.05, 0),
                    reduced: reduced,
                    child: widget.list,
                  ),
                ),
              ),
              _part(
                _panels,
                shown: _panelsShown || _listShown,
                away: const Offset(0, 0.25),
                reduced: reduced,
                child: widget.panels,
              ),
            ],
          ),
        ),
        // At the window's edge, easy to throw the pointer at. With the list
        // out it covers the rail too, so crossing it keeps the list.
        Positioned(
          key: AutoHideColumn.listHandleKey,
          left: 0,
          top: 0,
          bottom: 0,
          width: _listShown ? widget.left : AutoHideColumn._edge,
          child: _handle(
            _listHandle,
            shown: !_listShown,
            alignment: Alignment.centerLeft,
            size: const Size(4, 40),
          ),
        ),
        Positioned(
          key: AutoHideColumn.panelsHandleKey,
          left: widget.left,
          bottom: 0,
          width: widget.width,
          height: OcFloats.gap + AutoHideColumn._reach,
          child: _handle(
            _panelsHandle,
            shown: !_panelsShown && !_listShown,
            alignment: Alignment.bottomCenter,
            size: const Size(40, 4),
          ),
        ),
      ],
    );
  }

  /// A part of the column, [away] by that much of its size while not shown.
  Widget _part(
    Object part, {
    required bool shown,
    required Offset away,
    required bool reduced,
    required Widget child,
  }) {
    final duration = reduced ? Duration.zero : OcSpring.pane.settle;
    return IgnorePointer(
      ignoring: !shown,
      child: ExcludeFocus(
        excluding: !shown,
        child: ExcludeSemantics(
          excluding: !shown,
          child: AnimatedSlide(
            offset: shown ? Offset.zero : away,
            duration: duration,
            curve: OcSpring.pane.curve,
            child: AnimatedOpacity(
              opacity: shown ? 1 : 0,
              duration: duration,
              curve: OcMotion.curve,
              child: MouseRegion(
                onEnter: (_) => _enter(part),
                onExit: (_) => _exit(part),
                child: child,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Where the pointer asks for a part back, with a small bar in the gap to
  /// say so while it is away.
  Widget _handle(
    Object part, {
    required bool shown,
    required Alignment alignment,
    required Size size,
  }) {
    return MouseRegion(
      opaque: false,
      onEnter: (_) => _enter(part),
      onExit: (_) => _exit(part),
      child: IgnorePointer(
        child: Align(
          alignment: alignment,
          child: AnimatedOpacity(
            opacity: shown ? 1 : 0,
            duration: OcMotion.of(context).morph,
            child: Container(
              width: size.width,
              height: size.height,
              margin: const EdgeInsets.all(2),
              decoration: BoxDecoration(
                color: context.oc.textMuted,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Cuts at the rail's edge only, leaving the floats their shadows elsewhere.
class _BesideRail extends CustomClipper<Rect> {
  const _BesideRail();

  static const _shadow = 64.0;

  @override
  Rect getClip(Size size) => Rect.fromLTRB(
    -OcFloats.gap / 2,
    -_shadow,
    size.width + _shadow,
    size.height + _shadow,
  );

  @override
  bool shouldReclip(_BesideRail oldClipper) => false;
}
