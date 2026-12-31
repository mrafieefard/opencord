import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/model/misc.dart';
import 'package:opencord/core/model/plugins.dart';
import 'package:opencord/features/voice/voice_layout.dart';

void main() {
  test('each participant gets a tile, and a screenshare one more', () {
    final tiles = voiceTiles(const [
      VoiceParticipant(userId: 1),
      VoiceParticipant(userId: 2, screensharing: true),
      VoiceParticipant(userId: 3, camera: true),
    ]);

    expect(tiles, [
      (userId: 1, screen: false, session: null),
      (userId: 2, screen: false, session: null),
      (userId: 2, screen: true, session: null),
      (userId: 3, screen: false, session: null),
    ]);
  });

  // Plugins M3 §15.2: activities come after every person and screen,
  // oldest first, and stay when only video is shown.
  group('activity sessions', () {
    ActivitySession session(int id, DateTime startedAt) => ActivitySession(
      id: id,
      channelId: 50,
      pluginId: 'paint',
      activityKey: 'paint$id',
      name: 'Paint $id',
      pluginName: 'Paint',
      starterId: 1,
      startedAt: startedAt,
    );
    // Given newest first, so an order taken from the list fails.
    final sessions = [
      session(9, DateTime.utc(2026, 11, 12, 10, 5)),
      session(7, DateTime.utc(2026, 11, 12, 10)),
    ];
    const people = [
      VoiceParticipant(userId: 1, screensharing: true),
      VoiceParticipant(userId: 2, camera: true),
    ];

    test('after every person and screen, oldest first', () {
      expect(voiceTiles(people, sessions: sessions), [
        (userId: 1, screen: false, session: null),
        (userId: 1, screen: true, session: null),
        (userId: 2, screen: false, session: null),
        (userId: 0, screen: false, session: 7),
        (userId: 0, screen: false, session: 9),
      ]);
    });

    test('they stay with only video shown', () {
      expect(voiceTiles(people, videoOnly: true, sessions: sessions), [
        (userId: 1, screen: true, session: null),
        (userId: 2, screen: false, session: null),
        (userId: 0, screen: false, session: 7),
        (userId: 0, screen: false, session: 9),
      ]);
    });
  });

  test('columns grow with the number of tiles (§4.10)', () {
    expect(
      [
        for (final count in [1, 2, 4, 5, 9, 10, 25]) gridColumns(count),
      ],
      [1, 2, 2, 3, 3, 4, 4],
    );
  });

  group('tiles fit without scrolling', () {
    test('a wide area is limited by its height', () {
      final tile = fitTiles(const Size(1000, 300), 4, gap: 0);

      expect(tile, const Size(240, 150));
    });

    test('a tall area is limited by its width', () {
      final tile = fitTiles(const Size(1000, 1000), 4, gap: 0);

      expect(tile.width, 500);
      expect(tile.height, closeTo(312.5, 0.001));
    });

    test('gaps are left between tiles', () {
      final tile = fitTiles(const Size(1010, 2000), 4, gap: 10);

      expect(tile.width, 500);
    });

    test('every row fits in the height', () {
      const area = Size(1600, 600);
      for (final count in [1, 3, 7, 12, 30]) {
        final tile = fitTiles(area, count, gap: 8);
        final rows = (count / gridColumns(count)).ceil();
        expect(tile.height * rows + 8 * (rows - 1), lessThanOrEqualTo(600));
        expect(tile.width / tile.height, closeTo(16 / 10, 0.001));
      }
    });

    test('no tiles or no room give an empty tile', () {
      expect(fitTiles(const Size(800, 600), 0), Size.zero);
      expect(fitTiles(const Size(4, 4), 9, gap: 8), Size.zero);
    });

    test('a group is at most 1040 wide, or 520 under 3 tiles', () {
      const area = Size(2000, 2000);

      expect(fitTiles(area, 1).width, 520);
      expect(fitTiles(area, 2).width, 256);
      expect(fitTiles(area, 3).width, 516);
      expect(fitTiles(area, 6).width, closeTo(1024 / 3, 0.001));
    });
  });

  group('columns fit the width', () {
    test('as many as gridColumns says while each is at least 190', () {
      expect(tileColumns(6, 600), 3);
      expect(tileColumns(6, 586), 3);
      expect(tileColumns(6, 585), 2);
      expect(tileColumns(4, 1040), 2);
      expect(tileColumns(6, 100), 1);
    });
  });

  group('gridLayout', () {
    test('6 tiles at 1280 are the prototype\'s', () {
      final layout = gridLayout(const Size(600, 674), 6);

      expect(layout.group.left, 0);
      expect(layout.group.width, closeTo(600, 0.001));
      expect(layout.group.height, closeTo(251.33, 0.01));
      expect(layout.group.top, closeTo(211.33, 0.01));
      expect(layout.tiles.last.left, closeTo(405.33, 0.01));
      expect(layout.tiles.last.top, closeTo(129.67, 0.01));
    });

    test('a short last row starts at the left', () {
      final layout = gridLayout(const Size(600, 674), 5);

      expect(layout.tiles[3].left, 0);
      expect(layout.tiles[4].left, closeTo(202.67, 0.01));
    });

    test('a group narrower than its stage is centred', () {
      final layout = gridLayout(const Size(1400, 800), 2);

      expect(layout.group.width, 520);
      expect(layout.group.left, 440);
    });

    test('no tiles have no group', () {
      final layout = gridLayout(const Size(600, 600), 0);

      expect(layout.tiles, isEmpty);
      expect(layout.group.size, Size.zero);
    });
  });

  group('centredTile', () {
    test('as wide as a tall area, in its middle', () {
      expect(
        centredTile(const Rect.fromLTWH(0, 0, 608, 598)),
        const Rect.fromLTWH(0, 128, 608, 342),
      );
    });

    test('as tall as a wide area, in its middle', () {
      expect(
        centredTile(const Rect.fromLTWH(0, 0, 1000, 450)),
        const Rect.fromLTWH(100, 0, 800, 450),
      );
    });
  });

  test('centredTile takes the shape it is given', () {
    expect(
      centredTile(const Rect.fromLTWH(0, 0, 1000, 600), 4 / 3),
      const Rect.fromLTWH(100, 0, 800, 600),
    );
  });

  // An opened activity is a page, not a picture: it has no shape of its
  // own, so it takes the stage's whole width.
  group('gridLayout with opened activities', () {
    const stage = Size(1264, 700);
    double aspect(Rect rect) => rect.width / rect.height;

    test('one takes the whole width under the others', () {
      final layout = gridLayout(stage, 3, wide: {2});

      expect(layout.group, Offset.zero & stage);
      final [first, second, activity] = layout.tiles;
      expect(activity.left, 0);
      expect(activity.width, stage.width);
      expect(activity.bottom, closeTo(stage.height, 0.001));
      expect(activity.height, greaterThan(stage.height / 2));
      expect(aspect(first), closeTo(16 / 10, 0.001));
      expect(first.top, 0);
      expect(first.bottom, closeTo(activity.top - tileGap, 0.001));
      // The others stay centred.
      expect(first.left, closeTo(stage.width - second.right, 0.001));
    });

    test('an unopened one stays with the others', () {
      final layout = gridLayout(stage, 4, wide: {3});

      expect(aspect(layout.tiles[2]), closeTo(16 / 10, 0.001));
      expect(layout.tiles[2].top, 0);
      expect(layout.tiles[3].width, stage.width);
    });

    test('three others stay in one row above it', () {
      final layout = gridLayout(stage, 4, wide: {3});

      final [first, second, third, activity] = layout.tiles;
      expect(second.top, first.top);
      expect(third.top, first.top);
      expect(first.bottom, closeTo(activity.top - tileGap, 0.001));
    });

    test('two share the height under the others', () {
      final layout = gridLayout(stage, 3, wide: {1, 2});

      final [person, one, two] = layout.tiles;
      expect(one.width, stage.width);
      expect(two.width, stage.width);
      expect(one.height, closeTo(two.height, 0.001));
      expect(one.top, closeTo(person.bottom + tileGap, 0.001));
      expect(two.top, closeTo(one.bottom + tileGap, 0.001));
      expect(two.bottom, closeTo(stage.height, 0.001));
    });

    test('alone it has the whole stage', () {
      final layout = gridLayout(stage, 1, wide: {0});

      expect(layout.tiles.single, Offset.zero & stage);
    });

    test('on a short stage everyone still shows, nothing overlapping', () {
      const short = Size(400, 240);
      final layout = gridLayout(short, 5, wide: {3, 4});

      for (final (index, tile) in layout.tiles.indexed) {
        expect(tile.width, greaterThan(0), reason: 'tile $index');
        expect(tile.height, greaterThan(0), reason: 'tile $index');
        expect(tile.left, greaterThanOrEqualTo(-0.001));
        expect(tile.right, lessThanOrEqualTo(short.width + 0.001));
        expect(tile.bottom, lessThanOrEqualTo(short.height + 0.001));
        for (final other in layout.tiles.skip(index + 1)) {
          final shared = tile.deflate(0.01).intersect(other.deflate(0.01));
          expect(shared.width <= 0 || shared.height <= 0, isTrue);
        }
      }
    });
  });

  group('focusLayout', () {
    const area = Size(608, 682);

    test('the large one fills above a 76 strip, 8 between', () {
      final layout = focusLayout(area, 5);

      expect(layout.large, const Rect.fromLTWH(0, 0, 608, 598));
      expect(layout.strip, const Rect.fromLTWH(0, 606, 608, 76));
      expect(layout.stripTile.width, closeTo(121.6, 0.001));
      expect(layout.stripTile.height, 76);
    });

    test('strip tiles are 16:10 however many there are', () {
      for (final others in [1, 5, 20]) {
        final tile = focusLayout(area, others).stripTile;
        expect(tile.width / tile.height, closeTo(1.6, 0.001));
      }
    });

    test('without others there is no strip', () {
      final layout = focusLayout(area, 0);

      expect(layout.large, Offset.zero & area);
      expect(layout.strip, Rect.zero);
    });

    test('a stage shorter than a strip stays laid out', () {
      final layout = focusLayout(const Size(608, 40), 3);

      expect(layout.large.height, 0);
      expect(layout.strip.height, 40);
    });
  });
}
