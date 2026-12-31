import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:opencord/features/updates/update_square.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_motion.dart';
import 'package:opencord/ui/theme/oc_springs.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/theme/oc_update_colors.dart';

/// The square in the middle, as the rail's float is wide; and the button
/// the circle opens from.
const _square = OcFloats.rail;
const _half = _square / 2;
const _button = 28.0;

/// How much the square grows on its way to the middle.
const _grown = 1.2;

/// The middle the square glides to sits this far above the window's.
const _raise = 18.0;

/// The wave reaches this far past the window's far corner.
const _past = 4.0;

/// The ring sits this far ahead of the wave's edge, and this much further
/// at the end; it fades out a little before the wave lands.
const _ringAhead = 8.0;
const _ringGrows = 20.0;
const _ringFade = 1.15;
const _ringWidth = 2.0;

/// The caption's top, below the middle; its rise as it fades in, and its
/// drop as it fades out.
const _captionBelow = 58.0;
const _captionRise = 6.0;
const _captionDrop = 4.0;

/// Where in the wave the square turns white, and the caption comes in.
const _whiteAt = 0.25;
const _captionAt = 0.85;

/// The check mark grows from this as it arrives.
const _checkFrom = 0.6;

/// How long "Updated to …" stays before the cover pulls back, and the
/// square waits at home before it folds (the mockup's waits).
const _hold = Duration(milliseconds: 950);
const _beforeFold = Duration(milliseconds: 250);

/// With reduce motion: the cover fades in and out over this, and nothing
/// moves.
const _reducedFade = Duration(milliseconds: 200);

const _wave = Duration(milliseconds: 700);
const _waveBack = Duration(milliseconds: 600);

/// Plays the update restart's cover (design: "The restart animation"),
/// steps 1–2 before the restart and 5–7 after it, on an [UpdateCover].
class UpdateCoverController extends ChangeNotifier {
  /// [covered]: the start after an update restart, whose first frame is
  /// already covered (design: "The launcher holds the cover", step 5).
  UpdateCoverController({bool covered = false}) : _startCovered = covered;

  bool _startCovered;
  _Springs? _springs;
  RenderBox? Function()? _box;
  bool _reduced = false;

  bool _shown = false;
  bool _waveShown = false;
  bool _ringShown = false;
  bool _covering = false;
  bool _white = false;
  bool _captioned = false;
  bool _captionEntering = true;
  String _title = '';
  String? _subtitle;
  IconData _icon = OcIcons.download;
  Rect _home = Rect.zero;
  Future<void>? _captionIn;

  /// The wave's progress at which the circle reaches the middle.
  double _whiteWave = _whiteAt;

  /// Plays steps 1–2: the square at [squareRect] (global) glides to the
  /// middle, growing, then the wave covers the window and the caption
  /// comes in. Completes once everything has landed, or the cover is
  /// taken away.
  Future<void> cover({required Rect squareRect}) async {
    final springs = _springs;
    if (springs == null) return;
    _home = _local(squareRect);
    _shown = true;
    _icon = OcIcons.download;
    _title = 'Updating Opencord';
    _subtitle = 'This takes a few seconds';
    _captionEntering = true;
    if (_reduced) {
      _coveredValues(springs);
      springs.fade.value = 0;
      notifyListeners();
      await _run(springs.fade.animateTo(1, duration: _reducedFade));
      return;
    }
    // The circle starts from nothing, as it ends in nothing.
    final size = _box?.call()?.size;
    springs
      ..fade.value = 1
      ..glide.value = 1
      ..wave.value = size == null ? 0 : _gone(size)
      ..white.value = 0
      ..caption.value = 0
      ..fold.value = 0;
    _waveShown = false;
    _ringShown = false;
    _white = false;
    _captioned = false;
    _whiteWave = _whiteAt;
    if (size != null) {
      // The middle's icon turns on once the circle has reached it.
      final reach = (_middle(size) - _home.center).distance;
      final end = _farCorner(size);
      final start = _button / 2;
      _whiteWave = ((reach - start) / (end - start)).clamp(_whiteAt, 0.9);
    }
    notifyListeners();

    // The circle opens from the button and covers the window; the icon in
    // the middle turns on once it has reached it, and the caption follows.
    _waveShown = true;
    _ringShown = true;
    _covering = true;
    await _run(
      OcSprings.simulate(
        springs.wave,
        spring: OcSprings.smoothFor(_wave),
        to: 1,
      ),
    );
    _covering = false;
    if (_springs == null) return;
    _ringShown = false;
    notifyListeners();
    await Future.wait([?_captionIn, ?springs.whiteDone]);
  }

