import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:opencord/features/soundboard/sound_span.dart';
import 'package:opencord/features/soundboard/timeline_painters.dart';
import 'package:opencord/ui/theme/oc_colors.dart';

/// What the pointer is over, and so what a drag from there does.
enum TimelineZone { ruler, startEdge, inside, endEdge, outside }

/// A file on a time line with the chosen part over it, as in an audio
/// editor: drag the part to move it, its edges to trim it, elsewhere to
/// choose anew; click to put it there. It opens showing the whole file. The
/// wheel zooms, Shift or a sideways wheel pans, and so does dragging the
/// ruler. On a touchpad, swiping sideways pans, up and down or a pinch zooms.
/// With the keyboard, Space plays, the arrows move (Shift: a second), + and -
/// zoom, Home and End go to the ends.
class SoundTimeline extends StatefulWidget {
  const SoundTimeline({
    super.key,
    required this.waveform,
    required this.limits,
    required this.span,
    required this.onChanged,
    required this.onPlay,
    required this.playback,
  });

  final List<double> waveform;
  final SoundLimits limits;
  final SoundSpan span;
  final ValueChanged<SoundSpan> onChanged;

  /// Space: play, or stop.
  final VoidCallback onPlay;

  /// Through the part while it plays.
  final Animation<double> playback;

  static const mainKey = ValueKey('sound-timeline');
  static const height = rulerHeight + 72.0;
  static const rulerHeight = 20.0;

  /// How far outside the part an edge is still grabbed.
  static const handle = 12.0;

  @override
  State<SoundTimeline> createState() => _SoundTimelineState();
}

/// A drag under way: where it began, so that each move is worked out from
/// there and nothing is lost between frames.
class _Drag {
  _Drag(this.zone, this.from, this.at, this.span, this.view) : last = from;

  final TimelineZone zone;
  final double from;

  /// The time under the pointer when it went down.
  final int at;
  final SoundSpan span;
  final SoundView view;
  double last;
  bool moved = false;
}

class _SoundTimelineState extends State<SoundTimeline> {
  static const _zoom = 1.25;

  /// How far one notch of a wheel scrolls, on Linux.
  static const _notch = 53.0;

  final _focus = FocusNode(debugLabel: 'sound timeline');
  late var _view = SoundView.within(_total, 0, _total.toDouble());
  var _width = 1.0;
  _Drag? _drag;
  Timer? _scrolling;

  /// The touchpad gesture under way: how far it has pinched, and whether
  /// its swipe is sideways, which it then stays.
  var _pinch = 1.0;
  bool? _sideways;
  MouseCursor _cursor = SystemMouseCursors.basic;

  int get _total => widget.limits.total;

  double get _msPerPixel => _view.length / _width;

  double _x(num time) => (time - _view.start) / _msPerPixel;

  int _time(double x) => (_view.start + x * _msPerPixel).round();

  @override
  void didUpdateWidget(SoundTimeline old) {
    super.didUpdateWidget(old);
    // Moved by the keyboard or a screen reader: keep it in sight.
    if (_drag == null && old.span != widget.span) {
      _view = _view.showing(_total, widget.span);
    }
  }

  @override
  void dispose() {
    _scrolling?.cancel();
    _focus.dispose();
    super.dispose();
  }

  TimelineZone _zoneAt(Offset point) {
    if (point.dy < SoundTimeline.rulerHeight) return TimelineZone.ruler;
    final left = _x(widget.span.start);
    final right = _x(widget.span.end);
    // Into the part as far as a handle drawn there, else barely; never more
    // than a third, so a narrow one still moves.
    double inward(bool drawnInside) =>
        math.min(drawnInside ? SoundTimeline.handle : 4.0, (right - left) / 3);
    final startInward = inward(TimelinePainter.startHandleInside(left));
    final endInward = inward(TimelinePainter.endHandleInside(right, _width));
    final x = point.dx;
    if (x >= left - SoundTimeline.handle && x <= left + startInward) {
      return TimelineZone.startEdge;
    }
    if (x >= right - endInward && x <= right + SoundTimeline.handle) {
      return TimelineZone.endEdge;
    }
    return x > left && x < right ? TimelineZone.inside : TimelineZone.outside;
  }

