import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:opencord/ui/theme/oc_motion.dart';

/// A value that rolls over as it changes, a character at a time: up when it
/// grows, down when it shrinks. At rest it is one [Text].
class RollingText extends StatefulWidget {
  const RollingText(this.text, {super.key, required this.style});

  final String text;
  final TextStyle style;

  @override
  State<RollingText> createState() => _RollingTextState();
}

class _RollingTextState extends State<RollingText>
    with SingleTickerProviderStateMixin {
  late final AnimationController _roll = AnimationController(
    vsync: this,
    value: 1,
  );

  /// What it is rolling from.
  late String _from = widget.text;
  bool _up = true;

  @override
  void didUpdateWidget(RollingText old) {
    super.didUpdateWidget(old);
    if (old.text == widget.text) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _roll.value = 1;
      return;
    }
    _from = old.text;
    _up = _number(widget.text) >= _number(old.text);
    _roll.duration = OcMotion.of(context).hover;
    _roll.forward(from: 0);
  }

  static double _number(String text) =>
      double.tryParse(text.replaceAll(RegExp('[^0-9.-]'), '')) ?? 0;

  @override
  void dispose() {
    _roll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = widget.style.copyWith(
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return AnimatedBuilder(
      animation: _roll,
      builder: (context, _) {
        final text = widget.text;
        if (_roll.value >= 1) return Text(text, style: style);
        // Lined up from the right, where a number keeps its units.
        final length = math.max(text.length, _from.length);
        final to = text.padLeft(length), from = _from.padLeft(length);
        final turned = OcMotion.curve.transform(_roll.value);
        final way = _up ? 1.0 : -1.0;
        return Semantics(
          label: text,
          excludeSemantics: true,
          child: ClipRect(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < length; i++)
                  if (to[i] == from[i])
                    Text(to[i], style: style)
                  else
                    Stack(
                      alignment: Alignment.center,
                      children: [
                        FractionalTranslation(
                          translation: Offset(0, -way * turned),
                          child: Text(from[i], style: style),
                        ),
                        FractionalTranslation(
                          translation: Offset(0, way * (1 - turned)),
                          child: Text(to[i], style: style),
                        ),
                      ],
                    ),
              ],
            ),
          ),
        );
      },
    );
  }
}