  /// Plays steps 5–7 from the covered state: the square goes home to
  /// [squareHome] (global). [updated]: the arrow turns into a check,
  /// "Updated to [version]" shows for a moment, the wave pulls back, the
  /// square glides home and folds away. Not [updated] (the launcher didn't
  /// switch): no check and no caption, and the square glides back and
  /// stays.
  ///
  /// Without a [squareHome] (no rail on screen yet: onboarding, or the shell
  /// still loading), it fades out where it is after "Updated to". [onFold]
  /// is called as the square starts folding away (step 7), when the rail
  /// takes its room back.
  Future<void> uncover({
    required Rect? squareHome,
    required bool updated,
    String? version,
    VoidCallback? onFold,
  }) async {
    final springs = _springs;
    if (springs == null) return;
    if (!_shown) showCovered();
    if (squareHome != null) _home = _local(squareHome);
    if (_reduced) {
      await _run(springs.fade.animateTo(0, duration: _reducedFade));
      _hide();
      return;
    }
    if (updated) {
      _icon = OcIcons.check;
      springs.check.value = 0;
      _title = 'Updated to ${version ?? ''}';
      _subtitle = null;
      _captionEntering = true;
      springs.caption.value = 0;
      notifyListeners();
      await Future.wait([
        _run(
          OcSprings.simulate(springs.check, spring: OcSprings.bouncy, to: 1),
        ),
        _run(
          OcSprings.simulate(springs.caption, spring: OcSprings.smooth, to: 1),
        ),
      ]);
      await _wait(_hold);
      if (_springs == null) return;
    }
    if (squareHome == null) {
      // Nowhere to go home to: it fades where it is.
      await _run(springs.fade.animateTo(0, duration: _reducedFade));
      _hide();
      return;
    }
    _captionEntering = false;
    notifyListeners();
    await _run(
      OcSprings.simulate(springs.caption, spring: OcSprings.smooth, to: 0),
    );
    if (_springs == null) return;

    // 6. The icon in the middle fades and the circle closes back onto the
    // button.
    unawaited(
      _run(OcSprings.simulate(springs.white, spring: OcSprings.smooth, to: 0)),
    );
    _white = false;
    // It goes on shrinking past the button's size, to nothing.
    final size = _box?.call()?.size;
    final gone = size == null ? -1.0 : _gone(size);
    await _run(
      OcSprings.simulate(
        springs.wave,
        spring: OcSprings.smoothFor(_waveBack),
        to: gone,
      ),
    );
    if (_springs == null) return;
    _waveShown = false;
    notifyListeners();
    if (_springs == null || !updated) return;

    // 7. The button folds away.
    await _wait(_beforeFold);
    if (_springs == null) return;
    onFold?.call();
    await _run(
      OcSprings.simulate(springs.fold, spring: OcSprings.smooth, to: 1),
    );
    _hide();
  }

  /// Draws the end of step 2 at once: the full fill, the square in the
  /// middle, white, and the caption. The new version opens on it.
  void showCovered() {
    final springs = _springs;
    if (springs == null) return;
    _shown = true;
    _icon = OcIcons.download;
    _title = 'Updating Opencord';
    _subtitle = 'This takes a few seconds';
    _captionEntering = true;
    _coveredValues(springs);
    springs.fade.value = 1;
    notifyListeners();
  }

