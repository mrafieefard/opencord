import 'dart:math' as math;
import 'dart:ui';

import 'package:opencord/core/model/misc.dart';
import 'package:opencord/core/model/plugins.dart';

/// A tile in the voice view: someone, the screen they share, or an activity
/// session running in the call (plugins M3, §15.2). A person's and a
/// screen's have `session: null`; an activity's has `userId: 0`,
/// `screen: false` and its session's id.
typedef VoiceTileId = ({int userId, bool screen, int? session});

/// The tile of someone ([screen] false) or of the screen they share.
VoiceTileId personTile(int userId, {bool screen = false}) =>
    (userId: userId, screen: screen, session: null);

/// The tile of the activity session [sessionId].
VoiceTileId sessionTile(int sessionId) =>
    (userId: 0, screen: false, session: sessionId);

/// One tile per participant, and each screenshare right after the person
/// sharing it (§4.10). With [videoOnly] (Phase 2 §12, "Hide non-video
/// participants"), only cameras and screenshares. The call's activity
/// [sessions] come after all of them, oldest first, and stay with
/// [videoOnly].
List<VoiceTileId> voiceTiles(
  List<VoiceParticipant> participants, {
  bool videoOnly = false,
  Iterable<ActivitySession> sessions = const [],
}) => [
  for (final participant in participants) ...[
    if (!videoOnly || participant.camera) personTile(participant.userId),
    if (participant.screensharing) personTile(participant.userId, screen: true),
  ],
  for (final session in [...sessions]..sort(_oldestFirst))
    sessionTile(session.id),
];

int _oldestFirst(ActivitySession a, ActivitySession b) {
  final byStart = a.startedAt.compareTo(b.startedAt);
  return byStart != 0 ? byStart : a.id.compareTo(b.id);
}

/// Grid columns for [count] tiles (§4.10): 1 → 1, up to 4 → 2, up to 9 → 3,
/// more → 4.
int gridColumns(int count) => switch (count) {
  <= 1 => 1,
  <= 4 => 2,
  <= 9 => 3,
  _ => 4,
};

/// Between tiles, in the grid and the strip.
const double tileGap = 8;

/// The stage's padding around the grid, and around focus mode (§5.14).
const double gridPadding = 12, focusPadding = 8;

/// The call's controls float this far above the stage's bottom, this tall
/// (the bar's [VoiceDock.bottomGap] and [VoiceDock.height]).
const double dockBottom = 12, dockHeight = 52;

/// [area], inset by [padding] from the stage, cut so that it ends a tile
/// gap above the controls: a plugin's page is a native view, which would
/// hide them.
Size aboveDock(Size area, double padding) => Size(
  area.width,
  math.max(0, area.height - (dockBottom + dockHeight + tileGap - padding)),
);

const double _tileAspect = 16 / 10;
const double _groupWidth = 1040, _fewGroupWidth = 520;
const int _fewTiles = 3;

/// The prototype's grid gives no tile less than this, and takes a column away
/// first.
const double _tileMinWidth = 190;

const double _stripHeight = 76;

double _groupLimit(double width, int count) =>
    math.min(width, count < _fewTiles ? _fewGroupWidth : _groupWidth);

/// [gridColumns], as many as fit in [width] at the narrowest a tile may be.
int tileColumns(int count, double width, {double gap = tileGap}) {
  final fit = ((width + gap) / (_tileMinWidth + gap)).floor();
  return math.max(1, math.min(gridColumns(count), fit));
}

/// The largest 16:10 tile that lets [count] tiles fit in [area], [gap]
/// apart, without scrolling, in a group at most 1040 wide, or 520 for a few.
Size fitTiles(Size area, int count, {double gap = tileGap}) {
  if (count <= 0) return Size.zero;
  final limit = _groupLimit(area.width, count);
  final columns = tileColumns(count, limit, gap: gap);
  final rows = (count / columns).ceil();
  final byWidth = (limit - gap * (columns - 1)) / columns;
  final byHeight = (area.height - gap * (rows - 1)) / rows * _tileAspect;
  final width = math.min(byWidth, byHeight);
  if (width <= 0) return Size.zero;
  return Size(width, width / _tileAspect);
}

/// The least height a wide row wants, and the share of the stage the tiles
/// above the wide rows get at the least and at the most.
const double _wideHeight = 200;
const double _aboveWideMin = 0.2, _aboveWideMax = 0.3;

