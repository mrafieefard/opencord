import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/features/soundboard/sound_span.dart';

void main() {
  final limits = SoundLimits(48000, longest: 5000);
  const span = SoundSpan(10000, 13000);

  test('moving keeps the length and stays inside the file', () {
    expect(limits.moved(span, 20000), const SoundSpan(20000, 23000));
    expect(limits.moved(span, -500), const SoundSpan(0, 3000));
    expect(limits.moved(span, 99000), const SoundSpan(45000, 48000));
  });

  test('dragging an edge never moves the other one', () {
    expect(limits.endedAt(span, 40000), const SoundSpan(10000, 15000));
    expect(limits.endedAt(span, 0), const SoundSpan(10000, 10100));
    expect(limits.startedAt(span, 0), const SoundSpan(8000, 13000));
    expect(limits.startedAt(span, 40000), const SoundSpan(12900, 13000));
  });

  test('a selection is drawn either way, at most the longest', () {
    expect(limits.drawn(20000, 22000), const SoundSpan(20000, 22000));
    expect(limits.drawn(20000, 30000), const SoundSpan(20000, 25000));
    expect(limits.drawn(20000, 18000), const SoundSpan(18000, 20000));
    expect(limits.drawn(20000, 1000), const SoundSpan(15000, 20000));
    expect(limits.drawn(47990, 48000), const SoundSpan(47900, 48000));
  });

  test('a file shorter than the longest is all there is', () {
    final short = SoundLimits(60, longest: 5000);
    expect((short.min, short.max), (60, 60));
    expect(short.drawn(10, 50), const SoundSpan(0, 60));
    expect(SoundView.within(60, 10, 20000), const SoundView(0, 60));
  });

  test('zooming keeps the time under the pointer where it is', () {
    const view = SoundView(10000, 20000);
    final closer = view.zoomed(48000, 0.5, 15000);
    expect(closer, const SoundView(12500, 10000));
    // Never wider than the file, nor closer than half a second.
    expect(view.zoomed(48000, 100, 15000), const SoundView(0, 48000));
    expect(view.zoomed(48000, 0.0001, 15000).length, SoundView.shortest);
  });

  test('the view follows a selection that left it', () {
    const view = SoundView(10000, 5000);
    expect(view.showing(48000, const SoundSpan(11000, 12000)), view);
    expect(
      view.showing(48000, const SoundSpan(20000, 21000)),
      const SoundView(16000, 5000),
    );
    expect(
      view.showing(48000, const SoundSpan(2000, 3000)),
      const SoundView(2000, 5000),
    );
  });
}
