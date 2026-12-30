import 'dart:async';
import 'dart:ui' as ui;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'controller.dart';
import 'log.dart';
import 'platform.dart';

/// How long an uncover waits before the page shows again. A cover that
/// comes in that time keeps the picture: a pointer crossing hover bars
/// doesn't flip the page back and forth.
const webAreaUncoverHold = Duration(milliseconds: 150);

/// Places a [WebAreaController]'s native view where this widget is laid
/// out. The native view floats above Flutter, so this widget only reports
/// its frame and whether the view shows.
///
/// While [covered] (a popup or menu over the page), it shows a picture of
/// the page and hides the native view; a picture that doesn't come in time
/// leaves [placeholder]. The picture is on screen before the view hides, and
/// stays until the view is back, [webAreaUncoverHold] after the uncover.
/// Unmounting only hides the view: the controller owns it, so the page can
/// move to another [WebArea] without reloading.
///
/// No Flutter clip reaches the native view, so a rounded parent says so
/// with [topRadius] and [bottomRadius]. With [interactive] off the page shows and runs but
/// takes no input: presses on it reach the Flutter widgets around it.
///
/// A page drawn inside Flutter on Linux has the keyboard while Flutter's
/// focus is on [WebAreaController.focusNode]: a press on it asks for that.
class WebArea extends StatefulWidget {
  const WebArea({
    super.key,
    required this.controller,
    this.covered = false,
    this.topRadius = 0,
    this.bottomRadius = 0,
    this.interactive = true,
    this.placeholder,
    this.hidden = false,
  });

  final WebAreaController controller;

  /// Places the page at this area's frame without showing it: a page still
  /// loading is laid out at its real size, as a page that reads its own
  /// address (a map) needs.
  final bool hidden;
  final bool covered;
  final double topRadius;
  final double bottomRadius;
  final bool interactive;

  /// What stands in for a covered page that has no picture.
  final Widget? placeholder;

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

  /// The page had the keyboard and its view lost it (a cover hid it, or a
  /// texture came back floating): it gets it back once it shows.
  bool _refocus = false;

  /// The page was told it has the keyboard ([_syncKeyboard]).
  bool _hasKeyboard = false;
  ui.Image? _picture;

  /// A cover that got no picture shows [WebArea.placeholder].
  bool _placeholder = false;

  /// Whether the native view should show: false from when the picture of
  /// the page is on screen until the area is uncovered again.
  late bool _showView = !widget.covered;

  /// Counts covers and uncovers, so a step that waited knows whether it is
  /// still wanted.
  int _cover = 0;

  /// Runs while an uncover waits [webAreaUncoverHold].
  Timer? _holding;

  /// Whether the page floats above Flutter: only then is it placed by
  /// frames and covered by pictures. A platform view or texture is drawn by
  /// Flutter, under whatever Flutter draws over it.
  bool get _floating => widget.controller.surface.value is WebAreaFloating;

  /// Whether Flutter draws the page here now: not floating, not [hidden],
  /// and not in a subtree whose tickers are off (a tab at the back).
  bool get _drawnHere =>
      !_floating && !widget.hidden && TickerMode.valuesOf(context).enabled;

  /// The interactivity last told to a page Flutter draws.
  bool? _toldInteractive;

  /// Two fingers on a touchpad scroll the page: from their start on it until
  /// they lift, the pointer leaves the page (a menu opens under it) or the
  /// page stops taking input. Flutter sends the whole gesture here once it
  /// began here, whatever has come over the page since.
  bool _panning = false;

  @override
  void initState() {
    super.initState();
    widget.controller.surface.addListener(_surfaceChanged);
    widget.controller.focusNode.addListener(_syncKeyboard);
    if (widget.covered && _floating) _coverWith();
    _watch();
  }

  /// The native view said how it reaches the screen: one Flutter draws needs
  /// no picture, and is built here.
  void _surfaceChanged() {
    if (!mounted) return;
    setState(() {
      if (_floating) {
        // A page Flutter drew came back as a floating view (Linux: its
        // helper failed before it drew): a new native view, placed afresh,
        // and covered by a picture if something is over it.
        _reported = null;
        _reportedClip = null;
        _reportedVisible = null;
        _reportedTopRadius = null;
        _reportedRadius = null;
        _reportedInteractive = null;
        _toldInteractive = null;
        _showView = !widget.covered;
        // The texture that had the keyboard is gone: the floating view gets
        // it, and is never blurred.
        if (_hasKeyboard) {
          _hasKeyboard = false;
          _refocus = true;
        }
        if (widget.covered) _coverWith();
        return;
      }
      _cover++;
      _holding?.cancel();
      _holding = null;
      _dropPicture();
      _showView = true;
      _refocus = false;
      _toldInteractive = null;
    });
  }

