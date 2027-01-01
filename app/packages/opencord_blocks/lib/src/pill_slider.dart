import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';

/// The app's slider: a thick rounded track, a solid fill, and a thin handle
/// line just inside the fill's end. A theme for a [Slider]; its `padding`
/// must be zero for the track to line up with what is above it.
SliderThemeData pillSliderTheme(
  SliderThemeData base, {
  required double trackHeight,
  required Color fill,
  required Color track,
  required Color handle,
  required Color disabledFill,
  Color? focus,
}) => base.copyWith(
  trackHeight: trackHeight,
  trackShape: PillSliderTrackShape(focus: focus),
  thumbShape: const _NoThumb(),
  overlayShape: SliderComponentShape.noOverlay,
  tickMarkShape: SliderTickMarkShape.noTickMark,
  showValueIndicator: ShowValueIndicator.never,
  activeTrackColor: fill,
  inactiveTrackColor: track,
  thumbColor: handle,
  disabledActiveTrackColor: disabledFill,
  disabledInactiveTrackColor: track,
  disabledThumbColor: handle,
);

/// A [Slider] in [pillSliderTheme]. A press far from the fill's end glides
/// there rather than jumping. One with [divisions] follows the pointer
/// while dragged, reporting only whole steps, and settles on release: on the
/// nearest step, or after a flick on the next one, with a bounce that grows
/// with the speed. Where steps are too narrow to tell apart it just settles.
class PillSlider extends StatefulWidget {
  const PillSlider({
    super.key,
    required this.value,
    required this.onChanged,
    required this.trackHeight,
    required this.fill,
    required this.track,
    required this.handle,
    required this.disabledFill,
    this.boxHeight,
    this.focus,
    this.min = 0,
    this.max = 1,
    this.divisions,
    this.onChangeStart,
    this.onChangeEnd,
    this.semanticFormatterCallback,
  });

  final double value, min, max, trackHeight;

  /// How tall the slider is to the pointer; what its place gives it if null.
  final double? boxHeight;
  final int? divisions;
  final ValueChanged<double>? onChanged, onChangeStart, onChangeEnd;
  final SemanticFormatterCallback? semanticFormatterCallback;
  final Color fill, track, handle, disabledFill;

  /// The outline's colour while the keyboard is on the slider.
  final Color? focus;

  @override
  State<PillSlider> createState() => _PillSliderState();
}

class _PillSliderState extends State<PillSlider> with TickerProviderStateMixin {
  /// The narrowest a step may be for a flick and a bounce to be felt.
  static const _felt = 12.0;

  /// How far a flick would carry, in seconds of its speed: Apple's momentum
  /// projection at the usual deceleration rate, 0.998 / (1 - 0.998) / 1000.
  static const _carry = 0.499;

  /// Slower than this, in pixels a second, is a release, not a flick.
  static const _flick = 80.0;

  late final _focusNode = FocusNode(onKeyEvent: _onKey);
  late final AnimationController _spring = AnimationController.unbounded(
    vsync: this,
  )..addListener(_onSpring);

  /// A press this many pixels or more from the fill's end glides there.
  static const _far = 24.0;

  /// How far the fill still is behind where it belongs, after such a press;
  /// it closes up even while a drag moves that place.
  late final AnimationController _behind = AnimationController.unbounded(
    vsync: this,
  )..addListener(_repaint);

  /// Whether the pointer has yet to move the value.
  bool _pressed = false;

  /// Where the fill is while the pointer or the spring has it.
  double? _shown;

  /// The step last told to [PillSlider.onChanged].
  double? _told;
  VelocityTracker? _pointer;
  double _speed = 0;
  bool _moved = false;

  bool get _stepped => (widget.divisions ?? 0) > 0;
  double get _step => (widget.max - widget.min) / widget.divisions!;

