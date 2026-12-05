import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/features/updates/update_cover.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_springs.dart';
import 'package:opencord/ui/theme/oc_update_colors.dart';

import '../../support/pump.dart';

const _frame = Duration(milliseconds: 16);
final _boundary = GlobalKey();

/// The rail's square at the bottom left of a [size] window.
Rect _home(Size size) => Rect.fromLTWH(8, size.height - 8 - 62, 62, 62);

Offset _middle(Size size) => Offset(size.width / 2, size.height / 2 - 18);

double _far(Size size) {
  final c = _middle(size);
  final dx = c.dx > size.width - c.dx ? c.dx : size.width - c.dx;
  final dy = c.dy > size.height - c.dy ? c.dy : size.height - c.dy;
  return Offset(dx, dy).distance + 4;
}

Future<UpdateCoverController> _pump(
  WidgetTester tester,
  Size size, {
  bool reduced = false,
}) async {
  final controller = UpdateCoverController();
  addTearDown(controller.dispose);
  // Runs first (tear-downs run last in, first out): the cover goes, and
  // its springs with it, before the controller does, even when a test
  // fails part way.
  addTearDown(() => tester.pumpWidget(const SizedBox()));
  await pumpThemed(
    tester,
    surface: size,
    RepaintBoundary(
      key: _boundary,
      child: MediaQuery(
        data: MediaQueryData(size: size, disableAnimations: reduced),
        child: UpdateCover(controller: controller),
      ),
    ),
  );
  return controller;
}

/// Pumps frames until [done], for up to [limit] of them.
Future<void> _until(
  WidgetTester tester,
  bool Function() done, {
  int limit = 400,
}) async {
  for (var i = 0; i < limit && !done(); i++) {
    await tester.pump(_frame);
  }
  expect(done(), isTrue, reason: 'it finished');
}

Rect _square(WidgetTester tester) =>
    tester.getRect(find.byKey(UpdateCover.squareKey));

UpdateWavePainter? _wave(WidgetTester tester) {
  final paint = find.byKey(UpdateCover.waveKey);
  if (paint.evaluate().isEmpty) return null;
  return tester.widget<CustomPaint>(paint).painter! as UpdateWavePainter;
}

double _caption(WidgetTester tester) =>
    tester.widget<Opacity>(find.byKey(UpdateCover.captionKey)).opacity;

double _x(SpringDescription spring, int frames) =>
    SpringSimulation(spring, 0, 1, 0).x(frames * _frame.inMicroseconds / 1e6);

Future<ByteData> _pixels(WidgetTester tester) async {
  final boundary =
      _boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  return (await tester.runAsync(() async {
    final image = await boundary.toImage();
    final data = await image.toByteData();
    image.dispose();
    return data!;
  }))!;
}

Color _at(ByteData pixels, Size size, int x, int y) {
  final i = (y * size.width.round() + x) * 4;
  return Color.fromARGB(
    pixels.getUint8(i + 3),
    pixels.getUint8(i),
    pixels.getUint8(i + 1),
    pixels.getUint8(i + 2),
  );
}

/// The fill's colour at [point], from CSS's 150° line over the window.
Color _fillAt(Size size, Offset point) {
  final (start, end) = CssLinearGradient.line(Offset.zero & size, 150);
  final line = end - start;
  final t =
      ((point - start).dx * line.dx + (point - start).dy * line.dy) /
      (line.distance * line.distance);
  return Color.lerp(UpdateColors.fillFrom, UpdateColors.fillTo, t)!;
}