  @override
  void didUpdateWidget(WebArea old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.surface.removeListener(_surfaceChanged);
      widget.controller.surface.addListener(_surfaceChanged);
      old.controller.focusNode.removeListener(_syncKeyboard);
      widget.controller.focusNode.addListener(_syncKeyboard);
      if (_hasKeyboard) {
        _hasKeyboard = false;
        unawaited(old.controller.blur());
      }
      _toldInteractive = null;
      _hide(old.controller);
      _reported = null;
      _reportedClip = null;
      _reportedVisible = null;
      _reportedRadius = null;
      _reportedInteractive = null;
      _refocus = false;
      // The old page's picture and pending steps aren't this page's.
      _cover++;
      _holding?.cancel();
      _holding = null;
      _dropPicture();
      _showView = !widget.covered || !_floating;
      if (widget.covered && _floating) _coverWith();
      return;
    }
    if (!widget.interactive || widget.hidden) _panning = false;
    // Turned passive, the native view gives the keyboard up: it gets it
    // back once it takes input again. So does a texture while it's covered.
    final passive =
        !widget.interactive ||
        (widget.covered && widget.controller.surface.value is WebAreaTexture);
    final wasPassive =
        !old.interactive ||
        (old.covered && widget.controller.surface.value is WebAreaTexture);
    // Not where Flutter's focus says who has the keyboard: the node keeps it
    // under a cover, unless something else takes it.
    if (passive &&
        !wasPassive &&
        widget.controller.pageFocused &&
        !widget.controller.followsFlutterFocus) {
      _refocus = true;
    }
    if (!_floating) return;
    if (widget.covered != old.covered) {
      widget.covered ? _coverWith() : _uncover();
    }
  }

  void _coverWith() {
    final held = _holding != null;
    _holding?.cancel();
    _holding = null;
    // Covered again before the page showed: its picture is still up and the
    // view still hidden, so there is nothing to swap.
    if (held && !_showView && (_picture != null || _placeholder)) return;
    _refocus = _refocus || widget.controller.pageFocused;
    unawaited(_swapOut(++_cover));
  }

  /// Puts the picture in, waits until it is on screen, then hides the view.
  Future<void> _swapOut(int cover) async {
    final watch = Stopwatch()..start();
    _logStep('cover-asked', watch);
    final picture = await widget.controller.snapshot();
    if (!mounted || cover != _cover) {
      picture?.dispose();
      return;
    }
    _logStep(picture == null ? 'picture-missing' : 'picture-received', watch);
    setState(() {
      _dropPicture();
      _picture = picture;
      _placeholder = picture == null;
    });
    // The frame that paints it, and one more for it to reach the screen.
    await SchedulerBinding.instance.endOfFrame;
    await SchedulerBinding.instance.endOfFrame;
    if (!mounted || cover != _cover) return;
    _logStep('picture-shown', watch);
    _showView = false;
    await _report();
    _logStep('view-hidden', watch);
  }

  void _uncover() {
    final cover = ++_cover;
    final watch = Stopwatch()..start();
    _logStep('uncover-asked', watch);
    _holding?.cancel();
    _holding = Timer(
      webAreaUncoverHold,
      () => unawaited(_swapIn(cover, watch)),
    );
  }

  /// Shows the view, waits until it has drawn, then removes the picture.
  Future<void> _swapIn(int cover, Stopwatch watch) async {
    _holding = null;
    // A view that never hid kept the keyboard: nothing to give back.
    if (_showView) _refocus = false;
    _showView = true;
    await _report();
    _logStep('view-shown', watch);
    await SchedulerBinding.instance.endOfFrame;
    if (!mounted || cover != _cover) return;
    setState(_dropPicture);
    _logStep('picture-removed', watch);
  }

  void _dropPicture() {
    _picture?.dispose();
    _picture = null;
    _placeholder = false;
  }

  void _logStep(String step, Stopwatch watch) => webAreaLogger(
    'swap ${widget.controller.area} $step +${watch.elapsedMilliseconds}ms',
  );

  /// Checks the frame after every frame Flutter draws; scrolling and moving
  /// don't always repaint this widget, so painting alone can't tell.
  void _watch() {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_report());
      _watch();
    });
  }

  /// Tells a page that follows Flutter's focus when it gets or loses the
  /// keyboard: it has it while its node has the focus and it is drawn here,
  /// uncovered and takes input. When it is not, the node gives the focus up
  /// (to the scope, not to the field that had it before: that is for the
  /// person to choose) and remembers that the page had it. Uncovered, the
  /// node takes it back only if nothing else has it.
  void _syncKeyboard() {
    final controller = widget.controller;
    final allowed = _drawnHere && widget.interactive && !widget.covered;
    controller.focusAllowed = allowed;
    final node = controller.focusNode;
    if (controller.followsFlutterFocus) {
      if (!allowed && node.hasPrimaryFocus) {
        controller.focusWanted = true;
        node.unfocus();
      } else if (allowed && controller.focusWanted) {
        controller.focusWanted = false;
        final primary = FocusManager.instance.primaryFocus;
        if (primary == null || primary is FocusScopeNode) node.requestFocus();
      }
    }
    final has =
        controller.followsFlutterFocus && allowed && node.hasPrimaryFocus;
    if (has == _hasKeyboard) return;
    _hasKeyboard = has;
    final area = controller.area;
    // Logged once the native part has it, as the floating page's swap steps
    // are: from then on its keys go where the line says.
    unawaited(
      (has ? controller.giveKeyboard() : controller.blur()).then(
        (_) => webAreaLogger(
          'keys $area ${has ? 'to the page' : 'back to the app'}',
        ),
      ),
    );
  }

  /// Tells the native view where it is. Answers when it has been told; null
  /// when nothing changed.
  Future<void>? _report() {
    _syncKeyboard();
    final surface = widget.controller.surface.value;
    if (surface is WebAreaPlatformView && _drawnHere) {
      if (widget.interactive == _toldInteractive) return null;
      _toldInteractive = widget.interactive;
      final told = widget.controller.setInteractive(widget.interactive);
      if (widget.interactive && _refocus) {
        _refocus = false;
        unawaited(widget.controller.focus());
      }
      return told;
    }
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize || !box.attached) return null;
    final frame = box.localToGlobal(Offset.zero) & box.size;
    final clip = _clip(box, frame);
    // A platform view's page, hidden here, is only given its size; a
    // texture's is shown and sized by frames too, and takes no keyboard
    // while something covers it.
    final visible = switch (surface) {
      WebAreaFloating() =>
        !widget.hidden &&
            _showView &&
            TickerMode.valuesOf(context).enabled &&
            clip != null,
      WebAreaTexture() => _drawnHere && clip != null,
      WebAreaPlatformView() => false,
    };
    final interactive =
        widget.interactive && (surface is! WebAreaTexture || !widget.covered);
    if (frame == _reported &&
        clip == _reportedClip &&
        visible == _reportedVisible &&
        widget.topRadius == _reportedTopRadius &&
        widget.bottomRadius == _reportedRadius &&
        interactive == _reportedInteractive) {
      return null;
    }
    _reported = frame;
    _reportedClip = clip;
    _reportedVisible = visible;
    _reportedTopRadius = widget.topRadius;
    _reportedRadius = widget.bottomRadius;
    _reportedInteractive = interactive;
    widget.controller.placedBy = this;
    final told = widget.controller.setFrame(
      frame,
      visible: visible,
      clip: clip,
      topRadius: widget.topRadius,
      bottomRadius: widget.bottomRadius,
      interactive: interactive,
    );
    // A page that takes no input, or is still covered, doesn't get the
    // keyboard back yet.
    if (visible && _refocus && interactive && !widget.covered) {
      _refocus = false;
      unawaited(widget.controller.focus());
    }
    return told;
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

  /// The page as Flutter draws it, rounded as the frame would be.
  Widget _drawn(WebAreaSurface surface) {
    final Widget page = switch (surface) {
      WebAreaPlatformView(:final viewType) => AppKitView(
        key: ObjectKey(widget.controller),
        viewType: viewType,
        creationParams: {'area': widget.controller.area},
        creationParamsCodec: const StandardMessageCodec(),
      ),
      WebAreaTexture(:final textureId) => _texture(textureId),
      WebAreaFloating() => const SizedBox.expand(),
    };
    if (widget.topRadius == 0 && widget.bottomRadius == 0) return page;
    return ClipRRect(
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(widget.topRadius),
        bottom: Radius.circular(widget.bottomRadius),
      ),
      child: page,
    );
  }

  /// A texture's page, with the pointer events that land on it sent to the
  /// page; a passive one, or one covered by a popup there, gets none.
  Widget _texture(int textureId) {
    // The page and the popups open over it (Linux: a `<select>` list, the
    // context menu, each its own texture), in one clipped stack: a popup
    // never draws past the page, and presses on it go to the page's input.
    final page = ValueListenableBuilder<List<WebAreaPopup>>(
      valueListenable: widget.controller.popups,
      builder: (context, popups, _) => ClipRect(
        child: Stack(
          fit: StackFit.expand,
          children: [
            Texture(textureId: textureId),
            for (final popup in popups)
              Positioned.fromRect(
                rect: popup.rect,
                child: Texture(textureId: popup.textureId),
              ),
          ],
        ),
      ),
    );
    // The app's drop target gets every file dropped on the window: those on
    // the page are the page's, unless something covers it.
    final taking = !widget.interactive
        ? IgnorePointer(child: page)
        : DropTarget(
            enable: !widget.covered,
            onDragDone: (details) => widget.controller.drop(
              details.localPosition,
              [for (final file in details.files) file.path],
            ),
            child: _input(page),
          );
    if (!widget.controller.followsFlutterFocus) return taking;
    // Around both, so the node stays in the tree while the page is passive.
    // A press on the page isn't one outside a text field: the field's own
    // unfocus would come after the page's request, and undo it. A press
    // anywhere else in the app takes the keyboard from the page (spec
    // §4.3: the way out is a click elsewhere).
    return TapRegion(
      onTapOutside: _pressedOutside,
      child: TextFieldTapRegion(
        child: Focus(focusNode: widget.controller.focusNode, child: taking),
      ),
    );
  }

  /// The surface calls this after the pressed widget's own handlers, so a
  /// focus it asked for on the press is still pending: the unfocus waits
  /// until Flutter has applied it (its microtask is queued first), and then
  /// gives up only a focus the node still has.
  void _pressedOutside(PointerDownEvent event) {
    final node = widget.controller.focusNode;
    if (!node.hasFocus) return;
    scheduleMicrotask(() {
      if (node.hasPrimaryFocus) node.unfocus();
    });
  }

  Widget _input(Widget page) {
    // Linux: the page's native side sets its cursor image on the window
    // while the pointer is over it, so the region sets none (Flutter sets
    // its own again as the pointer leaves). Windows names its cursors.
    final ownCursor = !widget.controller.followsFlutterFocus;
    return ValueListenableBuilder<MouseCursor>(
      valueListenable: widget.controller.cursor,
      builder: (context, cursor, child) => MouseRegion(
        cursor: ownCursor ? cursor : MouseCursor.uncontrolled,
        onExit: (event) {
          _panning = false;
          _send(event, WebAreaPointerPhase.leave);
        },
        child: child,
      ),
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerHover: (event) => _send(event, WebAreaPointerPhase.hover),
        onPointerDown: (event) {
          // Under a cover (any cover rect over the page counts) a press
          // takes nothing.
          if (widget.controller.followsFlutterFocus && !widget.covered) {
            widget.controller.focusNode.requestFocus();
          }
          _send(event, WebAreaPointerPhase.down);
        },
        onPointerMove: (event) => _send(event, WebAreaPointerPhase.move),
        onPointerUp: (event) => _send(event, WebAreaPointerPhase.up),
        onPointerCancel: (event) => _send(event, WebAreaPointerPhase.cancel),
        onPointerSignal: (event) {
          if (event is PointerScrollEvent) {
            _send(event, WebAreaPointerPhase.scroll, event.scrollDelta);
          }
        },
        onPointerPanZoomStart: (_) => _panning = true,
        onPointerPanZoomUpdate: _pan,
        onPointerPanZoomEnd: (event) {
          _panning = false;
          _send(event, WebAreaPointerPhase.panEnd);
        },
        child: page,
      ),
    );
  }

  /// Two fingers moved on a touchpad: the page goes the other way, as a list
  /// does. A pinch moves nothing.
  void _pan(PointerPanZoomUpdateEvent event) {
    if (!mounted || !_drawnHere) _panning = false;
    if (!_panning || event.localPanDelta == Offset.zero) return;
    _send(event, WebAreaPointerPhase.pan, -event.localPanDelta);
  }

  void _send(
    PointerEvent event,
    WebAreaPointerPhase phase, [
    Offset scrollDelta = Offset.zero,
  ]) {
    widget.controller.pointer(
      WebAreaPointer(
        kind: switch (event.kind) {
          PointerDeviceKind.touch => WebAreaPointerKind.touch,
          PointerDeviceKind.stylus ||
          PointerDeviceKind.invertedStylus => WebAreaPointerKind.pen,
          _ => WebAreaPointerKind.mouse,
        },
        phase: phase,
        position: event.localPosition,
        pointer: event.pointer,
        buttons: event.buttons,
        scrollDelta: scrollDelta,
      ),
    );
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
    widget.controller.surface.removeListener(_surfaceChanged);
    widget.controller.focusNode.removeListener(_syncKeyboard);
    if (widget.controller.placedBy == this) {
      widget.controller.focusAllowed = false;
    }
    // The node detaches after this: nothing would hear it.
    if (_hasKeyboard) unawaited(widget.controller.blur());
    _hide(widget.controller);
    _holding?.cancel();
    _picture?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_drawnHere) return _drawn(widget.controller.surface.value);
    final picture = _picture;
    final standIn = picture != null
        ? RawImage(image: picture, fit: BoxFit.fill)
        : (_placeholder ? widget.placeholder : null);
    if (standIn == null) return const SizedBox.expand();
    return ClipRRect(
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(widget.topRadius),
        bottom: Radius.circular(widget.bottomRadius),
      ),
      child: standIn,
    );
  }
}