  /// Whether anything of the cover shows.
  bool get showing => _shown;

  /// Takes the cover away at once: after the failed path, whose square
  /// stays at home, once the rail's own square is back in its place.
  void dismiss() {
    if (!_shown) return;
    _hide();
  }

  void _coveredValues(_Springs springs) {
    springs
      ..glide.value = 1
      ..wave.value = 1
      ..white.value = 1
      ..caption.value = 1
      ..check.value = 0
      ..fold.value = 0;
    _waveShown = true;
    _ringShown = false;
    _white = true;
    _captioned = true;
  }

  /// The waits `uncover` holds for; taking the cover away ends them.
  final _waits = <Timer, Completer<void>>{};

  Future<void> _wait(Duration duration) {
    if (_springs == null) return Future.value();
    final done = Completer<void>();
    late final Timer timer;
    timer = Timer(duration, () {
      _waits.remove(timer);
      done.complete();
    });
    _waits[timer] = done;
    return done.future;
  }

  void _hide() {
    _shown = false;
    _waveShown = false;
    _ringShown = false;
    notifyListeners();
  }

  /// Where the icon and the caption sit: the window's middle, a little up.
  Offset _middle(Size size) => Offset(size.width / 2, size.height / 2 - _raise);

  /// How far the circle opening from the button must reach to cover [size].
  double _farCorner(Size size) {
    final from = _home.center;
    return math.sqrt(
          math.pow(math.max(from.dx, size.width - from.dx), 2) +
              math.pow(math.max(from.dy, size.height - from.dy), 2),
        ) +
        _past;
  }

  /// The wave's value at which the circle is nothing.
  double _gone(Size size) {
    const start = _button / 2;
    return -start / (_farCorner(size) - start);
  }

  Rect _local(Rect global) {
    final box = _box?.call();
    if (box == null || !box.hasSize) return global;
    final topLeft = box.globalToLocal(global.topLeft);
    return topLeft & global.size;
  }

  /// The marks on the wave's way: the square turns white past
  /// [_whiteAt], and the caption comes in past [_captionAt].
  void _onWave() {
    final springs = _springs;
    if (springs == null || !_covering) return;
    final x = springs.wave.value;
    if (!_white && x >= _whiteWave) {
      _white = true;
      springs.whiteDone = _run(
        OcSprings.simulate(springs.white, spring: OcSprings.smooth, to: 1),
      );
    }
    if (!_captioned && x >= _captionAt) {
      _captioned = true;
      _captionIn = _run(
        OcSprings.simulate(springs.caption, spring: OcSprings.smooth, to: 1),
      );
    }
  }

  void _attach(TickerProvider vsync, RenderBox? Function() box) {
    final springs = _Springs(vsync);
    springs.wave.addListener(_onWave);
    springs.all.addListener(notifyListeners);
    _springs = springs;
    _box = box;
    if (_startCovered) {
      // In the cover's first build: its first frame is covered.
      _startCovered = false;
      _shown = true;
      _icon = OcIcons.download;
      _title = 'Updating Opencord';
      _subtitle = 'This takes a few seconds';
      _captionEntering = true;
      _coveredValues(springs);
      springs.fade.value = 1;
    }
  }

  void _detach() {
    final springs = _springs;
    _springs = null;
    _box = null;
    for (final MapEntry(key: timer, value: done) in _waits.entries) {
      timer.cancel();
      done.complete();
    }
    _waits.clear();
    springs?.dispose();
  }
}

/// Waits for a spring. One that stops early (the cover went away, or the
/// same spring was started again) counts as done, so whoever waits on the
/// cover is never left waiting.
Future<void> _run(TickerFuture spring) async {
  try {
    await spring.orCancel;
  } on TickerCanceled {
    // Stopped: the caller checks whether the cover is still there.
  }
}