/// Where a grid of [count] tiles goes in [area]: the group, centred, and each
/// tile in it. A short last row starts at the left, as the prototype's does.
///
/// The tiles at [wide] are opened activities: pages, with no shape of their
/// own. Each gets a row across the whole stage, under the others, and they
/// share the height the others leave.
({Rect group, List<Rect> tiles}) gridLayout(
  Size area,
  int count, {
  Set<int> wide = const {},
}) {
  if (wide.isNotEmpty) return _wideLayout(area, count, wide);
  final tile = fitTiles(area, count);
  final columns = tileColumns(count, _groupLimit(area.width, count));
  final rows = count == 0 ? 0 : (count / columns).ceil();
  final group = Size(
    columns * tile.width + (columns - 1) * tileGap,
    math.max(0, rows * tile.height + (rows - 1) * tileGap),
  );
  return (
    group: Rect.fromCenter(
      center: area.center(Offset.zero),
      width: group.width,
      height: group.height,
    ),
    tiles: [
      for (var index = 0; index < count; index++)
        Offset(
              (index % columns) * (tile.width + tileGap),
              (index ~/ columns) * (tile.height + tileGap),
            ) &
            tile,
    ],
  );
}

/// What a camera sends, for a tile shown large with no video to go by.
const double wideAspect = 16 / 9;

/// The largest tile of the shape [aspect] (width over height) in [area], in
/// its middle: how a person or a screen is shown large, in the shape of
/// their video.
Rect centredTile(Rect area, [double aspect = wideAspect]) {
  final width = math.min(area.width, area.height * aspect);
  return Rect.fromCenter(
    center: area.center,
    width: width,
    height: width / aspect,
  );
}

({Rect group, List<Rect> tiles}) _wideLayout(
  Size area,
  int count,
  Set<int> wide,
) {
  final others = count - wide.length;
  final stage = math.max(0.0, area.height);
  final above = _largestFit(
    Size(
      area.width,
      (stage - wide.length * (_wideHeight + tileGap)).clamp(
        stage * _aboveWideMin,
        stage * _aboveWideMax,
      ),
    ),
    others,
  );
  final top = others == 0 ? 0.0 : above.group.height + tileGap;
  final height = math.max(
    0.0,
    (stage - top - tileGap * (wide.length - 1)) / wide.length,
  );
  final left = (area.width - above.group.width) / 2;
  var nextOther = 0, nextWide = 0;
  return (
    group: Offset.zero & area,
    tiles: [
      for (var index = 0; index < count; index++)
        if (wide.contains(index))
          Rect.fromLTWH(
            0,
            top + nextWide++ * (height + tileGap),
            area.width,
            height,
          )
        else
          Offset(
                left +
                    (nextOther % above.columns) * (above.tile.width + tileGap),
                (nextOther++ ~/ above.columns) * (above.tile.height + tileGap),
              ) &
              above.tile,
    ],
  );
}

/// The columns that give [count] 16:10 tiles in [area] the most width: above
/// a wide row the height is short, so they go side by side rather than in
/// [gridColumns]' shape.
({int columns, Size tile, Size group}) _largestFit(Size area, int count) {
  if (count <= 0) return (columns: 1, tile: Size.zero, group: Size.zero);
  final limit = _groupLimit(area.width, count);
  var columns = 1;
  var width = 0.0;
  for (var tried = 1; tried <= count; tried++) {
    final rows = (count / tried).ceil();
    final fits = math.min(
      (limit - tileGap * (tried - 1)) / tried,
      (area.height - tileGap * (rows - 1)) / rows * _tileAspect,
    );
    // As large with more columns is as large with fewer rows.
    if (fits > 0 && fits >= width) {
      columns = tried;
      width = fits;
    }
  }
  final tile = Size(width, width / _tileAspect);
  final rows = (count / columns).ceil();
  return (
    columns: columns,
    tile: tile,
    group: Size(
      columns * tile.width + (columns - 1) * tileGap,
      math.max(0, rows * tile.height + (rows - 1) * tileGap),
    ),
  );
}

/// Focus mode in [area]: one thing above a strip of [others] tiles, which
/// keep the grid's shape and scroll when they don't all fit. Without others
/// there's no strip, and the large one has it all.
({Rect large, Rect strip, Size stripTile}) focusLayout(Size area, int others) {
  if (others == 0) {
    return (large: Offset.zero & area, strip: Rect.zero, stripTile: Size.zero);
  }
  final height = math.min(_stripHeight, area.height);
  final top = math.max(0.0, area.height - _stripHeight);
  return (
    large: Rect.fromLTWH(0, 0, area.width, math.max(0, top - tileGap)),
    strip: Rect.fromLTWH(0, top, area.width, height),
    stripTile: Size(height * _tileAspect, height),
  );
}
