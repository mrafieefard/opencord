import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// A tab without its name: `[6][icon 18][6][glyph 16][5][name][6][badge 16][6]`.
const tabFixedWidth = 79.0, tabGap = 4.0, tabNameMax = 140.0, tabNameMin = 32.0;

/// The `+` button's hit area, and the arrows' width (two 28 px buttons and
/// 2 px between).
const plusWidth = 28.0, arrowsWidth = 58.0;

/// Where tabs may go in the title row, in its pixels (voice tabs §3.1):
/// from after the arrows to before the `+`, which sits at [plusX].
@immutable
class StripBounds {
  const StripBounds({
    required this.start,
    required this.end,
    required this.plusX,
  });

  final double start;
  final double end;
  final double plusX;

  @override
  bool operator ==(Object other) =>
      other is StripBounds &&
      other.start == start &&
      other.end == end &&
      other.plusX == plusX;

  @override
  int get hashCode => Object.hash(start, end, plusX);

  @override
  String toString() => 'StripBounds($start–$end, plus at $plusX)';
}

/// The strip's bounds in a row [width] wide whose arrows start at
/// [arrowsLeft]. With window buttons on the right, a divider sits at
/// [dividerX] and the `+` 8 px left of it; without, the `+` is 8 px from
/// the right edge. [trailing] is the room right of the `+`, for the update
/// button.
StripBounds stripBounds({
  required double width,
  required double arrowsLeft,
  double? dividerX,
  double trailing = 0,
}) {
  final plusX = (dividerX ?? width) - 8 - trailing - plusWidth;
  return StripBounds(
    start: arrowsLeft + arrowsWidth + 8,
    end: plusX - 8,
    plusX: plusX,
  );
}

/// One tab's place: its left edge, width, and how wide its name may be.
@immutable
class TabSlot {
  const TabSlot({
    required this.x,
    required this.width,
    required this.nameWidth,
  });

  final double x;
  final double width;
  final double nameWidth;

  @override
  bool operator ==(Object other) =>
      other is TabSlot &&
      other.x == x &&
      other.width == width &&
      other.nameWidth == nameWidth;

  @override
  int get hashCode => Object.hash(x, width, nameWidth);

  @override
  String toString() => 'TabSlot(x: $x, width: $width, name: $nameWidth)';
}

/// Tabs from [StripBounds.start], gap 4. Every name is capped at 140; while
/// the tabs don't fit, the cap drops by 2 for all names alike, down to 32.
/// If they still don't fit (six tabs on Windows at the narrowest window),
/// they run past [StripBounds.end] and the strip scrolls ([overflowOf]).
List<TabSlot> layoutTabs({
  required List<double> naturalNameWidths,
  required StripBounds bounds,
}) {
  final count = naturalNameWidths.length;
  if (count == 0) return const [];
  final room = bounds.end - bounds.start;
  final fixed = count * tabFixedWidth + (count - 1) * tabGap;
  double need(double cap) =>
      fixed + naturalNameWidths.fold(0.0, (sum, w) => sum + math.min(w, cap));
  var cap = tabNameMax;
  while (need(cap) > room && cap > tabNameMin) {
    cap -= 2;
  }
  final slots = <TabSlot>[];
  var x = bounds.start;
  for (final natural in naturalNameWidths) {
    final name = math.min(natural, cap);
    slots.add(TabSlot(x: x, width: tabFixedWidth + name, nameWidth: name));
    x += tabFixedWidth + name + tabGap;
  }
  return slots;
}

/// How far [slots] run past [StripBounds.end]: how far the strip scrolls.
double overflowOf(List<TabSlot> slots, StripBounds bounds) => slots.isEmpty
    ? 0
    : math.max(0, slots.last.x + slots.last.width - bounds.end);

/// The scroll, from [scroll], that brings [slot] inside [bounds] by as
/// little as it can, never past [overflow].
double scrollToShow(
  TabSlot slot, {
  required double scroll,
  required StripBounds bounds,
  required double overflow,
}) {
  var to = scroll;
  if (slot.x + slot.width - to > bounds.end) {
    to = slot.x + slot.width - bounds.end;
  }
  if (slot.x - to < bounds.start) to = slot.x - bounds.start;
  return to.clamp(0, overflow);
}
