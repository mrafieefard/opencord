import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/mock/mock_repository.dart';
import 'package:opencord/core/model/video.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';

VideoWant _want(String track, int size) =>
    VideoWant(trackId: track, width: size, height: size);

void main() {
  late ProviderContainer container;
  late VideoWantsNotifier wants;

  setUp(() {
    container = ProviderContainer(
      overrides: [
        repositoryProvider.overrideWithValue(
          MockRepository(simulateLife: false),
        ),
      ],
    );
    wants = container.read(videoWantsProvider.notifier);
  });
  tearDown(() => container.dispose());

  List<VideoWant> now() => container.read(videoWantsProvider);

  test('only the newest view of the main window counts', () {
    final stage = Object(), next = Object();
    wants.set(stage, [_want('a', 100)]);
    wants.set(next, [_want('b', 100)]);
    expect(now(), [_want('b', 100)]);
    wants.remove(next);
    expect(now(), [_want('a', 100)]);
  });

  test('a window of its own asks for its video besides the stage’s', () {
    final stage = Object(), window = Object();
    wants.set(stage, [_want('a', 100)]);
    wants.setWindow(window, [_want('b', 200)]);
    expect(now(), unorderedEquals([_want('a', 100), _want('b', 200)]));
  });

  test('a window keeps its video while the main window shows none', () {
    final stage = Object(), window = Object();
    wants.set(stage, [_want('a', 100)]);
    wants.setWindow(window, [_want('b', 200)]);
    wants.set(stage, const []);
    expect(now(), [_want('b', 200)]);
    wants.remove(stage);
    expect(now(), [_want('b', 200)]);
  });

  test('a track shown twice is asked for at the larger size', () {
    final stage = Object(), window = Object();
    wants.set(stage, [_want('a', 100)]);
    wants.setWindow(window, [_want('a', 300)]);
    expect(now(), [_want('a', 300)]);
    wants.removeWindow(window);
    expect(now(), [_want('a', 100)]);
  });

  test('closing a window leaves the stage’s video alone', () {
    final stage = Object(), window = Object();
    wants.set(stage, [_want('a', 100)]);
    wants.setWindow(window, [_want('b', 200)]);
    wants.removeWindow(window);
    expect(now(), [_want('a', 100)]);
  });
}
