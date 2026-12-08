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

  // The native view floats above Flutter, so it rounds its own corners and
  // stops taking presses only when it's told to.
  testWidgets('corners_and_presses_follow_the_widget', (tester) async {
    await start(tester);
    Widget area({
      double topRadius = 0,
      double bottomRadius = 0,
      bool interactive = true,
    }) => _app(
      SizedBox(
        width: 300,
        height: 200,
        child: WebArea(
          controller: controller,
          topRadius: topRadius,
          bottomRadius: bottomRadius,
          interactive: interactive,
        ),
      ),
    );
    await tester.pumpWidget(area(bottomRadius: 12));
    await tester.pump();
    expect(view().bottomRadius, 12);
    expect(view().interactive, isTrue);

    // A change of any alone is told, though nothing moved.
    await tester.pumpWidget(area(topRadius: 8, bottomRadius: 12));
    await tester.pump();
    expect(view().topRadius, 8);

    await tester.pumpWidget(
      area(topRadius: 8, bottomRadius: 12, interactive: false),
    );
    await tester.pump();
    expect(view().interactive, isFalse);
    expect(view().visible, isTrue);

    await tester.pumpWidget(area());
    await tester.pump();
    expect(view().bottomRadius, 0);
    expect(view().interactive, isTrue);
    expect(
      platform.calls.where((call) => call.startsWith('setFrame')).toList(),
      [
        'setFrame:${controller.area}:0,0,300,200:visible:radius=12',
        'setFrame:${controller.area}:0,0,300,200:visible:radius=12:top=8',
        'setFrame:${controller.area}:0,0,300,200:visible:radius=12:top=8'
            ':passive',
        'setFrame:${controller.area}:0,0,300,200:visible',
      ],
    );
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
  // CP1 review, finding 3. Fails if a partly scrolled area reports no clip
  // (the native view would show its whole page over what's beside it), or
  // the clip moves the page instead of cutting it.
  testWidgets('a_scrolled_area_shows_only_its_visible_part', (tester) async {
    await start(tester);
    final scroll = ScrollController();
    await tester.pumpWidget(
      _app(
        Padding(
          padding: const EdgeInsets.only(top: 40),
          child: SizedBox(
            width: 400,
            height: 300,
            child: ListView(
              controller: scroll,
              children: [
                const SizedBox(height: 50),
                SizedBox(height: 200, child: WebArea(controller: controller)),
                const SizedBox(height: 600),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(view().clip, const Rect.fromLTWH(0, 90, 400, 200));

    // Half of it scrolled above the list: laid out whole, cut to the list.
    scroll.jumpTo(150);
    await tester.pump();
    await tester.pump();
    expect(view().frame, const Rect.fromLTWH(0, -60, 400, 200));
    expect(view().clip, const Rect.fromLTWH(0, 40, 400, 100));
    expect(view().visible, isTrue);
    expect(
      platform.calls.last,
      'setFrame:${controller.area}:0,-60,400,200:visible:clip=0,40,400,100',
    );

    // All of it gone: hidden.
    scroll.jumpTo(260);
    await tester.pump();
    await tester.pump();
    expect(view().visible, isFalse);
  });

  // Fails if a clip that changes while the frame stays put isn't sent
  // (the list it's in got shorter: the page stays, less of it shows).
  testWidgets('a_shorter_list_cuts_more_of_the_page', (tester) async {
    await start(tester);
    var height = 300.0;
    late StateSetter setHeight;
    await tester.pumpWidget(
      _app(
        StatefulBuilder(
          builder: (context, setState) {
            setHeight = setState;
            return SizedBox(
              width: 400,
              height: height,
              child: ListView(
                children: [
                  const SizedBox(height: 50),
                  SizedBox(height: 200, child: WebArea(controller: controller)),
                  const SizedBox(height: 600),
                ],
              ),
            );
          },
        ),
      ),
    );
    await tester.pump();
    expect(view().clip, const Rect.fromLTWH(0, 50, 400, 200));

    setHeight(() => height = 120);
    await tester.pump();
    await tester.pump();
    expect(view().frame, const Rect.fromLTWH(0, 50, 400, 200));
    expect(view().clip, const Rect.fromLTWH(0, 50, 400, 70));
  });

  // Fails if a page that had focus before a menu covered it doesn't get it
  // back: hiding the native view takes its focus away, so it has to be
  // remembered when the cover starts.
  testWidgets('the_page_keeps_focus_after_a_cover', (tester) async {
    await start(tester);
    Widget area(bool covered) => _app(
      SizedBox(
        width: 200,
        height: 100,
        child: WebArea(controller: controller, covered: covered),
      ),
    );
    await tester.pumpWidget(area(false));
    await tester.pump();
    platform.areas[controller.area]!.host.focus(true);

    await tester.pumpWidget(area(true));
    await tester.pump();
    // The native view, hidden, loses focus.
    platform.areas[controller.area]!.host.focus(false);
    platform.calls.clear();

    await tester.pumpWidget(area(false));
    await tester.pump();
    expect(platform.calls, contains('focus:${controller.area}'));

    // Not focused when covered: nothing is focused after.
    await tester.pumpWidget(area(true));
    await tester.pump();
    platform.calls.clear();
    await tester.pumpWidget(area(false));
    await tester.pump();
    expect(platform.calls, isNot(contains('focus:${controller.area}')));
  });
}
