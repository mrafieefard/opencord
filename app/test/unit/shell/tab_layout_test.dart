import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/features/tabs/tab_layout.dart';

/// The strip at the narrowest window (940) on each title row: Windows'
/// caption buttons, Linux buttons right and left, macOS's lights.
final _narrowest = {
  'windows': stripBounds(width: 940, arrowsLeft: 8, dividerX: 940 - 138 - 8),
  'linux-right': stripBounds(
    width: 940,
    arrowsLeft: 8,
    dividerX: 940 - 5 - 3 * 30 - 7,
  ),
  'linux-left': stripBounds(width: 940, arrowsLeft: 5 + 3 * 30),
  'macos': stripBounds(width: 940, arrowsLeft: 78),
};

void main() {
  const bounds = StripBounds(start: 74, end: 1000, plusX: 1008);

  test('tabs start after the arrows with a gap of 4', () {
    final slots = layoutTabs(naturalNameWidths: [50, 60], bounds: bounds);

    expect(slots[0], const TabSlot(x: 74, width: 129, nameWidth: 50));
    expect(slots[1].x, 74 + 79 + 50 + 4);
    expect(slots[1].width, 79 + 60);
  });

  test('names cap at 140', () {
    final slots = layoutTabs(naturalNameWidths: [200, 90], bounds: bounds);

    expect(slots.map((s) => s.nameWidth), [140, 90]);
  });

  test('a crowded strip caps every name alike, by steps of 2', () {
    // Room 600: three tabs of 79 and two gaps leave 355 for names, so
    // the cap steps down from 140 to 118 (3 · 118 = 354).
    final slots = layoutTabs(
      naturalNameWidths: [300, 200, 160],
      bounds: const StripBounds(start: 0, end: 600, plusX: 608),
    );

    expect(slots.map((s) => s.nameWidth), [118, 118, 118]);
    expect(slots.last.x + slots.last.width, lessThanOrEqualTo(600));
  });

  test('the + sits 8 left of a divider, or 8 from the edge', () {
    expect(_narrowest['windows']!.plusX, 940 - 138 - 8 - 8 - 28);
    expect(_narrowest['windows']!.end, 940 - 138 - 8 - 8 - 28 - 8);
    expect(_narrowest['macos']!.plusX, 940 - 8 - 28);
    expect(_narrowest['macos']!.start, 78 + 58 + 8);
  });

  for (final MapEntry(key: platform, value: strip) in _narrowest.entries) {
    test('six_tabs_fit_at_the_minimum_width ($platform)', () {
      final slots = layoutTabs(
        naturalNameWidths: List.filled(6, 140),
        bounds: strip,
      );

      expect(slots.first.x, strip.start);
      expect(slots.last.x + slots.last.width, lessThanOrEqualTo(strip.end));
      // Names shrink alike.
      expect(slots.map((s) => s.nameWidth).toSet(), hasLength(1));
    });
  }
}