class _Springs {
  _Springs(TickerProvider vsync)
    : glide = AnimationController.unbounded(vsync: vsync),
      wave = AnimationController.unbounded(vsync: vsync),
      white = AnimationController.unbounded(vsync: vsync),
      caption = AnimationController.unbounded(vsync: vsync),
      check = AnimationController.unbounded(vsync: vsync),
      fold = AnimationController.unbounded(vsync: vsync),
      fade = AnimationController(vsync: vsync, value: 1);

  /// 0 at home, 1 in the middle.
  final AnimationController glide;

  /// 0 the square's size, 1 the window covered.
  final AnimationController wave;

  /// 0 the square as in the rail, 1 white on the fill.
  final AnimationController white;
  final AnimationController caption;

  /// The check mark arriving.
  final AnimationController check;

  /// The square folding away at home.
  final AnimationController fold;

  /// The whole cover, with reduce motion on.
  final AnimationController fade;
  Future<void>? whiteDone;

  Listenable get all =>
      Listenable.merge([glide, wave, white, caption, check, fold, fade]);

  void dispose() {
    for (final controller in [glide, wave, white, caption, check, fold, fade]) {
      controller.dispose();
    }
  }
}

/// The restart animation's full-window overlay: the wave and its ring, the
/// square and the caption, painted from [controller]. It takes the pointer
/// while it shows.
class UpdateCover extends StatefulWidget {
  const UpdateCover({super.key, required this.controller});

  final UpdateCoverController controller;

  /// The square while the cover shows it.
  static const squareKey = Key('update-cover-square');

  /// The caption's fade.
  static const captionKey = Key('update-cover-caption');

  /// The wave's painter.
  static const waveKey = Key('update-cover-wave');

  @override
  State<UpdateCover> createState() => _UpdateCoverState();
}

