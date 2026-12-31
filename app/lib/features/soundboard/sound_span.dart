import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// A part of a file, in milliseconds.
@immutable
class SoundSpan {
  const SoundSpan(this.start, this.end);

  final int start;
  final int end;

  int get length => end - start;

  @override
  bool operator ==(Object other) =>
      other is SoundSpan && other.start == start && other.end == end;

  @override
  int get hashCode => Object.hash(start, end);

  @override
  String toString() => 'SoundSpan($start, $end)';
}

/// What a selection of a file [total] long may be: [min] to [max], inside
/// the file. Changing one edge never moves the other.
@immutable
class SoundLimits {
  SoundLimits(this.total, {required int longest, int shortest = 100})
    : min = math.min(shortest, total),
      max = math.min(longest, total);

  final int total;
  final int min;
  final int max;

  /// [span] moved to start at [start], as long as before.
  SoundSpan moved(SoundSpan span, int start) {
    final at = start.clamp(0, total - span.length);
    return SoundSpan(at, at + span.length);
  }

  /// [span] with its start edge dragged to [start].
  SoundSpan startedAt(SoundSpan span, int start) => SoundSpan(
    start.clamp(math.max(0, span.end - max), span.end - min),
    span.end,
  );

  /// [span] with its end edge dragged to [end].
  SoundSpan endedAt(SoundSpan span, int end) => SoundSpan(
    span.start,
    end.clamp(span.start + min, math.min(total, span.start + max)),
  );

  /// A selection drawn from [anchor] to [point], either way round.
  SoundSpan drawn(int anchor, int point) {
    if (point >= anchor) {
      final start = anchor.clamp(0, total - min);
      return endedAt(SoundSpan(start, start + min), point);
    }
    final end = anchor.clamp(min, total);
    return startedAt(SoundSpan(end - min, end), point);
  }
}

/// The part of a file the editor shows.
@immutable
class SoundView {
  const SoundView(this.start, this.length);

  /// The most the editor zooms in.
  static const shortest = 500.0;

  final double start;
  final double length;

  double get end => start + length;

  /// [length] from [start], kept inside a file [total] long.
  static SoundView within(int total, double start, double length) {
    // Named first: inside `clamp` they would be taken for `num`s.
    final least = math.min(shortest, total.toDouble());
    final most = math.max(1.0, total.toDouble());
    final shown = length.clamp(least, most);
    final last = math.max(0.0, total - shown);
    return SoundView(start.clamp(0.0, last), shown);
  }

  /// Zoomed by [factor] (under 1 is closer), [at] staying where it is.
  SoundView zoomed(int total, double factor, double at) {
    final next = within(total, start, length * factor).length;
    return within(total, at - (at - start) * next / length, next);
  }

  SoundView panned(int total, double by) => within(total, start + by, length);

  /// Moved, not zoomed, as little as shows all of [span], or its start
  /// where it is longer than the view.
  SoundView showing(int total, SoundSpan span) {
    if (span.start < start || span.length > length) {
      return within(total, span.start.toDouble(), length);
    }
    if (span.end > end) return within(total, span.end - length, length);
    return this;
  }

  @override
  bool operator ==(Object other) =>
      other is SoundView && other.start == start && other.length == length;

  @override
  int get hashCode => Object.hash(start, length);
}
