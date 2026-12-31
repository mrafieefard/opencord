import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord_web_area/opencord_web_area.dart';

import 'support.dart';

/// Pins the channel protocol the native parts implement (plan Task 3).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('opencord/web_area');
  const codec = StandardMethodCodec();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> sent;

  setUp(() {
    sent = [];
    messenger.setMockMethodCallHandler(channel, (call) async {
      sent.add(call);
      return switch (call.method) {
        'snapshot' => Uint8List.fromList([1, 2]),
        'storageSize' => 1234,
        _ => null,
      };
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  /// The native side calls Dart, as a native part would.
  Future<Object?> fromNative(String method, Map<String, Object?> arguments) {
    final reply = Completer<Object?>();
    messenger.handlePlatformMessage(
      'opencord/web_area',
      codec.encodeMethodCall(MethodCall(method, arguments)),
      (data) =>
          reply.complete(data == null ? null : codec.decodeEnvelope(data)),
    );
    return reply.future;
  }

  // Fails if create's answer isn't read as the native part meant it: no
  // answer (Linux) must stay a floating view, a platform view or texture
  // must reach the controller, and setInteractive and a texture's drop must
  // reach the native part.
  test('create_says_how_the_page_reaches_the_screen', () async {
    final answers = <Object?>[
      null,
      {'surface': 'platformView', 'viewType': 'opencord_web_area/view'},
      {'surface': 'texture', 'textureId': 7},
      {'surface': 'something new'},
    ];
    final surfaces = <WebAreaSurface>[];
    for (final answer in answers) {
      messenger.setMockMethodCallHandler(channel, (call) async {
        sent.add(call);
        return call.method == 'create' ? answer : null;
      });
      final controller = WebAreaController(
        config(),
        platform: ChannelWebAreaPlatform(storageRoot: '/data'),
      );
      await pumpEventQueue();
      surfaces.add(controller.surface.value);
      if (answer == answers[1]) {
        await controller.setInteractive(false);
        expect(sent.last.method, 'setInteractive');
        expect(sent.last.arguments, {
          'area': controller.area,
          'interactive': false,
        });
      }
      if (answer == answers[2]) {
        controller.drop(const Offset(3, 4), ['C:\\a.png']);
        await pumpEventQueue();
        expect(sent.last.method, 'drop');
        expect(sent.last.arguments, {
          'area': controller.area,
          'x': 3.0,
          'y': 4.0,
          'paths': ['C:\\a.png'],
        });
      }
    }
    expect(surfaces[0], isA<WebAreaFloating>());
    expect(
      (surfaces[1] as WebAreaPlatformView).viewType,
      'opencord_web_area/view',
    );
    expect((surfaces[2] as WebAreaTexture).textureId, 7);
    expect(surfaces[3], isA<WebAreaFloating>());
  });

  // Fails if a file dropped on a page whose native part takes none (Linux
  // answers `drop` as not implemented) leaves an unhandled error: the drop
  // does nothing, and the page goes on.
  test('a_drop_where_pages_take_no_files_does_nothing', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      sent.add(call);
      return switch (call.method) {
        'create' => {'surface': 'texture', 'textureId': 7},
        'drop' => throw MissingPluginException(),
        _ => null,
      };
    });
    final controller = WebAreaController(
      config(),
      platform: ChannelWebAreaPlatform(storageRoot: '/data'),
    );
    await pumpEventQueue();
    controller.drop(const Offset(3, 4), ['/a.png']);
    await pumpEventQueue();
    expect(sent.last.method, 'drop');
    controller.post('{"a":1}');
    await pumpEventQueue();
    expect(sent.last.method, 'post');
  });

  test('Dart to native: every method and its arguments', () async {
    final platform = ChannelWebAreaPlatform(storageRoot: '/data/web-apps');
    final controller = WebAreaController(
      config(devTools: true),
      platform: platform,
    );
    await pumpEventQueue();
    final area = controller.area;
    expect(sent.single.method, 'create');
    expect(sent.single.arguments, {
      'area': area,
      'storageId': 'p-abc',
      'storageRoot': '/data/web-apps',
      'origin': 'opencord-plugin://p-abc',
      'entryUrl': 'opencord-plugin://p-abc/web/index.html',
      'initScript': 'window.opencord = {};',
      'devTools': true,
      'shortcuts': <Object?>[],
    });

    sent.clear();
    await controller.setFrame(
      const Rect.fromLTWH(10, 20, 300, 200),
      visible: true,
    );
    controller.post('{"a":1}');
    await pumpEventQueue();
    await controller.reload();
    await controller.focus();
    await platform.snapshot(area);
    controller.shortcuts = [
      const SingleActivator(
        LogicalKeyboardKey.keyK,
        control: true,
        shift: true,
      ),
    ];
    await pumpEventQueue();
    WebAreaPlatform.instance = platform;
    expect(await WebAreaPlatform.storageSize('p-abc'), 1234);
    await WebAreaPlatform.clearStorage('p-abc');
    await controller.dispose();

    expect(sent.map((call) => [call.method, call.arguments]), [
      [
        'setFrame',
        {
          'area': area,
          'x': 10.0,
          'y': 20.0,
          'width': 300.0,
          'height': 200.0,
          'visible': true,
          'clipX': 10.0,
          'clipY': 20.0,
          'clipWidth': 300.0,
          'clipHeight': 200.0,
          'topRadius': 0.0,
          'bottomRadius': 0.0,
          'interactive': true,
        },
      ],
      [
        'post',
        {'area': area, 'json': '{"a":1}'},
      ],
      [
        'reload',
        {'area': area},
      ],
      [
        'focus',
        {'area': area},
      ],
      [
        'snapshot',
        {'area': area},
      ],
      [
        'setShortcuts',
        {
          'area': area,
          'shortcuts': [
            {
              'key': LogicalKeyboardKey.keyK.keyId,
              'control': true,
              'shift': true,
              'alt': false,
              'meta': false,
            },
          ],
        },
      ],
      [
        'storageSize',
        {'storageId': 'p-abc', 'storageRoot': '/data/web-apps'},
      ],
      [
        'clearStorage',
        {'storageId': 'p-abc', 'storageRoot': '/data/web-apps'},
      ],
      [
        'dispose',
        {'area': area},
      ],
    ]);
  });

  test('native to Dart: every call reaches the controller', () async {
    final files = EchoFiles();
    final platform = ChannelWebAreaPlatform(storageRoot: '/data/web-apps');
    final controller = WebAreaController(
      config(files: files),
      platform: platform,
    );
    final messages = <WebAreaMessage>[];
    final events = <WebAreaEvent>[];
    controller.messagesWithPress.listen(messages.add);
    controller.events.listen((event) {
      events.add(event);
      if (event is WebAreaDialog) {
        event.request.answer(ok: true, text: 'Ada');
      }
      if (event is WebAreaChooseFiles) event.request.answer(['/tmp/a.png']);
    });
    controller.shortcuts = [const SingleActivator(LogicalKeyboardKey.keyK)];
    await pumpEventQueue();
    final area = controller.area;

    final fetched = await fromNative('fetch', {
      'area': area,
      'url': 'opencord-plugin://p-abc/web/index.html',
    });
    expect(fetched, {
      'status': 200,
      'headers': {'content-type': 'text/html'},
      'body': Uint8List.fromList(
        'opencord-plugin://p-abc/web/index.html'.codeUnits,
      ),
    });
    expect(
      await fromNative('dialog', {
        'area': area,
        'kind': 'prompt',
        'message': 'Name?',
        'defaultText': 'x',
      }),
      {'ok': true, 'text': 'Ada'},
    );
    expect(
      await fromNative('chooseFiles', {
        'area': area,
        'accept': ['image/*'],
        'multiple': false,
      }),
      {
        'paths': ['/tmp/a.png'],
      },
    );
    await fromNative('loaded', {'area': area});
    await fromNative('openLink', {
      'area': area,
      'url': 'https://example.com',
      'sincePressMs': 12,
    });
    await fromNative('message', {
      'area': area,
      'json': '{"b":2}',
      'sincePressMs': null,
    });
    await fromNative('loadFailed', {'area': area, 'message': 'nope'});
    await fromNative('processGone', {'area': area});
    await fromNative('navigationBlocked', {
      'area': area,
      'url': 'file:///etc/passwd',
    });
    await fromNative('focus', {'area': area, 'focused': true});
    await fromNative('shortcut', {'area': area, 'index': 0});

    expect(messages.single.json, '{"b":2}');
    expect(messages.single.sincePressMs, isNull);
    expect(events.map((event) => event.runtimeType), [
      WebAreaDialog,
      WebAreaChooseFiles,
      WebAreaLoaded,
      WebAreaOpenLink,
      WebAreaLoadFailed,
      WebAreaGone,
      WebAreaNavigationBlocked,
      WebAreaFocus,
      WebAreaShortcut,
    ]);
    expect((events[3] as WebAreaOpenLink).sincePressMs, 12);
    expect((events[6] as WebAreaNavigationBlocked).url, 'file:///etc/passwd');
    await controller.dispose();
  });

  test('a file answer names the file, not its bytes', () async {
    final platform = ChannelWebAreaPlatform(storageRoot: '/data/web-apps');
    final controller = WebAreaController(
      config(files: _FileOnly()),
      platform: platform,
    );
    await pumpEventQueue();
    expect(await fromNative('fetch', {'area': controller.area, 'url': 'u'}), {
      'status': 200,
      'headers': <String, String>{},
      'file': '/cache/big.mp4',
    });
    await controller.dispose();
  });

  // Fails if the request's `Range` (which the native parts pass as
  // `range`) isn't answered with a piece, or a big file comes whole.
  test('a file is answered by the request\'s range', () async {
    final dir = Directory.systemTemp.createTempSync('channel-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final big = File('${dir.path}/big.bin')
      ..writeAsBytesSync(Uint8List(webAreaWholeFileBytes + 1));
    final platform = ChannelWebAreaPlatform(storageRoot: '/data/web-apps');
    final controller = WebAreaController(
      config(files: _FileOnly(big.path)),
      platform: platform,
    );
    await pumpEventQueue();
    final area = controller.area;
    final whole = await fromNative('fetch', {'area': area, 'url': 'u'});
    expect(whole, {
      'status': 416,
      'headers': {
        'Accept-Ranges': 'bytes',
        'Content-Range': 'bytes */${webAreaWholeFileBytes + 1}',
      },
      'body': Uint8List(0),
    });
    final piece =
        await fromNative('fetch', {
              'area': area,
              'url': 'u',
              'range': 'bytes=0-',
            })
            as Map<Object?, Object?>;
    expect(piece['status'], 206);
    expect(piece['body'], isNull);
    expect(piece['file'], big.path);
    expect(piece['offset'], 0);
    expect(piece['length'], webAreaPieceBytes);
    expect(
      (piece['headers'] as Map)['Content-Range'],
      'bytes 0-${webAreaPieceBytes - 1}/${webAreaWholeFileBytes + 1}',
    );
    await controller.dispose();
  });

  // Fails if a media element's request (`media`, which the Linux part sets)
  // is cut to one piece like a script's.
  test('a media element\'s request is not cut to a piece', () async {
    final dir = Directory.systemTemp.createTempSync('channel-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final song = File('${dir.path}/song.wav')
      ..writeAsBytesSync(Uint8List(webAreaPieceBytes + 5));
    final controller = WebAreaController(
      config(files: _FileOnly(song.path)),
      platform: ChannelWebAreaPlatform(storageRoot: '/data/web-apps'),
    );
    await pumpEventQueue();
    final rest =
        await fromNative('fetch', {
              'area': controller.area,
              'url': 'u',
              'range': 'bytes=1-',
              'media': true,
            })
            as Map<Object?, Object?>;
    expect(rest['status'], 206);
    expect(rest['offset'], 1);
    expect(rest['length'], webAreaPieceBytes + 4);
    await controller.dispose();
  });

  // Fails if `ChannelWebAreaPlatform.snapshot` doesn't read Linux's map of
  // raw pixels, takes a PNG for anything but a PNG, or passes on a map whose
  // fields aren't what the native part sends.
  test('a_linux_picture_map_is_read', () async {
    final bgra = Uint8List.fromList(List.filled(16, 9));
    Object? reply;
    messenger.setMockMethodCallHandler(channel, (call) async => reply);
    final platform = ChannelWebAreaPlatform(storageRoot: '/d');

    reply = {'bgra': bgra, 'width': 2, 'height': 2, 'stride': 8};
    final pixels = (await platform.snapshot(1))!;
    expect(pixels.format, WebAreaPixelFormat.bgra);
    expect((pixels.width, pixels.height, pixels.stride), (2, 2, 8));
    expect(pixels.bytes, bgra);

    // Windows and macOS send a PNG.
    reply = Uint8List.fromList([1, 2]);
    final png = (await platform.snapshot(1))!;
    expect(png.format, WebAreaPixelFormat.png);
    expect(png.bytes, [1, 2]);

    reply = {'bgra': bgra, 'width': '2', 'height': 2, 'stride': 8};
    expect(await platform.snapshot(1), isNull);
    reply = null;
    expect(await platform.snapshot(1), isNull);
  });

  // Fails if `takeNote`'s answer isn't read the way each native part sends
  // it (the script's JSON as `page`; on Windows inside the DevTools answer
  // as `cdp`), or an answer in another form gives anything but no note, or
  // an unreadable page part loses the rest of the note.
  test('a_note_is_read_from_each_engine', () async {
    Object? reply;
    messenger.setMockMethodCallHandler(channel, (call) async => reply);
    final platform = ChannelWebAreaPlatform(storageRoot: '/d');
    const page = '{"sx":0,"sy":500,"session":"[[\\"k\\",\\"v\\"]]"}';

    reply = {
      'state': Uint8List.fromList([1, 2]),
      'url': 'opencord-plugin://p/a',
      'page': page,
    };
    var note = (await platform.takeNote(1))!;
    expect(note.engineState, [1, 2]);
    expect(note.url, 'opencord-plugin://p/a');
    expect((note.scrollX, note.scrollY), (0.0, 500.0));
    expect(note.session, '[["k","v"]]');

    reply = {
      'state': null,
      'url': 'opencord-plugin://p/b',
      'cdp': jsonEncode({
        'result': {'type': 'string', 'value': page},
      }),
    };
    note = (await platform.takeNote(1))!;
    expect((note.engineState, note.url), (null, 'opencord-plugin://p/b'));
    expect((note.scrollY, note.session), (500.0, '[["k","v"]]'));

    reply = {'state': null, 'url': 'u', 'page': 'not json'};
    note = (await platform.takeNote(1))!;
    expect((note.url, note.scrollY, note.session), ('u', 0.0, null));

    for (final other in [
      null,
      Uint8List(2),
      {'state': 'x', 'url': 'u', 'page': page},
      {'url': 'u', 'page': page},
    ]) {
      reply = other;
      expect(await platform.takeNote(1), isNull, reason: '$other');
    }
  });

  // Fails if `create` leaves out a note to restore from, or sends one's
  // parts under other names; a fresh page sends none of them (the first
  // test).
  test('a_restore_goes_with_create', () async {
    final platform = ChannelWebAreaPlatform(storageRoot: '/d');
    final base = config();
    final controller = WebAreaController(
      WebAreaConfig(
        storageId: base.storageId,
        origin: base.origin,
        entryUrl: base.entryUrl,
        initScript: base.initScript,
        devTools: false,
        files: base.files,
        restore: WebAreaNote(
          engineState: Uint8List.fromList([3]),
          url: 'opencord-plugin://p-abc/web/a',
          scrollX: 1,
          scrollY: 2,
          session: 'not sent',
        ),
      ),
      platform: platform,
    );
    await pumpEventQueue();
    final arguments = sent.single.arguments as Map<Object?, Object?>;
    expect(arguments['restoreState'], [3]);
    expect(arguments['restoreUrl'], 'opencord-plugin://p-abc/web/a');
    expect(
      (arguments['restoreScrollX'], arguments['restoreScrollY']),
      (1.0, 2.0),
    );
    expect(arguments.values, isNot(contains('not sent')));
    await controller.dispose();
  });

  test('a missing WebView2 reports webview2Missing', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(code: 'webview2_missing');
    });
    final controller = WebAreaController(
      config(),
      platform: ChannelWebAreaPlatform(storageRoot: '/d'),
    );
    await pumpEventQueue();
    expect(controller.availability.value, WebAreaAvailability.webview2Missing);
    await controller.dispose();
  });

  /// Answers `insideStatus` with [status] (or fails with [error]), counting
  /// the questions; the rest as [setUp] does.
  List<MethodCall> answerStatus({Object? status, Object? error}) {
    final asked = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      sent.add(call);
      if (call.method != 'insideStatus') return null;
      asked.add(call);
      if (error != null) throw error;
      return status;
    });
    return asked;
  }

  // Mutation: drop the `drawInsideFlutter` check in `create` → it asks for
  // the status and sends `inside`. With the switch off, today's argument
  // map must go to the native part unchanged.
  test('create_says_nothing_about_inside_when_the_switch_is_off', () async {
    final asked = answerStatus(status: {'available': true, 'reason': null});
    final controller = WebAreaController(
      config(),
      platform: ChannelWebAreaPlatform(storageRoot: '/d'),
    );
    await pumpEventQueue();
    expect(asked, isEmpty);
    final create = sent.singleWhere((call) => call.method == 'create');
    expect((create.arguments as Map).containsKey('inside'), isFalse);
    await controller.dispose();
  });

  // Mutation: drop the `available` check → `inside` goes with a status
  // that says no; or drop the `??=` that keeps the status → it is asked on
  // each `create`.
  test('create_asks_for_inside_only_when_it_is_usable', () async {
    var asked = answerStatus(status: {'available': true, 'reason': null});
    final usable = ChannelWebAreaPlatform(storageRoot: '/d')
      ..drawInsideFlutter = true;
    final first = WebAreaController(config(), platform: usable);
    final second = WebAreaController(config(), platform: usable);
    await pumpEventQueue();
    expect(asked, hasLength(1));
    final creates = sent.where((call) => call.method == 'create').toList();
    expect(creates, hasLength(2));
    for (final create in creates) {
      expect((create.arguments as Map)['inside'], isTrue);
    }
    expect((await usable.insideStatus()).available, isTrue);
    expect(asked, hasLength(1));
    await first.dispose();
    await second.dispose();

    sent.clear();
    const why = "X11 sessions aren't supported yet.";
    asked = answerStatus(status: {'available': false, 'reason': why});
    final unusable = ChannelWebAreaPlatform(storageRoot: '/d')
      ..drawInsideFlutter = true;
    final third = WebAreaController(config(), platform: unusable);
    await pumpEventQueue();
    expect(asked, hasLength(1));
    final create = sent.singleWhere((call) => call.method == 'create');
    expect((create.arguments as Map).containsKey('inside'), isFalse);
    expect(third.availability.value, WebAreaAvailability.ready);
    final status = await unusable.insideStatus();
    expect(status.available, isFalse);
    expect(status.reason, why);
    await third.dispose();
  });

  // Mutation: drop the `insideStatus` case in `_handle` (the status kept
  // as first answered) → the settings row goes on saying "usable" after the
  // page compositor failed to start in this run. Fails if a status the
  // native part changes isn't what the next question gets, without asking
  // the native part again, or if the next page still asks for `inside`.
  test('a_status_the_native_part_changes_is_the_next_answer', () async {
    final asked = answerStatus(status: {'available': true, 'reason': null});
    final platform = ChannelWebAreaPlatform(storageRoot: '/d')
      ..drawInsideFlutter = true;
    expect((await platform.insideStatus()).available, isTrue);
    const why = "the page compositor couldn't start.";
    await fromNative('insideStatus', {'available': false, 'reason': why});
    final status = await platform.insideStatus();
    expect(status.available, isFalse);
    expect(status.reason, why);
    expect(asked, hasLength(1));
    final controller = WebAreaController(config(), platform: platform);
    await pumpEventQueue();
    final create = sent.singleWhere((call) => call.method == 'create');
    expect((create.arguments as Map).containsKey('inside'), isFalse);
    await controller.dispose();
  });

  /// The package's log lines from now to the test's end.
  List<String> logLines() {
    final lines = <String>[];
    final before = webAreaLogger;
    webAreaLogger = lines.add;
    addTearDown(() => webAreaLogger = before);
    return lines;
  }

  // Mutation: drop `create`'s line, or the flag that keeps it to one → no
  // line, or one per page. Fails if a run with the switch on, whose pages
  // can't be drawn inside, doesn't say why in the log exactly once, or a run
  // with it off says anything.
  test('the_log_says_once_why_pages_float_with_the_switch_on', () async {
    const why = "this build of Opencord doesn't include it.";
    final lines = logLines();
    answerStatus(status: {'available': false, 'reason': why});
    final platform = ChannelWebAreaPlatform(storageRoot: '/d');
    final off = WebAreaController(config(), platform: platform);
    await pumpEventQueue();
    expect(lines, isEmpty);

    platform.drawInsideFlutter = true;
    final first = WebAreaController(config(), platform: platform);
    await pumpEventQueue();
    final second = WebAreaController(config(), platform: platform);
    await pumpEventQueue();
    expect(lines, ['the switch is on, but plugin pages float: $why']);
    await off.dispose();
    await first.dispose();
    await second.dispose();
  });

  // Mutation: print the status's reason as it is → "null". Fails if a status
  // without a reason leaves the line without words.
  test('a_status_without_a_reason_is_logged_in_words', () async {
    final lines = logLines();
    answerStatus(error: MissingPluginException('insideStatus'));
    final controller = WebAreaController(
      config(),
      platform: ChannelWebAreaPlatform(storageRoot: '/d')
        ..drawInsideFlutter = true,
    );
    await pumpEventQueue();
    expect(lines, [
      'the switch is on, but plugin pages float: no reason was given.',
    ]);
    await controller.dispose();
  });

  // Mutation: drop the flag set where the native part says the status
  // changed → a second line, after its own. Fails if a compositor that fails
  // to start, which the native part logs with more detail, is told twice.
  test('a_failure_the_native_part_logged_isnt_logged_again', () async {
    final lines = logLines();
    answerStatus(status: {'available': true, 'reason': null});
    final platform = ChannelWebAreaPlatform(storageRoot: '/d')
      ..drawInsideFlutter = true;
    final first = WebAreaController(config(), platform: platform);
    await pumpEventQueue();
    await fromNative('insideStatus', {
      'available': false,
      'reason': "the page compositor couldn't start.",
    });
    final second = WebAreaController(config(), platform: platform);
    await pumpEventQueue();
    expect(lines, isEmpty);
    await first.dispose();
    await second.dispose();
  });

  // Mutation: read a status with a reason as one that says no (`available:
  // false`, or `create` asking for `inside` only without a reason) → the
  // other plugins' pages float too. Fails if a plugin whose page helper
  // failed takes the choice from the plugins opened after it, or if the
  // settings row isn't told why its pages float.
  test('a_plugin_that_fell_back_leaves_the_others_inside', () async {
    final lines = logLines();
    final asked = answerStatus(status: {'available': true, 'reason': null});
    final platform = ChannelWebAreaPlatform(storageRoot: '/d')
      ..drawInsideFlutter = true;
    expect((await platform.insideStatus()).reason, isNull);
    const why = 'the page helper failed.';
    await fromNative('insideStatus', {'available': true, 'reason': why});
    final status = await platform.insideStatus();
    expect(status.available, isTrue);
    expect(status.reason, why);
    expect(asked, hasLength(1));
    final controller = WebAreaController(config(), platform: platform);
    await pumpEventQueue();
    final create = sent.singleWhere((call) => call.method == 'create');
    expect((create.arguments as Map)['inside'], isTrue);
    expect(lines, isEmpty);
    await controller.dispose();
  });

  // Mutation: let the exception out of `insideStatus` → a native part
  // that can't answer it (Windows, macOS) keeps the page from opening. The
  // page must open as today, and the status say no.
  test('a_status_nobody_answers_opens_the_page_as_today', () async {
    answerStatus(error: MissingPluginException('insideStatus'));
    final platform = ChannelWebAreaPlatform(storageRoot: '/d')
      ..drawInsideFlutter = true;
    final controller = WebAreaController(config(), platform: platform);
    await pumpEventQueue();
    final create = sent.singleWhere((call) => call.method == 'create');
    expect((create.arguments as Map).containsKey('inside'), isFalse);
    expect(controller.availability.value, WebAreaAvailability.ready);
    expect((await platform.insideStatus()).available, isFalse);
    await controller.dispose();
  });

  // Mutation: drop the platform dispose in `_create`'s disposed branch → a
  // page closed while its first `create` waits for the status keeps the
  // native view that is then made: it must be ended.
  test('a_page_closed_while_its_status_is_asked_leaves_no_view', () async {
    final status = Completer<Object?>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      sent.add(call);
      if (call.method == 'insideStatus') return status.future;
      return null;
    });
    final controller = WebAreaController(
      config(),
      platform: ChannelWebAreaPlatform(storageRoot: '/d')
        ..drawInsideFlutter = true,
    );
    await pumpEventQueue();
    final closed = controller.dispose();
    status.complete({'available': true, 'reason': null});
    await closed;
    final methods = sent.map((call) => call.method).toList();
    expect(methods, ['insideStatus', 'create', 'dispose']);
    expect(sent.last.arguments, {'area': controller.area});
  });

  // Mutation: drop the Linux check in `blur` → Windows and macOS, whose
  // native parts move the keyboard themselves, are sent a call they don't
  // know.
  test('blur_is_sent_on_linux_only', () async {
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final platform = ChannelWebAreaPlatform(storageRoot: '/d');
    for (final other in [TargetPlatform.windows, TargetPlatform.macOS]) {
      debugDefaultTargetPlatformOverride = other;
      await platform.blur(3);
    }
    expect(sent, isEmpty);
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    await platform.blur(3);
    expect(sent.single.method, 'blur');
    expect(sent.single.arguments, {'area': 3});
  });

  // Mutation: drop the `popups` case in the channel's handler (or the
  // controller's `popups` value) → a texture page's `<select>` list, drawn
  // by the compositor as its own texture, never reaches the widget.
  testWidgets('a_texture_pages_popups_reach_the_widget', (tester) async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      sent.add(call);
      return call.method == 'create'
          ? {'surface': 'texture', 'textureId': 7}
          : null;
    });
    final controller = WebAreaController(
      config(),
      platform: ChannelWebAreaPlatform(storageRoot: '/d'),
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 200,
            height: 100,
            child: WebArea(controller: controller),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(controller.surface.value, isA<WebAreaTexture>());
    await tester.runAsync(
      () => fromNative('popups', {
        'area': controller.area,
        'popups': [
          {'textureId': 9, 'x': 10, 'y': 20, 'width': 80, 'height': 60},
        ],
      }),
    );
    await tester.pump();
    expect(controller.popups.value.single.textureId, 9);
    expect(
      controller.popups.value.single.rect,
      const Rect.fromLTWH(10, 20, 80, 60),
    );
    final popup = find.byWidgetPredicate(
      (w) => w is Texture && w.textureId == 9,
    );
    expect(popup, findsOneWidget);
    expect(tester.getRect(popup), const Rect.fromLTWH(10, 20, 80, 60));
    expect(
      find.byWidgetPredicate((w) => w is Texture && w.textureId == 7),
      findsOneWidget,
    );

    // Closed: the list goes.
    await tester.runAsync(
      () => fromNative('popups', {'area': controller.area, 'popups': []}),
    );
    await tester.pump();
    expect(popup, findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(controller.dispose);
  });

  // Mutation: drop the `surface` case in the channel's handler (or the
  // WebArea's fresh setFrame for a page that came back floating, its
  // `_reported` kept) → a page whose helper failed before it drew, made
  // again as a floating view, stays a dead texture, or floats unplaced.
  testWidgets('a_page_that_comes_back_floating_is_placed_again', (
    tester,
  ) async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      sent.add(call);
      return call.method == 'create'
          ? {'surface': 'texture', 'textureId': 7}
          : null;
    });
    final controller = WebAreaController(
      config(),
      platform: ChannelWebAreaPlatform(storageRoot: '/d'),
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 200,
            height: 100,
            child: WebArea(controller: controller),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(controller.surface.value, isA<WebAreaTexture>());
    await tester.runAsync(
      () => fromNative('popups', {
        'area': controller.area,
        'popups': [
          {'textureId': 9, 'x': 10, 'y': 20, 'width': 80, 'height': 60},
        ],
      }),
    );
    await tester.pump();
    sent.clear();

    await tester.runAsync(
      () => fromNative('surface', {
        'area': controller.area,
        'surface': 'floating',
      }),
    );
    await tester.pump();
    await tester.pump();
    expect(controller.surface.value, isA<WebAreaFloating>());
    expect(controller.popups.value, isEmpty);
    expect(find.byType(Texture), findsNothing);
    final frames = sent.where((c) => c.method == 'setFrame').toList();
    expect(frames, isNotEmpty, reason: 'the floating view was never placed');
    final last = frames.last.arguments as Map;
    expect(last['area'], controller.area);
    expect(last['visible'], isTrue);
    expect((last['width'], last['height']), (200.0, 100.0));
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(controller.dispose);
  });
}

class _FileOnly implements WebAreaFiles {
  _FileOnly([this.path = '/cache/big.mp4']);

  final String path;

  @override
  Future<WebAreaResponse> fetch(String url) async =>
      WebAreaResponse.file(status: 200, headers: const {}, path: path);
}