class _UpdateCoverState extends State<UpdateCover>
    with TickerProviderStateMixin {
  @override
  void initState() {
    super.initState();
    widget.controller._attach(this, _box);
  }

  @override
  void didUpdateWidget(UpdateCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller._detach();
      widget.controller._attach(this, _box);
    }
  }

  @override
  void dispose() {
    widget.controller._detach();
    super.dispose();
  }

  RenderBox? _box() => context.findRenderObject() as RenderBox?;

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    controller._reduced = OcMotion.of(context).reduced;
    return LayoutBuilder(
      builder: (context, constraints) => AnimatedBuilder(
        animation: controller,
        builder: (context, _) => _paint(context, constraints.biggest),
      ),
    );
  }

  Widget _paint(BuildContext context, Size size) {
    final controller = widget.controller;
    final springs = controller._springs;
    if (!controller._shown || springs == null) return const SizedBox.shrink();
    final middle = controller._middle(size);
    final home = controller._home.center;
    final start = _button / 2;
    final end = controller._farCorner(size);
    final wave = springs.wave.value;
    final radius = math.max(0.0, start + (end - start) * wave);
    final white = springs.white.value.clamp(0.0, 1.0);
    final fold = springs.fold.value.clamp(0.0, 1.0);
    final caption = springs.caption.value;
    final captionShift =
        (controller._captionEntering ? _captionRise : _captionDrop) *
        (1 - caption);
    // The button, drawn here while the real one is held: it gives way to
    // the circle as it opens, and comes back as the circle closes.
    final button = (1 - wave * 4).clamp(0.0, 1.0) * (1 - fold);
    return AbsorbPointer(
      child: Opacity(
        opacity: springs.fade.value.clamp(0.0, 1.0),
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            if (controller._waveShown && radius > 0)
              Positioned.fill(
                child: CustomPaint(
                  key: UpdateCover.waveKey,
                  painter: UpdateWavePainter(
                    center: home,
                    radius: radius,
                    ring: controller._ringShown
                        ? (
                            radius + _ringAhead + _ringGrows * wave,
                            (1 - _ringFade * wave).clamp(0.0, 1.0),
                          )
                        : null,
                  ),
                ),
              ),
            Positioned(
              left: home.dx - _button / 2,
              top: home.dy - _button / 2,
              width: _button,
              height: _button,
              child: Opacity(
                opacity: button,
                child: Transform.scale(
                  scale: 1 - fold,
                  child: Icon(
                    OcIcons.download,
                    size: 16,
                    // White on the circle, green on its own.
                    color: Color.lerp(
                      UpdateColors.button,
                      UpdateColors.onFill,
                      (radius / start).clamp(0.0, 1.0),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: middle.dx - _half,
              top: middle.dy - _half,
              width: _square,
              height: _square,
              child: Opacity(
                opacity: white,
                child: Transform.scale(
                  scale: _grown,
                  child: _Square(springs: springs, icon: controller._icon),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              top: middle.dy + _captionBelow,
              child: Opacity(
                key: UpdateCover.captionKey,
                opacity: caption.clamp(0.0, 1.0),
                child: Transform.translate(
                  offset: Offset(0, captionShift),
                  child: _Caption(
                    title: controller._title,
                    subtitle: controller._subtitle,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The square on its way: as the rail's at first, white on the fill once
/// the wave has passed it, folding away at the end.
class _Square extends StatelessWidget {
  const _Square({required this.springs, required this.icon});

  final _Springs springs;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final check = springs.check.value;
    final checking = icon == OcIcons.check;
    return Container(
      key: UpdateCover.squareKey,
      width: _square,
      height: _square,
      decoration: BoxDecoration(
        color: UpdateColors.onFillFloat,
        borderRadius: BorderRadius.circular(OcFloats.radius),
      ),
      alignment: Alignment.center,
      child: UpdateTileFace(
        color: UpdateColors.onFillTile,
        wash: 0,
        icon: icon,
        white: 1,
        iconScale: checking ? _checkFrom + (1 - _checkFrom) * check : 1,
        arrowOpacity: checking ? check.clamp(0.0, 1.0) : 1,
      ),
    );
  }
}

class _Caption extends StatelessWidget {
  const _Caption({required this.title, required this.subtitle});

  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final subtitle = this.subtitle;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          title,
          textAlign: TextAlign.center,
          style: OcText.bodyStrong.copyWith(color: UpdateColors.onFill),
        ),
        if (subtitle != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              subtitle,
              textAlign: TextAlign.center,
              style: OcText.body.copyWith(
                fontSize: 12,
                color: UpdateColors.captionMuted,
              ),
            ),
          ),
      ],
    );
  }
}

/// The fill inside a circle of [radius] around [center], and the [ring]
/// (its radius and opacity) ahead of its edge.
class UpdateWavePainter extends CustomPainter {
  const UpdateWavePainter({
    required this.center,
    required this.radius,
    this.ring,
  });

  final Offset center;
  final double radius;
  final (double, double)? ring;

  @override
  void paint(Canvas canvas, Size size) {
    final window = Offset.zero & size;
    final fill = Paint()..shader = UpdateColors.fill.createShader(window);
    canvas
      ..save()
      ..clipPath(
        Path()..addOval(Rect.fromCircle(center: center, radius: radius)),
      )
      ..drawRect(window, fill)
      ..restore();
    if (ring case (final ringRadius, final opacity) when opacity > 0) {
      canvas.drawCircle(
        center,
        ringRadius - _ringWidth / 2,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = _ringWidth
          ..color = UpdateColors.ring.withValues(
            alpha: UpdateColors.ring.a * opacity,
          ),
      );
    }
  }

  @override
  bool shouldRepaint(UpdateWavePainter oldDelegate) =>
      oldDelegate.center != center ||
      oldDelegate.radius != radius ||
      oldDelegate.ring != ring;
}