  double _snap(double value) =>
      (widget.min + ((value - widget.min) / _step).round() * _step).clamp(
        widget.min,
        widget.max,
      );

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_onFocus);
  }

  void _repaint() => setState(() {});

  /// Where the fill's end is drawn.
  double get _drawn =>
      ((_shown ?? widget.value) + _behind.value).clamp(widget.min, widget.max);

  /// Leaves the fill where it is, to catch up with [to].
  void _glide(double to) {
    final width = context.size?.width ?? 0;
    final range = widget.max - widget.min;
    final gap = _drawn - to;
    if (width <= 0 ||
        gap.abs() / range * width < _far ||
        MediaQuery.disableAnimationsOf(context)) {
      return;
    }
    _behind.value = gap;
    _behind.animateWith(
      SpringSimulation(
        SpringDescription.withDurationAndBounce(
          duration: const Duration(milliseconds: 250),
        ),
        gap,
        0,
        0,
        snapToEnd: true,
        tolerance: Tolerance(distance: range * 0.002, velocity: range * 0.02),
      ),
    );
  }

  @override
  void dispose() {
    _behind.dispose();
    _spring.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _onFocus() => setState(() {});

  void _onSpring() =>
      setState(() => _shown = _spring.value.clamp(widget.min, widget.max));

  void _tell(double value) {
    if (value == (_told ?? widget.value)) return;
    _told = value;
    widget.onChanged?.call(value);
  }

  void _onStart(double value) {
    _spring.stop();
    _told = null;
    widget.onChangeStart?.call(_stepped ? _snap(value) : value);
  }

  void _onChanged(double value) {
    if (_pressed) {
      _pressed = false;
      _glide(value);
    }
    if (!_stepped) {
      widget.onChanged?.call(value);
      return;
    }
    if (_pointer != null) {
      setState(() => _shown = value);
      _tell(_snap(value));
      return;
    }
    // A screen reader moves less than a step at a time: it means one step.
    var next = _snap(value);
    final now = _snap(widget.value);
    if (next == now && value != widget.value) {
      next = _snap(now + (value > widget.value ? _step : -_step));
    }
    _told = null;
    _tell(next);
  }

  void _onEnd(double value) {
    if (!_stepped) {
      _pointer = null;
      widget.onChangeEnd?.call(value);
      return;
    }
    if (_pointer == null) {
      widget.onChangeEnd?.call(_snap(widget.value));
      return;
    }
    _pointer = null;
    final from = _shown ?? value;
    final width = context.size?.width ?? 0;
    final steps = widget.divisions!;
    final felt = width / steps >= _felt;
    final at = (from - widget.min) / _step;
    final nearest = at.round();
    var target = nearest;
    var speed = Directionality.of(context) == TextDirection.rtl
        ? -_speed
        : _speed;
    if (!_moved || speed.abs() < _flick) speed = 0;
    if (felt && speed != 0) {
      target = (at + speed * _carry / (width / steps)).round().clamp(
        nearest - 1,
        nearest + 1,
      );
    }
    final to = widget.min + target.clamp(0, steps) * _step;
    _tell(to);
    widget.onChangeEnd?.call(to);
    _settle(from, to, felt && width > 0 ? speed / width : null);
  }

  /// Springs the fill from [from] to [to]; [speed] is in slider widths a
  /// second, null to go there at once.
  void _settle(double from, double to, double? speed) {
    if (speed == null || MediaQuery.disableAnimationsOf(context)) {
      setState(() => _shown = null);
      return;
    }
    final range = widget.max - widget.min;
    _spring.value = from;
    _spring
        .animateWith(
          SpringSimulation(
            SpringDescription.withDurationAndBounce(
              duration: const Duration(milliseconds: 300),
              bounce: speed == 0 ? 0 : 0.3,
            ),
            from,
            to,
            speed * range,
            snapToEnd: true,
            // A pixel or so of a slider, however short the way.
            tolerance: Tolerance(
              distance: range * 0.002,
              velocity: range * 0.02,
            ),
          ),
        )
        .whenComplete(() {
          if (mounted) setState(() => _shown = null);
        });
  }

  /// The arrows move a stepped slider by its steps.
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (!_stepped || widget.onChanged == null || event is KeyUpEvent) {
      return KeyEventResult.ignored;
    }
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final tenth = (widget.divisions! / 10).ceil();
    final key = event.logicalKey;
    final double to;
    if (key == LogicalKeyboardKey.arrowUp ||
        key ==
            (rtl
                ? LogicalKeyboardKey.arrowLeft
                : LogicalKeyboardKey.arrowRight)) {
      to = widget.value + _step;
    } else if (key == LogicalKeyboardKey.arrowDown ||
        key ==
            (rtl
                ? LogicalKeyboardKey.arrowRight
                : LogicalKeyboardKey.arrowLeft)) {
      to = widget.value - _step;
    } else if (key == LogicalKeyboardKey.pageUp) {
      to = widget.value + tenth * _step;
    } else if (key == LogicalKeyboardKey.pageDown) {
      to = widget.value - tenth * _step;
    } else if (key == LogicalKeyboardKey.home) {
      to = widget.min;
    } else if (key == LogicalKeyboardKey.end) {
      to = widget.max;
    } else {
      return KeyEventResult.ignored;
    }
    _spring.stop();
    final next = _snap(to);
    setState(() => _shown = null);
    if (next != widget.value) {
      widget.onChangeStart?.call(widget.value);
      widget.onChanged?.call(next);
      widget.onChangeEnd?.call(next);
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onChanged != null;
    final slider = SliderTheme(
      data: pillSliderTheme(
        SliderTheme.of(context),
        trackHeight: widget.trackHeight,
        fill: widget.fill,
        track: widget.track,
        handle: widget.handle,
        disabledFill: widget.disabledFill,
        focus: _focusNode.hasFocus ? widget.focus : null,
      ),
      child: Listener(
        onPointerDown: (event) {
          if (!enabled) return;
          _spring.stop();
          _speed = 0;
          _moved = false;
          _pressed = true;
          _pointer = VelocityTracker.withKind(event.kind)
            ..addPosition(event.timeStamp, event.position);
        },
        onPointerMove: (event) {
          _moved = true;
          _pointer?.addPosition(event.timeStamp, event.position);
        },
        onPointerUp: (event) {
          // The slider ends the drag after this.
          _speed = _pointer?.getVelocity().pixelsPerSecond.dx ?? 0;
        },
        onPointerCancel: (_) => setState(() {
          _pointer = null;
          _shown = null;
        }),
        child: Slider(
          padding: EdgeInsets.zero,
          focusNode: _focusNode,
          mouseCursor: enabled
              ? SystemMouseCursors.resizeLeftRight
              : SystemMouseCursors.basic,
          value: _drawn,
          min: widget.min,
          max: widget.max,
          onChanged: enabled ? _onChanged : null,
          onChangeStart: enabled ? _onStart : null,
          onChangeEnd: enabled ? _onEnd : null,
          semanticFormatterCallback: widget.semanticFormatterCallback,
        ),
      ),
    );
    final height = widget.boxHeight;
    return height == null ? slider : SizedBox(height: height, child: slider);
  }
}

