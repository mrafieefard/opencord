import 'dart:async';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord_web_area/opencord_web_area.dart';

import 'support.dart';

Widget _app(Widget child) => Directionality(
  textDirection: TextDirection.ltr,
  child: Align(alignment: Alignment.topLeft, child: child),
);

/// A platform that answers `setFrame` late while [frameDelay] is set.
class _SlowFrames extends FakeWebAreaPlatform {
  Duration frameDelay = Duration.zero;

  @override
  Future<void> setFrame(
    int area,
    Rect frame, {
    required bool visible,
    Rect? clip,
    double topRadius = 0,
    double bottomRadius = 0,
    bool interactive = true,
  }) async {
    final delay = frameDelay;
    await super.setFrame(
      area,
      frame,
      visible: visible,
      clip: clip,
      topRadius: topRadius,
      bottomRadius: bottomRadius,
      interactive: interactive,
    );
    if (delay > Duration.zero) await Future<void>.delayed(delay);
  }
}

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

  /// Pumps until the cover's picture is in the tree. The engine decodes it
  /// outside the fake clock.
  Future<void> pumpUntilPicture(WidgetTester tester) async {
    for (var i = 0; i < 100; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
      if (find.byType(RawImage).evaluate().isNotEmpty) return;
    }
    fail('the picture never showed');
  }

  /// A cover with no picture, run to the end: the placeholder, then the two
  /// frames before the view hides.
  Future<void> pumpTheCover(WidgetTester tester) async {
    await tester.pump();
    await tester.pump();
    await tester.pump();
  }

  Widget covering(bool covered, {Widget? placeholder, double height = 100}) =>
      _app(
        SizedBox(
          width: 200,
          height: height,
          child: WebArea(
            controller: controller,
            covered: covered,
            placeholder: placeholder,
          ),
        ),
      );

  const placeholder = ColoredBox(key: ValueKey('ph'), color: Color(0xFF123456));

  List<String> frames() => [
    for (final call in platform.calls)
      if (call.startsWith('setFrame')) call,
  ];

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
    await tester.pumpWidget(covering(false));
    await tester.pump();
    expect(view().visible, isTrue);
    expect(find.byType(RawImage), findsNothing);

    await tester.pumpWidget(covering(true));
    await pumpUntilPicture(tester);
    await tester.pump();
    await tester.pump();
    expect(platform.calls, contains('snapshot:${controller.area}'));
    expect(find.byType(RawImage), findsOneWidget);
    expect(view().visible, isFalse);

    await tester.pumpWidget(covering(false));
    await tester.pump(webAreaUncoverHold);
    await tester.pump();
    expect(find.byType(RawImage), findsNothing);
    expect(view().visible, isTrue);
  });

  // Fails if _swapOut hides the view in the same step as it sets the
  // picture: the area would be empty until the picture's frame is drawn.
  testWidgets('the_picture_is_on_screen_before_the_page_hides', (tester) async {
    await start(tester);
    platform.picture = onePixelPng;
    await tester.pumpWidget(covering(false));
    await tester.pump();
    await tester.pumpWidget(covering(true));
    await pumpUntilPicture(tester);
    expect(find.byType(RawImage), findsOneWidget);
    expect(view().visible, isTrue);

    await tester.pump();
    await tester.pump();
    expect(view().visible, isFalse);
  });

  // Fails if _show removes the picture in the same step as it shows the
  // view: the area would be empty until the native view has drawn.
  testWidgets('the_page_shows_before_the_picture_goes', (tester) async {
    await start(tester);
    platform.picture = onePixelPng;
    await tester.pumpWidget(covering(false));
    await tester.pump();
    await tester.pumpWidget(covering(true));
    await pumpUntilPicture(tester);
    await tester.pump();
    await tester.pump();
    expect(view().visible, isFalse);

    await tester.pumpWidget(covering(false));
    await tester.pump(webAreaUncoverHold);
    expect(view().visible, isTrue);
    expect(find.byType(RawImage), findsOneWidget);
    await tester.pump();
    expect(find.byType(RawImage), findsNothing);
  });

  // Fails if _uncover shows the view at once instead of after
  // webAreaUncoverHold: a pointer crossing hover bars would flip the page.
  testWidgets('a_cover_within_the_hold_keeps_the_page_hidden', (tester) async {
    await start(tester);
    platform.picture = onePixelPng;
    await tester.pumpWidget(covering(false));
    await tester.pump();
    await tester.pumpWidget(covering(true));
    await pumpUntilPicture(tester);
    await tester.pump();
    await tester.pump();
    final hidden = frames().length;
    expect(frames().last, endsWith(':hidden'));

    await tester.pumpWidget(covering(false));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpWidget(covering(true));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(
      platform.calls.where((call) => call.startsWith('snapshot:')),
      hasLength(1),
    );
    expect(frames(), hasLength(hidden));
    expect(view().visible, isFalse);
    expect(find.byType(RawImage), findsOneWidget);
  });

  // Fails if _coverWith does nothing for every cover during a hold, even
  // when the view never hid: the page would stay on top of what covers it.
  testWidgets('a_cover_again_before_the_picture_still_hides_the_page', (
    tester,
  ) async {
    await start(tester);
    platform.snapshotDelay = const Duration(milliseconds: 200);
    await tester.pumpWidget(covering(false));
    await tester.pump();
    await tester.pumpWidget(covering(true));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpWidget(covering(false));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpWidget(covering(true));
    await tester.pump(const Duration(milliseconds: 300));
    await pumpTheCover(tester);
    expect(view().visible, isFalse);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 300));
    await controller.dispose();
  });

  // Fails if _swapOut uses the snapshot's reply without checking that it is
  // still the latest cover.
  testWidgets('a_quick_open_and_close_leaves_the_page_shown', (tester) async {
    await start(tester);
    platform
      ..picture = onePixelPng
      ..snapshotDelay = const Duration(milliseconds: 300);
    await tester.pumpWidget(covering(false));
    await tester.pump();
    await tester.pumpWidget(covering(true));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpWidget(covering(false));
    await tester.pump(const Duration(milliseconds: 800));
    // Time for a picture to be decoded, if one was.
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
    expect(view().visible, isTrue);
    expect(find.byType(RawImage), findsNothing);
    expect(frames().last, endsWith(':visible'));
    await controller.dispose();
  });

  // Fails if a missing picture is taken as the latest cover's without
  // checking: the placeholder would sit over a shown page.
  testWidgets('a_late_missing_picture_leaves_no_placeholder', (tester) async {
    await start(tester);
    platform.snapshotDelay = const Duration(milliseconds: 300);
    await tester.pumpWidget(covering(false, placeholder: placeholder));
    await tester.pump();
    await tester.pumpWidget(covering(true, placeholder: placeholder));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpWidget(covering(false, placeholder: placeholder));
    // The page is fully back before the reply arrives, at 300 ms.
    await tester.pump(webAreaUncoverHold);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await pumpTheCover(tester);
    expect(find.byKey(const ValueKey('ph')), findsNothing);
    expect(view().visible, isTrue);
    await controller.dispose();
  });

  // Fails if a missing picture leaves the area empty.
  testWidgets('a_missing_picture_shows_the_placeholder', (tester) async {
    await start(tester);
    platform
      ..picture = onePixelPng
      ..snapshotDelay = const Duration(seconds: 2);
    await tester.pumpWidget(covering(false, placeholder: placeholder));
    await tester.pump();
    await tester.pumpWidget(covering(true, placeholder: placeholder));
    await tester.pump(webAreaSnapshotWait + const Duration(milliseconds: 50));
    await pumpTheCover(tester);
    expect(find.byKey(const ValueKey('ph')), findsOneWidget);
    expect(find.byType(RawImage), findsNothing);
    expect(view().visible, isFalse);

    // Uncovered, it goes the way a picture does.
    await tester.pumpWidget(covering(false, placeholder: placeholder));
    await tester.pump(webAreaUncoverHold);
    await tester.pump();
    expect(find.byKey(const ValueKey('ph')), findsNothing);
    await tester.pump(const Duration(seconds: 2));
    await controller.dispose();
  });

  // Fails if _show leaves _refocus set when the view never hid: a later
  // resize would pull the keyboard back into the page.
  testWidgets('a_page_that_never_hid_is_not_focused_later', (tester) async {
    await start(tester);
    platform.snapshotDelay = const Duration(milliseconds: 200);
    await tester.pumpWidget(covering(false));
    await tester.pump();
    view().host.focus(true);
    await tester.pumpWidget(covering(true));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpWidget(covering(false));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    // The person went to type somewhere else, then the window resized.
    view().host.focus(false);
    platform.calls.clear();
    await tester.pumpWidget(covering(false, height: 120));
    await tester.pump();
    expect(frames(), isNotEmpty);
    expect(platform.calls, isNot(contains('focus:${controller.area}')));
    await controller.dispose();
  });

  // Fails if didUpdateWidget keeps the old page's picture, or its pending
  // uncover, when the area is given another page.
  testWidgets('another_page_starts_without_the_old_picture', (tester) async {
    await start(tester);
    platform.picture = onePixelPng;
    await tester.pumpWidget(covering(false));
    await tester.pump();
    await tester.pumpWidget(covering(true));
    await pumpUntilPicture(tester);
    await tester.pump();
    await tester.pump();
    await tester.pumpWidget(covering(false));

    final other = WebAreaController(config(), platform: platform);
    await tester.pumpWidget(
      _app(
        SizedBox(width: 200, height: 100, child: WebArea(controller: other)),
      ),
    );
    await tester.pump();
    expect(find.byType(RawImage), findsNothing);
    expect(platform.areas[other.area]!.visible, isTrue);
    await tester.pump(webAreaUncoverHold);
    await other.dispose();
    await controller.dispose();
  });

  // Fails if _swapOut doesn't check, after its two frames, that its cover is
  // still the latest: the page the area was given meanwhile would be hidden,
  // with nothing left to show it again.
  testWidgets('another_page_given_mid_cover_stays_shown', (tester) async {
    await start(tester);
    final other = WebAreaController(config(), platform: platform);
    await tester.pumpWidget(covering(false, placeholder: placeholder));
    await tester.pump();
    await tester.pumpWidget(covering(true, placeholder: placeholder));
    await tester.pump();
    // The stand-in is up and the page not yet hidden: between the two frames.
    expect(find.byKey(const ValueKey('ph')), findsOneWidget);
    expect(view().visible, isTrue);

    await tester.pumpWidget(
      _app(
        SizedBox(width: 200, height: 100, child: WebArea(controller: other)),
      ),
    );
    await pumpTheCover(tester);
    expect(platform.areas[other.area]!.visible, isTrue);
    await other.dispose();
    await controller.dispose();
  });

  // Fails if _swapIn doesn't check, once the view has been shown, that no
  // newer cover came: it would remove that cover's stand-in and leave the
  // area empty.
  testWidgets('a_cover_while_the_page_returns_keeps_its_picture', (
    tester,
  ) async {
    final slow = _SlowFrames();
    platform = slow;
    controller = WebAreaController(config(), platform: platform);
    await tester.pump();
    await tester.pumpWidget(covering(false, placeholder: placeholder));
    await tester.pump();
    await tester.pumpWidget(covering(true, placeholder: placeholder));
    await pumpTheCover(tester);
    expect(view().visible, isFalse);

    // The platform is slow to answer that the page is shown again.
    slow.frameDelay = const Duration(milliseconds: 200);
    await tester.pumpWidget(covering(false, placeholder: placeholder));
    await tester.pump(webAreaUncoverHold);
    expect(view().visible, isTrue);
    slow.frameDelay = Duration.zero;
    await tester.pumpWidget(covering(true, placeholder: placeholder));
    await pumpTheCover(tester);
    expect(view().visible, isFalse);

    await tester.pump(const Duration(milliseconds: 250));
    await pumpTheCover(tester);
    expect(find.byKey(const ValueKey('ph')), findsOneWidget);
    expect(view().visible, isFalse);
    await controller.dispose();
  });

  // Fails if any one log call is removed.
  testWidgets('each_swap_step_is_logged', (tester) async {
    final lines = <String>[];
    final before = webAreaLogger;
    webAreaLogger = lines.add;
    addTearDown(() => webAreaLogger = before);
    await start(tester);
    platform.picture = onePixelPng;
    await tester.pumpWidget(covering(false));
    await tester.pump();
    await tester.pumpWidget(covering(true));
    await pumpUntilPicture(tester);
    await tester.pump();
    await tester.pump();
    await tester.pumpWidget(covering(false));
    await tester.pump(webAreaUncoverHold);
    await tester.pump();
    expect(
      [for (final line in lines) line.split(' ')[2]],
      [
        'cover-asked',
        'picture-received',
        'picture-shown',
        'view-hidden',
        'uncover-asked',
        'view-shown',
        'picture-removed',
      ],
    );
    expect(
      lines.every(
        RegExp('^swap ${controller.area} [a-z-]+ \\+[0-9]+ms\$').hasMatch,
      ),
      isTrue,
      reason: '$lines',
    );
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
    await pumpTheCover(tester);
    expect(view().visible, isFalse);
    // The native view, hidden, loses focus.
    platform.areas[controller.area]!.host.focus(false);
    platform.calls.clear();

    await tester.pumpWidget(area(false));
    await tester.pump(webAreaUncoverHold);
    await tester.pump();
    expect(platform.calls, contains('focus:${controller.area}'));

    // Not focused when covered: nothing is focused after.
    await tester.pumpWidget(area(true));
    await pumpTheCover(tester);
    platform.calls.clear();
    await tester.pumpWidget(area(false));
    await tester.pump(webAreaUncoverHold);
    await tester.pump();
    expect(platform.calls, isNot(contains('focus:${controller.area}')));
  });
  // Fails if an area Flutter draws in a platform view (macOS) still places
  // a floating view, takes a picture to cover it, or doesn't build the
  // platform view for its area: the page would be swapped for nothing.
  testWidgets('a_platform_view_area_takes_no_pictures', (tester) async {
    final made = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform_views,
      (call) async {
        if (call.method == 'create') made.add(call.arguments);
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform_views,
        null,
      ),
    );
    platform = FakeWebAreaPlatform()
      ..surface = const WebAreaPlatformView('opencord_web_area/view')
      ..picture = onePixelPng;
    controller = WebAreaController(config(), platform: platform);
    await tester.pump();
    expect(controller.surface.value, isA<WebAreaPlatformView>());

    await tester.pumpWidget(covering(false));
    await tester.pumpWidget(covering(true));
    await pumpTheCover(tester);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpWidget(covering(false));
    await tester.pump(const Duration(seconds: 1));

    final view = tester.widget<AppKitView>(find.byType(AppKitView));
    expect(view.viewType, 'opencord_web_area/view');
    expect(view.creationParams, {'area': controller.area});
    expect(made, hasLength(1));
    expect(
      platform.calls.where((call) => call.startsWith('snapshot')),
      isEmpty,
    );
    expect(
      platform.calls.where((call) => call.startsWith('setFrame')),
      isEmpty,
    );
    expect(find.byType(RawImage), findsNothing);
  });
  // Fails if an area drawn into a texture (Windows) doesn't show its
  // texture, doesn't send the page its pointer events where they landed, in
  // order and with their buttons, sends them while passive, doesn't follow
  // the page's cursor, or still covers the page with a picture.
  testWidgets('a_texture_area_sends_its_pointer_events', (tester) async {
    platform = FakeWebAreaPlatform()
      ..surface = const WebAreaTexture(5)
      ..picture = onePixelPng;
    controller = WebAreaController(config(), platform: platform);
    await tester.pump();
    await tester.pumpWidget(covering(false));
    final texture = tester.widget<Texture>(find.byType(Texture));
    expect(texture.textureId, 5);
    expect(view().visible, isTrue);
    expect(view().frame, const Rect.fromLTWH(0, 0, 200, 100));

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(10, 10));
    await mouse.moveTo(const Offset(12, 14));
    await mouse.down(const Offset(20, 30));
    await mouse.moveTo(const Offset(40, 50));
    await mouse.up();
    tester.binding.handlePointerEvent(
      const PointerScrollEvent(
        position: Offset(40, 50),
        scrollDelta: Offset(0, 60),
      ),
    );
    await mouse.moveTo(const Offset(300, 300));
    await tester.pump();
    expect(platform.pointers, [
      'mouse:hover:12,14:0',
      'mouse:down:20,30:1',
      'mouse:move:40,50:1',
      'mouse:up:40,50:0',
      'mouse:scroll:40,50:0:0,60',
      'mouse:leave:300,300:0',
    ]);

    view().host.cursor('click');
    await tester.pump();
    final region = tester.widget<MouseRegion>(
      find.descendant(
        of: find.byType(WebArea),
        matching: find.byType(MouseRegion),
      ),
    );
    expect(region.cursor, SystemMouseCursors.click);

    // Covered: no picture, and the page gives the keyboard back.
    await tester.pumpWidget(covering(true));
    await pumpTheCover(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(
      platform.calls.where((call) => call.startsWith('snapshot')),
      isEmpty,
    );
    expect(view().visible, isTrue);
    expect(view().interactive, isFalse);

    // Passive: presses are the app's.
    platform.pointers.clear();
    await tester.pumpWidget(
      _app(
        SizedBox(
          width: 200,
          height: 100,
          child: WebArea(controller: controller, interactive: false),
        ),
      ),
    );
    await tester.tapAt(const Offset(20, 30));
    await tester.pump();
    expect(platform.pointers, isEmpty);

    // Gone from the tree: hidden, so the page can take its note.
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(view().visible, isFalse);
    await mouse.removePointer();
  });
  // Mutation: `_pan` sends `localPanDelta` as it is → the page scrolls
  // against the fingers. Fails too if a touchpad's two-finger scroll doesn't
  // reach a texture's page, if its end isn't told, or if a pinch, which
  // moves nothing, sends anything.
  testWidgets('two_fingers_on_a_texture_scroll_its_page', (tester) async {
    platform = FakeWebAreaPlatform()..surface = const WebAreaTexture(5);
    controller = WebAreaController(config(), platform: platform);
    await tester.pump();
    await tester.pumpWidget(covering(false));
    final touchpad = TestPointer(9, PointerDeviceKind.trackpad);
    const at = Offset(20, 30);
    for (final event in [
      touchpad.panZoomStart(at),
      touchpad.panZoomUpdate(at, pan: const Offset(0, -30)),
      touchpad.panZoomUpdate(at, pan: const Offset(5, -10)),
      touchpad.panZoomUpdate(at, pan: const Offset(5, -10), scale: 1.5),
      touchpad.panZoomEnd(),
    ]) {
      tester.binding.handlePointerEvent(event);
    }
    expect(platform.pointers, [
      'mouse:pan:20,30:0:0,30',
      'mouse:pan:20,30:0:-5,-20',
      'mouse:panEnd:20,30:0',
    ]);
    expect(tester.takeException(), isNull);
  });

  // Fails if a two-finger scroll reaches a page the mouse wheel wouldn't
  // reach there: under something over the page, passive, hidden, or closed.
  testWidgets('two_fingers_reach_the_pages_the_wheel_reaches', (tester) async {
    const under = Offset(20, 30), beside = Offset(150, 30);
    platform = FakeWebAreaPlatform()
      ..surface = const WebAreaTexture(5)
      ..picture = onePixelPng;
    controller = WebAreaController(config(), platform: platform);
    await tester.pump();
    Widget app({
      bool covered = false,
      bool interactive = true,
      bool hidden = false,
    }) => _app(
      SizedBox(
        width: 200,
        height: 100,
        child: Stack(
          children: [
            Positioned.fill(
              child: WebArea(
                controller: controller,
                covered: covered,
                interactive: interactive,
                hidden: hidden,
              ),
            ),
            if (covered)
              const Positioned(
                left: 0,
                top: 0,
                width: 100,
                height: 100,
                child: Listener(behavior: HitTestBehavior.opaque),
              ),
          ],
        ),
      ),
    );
    var pointer = 20;
    Future<(int, int)> reached(Offset at) async {
      int count(String phase) => platform.pointers
          .where((event) => event.startsWith('mouse:$phase:'))
          .length;
      platform.pointers.clear();
      final touchpad = TestPointer(pointer++, PointerDeviceKind.trackpad);
      tester.binding.handlePointerEvent(
        PointerScrollEvent(position: at, scrollDelta: const Offset(0, 60)),
      );
      tester.binding.handlePointerEvent(touchpad.panZoomStart(at));
      tester.binding.handlePointerEvent(
        touchpad.panZoomUpdate(at, pan: const Offset(0, -60)),
      );
      tester.binding.handlePointerEvent(touchpad.panZoomEnd());
      await tester.pump();
      return (count('scroll'), count('pan'));
    }

    await tester.pumpWidget(app());
    expect(await reached(under), (1, 1), reason: 'shown');
    await tester.pumpWidget(app(covered: true));
    await tester.pump();
    expect(await reached(under), (0, 0), reason: 'under the cover');
    expect(await reached(beside), (1, 1), reason: 'beside the cover');
    await tester.pumpWidget(app(interactive: false));
    await tester.pump();
    expect(await reached(under), (0, 0), reason: 'passive');
    await tester.pumpWidget(app(hidden: true));
    await tester.pump();
    expect(await reached(under), (0, 0), reason: 'hidden');
    await tester.pumpWidget(app());
    await tester.pump();
    await controller.dispose();
    expect(await reached(under), (0, 0), reason: 'closed');
  });

  // Mutation: `_pan` sends whatever comes → the page scrolls on, unseen.
  // Flutter sends a gesture's events to where it began, so one that began on
  // the page still comes after the page turned passive or hid.
  testWidgets('a_page_that_hides_mid_scroll_scrolls_no_further', (
    tester,
  ) async {
    platform = FakeWebAreaPlatform()..surface = const WebAreaTexture(5);
    controller = WebAreaController(config(), platform: platform);
    await tester.pump();
    Widget app({bool interactive = true, bool hidden = false}) => _app(
      SizedBox(
        width: 200,
        height: 100,
        child: WebArea(
          controller: controller,
          interactive: interactive,
          hidden: hidden,
        ),
      ),
    );
    const at = Offset(20, 30);
    var pointer = 40;
    for (final (what, after) in [
      ('passive', app(interactive: false)),
      ('hidden', app(hidden: true)),
      ('gone', const SizedBox()),
    ]) {
      await tester.pumpWidget(app());
      await tester.pump();
      platform.pointers.clear();
      final touchpad = TestPointer(pointer++, PointerDeviceKind.trackpad);
      tester.binding.handlePointerEvent(touchpad.panZoomStart(at));
      tester.binding.handlePointerEvent(
        touchpad.panZoomUpdate(at, pan: const Offset(0, -10)),
      );
      await tester.pumpWidget(after);
      await tester.pump();
      tester.binding.handlePointerEvent(
        touchpad.panZoomUpdate(at, pan: const Offset(0, -50)),
      );
      tester.binding.handlePointerEvent(touchpad.panZoomEnd());
      expect(platform.pointers, [
        'mouse:pan:20,30:0:0,10',
        'mouse:panEnd:20,30:0',
      ], reason: what);
    }
  });
  // Mutation: the page's `onExit` leaves `_panning` set → each later move of
  // the gesture enters the page again: it scrolls under the menu, hovered,
  // and may set its cursor over it. Beside the cover the fingers scroll on.
  testWidgets('a_menu_that_opens_under_the_pointer_ends_the_scroll', (
    tester,
  ) async {
    platform = FakeWebAreaPlatform()..surface = const WebAreaTexture(5);
    controller = WebAreaController(config(), platform: platform);
    await tester.pump();
    Widget app({required bool menu}) => _app(
      SizedBox(
        width: 200,
        height: 100,
        child: Stack(
          children: [
            Positioned.fill(
              child: WebArea(controller: controller, covered: menu),
            ),
            if (menu)
              const Positioned(
                left: 0,
                top: 0,
                width: 100,
                height: 100,
                child: Listener(behavior: HitTestBehavior.opaque),
              ),
          ],
        ),
      ),
    );
    var pointer = 60;
    for (final (at, sent) in [
      (const Offset(20, 30), ['pan', 'leave', 'panEnd']),
      (const Offset(150, 30), ['pan', 'pan', 'pan', 'panEnd']),
    ]) {
      await tester.pumpWidget(app(menu: false));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: at);
      await tester.pump();
      platform.pointers.clear();
      final touchpad = TestPointer(pointer++, PointerDeviceKind.trackpad);
      tester.binding.handlePointerEvent(touchpad.panZoomStart(at));
      tester.binding.handlePointerEvent(
        touchpad.panZoomUpdate(at, pan: const Offset(0, -10)),
      );
      await tester.pumpWidget(app(menu: true));
      await tester.pump();
      tester.binding.handlePointerEvent(
        touchpad.panZoomUpdate(at, pan: const Offset(0, -20)),
      );
      // Closed again: the wheel would scroll, but this gesture has ended.
      await tester.pumpWidget(app(menu: false));
      await tester.pump();
      tester.binding.handlePointerEvent(
        touchpad.panZoomUpdate(at, pan: const Offset(0, -30)),
      );
      tester.binding.handlePointerEvent(touchpad.panZoomEnd());
      expect(
        [
          for (final event in platform.pointers)
            if (event.split(':')[1] case final phase when phase != 'hover')
              phase,
        ],
        sent,
        reason: 'at $at',
      );
      await mouse.removePointer();
      await tester.pump();
    }
    // The next gesture there scrolls.
    platform.pointers.clear();
    final touchpad = TestPointer(pointer, PointerDeviceKind.trackpad);
    const at = Offset(20, 30);
    tester.binding.handlePointerEvent(touchpad.panZoomStart(at));
    tester.binding.handlePointerEvent(
      touchpad.panZoomUpdate(at, pan: const Offset(0, -10)),
    );
    expect(platform.pointers, ['mouse:pan:20,30:0:0,10']);
    tester.binding.handlePointerEvent(touchpad.panZoomEnd());
  });

  // Fails if a page Flutter draws itself (a texture on Windows, a platform
  // view on macOS) that had the keyboard when a menu opened doesn't get it
  // back when the menu closes: the native side gives it up while the area
  // is passive, and only the widget can remember it.
  testWidgets('a_drawn_page_gets_the_keyboard_back_after_a_menu', (
    tester,
  ) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform_views,
      (call) async => null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform_views,
        null,
      ),
    );
    for (final surface in const <WebAreaSurface>[
      WebAreaTexture(5),
      WebAreaPlatformView('opencord_web_area/view'),
    ]) {
      platform = FakeWebAreaPlatform()
        ..surface = surface
        ..picture = onePixelPng;
      controller = WebAreaController(config(), platform: platform);
      await tester.pump();
      Widget area(bool interactive) => _app(
        SizedBox(
          width: 200,
          height: 100,
          child: WebArea(controller: controller, interactive: interactive),
        ),
      );
      await tester.pumpWidget(area(true));
      await tester.pump();
      view().host.focus(true);

      // A menu opens: the area turns passive, and the page loses the keys.
      await tester.pumpWidget(area(false));
      await tester.pump();
      view().host.focus(false);
      platform.calls.clear();

      await tester.pumpWidget(area(true));
      await tester.pump();
      expect(
        platform.calls,
        contains('focus:${controller.area}'),
        reason: '$surface',
      );

      // Not focused when the menu opened: nothing is focused after.
      await tester.pumpWidget(area(false));
      await tester.pump();
      platform.calls.clear();
      await tester.pumpWidget(area(true));
      await tester.pump();
      expect(
        platform.calls,
        isNot(contains('focus:${controller.area}')),
        reason: '$surface',
      );
      await tester.pumpWidget(const SizedBox());
      await controller.dispose();
    }

    // A texture under a menu takes no keys either: covered, then uncovered.
    platform = FakeWebAreaPlatform()
      ..surface = const WebAreaTexture(5)
      ..picture = onePixelPng;
    controller = WebAreaController(config(), platform: platform);
    await tester.pump();
    await tester.pumpWidget(covering(false));
    await tester.pump();
    view().host.focus(true);
    await tester.pumpWidget(covering(true));
    await tester.pump();
    view().host.focus(false);
    platform.calls.clear();
    await tester.pumpWidget(covering(false));
    await tester.pump();
    expect(platform.calls, contains('focus:${controller.area}'));
  });
  // Fails if files dropped on a texture's page (Windows, where the app's own
  // drop target gets every drop on the window) don't reach the page where
  // they landed, or if the page takes a drop while covered or passive, or
  // one off its area, which stays the app's.
  testWidgets('files_dropped_on_a_texture_reach_its_page', (tester) async {
    final drops = <String, List<String>>{};
    Future<void> drag(String method, Object? arguments) =>
        tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          'desktop_drop',
          const StandardMethodCodec().encodeMethodCall(
            MethodCall(method, arguments),
          ),
          (_) {},
        );
    Future<void> dropAt(Offset at, String file) async {
      await drag('entered', [at.dx, at.dy]);
      await drag('updated', [at.dx, at.dy]);
      await drag('performOperation', [file]);
      await tester.pump();
    }

    platform = FakeWebAreaPlatform()
      ..surface = const WebAreaTexture(5)
      ..picture = onePixelPng;
    controller = WebAreaController(config(), platform: platform);
    await tester.pump();
    // Away from the window's corner: the page gets its own position.
    Widget app({bool covered = false, bool interactive = true}) => _app(
      Padding(
        padding: const EdgeInsets.only(left: 10, top: 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 200,
              height: 100,
              child: WebArea(
                controller: controller,
                covered: covered,
                interactive: interactive,
              ),
            ),
            // The app's own drop zone, below the page.
            DropTarget(
              onDragDone: (details) =>
                  drops['app'] = [for (final file in details.files) file.path],
              child: const SizedBox(width: 200, height: 100),
            ),
          ],
        ),
      ),
    );
    await tester.pumpWidget(app());
    await tester.pump();

    await dropAt(const Offset(40, 60), '/a.png');
    expect(platform.drops, ['30,40:/a.png']);

    await dropAt(const Offset(40, 160), '/b.png');
    expect(platform.drops, ['30,40:/a.png']);
    expect(drops['app'], ['/b.png']);

    await tester.pumpWidget(app(covered: true));
    await tester.pump();
    await dropAt(const Offset(40, 60), '/c.png');
    await tester.pumpWidget(app(interactive: false));
    await tester.pump();
    await dropAt(const Offset(40, 60), '/d.png');
    expect(platform.drops, ['30,40:/a.png']);
  });

  // Flutter's focus, for a texture page on Linux: it has no window, so the
  // node the page's area holds says who has the keyboard.
  final onLinux = TargetPlatformVariant.only(TargetPlatform.linux);
  final field = find.byType(TextField);
  final drawnPage = find.byType(Texture);

  /// A text field above a 200×100 page, as the app has them.
  Widget withField(
    FocusNode fieldNode, {
    bool covered = false,
    bool interactive = true,
    bool hidden = false,
  }) => MaterialApp(
    home: Material(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 200, child: TextField(focusNode: fieldNode)),
          SizedBox(
            width: 200,
            height: 100,
            child: WebArea(
              controller: controller,
              covered: covered,
              interactive: interactive,
              hidden: hidden,
            ),
          ),
        ],
      ),
    ),
  );

  Future<FocusNode> startTexture(WidgetTester tester) async {
    platform = FakeWebAreaPlatform()..surface = const WebAreaTexture(5);
    controller = WebAreaController(config(), platform: platform);
    await tester.pump();
    final fieldNode = FocusNode();
    addTearDown(fieldNode.dispose);
    await tester.pumpWidget(withField(fieldNode));
    return fieldNode;
  }

  int focusCalls() =>
      platform.calls.where((call) => call == 'focus:${controller.area}').length;

  /// Focus changes are applied after the frame that asked for them.
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump();
  }

  // Mutation: the page's `onPointerDown` doesn't request the node → the
  // field keeps the keyboard and the page is never told it has it.
  testWidgets('a_press_on_a_texture_page_takes_focus_from_a_text_field', (
    tester,
  ) async {
    final fieldNode = await startTexture(tester);
    await tester.tap(field);
    await settle(tester);
    expect(fieldNode.hasPrimaryFocus, isTrue);
    expect(focusCalls(), 0);

    await tester.tap(drawnPage);
    await settle(tester);
    expect(controller.focusNode.hasPrimaryFocus, isTrue);
    expect(fieldNode.hasFocus, isFalse);
    expect(focusCalls(), 1);
    expect(platform.blurs, isEmpty);
    await controller.dispose();
  }, variant: onLinux);

  // Mutations: `_syncKeyboard` never calls `blur` → the page keeps the
  // keyboard while the person types in the field. The node without
  // `skipTraversal` → Tab from the field lands on the page, which has no way
  // back with Tab.
  testWidgets('focusing_a_text_field_blurs_the_page', (tester) async {
    final fieldNode = await startTexture(tester);
    await tester.tap(drawnPage);
    await settle(tester);
    expect(platform.blurs, isEmpty);

    await tester.tap(field);
    await settle(tester);
    expect(fieldNode.hasPrimaryFocus, isTrue);
    expect(platform.blurs, [controller.area]);

    fieldNode.nextFocus();
    await settle(tester);
    expect(controller.focusNode.hasFocus, isFalse);
    await controller.dispose();
  }, variant: onLinux);

  // Mutations: a covered or passive page's node keeps the focus (no
  // `unfocus`, or `interactive` ignored) → Task 7's keys would reach a page
  // under a cover. `unfocus` to the previously focused child → the field
  // under a menu gets the keyboard. A press on a covered page requests the
  // node, or uncovering requests it whatever has the focus → the field the
  // person went to loses it. `didUpdateWidget` sets `_refocus` for these
  // pages too → a page that only says it has focus takes it on uncover.
  testWidgets(
    'covering_a_texture_page_blurs_it_and_uncovering_focuses_it_again',
    (tester) async {
      final fieldNode = await startTexture(tester);
      final node = controller.focusNode;
      Future<void> show({bool covered = false, bool interactive = true}) async {
        await tester.pumpWidget(
          withField(fieldNode, covered: covered, interactive: interactive),
        );
        await settle(tester);
      }

      // As the page says it (the floating page's `_refocus` reads this), on
      // a page whose node never had the focus.
      view().host.focus(true);
      await show(covered: true);
      await show();
      expect(node.hasFocus, isFalse);
      expect(focusCalls(), 0);

      // From the field, so there is a previous holder of the focus.
      await tester.tap(field);
      await settle(tester);
      await tester.tap(drawnPage);
      await settle(tester);

      await show(covered: true);
      expect(node.hasFocus, isFalse);
      expect(fieldNode.hasFocus, isFalse);
      expect(platform.blurs, [controller.area]);
      await show();
      expect(node.hasPrimaryFocus, isTrue);
      expect(focusCalls(), 2);

      await show(interactive: false);
      expect(node.hasFocus, isFalse);
      expect(platform.blurs, hasLength(2));
      await show();
      expect(node.hasPrimaryFocus, isTrue);
      expect(focusCalls(), 3);

      // A press on the covered page takes nothing, and nothing is taken
      // back from the field the person went to.
      await show(covered: true);
      await tester.tap(field);
      await settle(tester);
      await tester.tap(drawnPage);
      await settle(tester);
      expect(node.hasFocus, isFalse);
      expect(fieldNode.hasPrimaryFocus, isTrue);
      await show();
      expect(fieldNode.hasPrimaryFocus, isTrue);
      expect(node.hasFocus, isFalse);
      expect(focusCalls(), 3);
      expect(platform.blurs, hasLength(3));
      await controller.dispose();
    },
    variant: onLinux,
  );

  // Mutation: `_syncKeyboard` remembers only a gain (`_hasKeyboard` stays
  // after a blur) → Flutter gives the node its focus back when the dialog
  // closes, and the page is never told.
  testWidgets('closing_a_dialog_over_the_page_gives_it_the_keyboard_back', (
    tester,
  ) async {
    await startTexture(tester);
    await tester.tap(drawnPage);
    await settle(tester);

    final context = tester.element(field);
    unawaited(
      showDialog<void>(
        context: context,
        builder: (context) => const AlertDialog(content: Text('a dialog')),
      ),
    );
    await tester.pumpAndSettle();
    expect(platform.blurs, [controller.area]);

    Navigator.of(context).pop();
    await tester.pumpAndSettle();
    expect(focusCalls(), 2);

    // As `CoverableWebArea` does it: passive while the dialog is up, and
    // still so when Flutter hands the node its focus back.
    final fieldNode = tester.widget<TextField>(field).focusNode!;
    unawaited(
      showDialog<void>(
        context: context,
        builder: (context) => const AlertDialog(content: Text('a dialog')),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pumpWidget(withField(fieldNode, interactive: false));
    await tester.pumpAndSettle();
    Navigator.of(context).pop();
    await tester.pumpAndSettle();
    expect(controller.focusNode.hasFocus, isFalse);
    expect(focusCalls(), 2);
    await tester.pumpWidget(withField(fieldNode));
    await settle(tester);
    expect(controller.focusNode.hasPrimaryFocus, isTrue);
    expect(focusCalls(), 3);
    await controller.dispose();
  }, variant: onLinux);

  // Mutations: `controller.focus()` only sends the channel call for a
  // texture page → Flutter's focus stays in the field, so both have the
  // keyboard. It requests the node under a cover → the field there loses the
  // focus. The wish is forgotten under a cover → uncovering gives the page
  // nothing; or applied whatever has the focus → the field loses it then.
  testWidgets('the_apps_focus_call_takes_flutters_focus', (tester) async {
    final fieldNode = await startTexture(tester);
    final node = controller.focusNode;
    Future<void> show({bool covered = false}) async {
      await tester.pumpWidget(withField(fieldNode, covered: covered));
      await settle(tester);
    }

    Future<void> ask() async {
      unawaited(controller.focus());
      await settle(tester);
    }

    await tester.tap(field);
    await settle(tester);
    await ask();
    expect(node.hasPrimaryFocus, isTrue);
    expect(fieldNode.hasFocus, isFalse);
    expect(focusCalls(), 1);

    await tester.tap(field);
    await settle(tester);
    await show(covered: true);
    await ask();
    expect(node.hasFocus, isFalse);
    expect(fieldNode.hasPrimaryFocus, isTrue);
    await show();
    expect(fieldNode.hasPrimaryFocus, isTrue);
    expect(focusCalls(), 1);

    fieldNode.unfocus();
    await settle(tester);
    await show(covered: true);
    await ask();
    expect(node.hasFocus, isFalse);
    expect(focusCalls(), 1);
    await show();
    expect(node.hasPrimaryFocus, isTrue);
    expect(focusCalls(), 2);
    await controller.dispose();
  }, variant: onLinux);

  // Mutations: drop the `blur` in the area's `dispose`, or in the swap of
  // controllers in `didUpdateWidget` → a page off the screen keeps the
  // keyboard.
  testWidgets('a_texture_page_that_leaves_the_screen_is_blurred', (
    tester,
  ) async {
    final fieldNode = await startTexture(tester);
    await tester.tap(drawnPage);
    await settle(tester);
    await tester.pumpWidget(withField(fieldNode, hidden: true));
    await settle(tester);
    expect(platform.blurs, [controller.area]);

    await tester.pumpWidget(withField(fieldNode));
    await tester.tap(drawnPage);
    await settle(tester);
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
    expect(platform.blurs, [controller.area, controller.area]);

    // Another page takes the area: the first is blurred, not the new one.
    await tester.pumpWidget(withField(fieldNode));
    await tester.tap(drawnPage);
    await settle(tester);
    final first = controller;
    controller = WebAreaController(config(), platform: platform);
    await tester.pump();
    await tester.pumpWidget(withField(fieldNode));
    await settle(tester);
    expect(platform.blurs, [first.area, first.area, first.area]);

    // Disposed while it has the keyboard: nothing more is said to it.
    await tester.tap(drawnPage);
    await settle(tester);
    final said = platform.calls.where((call) => call.startsWith('focus'));
    final before = said.length;
    await controller.dispose();
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
    expect(platform.blurs, hasLength(3));
    expect(said.length, before);
    await first.dispose();
  }, variant: onLinux);

  // Mutations: `_surfaceChanged` doesn't drop `_hasKeyboard` → the new
  // floating view is blurred; it doesn't set `_refocus` → the page the person
  // was using is left without the keyboard.
  testWidgets('a_floating_page_is_never_blurred', (tester) async {
    platform = FakeWebAreaPlatform();
    controller = WebAreaController(config(), platform: platform);
    await tester.pump();
    final fieldNode = FocusNode();
    addTearDown(fieldNode.dispose);
    await tester.pumpWidget(withField(fieldNode));
    view().host.focus(true);
    await tester.tap(field);
    await settle(tester);
    await tester.pumpWidget(withField(fieldNode, covered: true));
    await pumpTheCover(tester);
    await tester.pumpWidget(withField(fieldNode, interactive: false));
    await tester.pump(webAreaUncoverHold);
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
    expect(platform.blurs, isEmpty);
    await controller.dispose();

    // A texture whose helper failed comes back floating while it has the
    // keyboard: the floating view gets it, and is never blurred.
    final node = await startTexture(tester);
    await tester.tap(drawnPage);
    await settle(tester);
    platform.calls.clear();
    view().host.surface(const WebAreaFloating());
    await settle(tester);
    expect(focusCalls(), 1);
    await tester.tap(field);
    await settle(tester);
    expect(node.hasPrimaryFocus, isTrue);
    await tester.pumpWidget(const SizedBox());
    await settle(tester);
    expect(platform.blurs, isEmpty);
    await controller.dispose();

    // Covered, so it had given the keyboard up, when it comes back floating:
    // uncovering gives the floating view no keyboard, and takes none from
    // the field.
    final other = await startTexture(tester);
    await tester.tap(drawnPage);
    await settle(tester);
    await tester.pumpWidget(withField(other, covered: true));
    await settle(tester);
    platform.calls.clear();
    view().host.surface(const WebAreaFloating());
    await pumpTheCover(tester);
    await tester.tap(field);
    await settle(tester);
    await tester.pumpWidget(withField(other));
    await tester.pump(webAreaUncoverHold);
    await settle(tester);
    expect(focusCalls(), 0);
    await controller.dispose();
  }, variant: onLinux);

  /// The page at (0, 0) 200×100; beside it a plain button that takes no
  /// focus (as the app's `Hoverable`), a widget that takes the focus on a
  /// press, and an empty part of the app; an app shortcut over all of it.
  Widget withButtons({
    required FocusNode other,
    required List<String> pressed,
    required List<String> heard,
    bool covered = false,
  }) => CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.keyQ): () => heard.add('q'),
    },
    child: MaterialApp(
      home: Material(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 200,
              height: 100,
              child: WebArea(controller: controller, covered: covered),
            ),
            GestureDetector(
              key: const Key('button'),
              behavior: HitTestBehavior.opaque,
              onTap: () => pressed.add('button'),
              child: const SizedBox(width: 200, height: 40),
            ),
            Focus(
              focusNode: other,
              child: Listener(
                key: const Key('focuser'),
                behavior: HitTestBehavior.opaque,
                onPointerDown: (_) => other.requestFocus(),
                child: const SizedBox(width: 200, height: 40),
              ),
            ),
            const SizedBox(key: Key('empty'), width: 200, height: 40),
          ],
        ),
      ),
    ),
  );

  // Spec §4.3: the way out of a page's keyboard is a click elsewhere.
  // Mutation: no `TapRegion(onTapOutside: …)` around the page → a press on
  // a button that takes no focus, or on an empty part of the app, leaves the
  // page's node with the focus, and the page keeps getting the keys. Its
  // unfocus done at once, not after the focus manager's pending change →
  // the scope takes the focus from the widget that asked for it on the
  // press.
  testWidgets('a_press_outside_a_texture_page_takes_its_keyboard', (
    tester,
  ) async {
    platform = FakeWebAreaPlatform()..surface = const WebAreaTexture(5);
    controller = WebAreaController(config(), platform: platform);
    await tester.pump();
    final other = FocusNode();
    addTearDown(other.dispose);
    final pressed = <String>[];
    final heard = <String>[];
    Future<void> show({bool covered = false}) async {
      await tester.pumpWidget(
        withButtons(
          other: other,
          pressed: pressed,
          heard: heard,
          covered: covered,
        ),
      );
      await settle(tester);
    }

    await show();
    final node = controller.focusNode;

    // A button that takes no focus.
    await tester.tap(drawnPage);
    await settle(tester);
    expect(node.hasPrimaryFocus, isTrue);
    expect(focusCalls(), 1);
    await tester.tap(find.byKey(const Key('button')));
    await settle(tester);
    expect(pressed, ['button']);
    expect(node.hasFocus, isFalse);
    expect(platform.blurs, [controller.area]);
    // The keys are the app's: its shortcut hears them.
    await tester.sendKeyEvent(LogicalKeyboardKey.keyQ);
    await settle(tester);
    expect(heard, ['q']);
    expect(node.hasFocus, isFalse);

    // Nothing gives it back by itself: not a cover and its end.
    await show(covered: true);
    await show();
    await tester.pump(webAreaUncoverHold);
    await settle(tester);
    expect(node.hasFocus, isFalse);
    expect(focusCalls(), 1);
    expect(platform.blurs, [controller.area]);

    // A press on the page takes it again.
    await tester.tap(drawnPage);
    await settle(tester);
    expect(node.hasPrimaryFocus, isTrue);
    expect(focusCalls(), 2);

    // An empty part of the app (its Material takes the press).
    await tester.tap(find.byKey(const Key('empty')), warnIfMissed: false);
    await settle(tester);
    expect(node.hasFocus, isFalse);
    expect(platform.blurs, [controller.area, controller.area]);

    // A widget that asks for the focus on the press keeps it.
    await tester.tap(drawnPage);
    await settle(tester);
    expect(node.hasPrimaryFocus, isTrue);
    await tester.tap(find.byKey(const Key('focuser')));
    await settle(tester);
    expect(other.hasPrimaryFocus, isTrue);
    expect(node.hasFocus, isFalse);
    expect(platform.blurs, hasLength(3));
    expect(focusCalls(), 3);
    await controller.dispose();
  }, variant: onLinux);

  // A guard: a floating page's keyboard is the system's; a press elsewhere
  // neither blurs it nor moves Flutter's focus for it.
  testWidgets('a_press_outside_a_floating_page_blurs_nothing', (tester) async {
    platform = FakeWebAreaPlatform();
    controller = WebAreaController(config(), platform: platform);
    await tester.pump();
    final other = FocusNode();
    addTearDown(other.dispose);
    await tester.pumpWidget(withButtons(other: other, pressed: [], heard: []));
    await settle(tester);
    view().host.focus(true);
    await tester.tap(find.byKey(const Key('button')));
    await tester.tap(find.byKey(const Key('empty')), warnIfMissed: false);
    await settle(tester);
    expect(platform.blurs, isEmpty);
    expect(controller.focusNode.hasFocus, isFalse);
    await controller.dispose();
  }, variant: onLinux);

  // Mutation: the page's region keeps the page's named cursor on Linux too
  // (`cursor` instead of `MouseCursor.uncontrolled`) → Flutter sets its
  // arrow on the window as the pointer enters the page, over the cursor
  // the page set there. Fails if a Linux texture page's region sets a
  // cursor of its own: the window's cursor is the page's (its native side
  // sets it), and Flutter's comes back as the pointer leaves.
  testWidgets('a_linux_texture_page_leaves_the_cursor_to_the_page', (
    tester,
  ) async {
    await startTexture(tester);
    view().host.cursor('click');
    await tester.pump();
    final region = tester.widget<MouseRegion>(
      find.descendant(
        of: find.byType(WebArea),
        matching: find.byType(MouseRegion),
      ),
    );
    expect(region.cursor, MouseCursor.uncontrolled);
    await controller.dispose();
  }, variant: onLinux);

  // Mutation: drop the Linux check in `followsFlutterFocus` → a Windows
  // page, whose keyboard the system moves, is told `focus` on a press.
  testWidgets(
    'a_windows_texture_page_is_left_alone',
    (tester) async {
      final fieldNode = await startTexture(tester);
      await tester.tap(field);
      await settle(tester);
      await tester.tap(drawnPage);
      await settle(tester);
      expect(controller.focusNode.hasFocus, isFalse);
      expect(focusCalls(), 0);
      await tester.pumpWidget(withField(fieldNode, covered: true));
      await settle(tester);
      expect(platform.blurs, isEmpty);
      // The app's own call goes to the system as before.
      await tester.pumpWidget(withField(fieldNode));
      unawaited(controller.focus());
      await settle(tester);
      expect(focusCalls(), 1);
      await controller.dispose();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
}
