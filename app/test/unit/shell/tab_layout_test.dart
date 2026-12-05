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

  for (final platform in ['linux-right', 'linux-left', 'macos']) {
    final strip = _narrowest[platform]!;
    test('six_tabs_fit_at_the_minimum_width ($platform)', () {
      final slots = layoutTabs(
        naturalNameWidths: List.filled(6, 140),
        bounds: strip,
      );

      expect(slots.first.x, strip.start);
      expect(slots.last.x + slots.last.width, lessThanOrEqualTo(strip.end));
      expect(overflowOf(slots, strip), 0);
      // Names shrink alike.
      expect(slots.map((s) => s.nameWidth).toSet(), hasLength(1));
    });
  }

  test('names never go under 32: what is left over scrolls', () {
    // Windows at 940: six tabs need 6 · (79 + 32) + 5 · 4 = 686 of 676.
    final strip = _narrowest['windows']!;
    final slots = layoutTabs(
      naturalNameWidths: List.filled(6, 140),
      bounds: strip,
    );

    expect(slots.map((s) => s.nameWidth).toSet(), {tabNameMin});
    expect(strip.end - strip.start, 676);
    expect(overflowOf(slots, strip), 10);
  });

  group('scrollToShow', () {
    const strip = StripBounds(start: 100, end: 400, plusX: 408);
    const slot = TabSlot(x: 380, width: 60, nameWidth: 0);

    test('scrolls a tab past the end back in, by as little as it can', () {
      expect(scrollToShow(slot, scroll: 0, bounds: strip, overflow: 80), 40);
    });

    test('scrolls a tab before the start back in', () {
      const first = TabSlot(x: 100, width: 60, nameWidth: 0);
      expect(scrollToShow(first, scroll: 30, bounds: strip, overflow: 80), 0);
    });

    test('leaves a tab already in view where it is', () {
      expect(scrollToShow(slot, scroll: 50, bounds: strip, overflow: 80), 50);
    });

    test('never scrolls past the overflow', () {
      expect(scrollToShow(slot, scroll: 0, bounds: strip, overflow: 20), 20);
    });
  });
}
