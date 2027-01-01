import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/ui/theme/oc_colors.dart';

/// The quietest level the meter shows: no block is lit there, and all of
/// them at 0 dBFS, evenly in dB between.
const _floorDbfs = -60.0;

/// A louder level shows nearly at once; a quieter one lets the blocks go out
/// more slowly, so they can be read.
const _rise = Duration(milliseconds: 60), _fall = Duration(milliseconds: 220);

/// The meters showing the microphone: voice media reports the level only
/// while one is open.
class LevelMeters {
  LevelMeters(this._repository);

  final OpencordRepository _repository;
  var _open = 0;

  void open() {
    if (_open++ == 0) _repository.setLevelMeter(true);
  }

  void close() {
    if (--_open == 0) _repository.setLevelMeter(false);
  }
}

final levelMetersProvider = Provider<LevelMeters>(
  (ref) => LevelMeters(ref.watch(repositoryProvider)),
);

/// The microphone's live level (§17.1), after processing and the input
/// volume: what voice activity hears. A row of upright blocks lit from the
/// left, from yellow toward green.
class InputLevelMeter extends ConsumerStatefulWidget {
  const InputLevelMeter({super.key});

  @override
  ConsumerState<InputLevelMeter> createState() => _InputLevelMeterState();
}

class _InputLevelMeterState extends ConsumerState<InputLevelMeter> {
  late final LevelMeters _meters;

  /// How much of the meter is lit, 0 to 1, and whether it last went up.
  double _lit = 0;
  bool _rising = false;

  @override
  void initState() {
    super.initState();
    _meters = ref.read(levelMetersProvider)..open();
  }

  @override
  void dispose() {
    _meters.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(inputLevelProvider, (_, level) {
      if (level == null) return;
      final lit = ((level - _floorDbfs) / -_floorDbfs).clamp(0.0, 1.0);
      if (lit == _lit) return;
      setState(() {
        _rising = lit > _lit;
        _lit = lit;
      });
    });
    final colors = context.oc;
    return Semantics(
      label: 'Input level',
      value: '${(_lit * 100).round()}%',
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: _lit),
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : _rising
            ? _rise
            : _fall,
        builder: (context, lit, _) => SizedBox(
          height: 16,
          width: double.infinity,
          child: CustomPaint(
            painter: _LevelBlocks(
              lit: lit,
              unlit: colors.selected,
              from: colors.warning,
              to: colors.live,
            ),
          ),
        ),
      ),
    );
  }
}

/// Blocks across the whole width, the first [lit] part of them colored by
/// where they are, from [from] to [to].
class _LevelBlocks extends CustomPainter {
  const _LevelBlocks({
    required this.lit,
    required this.unlit,
    required this.from,
    required this.to,
  });

  final double lit;
  final Color unlit, from, to;

  static const _width = 4.0, _gap = 4.0;

  @override
  void paint(Canvas canvas, Size size) {
    final count = ((size.width + _gap) / (_width + _gap)).floor();
    if (count < 2) return;
    // The gaps take what is left over, so that the ends line up.
    final step = (size.width - _width) / (count - 1);
    final on = (lit * count).round();
    for (var i = 0; i < count; i++) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(i * step, 0, _width, size.height),
          const Radius.circular(_width / 2),
        ),
        Paint()
          ..color = i < on ? Color.lerp(from, to, i / (count - 1))! : unlit,
      );
    }
  }

  @override
  bool shouldRepaint(_LevelBlocks old) =>
      old.lit != lit || old.unlit != unlit || old.from != from || old.to != to;
}
