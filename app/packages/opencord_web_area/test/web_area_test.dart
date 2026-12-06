import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show Colors;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord_web_area/opencord_web_area.dart';

import 'support.dart';

Widget _app(Widget child) => Directionality(
  textDirection: TextDirection.ltr,
  child: Align(alignment: Alignment.topLeft, child: child),
);

void main() {
  late FakeWebAreaPlatform platform;
  late WebAreaController controller;

  /// Made inside each test, so its futures belong to the test's clock.
  Future<void> start(WidgetTester tester) async {
    platform = FakeWebAreaPlatform();
    controller = WebAreaController(config(), platform: platform);
    await tester.pump();
  }

  FakeWebArea view() => platform.areas[controller.area]!;

  testWidgets('the_frame_follows_the_widget', (tester) async {
    await start(tester);
    final scroll = ScrollController();
    var height = 200.0;
    late StateSetter setHeight;
    await tester.pumpWidget(
      _app(
        SizedBox(
          width: 400,
          height: 300,
          child: ListView(
            controller: scroll,
            children: [
              const SizedBox(height: 50),
              StatefulBuilder(
                builder: (context, setState) {
                  setHeight = setState;
                  return SizedBox(
                    height: height,
                    child: WebArea(controller: controller),
                  );
                },
              ),
              const SizedBox(height: 600),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    expect(view().frame, const Rect.fromLTWH(0, 50, 400, 200));
    expect(view().visible, isTrue);

    // Scrolling moves the view without repainting the area.
    scroll.jumpTo(30);
    await tester.pump();
    await tester.pump();
    expect(view().frame, const Rect.fromLTWH(0, 20, 400, 200));

    // Resizing follows.
    setHeight(() => height = 120);
    await tester.pump();
    await tester.pump();
    expect(view().frame, const Rect.fromLTWH(0, 20, 400, 120));
  });

  testWidgets('moving_the_widget_keeps_the_page', (tester) async {
    await start(tester);
    Widget at(bool left) => _app(
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 100,
            height: 100,
            child: left ? WebArea(controller: controller) : null,
          ),
          SizedBox(
            width: 300,
            height: 200,
            child: left ? null : WebArea(controller: controller),
          ),
        ],
      ),
    );
    await tester.pumpWidget(at(true));
    await tester.pump();
    expect(view().frame, const Rect.fromLTWH(0, 0, 100, 100));

    await tester.pumpWidget(at(false));
    await tester.pump();
    expect(view().frame, const Rect.fromLTWH(100, 0, 300, 200));
    expect(view().visible, isTrue);

    // Gone from the screen: hidden, still alive.
    await tester.pumpWidget(_app(const SizedBox()));
    await tester.pump();
    expect(view().visible, isFalse);
    expect(platform.calls.where((call) => call.startsWith('create')), [
      'create:${controller.area}',
    ]);
    expect(platform.calls.where((call) => call.startsWith('dispose')), isEmpty);
  });

  testWidgets('a_covered_area_shows_its_picture_and_hides_the_view', (
    tester,
  ) async {
    await start(tester);
    platform.picture = onePixelPng;
    Widget area(bool covered) => _app(
      SizedBox(
        width: 200,
        height: 100,
        child: WebArea(controller: controller, covered: covered),
      ),
    );
    await tester.pumpWidget(area(false));
    await tester.pump();
    expect(view().visible, isTrue);
    expect(find.byType(RawImage), findsNothing);

    // The picture is decoded for real, outside the fake clock.
    await tester.runAsync(() async {
      await tester.pumpWidget(area(true));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();
    await tester.pump();
    expect(platform.calls, contains('snapshot:${controller.area}'));
    expect(find.byType(RawImage), findsOneWidget);
    expect(view().visible, isFalse);

    await tester.pumpWidget(area(false));
    await tester.pump();
    expect(find.byType(RawImage), findsNothing);
    expect(view().visible, isTrue);
  });

  testWidgets('a_slow_snapshot_shows_the_background', (tester) async {
    await start(tester);
    platform
      ..picture = onePixelPng
      ..snapshotDelay = const Duration(seconds: 2);
    Widget area(bool covered) => _app(
      ColoredBox(
        color: Colors.blue,
        child: SizedBox(
          width: 200,
          height: 100,
          child: WebArea(controller: controller, covered: covered),
        ),
      ),
    );
    await tester.pumpWidget(area(false));
    await tester.pump();
    await tester.pumpWidget(area(true));
    await tester.pump(webAreaSnapshotWait + const Duration(milliseconds: 50));
    await tester.pump();
    expect(find.byType(RawImage), findsNothing);
    expect(view().visible, isFalse);
    await tester.pump(const Duration(seconds: 2));
    await controller.dispose();
  });

  // CP1 review, finding 2. Fails if bytes that aren't a picture throw out
  // of the cover instead of leaving the plain background.
  testWidgets('a_broken_picture_shows_the_background', (tester) async {
    await start(tester);
    platform.picture = Uint8List.fromList([1, 2, 3]);
    Widget area(bool covered) => _app(
      SizedBox(
        width: 200,
        height: 100,
        child: WebArea(controller: controller, covered: covered),
      ),
    );
    await tester.pumpWidget(area(false));
    await tester.pump();
    await tester.runAsync(() async {
      await tester.pumpWidget(area(true));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    expect(find.byType(RawImage), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await controller.dispose();
  });
}