  MouseCursor _cursorFor(TimelineZone zone, {bool dragging = false}) =>
      switch (zone) {
        TimelineZone.ruler || TimelineZone.inside =>
          dragging ? SystemMouseCursors.grabbing : SystemMouseCursors.grab,
        TimelineZone.startEdge ||
        TimelineZone.endEdge => SystemMouseCursors.resizeLeftRight,
        TimelineZone.outside => SystemMouseCursors.precise,
      };

  void _show(MouseCursor cursor) {
    if (cursor != _cursor) setState(() => _cursor = cursor);
  }

  void _down(PointerDownEvent event) {
    if (event.buttons != kPrimaryButton) return;
    _focus.requestFocus();
    final point = event.localPosition;
    final zone = _zoneAt(point);
    _drag = _Drag(zone, point.dx, _time(point.dx), widget.span, _view);
    _show(_cursorFor(zone, dragging: true));
  }

  void _move(PointerMoveEvent event) {
    final drag = _drag;
    if (drag == null) return;
    drag.last = event.localPosition.dx;
    drag.moved = drag.moved || (drag.last - drag.from).abs() > 2;
    if (!drag.moved) return;
    _apply(drag);
    final outside = drag.last < 0 || drag.last > _width;
    if (outside && drag.zone != TimelineZone.ruler) {
      _scrolling ??= Timer.periodic(
        const Duration(milliseconds: 16),
        (_) => _scroll(),
      );
    } else {
      _stopScrolling();
    }
  }

  /// Past an end of the view: the further, the faster it follows.
  void _scroll() {
    final drag = _drag;
    if (drag == null) return _stopScrolling();
    final past = drag.last < 0 ? drag.last : drag.last - _width;
    setState(() => _view = _view.panned(_total, past * 0.2 * _msPerPixel));
    _apply(drag);
  }

  void _stopScrolling() {
    _scrolling?.cancel();
    _scrolling = null;
  }

  void _apply(_Drag drag) {
    final limits = widget.limits;
    final span = drag.span;
    final moved = _time(drag.last) - drag.at;
    switch (drag.zone) {
      case TimelineZone.ruler:
        final by = (drag.from - drag.last) * _msPerPixel;
        setState(() => _view = drag.view.panned(_total, by));
      case TimelineZone.inside:
        widget.onChanged(limits.moved(span, span.start + moved));
      case TimelineZone.startEdge:
        widget.onChanged(limits.startedAt(span, span.start + moved));
      case TimelineZone.endEdge:
        widget.onChanged(limits.endedAt(span, span.end + moved));
      case TimelineZone.outside:
        widget.onChanged(limits.drawn(drag.at, _time(drag.last)));
    }
  }

  void _up(PointerEvent event) {
    final drag = _drag;
    if (drag == null) return;
    _drag = null;
    _stopScrolling();
    // A click beside the part, or on the ruler, puts it there.
    final places =
        drag.zone == TimelineZone.outside || drag.zone == TimelineZone.ruler;
    if (event is PointerUpEvent && !drag.moved && places) {
      widget.onChanged(widget.limits.moved(drag.span, drag.at));
    }
    _show(_cursorFor(_zoneAt(event.localPosition)));
  }

  void _zoomBy(double factor, double at) =>
      setState(() => _view = _view.zoomed(_total, factor, at));

  /// Around the part where it shows, else the middle of the view.
  void _zoomKey(double factor) {
    final middle = (widget.span.start + widget.span.end) / 2;
    final shown = middle >= _view.start && middle <= _view.end;
    _zoomBy(factor, shown ? middle : _view.start + _view.length / 2);
  }

