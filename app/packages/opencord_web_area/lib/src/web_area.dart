import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'controller.dart';

/// Places a [WebAreaController]'s native view where this widget is laid
/// out. The native view floats above Flutter, so this widget only reports
/// its frame and whether the view shows.
///
/// While [covered] (a popup or menu over the page), it shows a picture of
/// the page and hides the native view; a picture that doesn't come in time
/// leaves the plain background. Unmounting only hides the view: the
/// controller owns it, so the page can move to another [WebArea] without
/// reloading.
///
/// No Flutter clip reaches the native view, so a rounded parent says so
/// with [topRadius] and [bottomRadius]. With [interactive] off the page shows and runs but
/// takes no input: presses on it reach the Flutter widgets around it.
class WebArea extends StatefulWidget {
  const WebArea({
    super.key,
    required this.controller,
    this.covered = false,
    this.topRadius = 0,
    this.bottomRadius = 0,
    this.interactive = true,
  });

  final WebAreaController controller;
  final bool covered;
  final double topRadius;
  final double bottomRadius;
  final bool interactive;

  @override
  State<WebArea> createState() => _WebAreaState();
}

class _WebAreaState extends State<WebArea> {
  Rect? _reported;
  Rect? _reportedClip;
  bool? _reportedVisible;
  double? _reportedTopRadius;
  double? _reportedRadius;
  bool? _reportedInteractive;

  /// The page had the keyboard when the cover came: hiding the native view
  /// takes it away, so it gets it back once it shows again.
  bool _refocus = false;
  ui.Image? _picture;

  /// Whether the native view should show: false while covered, and until
  /// the picture of the page has been taken.
  late bool _showView = !widget.covered;
  int _cover = 0;

  @override
  void initState() {
    super.initState();
    if (widget.covered) _coverWith();
    _watch();
  }

  @override
  void didUpdateWidget(WebArea old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      _hide(old.controller);
      _reported = null;
      _reportedClip = null;
      _reportedVisible = null;
      _reportedRadius = null;
      _reportedInteractive = null;
      _refocus = false;
    }
    if (widget.covered != old.covered) {
      widget.covered ? _coverWith() : _uncover();
    }
  }

  void _coverWith() {
    final cover = ++_cover;
    _refocus = widget.controller.pageFocused;
    unawaited(
      widget.controller.snapshot().then((picture) {
        if (!mounted || cover != _cover || !widget.covered) {
          picture?.dispose();
          return;
        }
        setState(() {
          _picture?.dispose();
          _picture = picture;
          _showView = false;
        });
        _report();
      }),
    );
  }

  void _uncover() {
    _cover++;
    setState(() {
      _picture?.dispose();
      _picture = null;
      _showView = true;
    });
  }

  /// Checks the frame after every frame Flutter draws; scrolling and moving
  /// don't always repaint this widget, so painting alone can't tell.
  void _watch() {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _report();
      _watch();
    });
  }

  void _report() {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize || !box.attached) return;
    final frame = box.localToGlobal(Offset.zero) & box.size;
    final clip = _clip(box, frame);
    final visible =
        _showView && TickerMode.valuesOf(context).enabled && clip != null;
    if (frame == _reported &&
        clip == _reportedClip &&
        visible == _reportedVisible &&
        widget.topRadius == _reportedTopRadius &&
        widget.bottomRadius == _reportedRadius &&
        widget.interactive == _reportedInteractive) {
      return;
    }
    _reported = frame;
    _reportedClip = clip;
    _reportedVisible = visible;
    _reportedTopRadius = widget.topRadius;
    _reportedRadius = widget.bottomRadius;
    _reportedInteractive = widget.interactive;
    widget.controller.placedBy = this;
    unawaited(
      widget.controller.setFrame(
        frame,
        visible: visible,
        clip: clip,
        topRadius: widget.topRadius,
        bottomRadius: widget.bottomRadius,
        interactive: widget.interactive,
      ),
    );
    if (visible && _refocus) {
      _refocus = false;
      // A page that takes no input doesn't get the keyboard back.
      if (widget.interactive) unawaited(widget.controller.focus());
    }
  }

  /// The part of [frame] that Flutter would draw: cut by every ancestor
  /// that clips (a scrolled list, a tile's rounded frame) and by the
  /// window. Null when none of it shows.
  Rect? _clip(RenderBox box, Rect frame) {
    var clip = frame;
    RenderObject child = box;
    for (var parent = box.parent; parent != null; parent = parent.parent) {
      final local = parent.describeApproximatePaintClip(child);
      if (local != null) {
        clip = clip.intersect(
          MatrixUtils.transformRect(parent.getTransformTo(null), local),
        );
      }
      child = parent;
    }
    if (View.maybeOf(context) case final view?) {
      clip = clip.intersect(
        Offset.zero & (view.physicalSize / view.devicePixelRatio),
      );
    }
    return clip.width > 0 && clip.height > 0 ? clip : null;
  }

  void _hide(WebAreaController controller) {
    // Another WebArea may have taken the page already: leave it shown.
    if (controller.placedBy != this) return;
    controller.placedBy = null;
    final frame = _reported;
    if (frame != null) unawaited(controller.setFrame(frame, visible: false));
  }

  @override
  void dispose() {
    _hide(widget.controller);
    _picture?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final picture = _picture;
    if (widget.covered && picture != null) {
      return ClipRRect(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(widget.topRadius),
          bottom: Radius.circular(widget.bottomRadius),
        ),
        child: RawImage(image: picture, fit: BoxFit.fill),
      );
    }
    return const SizedBox.expand();
  }
}