/// Draws the whole of [pillSliderTheme]'s slider.
class PillSliderTrackShape extends SliderTrackShape {
  const PillSliderTrackShape({this.focus});

  /// The outline's colour while the keyboard is on the slider.
  final Color? focus;

  @override
  Rect getPreferredRect({
    required RenderBox parentBox,
    Offset offset = Offset.zero,
    required SliderThemeData sliderTheme,
    bool isEnabled = false,
    bool isDiscrete = false,
  }) {
    final height = sliderTheme.trackHeight ?? 4;
    return Rect.fromLTWH(
      offset.dx,
      offset.dy + (parentBox.size.height - height) / 2,
      parentBox.size.width,
      height,
    );
  }

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required Offset thumbCenter,
    required TextDirection textDirection,
    Offset? secondaryOffset,
    bool isDiscrete = false,
    bool isEnabled = false,
  }) {
    final rect = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
    );
    final height = rect.height;
    final radius = Radius.circular(math.min(10, height * 0.3));
    final line = math.max(2.0, height * 0.1);
    // From the fill's end to the handle's middle, and the least a fill is:
    // enough to hold the handle at nothing.
    final inset = math.max(3.0, height * 0.28);
    final least = math.min(rect.width, 2 * inset);
    final rtl = textDirection == TextDirection.rtl;
    final reach = rtl
        ? rect.right - thumbCenter.dx
        : thumbCenter.dx - rect.left;
    final filled = reach.clamp(least, rect.width);
    final fill = rtl
        ? Rect.fromLTRB(rect.right - filled, rect.top, rect.right, rect.bottom)
        : Rect.fromLTWH(rect.left, rect.top, filled, height);

    final canvas = context.canvas;
    final shape = RRect.fromRectAndRadius(rect, radius);
    canvas.drawRRect(
      shape,
      Paint()
        ..color = isEnabled
            ? sliderTheme.inactiveTrackColor!
            : sliderTheme.disabledInactiveTrackColor!,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(fill, radius),
      Paint()
        ..color = isEnabled
            ? sliderTheme.activeTrackColor!
            : sliderTheme.disabledActiveTrackColor!,
    );
    final at = rtl ? fill.left + inset : fill.right - inset;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(at, rect.center.dy),
          width: line,
          height: height * 0.56,
        ),
        Radius.circular(line / 2),
      ),
      Paint()..color = sliderTheme.thumbColor!,
    );
    if (focus case final focus?) {
      canvas.drawRRect(
        shape.inflate(2),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = focus,
      );
    }
  }
}

/// The track shape draws the handle.
class _NoThumb extends SliderComponentShape {
  const _NoThumb();

  @override
  Size getPreferredSize(bool isEnabled, bool isDiscrete) => Size.zero;

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {}
}
