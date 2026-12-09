import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord_web_area/opencord_web_area.dart';

import 'support.dart';

void main() {
  test('the_controller_forwards_messages_and_events', () async {
    final platform = FakeWebAreaPlatform();
    final controller = WebAreaController(config(), platform: platform);
    final messages = <String>[];
    final pressed = <int?>[];
    final events = <WebAreaEvent>[];
    controller.messages.listen(messages.add);
    controller.messagesWithPress.listen((m) => pressed.add(m.sincePressMs));
    controller.events.listen(events.add);
    await pumpEventQueue();
    expect(controller.availability.value, WebAreaAvailability.ready);
    final area = controller.area;

    // App → page.
    controller.post('{"to":"page"}');
    await pumpEventQueue();
    expect(platform.areas[area]!.posted, ['{"to":"page"}']);

    // Page → app.
    platform.deliver(area, '{"to":"app"}', sincePressMs: 40);
    platform.load(area);
    platform.fail(area, 'broken');
    platform.clickLink(area, 'https://example.com', null);
    expect(messages, ['{"to":"app"}']);
    expect(pressed, [40]);
    expect(events, [
      isA<WebAreaLoaded>(),
      isA<WebAreaLoadFailed>().having((e) => e.message, 'message', 'broken'),
      isA<WebAreaOpenLink>()
          .having((e) => e.url, 'url', 'https://example.com')
          .having((e) => e.sincePressMs, 'sincePressMs', null),
    ]);

    // Shortcuts: only the indexes the app gave.
    controller.shortcuts = [
      const SingleActivator(LogicalKeyboardKey.keyK, control: true),
    ];
    await pumpEventQueue();
    platform.pressShortcut(area, 0);
    platform.pressShortcut(area, 3);
    expect(events.whereType<WebAreaShortcut>().map((e) => e.index), [0]);

    // The page's files come from the config.
    final response = await platform.fetch(area, 'opencord-plugin://p-abc/x');
    expect(response.status, 200);

    await controller.dispose();
    expect(platform.calls.last, 'dispose:$area');
  });

  test('a dialog is answered once, and dropped ones are cancelled', () async {
    final platform = FakeWebAreaPlatform();
    final controller = WebAreaController(config(), platform: platform);
    final dialogs = <WebAreaDialogRequest>[];
    controller.events.listen((event) {
      if (event is WebAreaDialog) dialogs.add(event.request);
    });
    await pumpEventQueue();

    final first = platform.askDialog(controller.area, 'confirm', 'Sure?');
    dialogs.single.answer(ok: true);
    dialogs.single.answer(ok: false);
    expect(await first, (ok: true, text: null));

    final second = platform.askDialog(controller.area, 'prompt', 'Name?');
    final files = platform.chooseFiles(controller.area);
    await controller.dispose();
    expect(await second, (ok: false, text: null));
    expect(await files, isEmpty);
  });

  test('a_missing_webkit_reports_webkit_missing', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('opencord/web_area');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(code: 'webkit_missing', message: 'no WebKitGTK');
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final platform = ChannelWebAreaPlatform(storageRoot: '/data/web-apps');
    final controller = WebAreaController(config(), platform: platform);
    await pumpEventQueue();
    expect(controller.availability.value, WebAreaAvailability.webkitMissing);
    // Nothing more goes to a view that was never made.
    await controller.reload();
    await controller.dispose();
  });

  // Fails if `WebAreaController.snapshot` gives a `bgra` picture to the PNG
  // codec (its bytes aren't a file it reads), or reads them as RGBA (blue
  // and red swap).
  test('a_raw_picture_becomes_an_image', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final platform = FakeWebAreaPlatform()
      ..pixels = WebAreaPixels(
        // Blue, then red: B, G, R, A each.
        bytes: Uint8List.fromList([255, 0, 0, 255, 0, 0, 255, 255]),
        width: 2,
        height: 1,
        stride: 8,
        format: WebAreaPixelFormat.bgra,
      );
    final controller = WebAreaController(config(), platform: platform);
    await pumpEventQueue();

    final image = await controller.snapshot();
    expect(image, isNotNull);
    expect((image!.width, image.height), (2, 1));
    final rgba = await image.toByteData();
    expect(rgba!.buffer.asUint8List(), [0, 0, 255, 255, 255, 0, 0, 255]);
    image.dispose();
    await controller.dispose();
  });

  // Fails if `WebAreaController.snapshot` reads a raw picture's rows without
  // its stride: the second row would start in the first one's padding.
  test('a_raw_picture_keeps_its_rows', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const pad = [7, 7, 7, 7];
    final platform = FakeWebAreaPlatform()
      ..pixels = WebAreaPixels(
        bytes: Uint8List.fromList([
          ...[255, 0, 0, 255], ...[0, 0, 255, 255], ...pad, // blue, red
          ...[0, 255, 0, 255], ...[255, 255, 255, 255], ...pad, // green, white
        ]),
        width: 2,
        height: 2,
        stride: 12,
        format: WebAreaPixelFormat.bgra,
      );
    final controller = WebAreaController(config(), platform: platform);
    await pumpEventQueue();

    final image = (await controller.snapshot())!;
    final rgba = await image.toByteData();
    expect(rgba!.buffer.asUint8List(), [
      ...[0, 0, 255, 255], ...[255, 0, 0, 255], //
      ...[0, 255, 0, 255], ...[255, 255, 255, 255],
    ]);
    image.dispose();
    await controller.dispose();
  });

  // Fails if a raw picture whose bytes are fewer than its rows need (the
  // engine's codec throws) escapes `WebAreaController.snapshot` as an error
  // instead of giving no picture.
  test('a_raw_picture_too_short_is_dropped', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final platform = FakeWebAreaPlatform()
      ..pixels = WebAreaPixels(
        bytes: Uint8List(8),
        width: 2,
        height: 2,
        stride: 8,
        format: WebAreaPixelFormat.bgra,
      );
    final controller = WebAreaController(config(), platform: platform);
    await pumpEventQueue();

    expect(
      await controller.snapshot().timeout(const Duration(seconds: 5)),
      isNull,
    );
    await controller.dispose();
  });

  // CP1 review, finding 2. Fails if a native error on an area (one the
  // native part already dropped) escapes as an unhandled error: every call
  // here is made the way the app makes it, awaited or not.
  test('a_native_error_is_logged_not_thrown', () async {
    final platform = FakeWebAreaPlatform();
    final controller = WebAreaController(config(), platform: platform);
    await pumpEventQueue();
    platform.failWith = PlatformException(code: 'no_area');

    controller.post('{"to":"page"}');
    controller.shortcuts = const [];
    await controller.reload();
    await controller.focus();
    await controller.setFrame(Rect.zero, visible: true);
    expect(await controller.snapshot(), isNull);
    await pumpEventQueue();

    expect(
      platform.calls.where((call) => !call.startsWith('create')),
      hasLength(6),
    );
    platform.failWith = null;
    await controller.dispose();
  });
}
