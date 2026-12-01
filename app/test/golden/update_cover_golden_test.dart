import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/features/updates/update_cover.dart';

import '../support/floating_scenes.dart';
import '../support/pump.dart';

const _window = Size(640, 400);
const _frame = Duration(milliseconds: 16);
const _home = Rect.fromLTWH(8, 400 - 8 - 62, 62, 62);

Future<void> _frames(WidgetTester tester, int count) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(_frame);
  }
}

/// Four moments of the restart animation: the glide, the wave, the check
/// with its caption, and the wave pulling back.
void main() {
  final moments =
      <String, Future<void> Function(WidgetTester, UpdateCoverController)>{
        'glide': (tester, cover) async {
          unawaited(cover.cover(squareRect: _home));
          await tester.pump();
          await _frames(tester, 8);
        },
        'wave': (tester, cover) async {
          unawaited(cover.cover(squareRect: _home));
          await tester.pump();
          while (find.byKey(UpdateCover.waveKey).evaluate().isEmpty) {
            await tester.pump(_frame);
          }
          await _frames(tester, 10);
        },
        'check': (tester, cover) async {
          cover.showCovered();
          await tester.pump();
          unawaited(
            cover.uncover(
              squareHome: _home,
              updated: true,
              version: '0.0.2-beta.6',
            ),
          );
          await tester.pump();
          await _frames(tester, 40);
        },
        'pull-back': (tester, cover) async {
          cover.showCovered();
          await tester.pump();
          unawaited(
            cover.uncover(
              squareHome: _home,
              updated: true,
              version: '0.0.2-beta.6',
            ),
          );
          await tester.pump();
          // The check and caption, the hold and the caption leaving, then
          // 10 frames of the wave's way back.
          double radius() =>
              (tester
                          .widget<CustomPaint>(find.byKey(UpdateCover.waveKey))
                          .painter!
                      as UpdateWavePainter)
                  .radius;
          final covered = radius();
          for (var i = 0; i < 400 && radius() == covered; i++) {
            await tester.pump(_frame);
          }
          await _frames(tester, 10);
        },
      };

  for (final MapEntry(key: name, value: play) in moments.entries) {
    testWidgets(
      'the update cover ($name)',
      (tester) => withRealShadows(() async {
        final cover = UpdateCoverController();
        addTearDown(cover.dispose);
        await pumpThemed(
          tester,
          surface: _window,
          background: (c) => c.rail,
          UpdateCover(controller: cover),
        );
        await play(tester, cover);
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('goldens/update_cover_$name.png'),
        );
        await tester.pumpWidget(const SizedBox());
      }),
    );
  }
}
