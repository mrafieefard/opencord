import 'dart:convert';
import 'dart:io';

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

  // Fails if a field of the note is lost or changed on its way through
  // JSON, the picture goes into the JSON, or a note of another version or
  // with a field of the wrong type is read.
  test('a_note_survives_json', () {
    final note = WebAreaNote(
      engineState: Uint8List.fromList([0, 1, 2, 250, 255]),
      url: 'opencord-plugin://p-abc/web/index.html#spot',
      scrollX: 12,
      scrollY: 500.5,
      session: '[["k","v \u2028 é"]]',
      picture: WebAreaPixels(
        bytes: Uint8List(4),
        width: 1,
        height: 1,
        stride: 4,
        format: WebAreaPixelFormat.bgra,
      ),
    );

    final json = jsonEncode(note.toJson());
    expect(json, isNot(contains('bytes')));
    final back = WebAreaNote.fromJson(jsonDecode(json) as Map<String, Object?>);
    expect(back.engineState, note.engineState);
    expect(back.url, note.url);
    expect((back.scrollX, back.scrollY), (12.0, 500.5));
    expect(back.session, note.session);
    expect(back.picture, isNull);

    const empty = WebAreaNote();
    final none = WebAreaNote.fromJson(
      jsonDecode(jsonEncode(empty.toJson())) as Map<String, Object?>,
    );
    expect(
      (none.engineState, none.url, none.session, none.scrollY),
      (null, null, null, 0.0),
    );
    for (final bad in <Map<String, Object?>>[
      {...note.toJson(), 'v': 2},
      {...note.toJson(), 'sx': '12'},
      {...note.toJson(), 'engine': 7},
      {...note.toJson(), 'session': const <Object?>[]},
      {...note.toJson()}..remove('url'),
    ]) {
      expect(() => WebAreaNote.fromJson(bad), throwsFormatException);
    }
  });

  // Fails if a `sessionStorage` over `webAreaSessionMaxBytes` (counted in
  // UTF-8, not characters) stays in the note, one at the limit is dropped,
  // or the drop isn't logged.
  test('a_big_session_is_left_out_of_the_note', () async {
    final lines = _collectLog();
    final platform = FakeWebAreaPlatform();
    final controller = WebAreaController(config(), platform: platform);
    await pumpEventQueue();
    // `[["k","…"]]` is 10 bytes around the value; `é` is 2 bytes.
    final fits = '[["k","${'é' * ((webAreaSessionMaxBytes - 10) ~/ 2)}"]]';
    expect(utf8.encode(fits).length, webAreaSessionMaxBytes);
    final over = '[["k","${'é' * ((webAreaSessionMaxBytes - 9) ~/ 2 + 1)}"]]';
    expect(over.length, lessThan(webAreaSessionMaxBytes));

    platform.note = WebAreaNote(url: 'u', session: fits);
    expect((await controller.takeNote())!.session, fits);
    platform.note = WebAreaNote(url: 'u', scrollY: 3, session: over);
    final note = (await controller.takeNote())!;
    expect((note.session, note.url, note.scrollY), (null, 'u', 3.0));

    final area = controller.area;
    expect(lines, [
      matches(RegExp('^note $area taken \\d+B \\+\\d+ms\$')),
      'note $area session-dropped ${utf8.encode(over).length}B',
      matches(RegExp('^note $area taken \\d+B \\+\\d+ms\$')),
    ]);
    await controller.dispose();
  });

  // Fails if a note later than `webAreaNoteWait`, a native error, or a
  // note asked of an area not made yet escapes as anything but null, or the
  // picture taken beside it is lost.
  test('a_note_comes_in_time_with_its_picture_or_not_at_all', () async {
    final platform = FakeWebAreaPlatform()
      ..note = const WebAreaNote(url: 'u')
      ..picture = onePixelPng;
    final controller = WebAreaController(config(), platform: platform);
    expect(await controller.takeNote(), isNull);
    await pumpEventQueue();

    final note = (await controller.takeNote())!;
    expect(note.picture?.bytes, onePixelPng);

    platform.snapshotDelay = webAreaNoteWait * 2;
    expect((await controller.takeNote())!.picture, isNull);
    platform.snapshotDelay = Duration.zero;
    platform.noteDelay = webAreaNoteWait + const Duration(milliseconds: 50);
    expect(await controller.takeNote(), isNull);
    platform
      ..noteDelay = Duration.zero
      ..failWith = PlatformException(code: 'no_area');
    expect(await controller.takeNote(), isNull);
    platform.failWith = null;
    await controller.dispose();
    expect(await controller.takeNote(), isNull);
  });

  // Fails if a picture that is late holds the note back past
  // webAreaNotePictureGrace (Windows: a hidden page's picture never comes,
  // and every offload would wait the whole webAreaNoteWait), or if a
  // picture that failed on the native side isn't logged.
  test('a_late_picture_does_not_hold_the_note', () async {
    final printed = <String>[];
    final before = debugPrint;
    debugPrint = (message, {wrapWidth}) => printed.add(message ?? '');
    addTearDown(() => debugPrint = before);
    final platform = FakeWebAreaPlatform()
      ..note = const WebAreaNote(url: 'u')
      ..picture = onePixelPng
      ..snapshotDelay = const Duration(milliseconds: 300);
    final controller = WebAreaController(config(), platform: platform);
    await pumpEventQueue();

    final took = Stopwatch()..start();
    final note = (await controller.takeNote())!;
    expect(took.elapsed, lessThan(const Duration(milliseconds: 200)));
    expect(note.picture, isNull);

    platform
      ..snapshotDelay = Duration.zero
      ..snapshotFailWith = PlatformException(code: 'gone');
    expect((await controller.takeNote())!.url, 'u');
    expect(printed, contains(contains('note picture failed')));
    await controller.dispose();
  });

  // Fails if a page made from a note isn't logged as restored at its first
  // load, or is logged again at a later one, or a fresh page is.
  test('a_restored_page_is_logged_once', () async {
    final lines = _collectLog();
    final platform = FakeWebAreaPlatform();
    final fresh = WebAreaController(config(), platform: platform);
    final base = config();
    final restored = WebAreaController(
      WebAreaConfig(
        storageId: base.storageId,
        origin: base.origin,
        entryUrl: base.entryUrl,
        initScript: base.initScript,
        devTools: false,
        files: base.files,
        restore: const WebAreaNote(url: 'opencord-plugin://p-abc/web/a'),
      ),
      platform: platform,
    );
    await pumpEventQueue();
    platform
      ..load(fresh.area)
      ..load(restored.area)
      ..load(restored.area);
    expect(lines, ['note ${restored.area} restored']);
    await fresh.dispose();
    await restored.dispose();
  });

  // Fails if the app's cap on a note's `sessionStorage` and the core's
  // drift apart: the core would refuse what the app keeps.
  test('the_session_cap_matches_the_core', () {
    final notes = File(
      '../../../crates/opencord-core/src/views/web/notes.rs',
    ).readAsStringSync();
    final found = RegExp(
      r'SESSION_MAX_BYTES: usize = ([\d_]+);',
    ).firstMatch(notes);
    expect(found, isNotNull);
    expect(
      int.parse(found!.group(1)!.replaceAll('_', '')),
      webAreaSessionMaxBytes,
    );
  });
}

/// The package's log lines from now on, until the test ends.
List<String> _collectLog() {
  final lines = <String>[];
  final before = webAreaLogger;
  webAreaLogger = lines.add;
  addTearDown(() => webAreaLogger = before);
  return lines;
}