void main() {
  const size = Size(1280, 800);

  testWidgets('every step runs on the design spring', (tester) async {
    // Fails if the glide isn't `.snappy`, the wave isn't `.smooth(0.7)`,
    // the caption isn't `.smooth`, or the check isn't `.bouncy`.
    final cover = await _pump(tester, size);
    final home = _home(size);
    final middle = _middle(size);
    var covered = false;
    cover.cover(squareRect: home).then((_) => covered = true);

    // Step 1: the glide, 6 frames in.
    await tester.pump();
    for (var i = 0; i < 6; i++) {
      await tester.pump(_frame);
    }
    final glide = _x(OcSprings.snappy, 6);
    final square = _square(tester);
    expect(
      square.center.dx,
      closeTo(home.center.dx + (middle.dx - home.center.dx) * glide, 0.01),
    );
    expect(
      square.center.dy,
      closeTo(home.center.dy + (middle.dy - home.center.dy) * glide, 0.01),
    );
    expect(square.width, closeTo(62 * (1 + 0.2 * glide), 0.01));

    // Step 2: the wave, from the frame it first shows, 6 frames in.
    await _until(tester, () => _wave(tester) != null);
    const r0 = 31 * 1.2;
    final far = _far(size);
    expect(_wave(tester)!.radius, closeTo(r0, 1e-6));
    for (var i = 0; i < 6; i++) {
      await tester.pump(_frame);
    }
    final wave = _x(OcSprings.smoothFor(const Duration(milliseconds: 700)), 6);
    expect(_wave(tester)!.radius, closeTo(r0 + (far - r0) * wave, 0.01));

    // The caption, from the frame the wave passes 85 %.
    await _until(tester, () => _wave(tester)!.radius >= r0 + (far - r0) * 0.85);
    for (var i = 0; i < 6; i++) {
      await tester.pump(_frame);
    }
    expect(_caption(tester), closeTo(_x(OcSprings.smooth, 6), 1e-6));
    await _until(tester, () => covered);

    // Step 5: the check, 6 frames in.
    var uncovered = false;
    cover
        .uncover(squareHome: home, updated: true, version: '0.0.2-beta.6')
        .then((_) => uncovered = true);
    await tester.pump();
    for (var i = 0; i < 6; i++) {
      await tester.pump(_frame);
    }
    final check = tester.getRect(find.byIcon(OcIcons.check));
    expect(
      check.width,
      closeTo(26 * (0.6 + 0.4 * _x(OcSprings.bouncy, 6)) * 1.2, 0.01),
    );
    await _until(tester, () => uncovered);
  });

  for (final window in const [Size(800, 600), Size(2560, 1440)]) {
    testWidgets('cover_ends_fully_covered_at_any_size ($window)', (
      tester,
    ) async {
      // Fails if the wave stops short of the far corner (to the near one,
      // or without its 4 px), or the middle isn't 18 px above the window's.
      final cover = await _pump(tester, window);
      var covered = false;
      cover.cover(squareRect: _home(window)).then((_) => covered = true);
      await tester.pump();
      await _until(tester, () => covered);
      expect(_square(tester).center, _middle(window));

      final pixels = await _pixels(tester);
      final w = window.width.round() - 1;
      final h = window.height.round() - 1;
      for (final (x, y) in [(0, 0), (w, 0), (0, h), (w, h)]) {
        final drawn = _at(pixels, window, x, y);
        final fill = _fillAt(window, Offset(x + 0.5, y + 0.5));
        expect(drawn.a, 1, reason: 'corner ($x, $y) covered');
        expect((drawn.r - fill.r).abs(), lessThan(2 / 255), reason: '($x,$y)');
        expect((drawn.g - fill.g).abs(), lessThan(2 / 255), reason: '($x,$y)');
        expect((drawn.b - fill.b).abs(), lessThan(2 / 255), reason: '($x,$y)');
      }
    });
  }

  testWidgets('show_covered_matches_the_end_of_cover', (tester) async {
    // Fails if `showCovered` draws anything the end of `cover` doesn't:
    // the ring, the square's colours, the caption's place.
    var cover = await _pump(tester, size);
    var covered = false;
    cover.cover(squareRect: _home(size)).then((_) => covered = true);
    await tester.pump();
    await _until(tester, () => covered);
    await tester.pump(_frame);
    final ended = await _pixels(tester);

    await tester.pumpWidget(const SizedBox());
    cover = await _pump(tester, size);
    cover.showCovered();
    await tester.pump();
    final shown = await _pixels(tester);
    expect(shown.buffer.asUint8List(), ended.buffer.asUint8List());
    await expectLater(
      find.byKey(_boundary),
      matchesGoldenFile('../../golden/goldens/update_cover_covered.png'),
    );
  });

  testWidgets('uncover_updated_ends_with_the_square_gone', (tester) async {
    // Fails if the updated path skips the check and its caption, or leaves
    // the square or the fill behind.
    final cover = await _pump(tester, size);
    cover.showCovered();
    await tester.pump();
    var done = false;
    cover
        .uncover(
          squareHome: _home(size),
          updated: true,
          version: '0.0.2-beta.6',
        )
        .then((_) => done = true);
    await tester.pump();
    await _until(
      tester,
      () => find.byIcon(OcIcons.check).evaluate().isNotEmpty,
    );
    await _until(tester, () => _caption(tester) > 0.99);
    expect(find.text('Updated to 0.0.2-beta.6'), findsOneWidget);
    await _until(tester, () => done);
    await tester.pump();
    expect(find.byKey(UpdateCover.squareKey), findsNothing);
    expect(_wave(tester), isNull);
  });

  testWidgets('uncover_failed_brings_the_square_back', (tester) async {
    // Fails if the failed path shows the check or a caption, folds the
    // square away, or leaves it anywhere but home.
    final cover = await _pump(tester, size);
    cover.showCovered();
    await tester.pump();
    var done = false;
    cover
        .uncover(squareHome: _home(size), updated: false)
        .then((_) => done = true);
    await tester.pump();
    var sawCheck = false;
    await _until(tester, () {
      sawCheck |= find.byIcon(OcIcons.check).evaluate().isNotEmpty;
      return done;
    });
    await tester.pump();
    expect(sawCheck, isFalse);
    expect(_square(tester), _home(size));
    expect(find.byIcon(OcIcons.download), findsOneWidget);
    expect(_caption(tester), 0);
    expect(_wave(tester), isNull);
  });

  testWidgets('reduce_motion_fades_without_moving', (tester) async {
    // Fails if `cover` or `uncover` move anything with reduce motion on,
    // or skip the fade.
    final cover = await _pump(tester, size, reduced: true);
    var covered = false;
    cover.cover(squareRect: _home(size)).then((_) => covered = true);
    await tester.pump();
    final first = _square(tester);
    final fades = <double>[];
    double fade() => tester
        .widget<Opacity>(
          find
              .descendant(
                of: find.byType(UpdateCover),
                matching: find.byType(Opacity),
              )
              .first,
        )
        .opacity;
    await _until(tester, () {
      expect(_square(tester), first);
      fades.add(fade());
      return covered;
    });
    expect(first.center, _middle(size));
    expect(fades.first, lessThan(0.2));
    expect(fades.last, 1);
    expect(fades.length, inInclusiveRange(10, 16), reason: 'about 0.2 s');

    var done = false;
    cover
        .uncover(squareHome: _home(size), updated: true, version: '0.0.2')
        .then((_) => done = true);
    await tester.pump();
    await _until(tester, () {
      if (find.byKey(UpdateCover.squareKey).evaluate().isNotEmpty) {
        expect(_square(tester), first);
      }
      return done;
    });
    await tester.pump();
    expect(find.byKey(UpdateCover.squareKey), findsNothing);
  });

  testWidgets('a cover taken away part way still lets its caller go on', (
    tester,
  ) async {
    // Fails if `cover` awaits a spring without `orCancel`: disposing the
    // cover would leave Task 15's hand-off waiting for ever.
    final cover = await _pump(tester, size);
    var covered = false;
    cover.cover(squareRect: _home(size)).then((_) => covered = true);
    await tester.pump();
    for (var i = 0; i < 3; i++) {
      await tester.pump(_frame);
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(covered, isTrue);
  });

  testWidgets('a cover taken away while uncovering leaves nothing behind', (
    tester,
  ) async {
    // Fails if `uncover` starts its hold or fold wait after the cover went
    // away: a timer would outlive the cover (the test framework fails on
    // one left pending).
    final cover = await _pump(tester, size);
    cover.showCovered();
    await tester.pump();
    var done = false;
    cover
        .uncover(squareHome: _home(size), updated: true, version: '0.0.2')
        .then((_) => done = true);
    await tester.pump();
    for (var i = 0; i < 10; i++) {
      await tester.pump(_frame);
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(done, isTrue);
  });
}