  void _signal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    // Claimed, so that what is behind doesn't scroll as well.
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      final delta = event.scrollDelta;
      final shift = HardwareKeyboard.instance.isShiftPressed;
      final sideways = shift && delta.dx == 0 ? delta.dy : delta.dx;
      if (shift || sideways != 0 && sideways.abs() >= delta.dy.abs()) {
        _pan(sideways);
      } else if (delta.dy != 0) {
        _scrollZoom(delta.dy, event.localPosition.dx);
      }
    });
  }

  void _pan(double pixels) =>
      setState(() => _view = _view.panned(_total, pixels * _msPerPixel));

  /// Zooms as far as was scrolled: one step a notch.
  void _scrollZoom(double pixels, double x) {
    final steps = (pixels / _notch).clamp(-2.0, 2.0);
    _zoomBy(math.pow(_zoom, steps).toDouble(), _view.start + x * _msPerPixel);
  }

  void _swipeStart(PointerPanZoomStartEvent event) {
    _focus.requestFocus();
    _pinch = 1;
    _sideways = null;
  }

  void _swipe(PointerPanZoomUpdateEvent event) {
    final x = event.localPosition.dx;
    if (event.scale != _pinch && event.scale > 0) {
      _zoomBy(_pinch / event.scale, _view.start + x * _msPerPixel);
      _pinch = event.scale;
      return;
    }
    // As far as the fingers went, which is against what is scrolled.
    final by = event.localPanDelta;
    if (by == Offset.zero) return;
    if (_sideways ??= by.dx.abs() >= by.dy.abs()) {
      _pan(-by.dx);
    } else {
      _scrollZoom(-by.dy, x);
    }
  }

  void _nudge(int by) => widget.onChanged(
    widget.limits.moved(widget.span, widget.span.start + by),
  );

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final step = HardwareKeyboard.instance.isShiftPressed ? 1000 : 100;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.space:
        if (event is KeyDownEvent) widget.onPlay();
      case LogicalKeyboardKey.arrowLeft:
        _nudge(-step);
      case LogicalKeyboardKey.arrowRight:
        _nudge(step);
      case LogicalKeyboardKey.home:
        _nudge(-_total);
      case LogicalKeyboardKey.end:
        _nudge(_total);
      case LogicalKeyboardKey.equal ||
          LogicalKeyboardKey.add ||
          LogicalKeyboardKey.numpadAdd:
        _zoomKey(1 / _zoom);
      case LogicalKeyboardKey.minus || LogicalKeyboardKey.numpadSubtract:
        _zoomKey(_zoom);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  String _spoken(int start) {
    String seconds(int ms) => (ms / 1000).toStringAsFixed(1);
    return '${seconds(start)} to ${seconds(start + widget.span.length)} '
        'seconds';
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.oc;
    final palette = TimelineColors.of(colors);
    final limits = widget.limits;
    final span = widget.span;
    return Semantics(
      label: 'Sound window',
      value: _spoken(span.start),
      increasedValue: _spoken(limits.moved(span, span.start + 100).start),
      decreasedValue: _spoken(limits.moved(span, span.start - 100).start),
      onIncrease: () => _nudge(100),
      onDecrease: () => _nudge(-100),
      child: Focus(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: _key,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: ColoredBox(
            color: colors.hover,
            child: LayoutBuilder(
              builder: (context, constraints) {
                _width = math.max(1, constraints.maxWidth);
                final line = Listener(
                  key: SoundTimeline.mainKey,
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: _down,
                  onPointerMove: _move,
                  onPointerUp: _up,
                  onPointerCancel: _up,
                  onPointerSignal: _signal,
                  onPointerPanZoomStart: _swipeStart,
                  onPointerPanZoomUpdate: _swipe,
                  child: MouseRegion(
                    cursor: _cursor,
                    onHover: (event) =>
                        _show(_cursorFor(_zoneAt(event.localPosition))),
                    child: CustomPaint(
                      size: Size(_width, SoundTimeline.height),
                      painter: TimelinePainter(
                        waveform: widget.waveform,
                        total: _total,
                        span: span,
                        view: _view,
                        colors: palette,
                      ),
                      foregroundPainter: PlayheadPainter(
                        playback: widget.playback,
                        span: span,
                        view: _view,
                        color: colors.text,
                      ),
                    ),
                  ),
                );
                // The touchpad is the time line's, not the dialog's
                // scrolling's.
                return RawGestureDetector(
                  gestures: {
                    _TouchpadClaim:
                        GestureRecognizerFactoryWithHandlers<_TouchpadClaim>(
                          _TouchpadClaim.new,
                          (_) {},
                        ),
                  },
                  child: line,
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// Wins every touchpad gesture that starts on it, so nothing behind moves.
class _TouchpadClaim extends OneSequenceGestureRecognizer {
  _TouchpadClaim()
    : super(supportedDevices: const {PointerDeviceKind.trackpad});

  @override
  bool isPointerAllowed(PointerDownEvent event) => false;

  @override
  void addAllowedPointerPanZoom(PointerPanZoomStartEvent event) {
    startTrackingPointer(event.pointer, event.transform);
    resolve(GestureDisposition.accepted);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerPanZoomEndEvent) stopTrackingPointer(event.pointer);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {}

  @override
  String get debugDescription => 'touchpad claim';
}
