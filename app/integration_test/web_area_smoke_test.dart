import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:opencord_web_area/opencord_web_area.dart';

// The web area on every desktop (web apps plan Tasks 5-7, Step 0): one
// page with its policy header, a message each way, and the init script
// running first in every frame, so the bridge's WebRTC lock holds. CI runs
// it on Linux (Xvfb), Windows and macOS.

const _policy =
    "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; "
    "img-src 'self' data:; connect-src 'self'; frame-src 'self'; "
    "object-src 'none'; base-uri 'none'; form-action 'none'";

// What the app sends with a plugin's page (core's `views/web/policy.rs`).
const _appPolicy =
    "default-src 'none'; script-src 'self' https: 'wasm-unsafe-eval'; "
    "style-src 'self' 'unsafe-inline' https:; "
    "img-src 'self' data: blob: https:; media-src 'self' data: blob: https:; "
    "font-src 'self' data: https:; connect-src 'self' https: wss:; "
    "worker-src 'self'; frame-src https:; child-src 'none'; "
    "object-src 'none'; form-action 'none'; base-uri 'none'; "
    "manifest-src 'none'; frame-ancestors 'none'";

// Stands in for the bridge: its way out on each engine, and the lock.
const _initScript = '''
(function () {
  var post = window.webkit && window.webkit.messageHandlers &&
      window.webkit.messageHandlers.opencord
    ? function (s) { window.webkit.messageHandlers.opencord.postMessage(s); }
    : function (s) { window.chrome.webview.postMessage(s); };
  window.ocPost = function (m) { post(JSON.stringify(m)); };
  window.__opencordReceive = function (m) {
    window.ocPost({t: 'echo', got: m});
  };
  delete window.RTCPeerConnection;
  delete window.webkitRTCPeerConnection;
  window.ocLocked = true;
})();
''';

class _Files implements WebAreaFiles {
  _Files(
    this.origin, {
    this.files = _page,
    this.policy = _policy,
    this.hold,
    this.session,
  });

  final String origin;
  final Map<String, String> files;
  final String policy;

  /// What `/_opencord/session` answers, once, as the core does; after that
  /// it's a 404.
  String? session;

  /// What answers to `/held` wait for.
  final Future<void>? hold;
  var held = 0;

  static const _page = {
    '/index.html':
        '<!doctype html><html><head><meta charset="utf-8">'
        '<script>window.inlineRan = true;</script>'
        '<script src="app.js"></script></head>'
        '<body><iframe src="frame.html"></iframe></body></html>',
    '/frame.html':
        '<!doctype html><html><head><script src="frame.js"></script>'
        '</head></html>',
    '/frame.js':
        "parent.postMessage({rtc: typeof RTCPeerConnection, "
        "locked: window.ocLocked === true}, '*');",
    '/app.js': '''
      var frame = null;
      window.addEventListener('message', function (e) {
        frame = e.data;
        report();
      });
      var loaded = false;
      window.addEventListener('DOMContentLoaded', function () {
        loaded = true;
        report();
      });
      function report() {
        if (!loaded || frame === null) return;
        ocPost({
          t: 'ran',
          inline: window.inlineRan === true,
          rtc: typeof RTCPeerConnection,
          frameRtc: frame.rtc,
          frameLocked: frame.locked
        });
      }
    ''',
  };

  @override
  Future<WebAreaResponse> fetch(String url) async {
    var path = url.startsWith(origin) ? url.substring(origin.length) : '';
    // As the core reads it (`views/web/origin.rs`): WebKit asks for a page
    // loaded back from its history with the address's `#fragment`.
    path = path.split('#').first.split('?').first;
    if (path == '/held') {
      held++;
      await hold;
    }
    if (path == '/_opencord/session') {
      final pairs = session;
      session = null;
      return WebAreaResponse.bytes(
        status: pairs == null ? 404 : 200,
        headers: {
          'Content-Security-Policy': policy,
          'X-Content-Type-Options': 'nosniff',
          'Content-Type': 'application/json; charset=utf-8',
        },
        bytes: Uint8List.fromList(utf8.encode(pairs ?? '')),
      );
    }
    final text = files[path];
    final type = path.endsWith('.js')
        ? 'text/javascript; charset=utf-8'
        : 'text/html; charset=utf-8';
    return WebAreaResponse.bytes(
      status: text == null ? 404 : 200,
      headers: {
        'Content-Security-Policy': policy,
        'X-Content-Type-Options': 'nosniff',
        'Content-Type': type,
      },
      bytes: Uint8List.fromList(utf8.encode(text ?? '')),
    );
  }
}

/// `--dart-define=WEB_AREA_ENGINE=compositor`: pages are asked to be drawn
/// inside Flutter (Linux: through the app's compositor; run with
/// `OC_WEB_FORCE_COMPOSITOR=1` under Xvfb), and the texture tests assert
/// they are, so a silent fall back to a floating view fails them.
const _inside = String.fromEnvironment('WEB_AREA_ENGINE') == 'compositor';

/// Whether this run draws pages into Flutter textures: Windows always, and
/// Linux with the compositor.
final _textures = Platform.isWindows || (Platform.isLinux && _inside);

/// The surface the run asked for, on Linux: a texture with the define (a
/// page that silently fell back to a floating view fails), a floating view
/// without it.
void _expectSurface(WebAreaController controller) {
  if (!Platform.isLinux) return;
  expect(
    controller.surface.value,
    _inside ? isA<WebAreaTexture>() : isA<WebAreaFloating>(),
    reason: _inside ? 'the page fell back to floating' : null,
  );
}

const _host =
    '<!doctype html><html><head><script src="app.js"></script>'
    '</head><body></body></html>';

/// A platform with storage of its own, deleted when the test ends.
void _freshPlatform() {
  final root = Directory.systemTemp.createTempSync('web-area-smoke-');
  addTearDown(() {
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException {
      // The engine may still hold its files for a moment.
    }
  });
  WebAreaPlatform.instance = ChannelWebAreaPlatform(storageRoot: root.path)
    ..drawInsideFlutter = _inside;
}

WebAreaController _controller(
  String id,
  _Files files, {
  String initScript = _initScript,
  WebAreaNote? restore,
}) => WebAreaController(
  WebAreaConfig(
    storageId: id,
    origin: files.origin,
    entryUrl: '${files.origin}/index.html',
    initScript: initScript,
    devTools: false,
    files: files,
    restore: restore,
  ),
);

/// Each message the page sends, decoded.
List<Map<String, Object?>> _heard(WebAreaController controller) {
  final heard = <Map<String, Object?>>[];
  controller.messages.listen(
    (json) => heard.add(jsonDecode(json) as Map<String, Object?>),
  );
  return heard;
}

/// The page, kept by a tab, goes hidden (its area unmounts), and its note
/// is taken.
Future<WebAreaNote> _hideAndNote(
  WidgetTester tester,
  WebAreaController controller,
) async {
  await tester.pumpWidget(const SizedBox());
  final note = await tester.runAsync(controller.takeNote);
  expect(note, isNotNull, reason: 'no note within $webAreaNoteWait');
  // Which engines give a picture of a hidden page, for the CI logs.
  debugPrint('note picture: ${note!.picture != null}');
  return note;
}

/// The core's start script for a page (`views/web/bridge.rs`): the real
/// `bridge.js`, called with the start settings. The script comes from
/// `--dart-define=OC_BRIDGE_JS_B64=<the file in base64>` (macOS: the app's
/// sandbox reads no file of the repository), or else from the repository's
/// file.
String _bridgeScript(Map<String, Object?> settings) {
  const passed = String.fromEnvironment('OC_BRIDGE_JS_B64');
  var bridge = passed.isEmpty ? '' : utf8.decode(base64Decode(passed));
  if (bridge.isEmpty) {
    for (var dir = Directory.current; ; dir = dir.parent) {
      final file = File('${dir.path}/crates/opencord-plugins/web/bridge.js');
      if (file.existsSync()) {
        bridge = file.readAsStringSync();
        break;
      }
      if (dir.parent.path == dir.path) {
        fail('bridge.js not found above ${Directory.current.path}');
      }
    }
  }
  return '${bridge.trimRight()}(${jsonEncode(settings)});\n';
}

/// A tall page with a text field. The first time it loads it moves to
/// `#spot`, scrolls to 500 and types into the field; it writes its
/// `sessionStorage` only as it goes hidden. Any message from the app makes
/// it report where it is.
const _notedPage = {
  '/index.html':
      '<!doctype html><html><head><meta charset="utf-8">'
      '<script src="app.js"></script></head><body style="margin:0">'
      '<input id="name"><div style="height:3000px"></div></body></html>',
  '/app.js': '''
    document.addEventListener('visibilitychange', function () {
      if (document.visibilityState === 'hidden') {
        sessionStorage.setItem('saved', 'on hiding');
      }
    });
    window.__opencordReceive = function () {
      ocPost({
        t: 'report',
        hash: location.hash,
        y: Math.round(scrollY),
        typed: document.getElementById('name').value
      });
    };
    addEventListener('load', function () {
      if (location.hash !== '#spot') {
        history.replaceState(null, '', '#spot');
        document.getElementById('name').value = 'typed';
        scrollTo(0, 500);
      }
      requestAnimationFrame(function () { ocPost({t: 'ready'}); });
    });
  ''',
};

Future<void> _show(WidgetTester tester, WebAreaController controller) =>
    tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            width: 400,
            height: 300,
            child: WebArea(key: ObjectKey(controller), controller: controller),
          ),
        ),
      ),
    );

Future<void> _pumpFor(WidgetTester tester, Duration time) async {
  final end = DateTime.now().add(time);
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _until(
  WidgetTester tester,
  String what,
  bool Function() done,
) async {
  final end = DateTime.now().add(const Duration(seconds: 30));
  while (!done()) {
    if (DateTime.now().isAfter(end)) fail('timed out waiting for $what');
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// A white page with a red 100×100 square at its top left, which says
/// where a press landed.
const _redCorner = {
  '/index.html':
      '<!doctype html><html><head><style>'
      'html,body{margin:0;height:100%;background:#fff}'
      '#red{position:absolute;left:0;top:0;width:100px;'
      'height:100px;background:#f00}'
      '</style><script src="app.js"></script></head>'
      '<body><div id="red"></div></body></html>',
  '/app.js': '''
    addEventListener('pointerdown', function (e) {
      ocPost({t: 'press', x: e.clientX, y: e.clientY});
    });
    addEventListener('load', function () {
      requestAnimationFrame(function () { ocPost({t: 'ready'}); });
    });
  ''',
};

/// The package's log lines, kept for a failure's message.
List<String> _logInto() {
  _freshPlatform();
  final logged = <String>[];
  final before = webAreaLogger;
  webAreaLogger = (line) {
    logged.add(line);
    before(line);
  };
  addTearDown(() => webAreaLogger = before);
  return logged;
}

/// What [_placed] draws: the area, as Flutter composites it.
final _areaKey = GlobalKey();

/// A 200×100 area at [at] from the window's top left.
Widget _placed(WebAreaController controller, EdgeInsets at) => Directionality(
  textDirection: TextDirection.ltr,
  child: Align(
    alignment: Alignment.topLeft,
    child: Padding(
      padding: at,
      child: SizedBox(
        width: 200,
        height: 100,
        child: RepaintBoundary(
          key: _areaKey,
          child: WebArea(controller: controller),
        ),
      ),
    ),
  ),
);

void _expectTexture(WebAreaController controller, List<String> logged) {
  final surface = controller.surface.value;
  expect(surface, isA<WebAreaTexture>(), reason: logged.join('\n'));
  final textureId = (surface as WebAreaTexture).textureId;
  expect(
    find.byWidgetPredicate((w) => w is Texture && w.textureId == textureId),
    findsOneWidget,
  );
}

/// What Flutter drew of [_placed]'s area, in device pixels (RGBA, its
/// width and height): the texture as composited, not the page's own copy of
/// its frame. Null before the area is laid out.
Future<(Uint8List, int, int)?> _drawn(WidgetTester tester) async {
  final box = _areaKey.currentContext?.findRenderObject();
  if (box is! RenderRepaintBoundary || box.debugNeedsPaint) return null;
  final ratio = tester.view.devicePixelRatio;
  return tester.runAsync(() async {
    final image = await box.toImage(pixelRatio: ratio);
    final data = await image.toByteData();
    final drawn = (data!.buffer.asUint8List(), image.width, image.height);
    image.dispose();
    return drawn;
  });
}

/// Waits until the page is red at (50, 50) and white at (150, 50), at the
/// area's size: in the last captured frame, read back, and (Linux) in what
/// Flutter drew of the texture, so a frame that never reaches the texture,
/// or reaches it in the wrong channel order or size, fails.
Future<void> _expectRedCorner(
  WidgetTester tester,
  WebAreaController controller,
  List<String> logged,
) async {
  final ratio = tester.view.devicePixelRatio;
  final size = ((200 * ratio).round(), (100 * ratio).round());
  List<int> at(Uint8List rgba, int width, double x, double y) {
    final offset = ((y * ratio).round() * width + (x * ratio).round()) * 4;
    return rgba.sublist(offset, offset + 4);
  }

  bool page(Uint8List rgba, int width) =>
      listEquals(at(rgba, width, 50, 50), [255, 0, 0, 255]) &&
      listEquals(at(rgba, width, 150, 50), [255, 255, 255, 255]);

  final end = DateTime.now().add(const Duration(seconds: 30));
  var last = 'no frame captured';
  while (true) {
    final picture = await tester.runAsync(controller.snapshot);
    var captured = false;
    if (picture != null) {
      final rgba = (await tester.runAsync(picture.toByteData))!;
      final bytes = rgba.buffer.asUint8List();
      final got = (picture.width, picture.height);
      captured = got == size && page(bytes, picture.width);
      last =
          'the frame is $got at a device pixel ratio of $ratio, red part '
          '${at(bytes, picture.width, 50, 50)}, white part '
          '${at(bytes, picture.width, 150, 50)}';
      picture.dispose();
    }
    var drawn = !Platform.isLinux;
    if (captured && !drawn) {
      final shown = await _drawn(tester);
      if (shown != null) {
        final (rgba, width, height) = shown;
        drawn = (width, height) == size && page(rgba, width);
        last =
            'Flutter drew $width×$height at a device pixel ratio of $ratio, '
            'red part ${at(rgba, width, 50, 50)}, white part '
            '${at(rgba, width, 150, 50)}';
      }
    }
    if (captured && drawn) return;
    if (DateTime.now().isAfter(end)) fail('$last; log: ${logged.join('\n')}');
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  // Fails if the page doesn't load from the app's answers, the policy
  // header doesn't apply, a message doesn't cross either way, or page code
  // (in the page or a frame) runs before the init script.
  testWidgets('a_page_loads_and_talks_both_ways', (tester) async {
    final root = Directory.systemTemp.createTempSync('web-area-smoke-');
    addTearDown(() {
      try {
        root.deleteSync(recursive: true);
      } on FileSystemException {
        // The engine may still hold its files for a moment.
      }
    });
    WebAreaPlatform.instance = ChannelWebAreaPlatform(storageRoot: root.path)
      ..drawInsideFlutter = _inside;
    const id = 'plugin--5a5a5a5a5a5a';
    const origin = 'opencord-plugin://$id';
    final controller = WebAreaController(
      WebAreaConfig(
        storageId: id,
        origin: origin,
        entryUrl: '$origin/index.html',
        initScript: _initScript,
        devTools: false,
        files: _Files(origin),
      ),
    );
    final seen = <Map<String, Object?>>[];
    controller.messages.listen(
      (json) => seen.add(jsonDecode(json) as Map<String, Object?>),
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            width: 400,
            height: 300,
            child: WebArea(controller: controller),
          ),
        ),
      ),
    );

    Future<void> until(String what, bool Function() done) async {
      final end = DateTime.now().add(const Duration(seconds: 30));
      while (!done()) {
        if (DateTime.now().isAfter(end)) {
          fail(
            'timed out waiting for $what '
            '(availability ${controller.availability.value}, seen $seen)',
          );
        }
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    await until('the page', () => seen.isNotEmpty);
    _expectSurface(controller);
    expect(seen.first, {
      't': 'ran',
      'inline': false,
      'rtc': 'undefined',
      'frameRtc': 'undefined',
      'frameLocked': true,
    });

    controller.post('{"t":"event","name":"ping","data":1}');
    await until('the echo', () => seen.length > 1);
    expect(seen[1], {
      't': 'echo',
      'got': {'t': 'event', 'name': 'ping', 'data': 1},
    });
    await controller.dispose();
  });

  // Fails if a closed page keeps running: it would go on talking to its
  // website after the viewer left or took the agreement back.
  testWidgets('a_closed_page_stops_running', (tester) async {
    _freshPlatform();
    var requests = 0;
    final server = await HttpServer.bind('127.0.0.1', 0);
    server.listen((request) {
      requests++;
      request.response.headers.add('Access-Control-Allow-Origin', '*');
      unawaited(request.response.close());
    });
    addTearDown(() => server.close(force: true));
    final site = 'http://127.0.0.1:${server.port}';
    const id = 'plugin--6b6b6b6b6b6b';
    final controller = _controller(
      id,
      _Files(
        'opencord-plugin://$id',
        policy:
            "default-src 'none'; script-src 'self'; "
            'img-src $site; connect-src $site',
        files: {
          '/index.html': _host,
          '/app.js':
              '''
            var n = 0;
            setInterval(function () {
              n += 1;
              new Image().src = '$site/image?' + n;
              fetch('$site/fetch?' + n, {mode: 'no-cors', cache: 'no-store'})
                .catch(function () {});
            }, 100);
          ''',
        },
      ),
    );
    await _show(tester, controller);
    await _until(tester, 'the page to talk', () => requests > 5);
    _expectSurface(controller);

    await controller.dispose();
    await tester.pumpWidget(const SizedBox());
    // What was already on its way arrives.
    await _pumpFor(tester, const Duration(seconds: 2));
    final after = requests;
    await _pumpFor(tester, const Duration(seconds: 2));
    expect(requests, after);
  });

  // Fails (by crashing) if an answer for a closed page reaches into it.
  testWidgets('answers_arriving_after_a_close_are_dropped', (tester) async {
    _freshPlatform();
    final release = Completer<void>();
    const id = 'plugin--7c7c7c7c7c7c';
    final files = _Files(
      'opencord-plugin://$id',
      hold: release.future,
      files: {
        '/index.html': _host,
        '/app.js': "for (var n = 0; n < 8; n++) fetch('held?' + n);",
        '/held': 'late',
      },
    );
    final controller = _controller(id, files);
    await _show(tester, controller);
    await _until(tester, 'the requests', () => files.held > 0);
    _expectSurface(controller);

    await controller.dispose();
    await tester.pumpWidget(const SizedBox());
    release.complete();
    await _pumpFor(tester, const Duration(seconds: 2));

    // The app still makes pages.
    const next = 'plugin--8d8d8d8d8d8d';
    final again = _controller(next, _Files('opencord-plugin://$next'));
    final seen = <String>[];
    again.messages.listen(seen.add);
    await _show(tester, again);
    await _until(tester, 'the next page', () => seen.isNotEmpty);
    _expectSurface(again);
    await again.dispose();
  });

  // Fails if a plugin page can't use another website over https: its data,
  // scripts, pictures and frames are the plugin's to use.
  testWidgets('a_page_reaches_https_websites', (tester) async {
    final tried = await _tries(tester, 'plugin--9e9e9e9e9e9e', 'https');
    expect(tried.sent.keys.where((kind) => tried.sent[kind] == 0), isEmpty);
    // A frame is shown in the page, not offered to the app as a link.
    expect(tried.events.whereType<WebAreaOpenLink>(), isEmpty);
    expect(tried.events.whereType<WebAreaNavigationBlocked>(), isEmpty);
  });

  // Fails if anything of the page goes out over plain http, which anyone on
  // the way can read and change. A bare connection with nothing sent is not
  // counted: WebView2 opens one ahead of a request it then refuses.
  testWidgets('a_page_sends_nothing_over_plain_http', (tester) async {
    final tried = await _tries(tester, 'plugin--aeaeaeaeaeae', 'http');
    expect(tried.sent.keys.where((kind) => tried.sent[kind] != 0), isEmpty);
  });

  // Fails if a frame the page writes itself can bring in a script: that
  // frame would be the plugin's own page, and text from someone else put in
  // as HTML could make one.
  testWidgets('a_frame_written_by_the_page_asks_for_no_script', (tester) async {
    _freshPlatform();
    final site = await _Website.start();
    const id = 'plugin--cececececece';
    final controller = _controller(
      id,
      _Files(
        'opencord-plugin://$id',
        policy: _appPolicy,
        files: {
          '/index.html': _host,
          '/app.js':
              """
            addEventListener('DOMContentLoaded', function () {
              var holder = document.createElement('div');
              document.body.append(holder);
              holder.innerHTML = '<iframe srcdoc="<script ' +
                  'src=https://127.0.0.1:${site.port}/in.js></' +
                  'script>"></iframe>';
              ocPost({t: 'tried'});
            });
          """,
        },
      ),
    );
    final seen = <String>[];
    controller.messages.listen(seen.add);
    await _show(tester, controller);
    await _until(tester, 'the page to try', () => seen.isNotEmpty);
    _expectSurface(controller);
    await _pumpFor(tester, const Duration(seconds: 3));
    expect(site.received, 0);
    await controller.dispose();
  });

  // Fails if Linux draws its fallback picture (taken while the page waits on
  // its own dialog, when WebKit can't draw it) at the area's logical size:
  // on a screen at twice the scale it comes out at half the pixels. Or if
  // the raw pixels arrive with blue and red swapped. CI runs it once more
  // with GDK_SCALE=2. Skipped with the compositor (the define): a texture
  // page is drawn by Flutter under a menu, never replaced by a picture, so
  // this floating page's fallback picture isn't used there.
  testWidgets(
    'a_covered_page_gives_a_sharp_picture',
    skip: !Platform.isLinux || _inside,
    (tester) async {
      _freshPlatform();
      const id = 'plugin--dfdfdfdfdfdf';
      final controller = _controller(
        id,
        _Files(
          'opencord-plugin://$id',
          files: {
            '/index.html':
                '<!doctype html><html><head><style>'
                'html,body{margin:0;height:100%;background:#fff}'
                '#red{position:absolute;left:0;top:0;width:100px;'
                'height:100px;background:#f00}'
                '</style><script src="app.js"></script></head>'
                '<body><div id="red"></div></body></html>',
            '/app.js': '''
              addEventListener('load', function () {
                requestAnimationFrame(function () {
                  setTimeout(function () { alert('held'); }, 300);
                });
              });
            ''',
          },
        ),
      );
      final dialogs = <WebAreaDialogRequest>[];
      controller.events.listen((event) {
        if (event is WebAreaDialog) dialogs.add(event.request);
      });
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
      await _until(tester, 'the dialog', () => dialogs.isNotEmpty);

      final ratio = tester.view.devicePixelRatio;
      final picture = await tester.runAsync(controller.snapshot);
      expect(picture, isNotNull);
      expect(
        (picture!.width, picture.height),
        ((200 * ratio).round(), (100 * ratio).round()),
        reason: 'at a device pixel ratio of $ratio',
      );
      final rgba = (await tester.runAsync(picture.toByteData))!;
      List<int> at(double x, double y) {
        final offset =
            ((y * ratio).round() * picture.width + (x * ratio).round()) * 4;
        return rgba.buffer.asUint8List(offset, 4);
      }

      expect(at(50, 50), [255, 0, 0, 255], reason: 'red, opaque');
      expect(at(150, 50), [255, 255, 255, 255], reason: 'white, opaque');
      picture.dispose();
      dialogs.single.answer(ok: true);
      await controller.dispose();
    },
  );

  // Fails if a note doesn't bring the page back: its address hash, scroll
  // and typed text on Linux and macOS (the address and scroll on Windows),
  // or if its `sessionStorage` is read before the page's own
  // `visibilitychange` handler wrote it.
  testWidgets('a_note_brings_the_page_back', (tester) async {
    _freshPlatform();
    const id = 'plugin--a1a1a1a1a1a1';
    final first = _controller(
      id,
      _Files('opencord-plugin://$id', files: _notedPage),
    );
    final heard = _heard(first);
    await _show(tester, first);
    await _until(tester, 'the page', () => heard.any((m) => m['t'] == 'ready'));
    _expectSurface(first);

    final note = await _hideAndNote(tester, first);
    expect(note.session, '[["saved","on hiding"]]');
    await first.dispose();

    final second = _controller(
      id,
      _Files('opencord-plugin://$id', files: _notedPage),
      restore: note,
    );
    final back = _heard(second);
    final events = <WebAreaEvent>[];
    second.events.listen(events.add);
    await _show(tester, second);
    final everything = !Platform.isWindows;
    final want = {
      't': 'report',
      'hash': '#spot',
      'y': 500,
      'typed': everything ? 'typed' : '',
    };
    await _until(tester, 'the page back as it was', () {
      if (back.isNotEmpty && mapEquals(back.last, want)) {
        return true;
      }
      if (back.any((m) => m['t'] == 'ready')) second.post('{"t":"where"}');
      return false;
    }).catchError(
      (Object error) => fail('$error; last heard ${back.lastOrNull}'),
    );
    _expectSurface(second);
    expect(events.whereType<WebAreaNavigationBlocked>(), isEmpty);
    expect(events.whereType<WebAreaOpenLink>(), isEmpty);
    await second.dispose();
  });

  // Fails if the real bridge, started with `restoreSession`, doesn't write
  // the noted `sessionStorage` back before the page's first script runs:
  // the engine refuses the synchronous request, or the bridge doesn't ask
  // or doesn't write.
  testWidgets('the_session_comes_back_through_the_bridge', (tester) async {
    _freshPlatform();
    const id = 'plugin--b2b2b2b2b2b2';
    const files = {
      '/index.html': _host,
      '/app.js': '''
        opencord.send('first', {kept: sessionStorage.getItem('kept')});
        if (sessionStorage.getItem('kept') === null) {
          sessionStorage.setItem('kept', 'from the first page');
        }
      ''',
    };
    const settings = {
      'theme': {'mode': 'dark', 'vars': <String, String>{}},
      'fileInputs': 'engine',
    };
    final first = _controller(
      id,
      _Files('opencord-plugin://$id', files: files, policy: _appPolicy),
      initScript: _bridgeScript(settings),
    );
    final heard = _heard(first);
    await _show(tester, first);
    await _until(tester, 'the first page', () => heard.isNotEmpty);
    _expectSurface(first);
    final note = await _hideAndNote(tester, first);
    expect(note.session, '[["kept","from the first page"]]');
    await first.dispose();

    final served = _Files(
      'opencord-plugin://$id',
      files: files,
      policy: _appPolicy,
      session: note.session,
    );
    final second = _controller(
      id,
      served,
      initScript: _bridgeScript({...settings, 'restoreSession': true}),
      restore: note,
    );
    final back = _heard(second);
    await _show(tester, second);
    await _until(tester, 'the page back', () => back.isNotEmpty);
    _expectSurface(second);
    expect(back.first, {
      't': 'send',
      'name': 'first',
      'data': {'kept': 'from the first page'},
    });
    expect(served.session, isNull, reason: 'the session was never asked for');
    await second.dispose();
  });

  // Fails if a note brings the page back but not the address its frame
  // had moved to (a map in a frame keeps its spot in its address, smooth
  // plugin pages design §10): the frame would load its first address. On
  // Windows it does: a note there keeps only the main frame's address.
  testWidgets('a_note_brings_a_frame_back_to_its_address', (tester) async {
    _freshPlatform();
    const id = 'plugin--f5f5f5f5f5f5';
    const files = {
      '/index.html':
          '<!doctype html><html><head><meta charset="utf-8">'
          '<script src="app.js"></script></head><body>'
          '<iframe src="frame.html" sandbox="allow-scripts allow-same-origin">'
          '</iframe></body></html>',
      '/app.js': '''
        addEventListener('message', function (e) {
          ocPost({t: 'frame', at: e.data});
        });
      ''',
      '/frame.html':
          '<!doctype html><html><head><script src="frame.js"></script>'
          '</head><body>frame</body></html>',
      '/frame.js': '''
        parent.postMessage(location.hash, '*');
        if (location.hash !== '#spot') {
          history.replaceState(null, '', '#spot');
        }
      ''',
    };
    final first = _controller(
      id,
      _Files('opencord-plugin://$id', files: files),
    );
    final heard = _heard(first);
    await _show(tester, first);
    await _until(tester, 'the frame', () => heard.isNotEmpty);
    _expectSurface(first);
    expect(heard.first, {'t': 'frame', 'at': ''});
    await _pumpFor(tester, const Duration(milliseconds: 300));
    final note = await _hideAndNote(tester, first);
    await first.dispose();

    final second = _controller(
      id,
      _Files('opencord-plugin://$id', files: files),
      restore: note,
    );
    final back = _heard(second);
    await _show(tester, second);
    await _until(tester, 'the frame back', () => back.isNotEmpty);
    _expectSurface(second);
    expect(back.first, {'t': 'frame', 'at': Platform.isWindows ? '' : '#spot'});
    await second.dispose();
  });

  // Fails if a page placed hidden (still loading) isn't laid out at its
  // frame: it would load with no size, and a page that lays itself out from
  // its address then (a map in a frame) comes back at the wrong spot.
  testWidgets('a_page_placed_hidden_loads_at_its_size', (tester) async {
    _freshPlatform();
    const id = 'plugin--a7a7a7a7a7a7';
    final controller = _controller(
      id,
      _Files(
        'opencord-plugin://$id',
        files: {
          '/index.html': _host,
          '/app.js': '''
            addEventListener('load', function () {
              ocPost({t: 'size', w: innerWidth, h: innerHeight});
            });
          ''',
        },
      ),
    );
    final heard = _heard(controller);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            width: 400,
            height: 300,
            child: WebArea(controller: controller, hidden: true),
          ),
        ),
      ),
    );
    await _until(tester, 'the page', () => heard.isNotEmpty);
    _expectSurface(controller);
    expect(heard.first, {'t': 'size', 'w': 400, 'h': 300});
    await controller.dispose();
  });

  // Fails if macOS doesn't draw the page in Flutter's platform view, or
  // moving the page to another WebArea (an activity's tile and its large
  // view) reloads it, leaves it in the old one, or doesn't size it to the
  // new one: the page must keep its state and fill whichever area shows it.
  // The page answers only on an animation frame, which WebKit gives only a
  // page in a window, so a page left in no view (not put into its host)
  // never answers.
  testWidgets(
    'a_page_moves_between_platform_views_without_reloading',
    skip: !Platform.isMacOS,
    (tester) async {
      _freshPlatform();
      const id = 'plugin--a8a8a8a8a8a8';
      final controller = _controller(
        id,
        _Files(
          'opencord-plugin://$id',
          files: {
            '/index.html': _host,
            '/app.js': '''
            var me = String(Math.random());
            window.__opencordReceive = function () {
              requestAnimationFrame(function () {
                ocPost({t: 'here', me: me, w: innerWidth, h: innerHeight});
              });
            };
            addEventListener('load', function () { ocPost({t: 'ready'}); });
          ''',
          },
        ),
      );
      final heard = _heard(controller);
      final loads = <WebAreaEvent>[];
      controller.events.where((e) => e is WebAreaLoaded).listen(loads.add);
      Widget at(Key key, double width, double height) => Directionality(
        textDirection: TextDirection.ltr,
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: width,
            height: height,
            child: WebArea(key: key, controller: controller),
          ),
        ),
      );
      Future<Map<String, Object?>> where(num width) async {
        Map<String, Object?>? found;
        await _until(tester, 'the page at width $width', () {
          found = heard.lastWhere(
            (m) => m['t'] == 'here' && m['w'] == width,
            orElse: () => const {},
          );
          if (found!.isNotEmpty) return true;
          controller.post('{"t":"where"}');
          return false;
        }).catchError(
          (Object error) => fail('$error; last heard ${heard.lastOrNull}'),
        );
        return found!;
      }

      await tester.pumpWidget(at(const ValueKey('tile'), 320, 200));
      await _until(
        tester,
        'the page',
        () => heard.any((m) => m['t'] == 'ready'),
      );
      expect(controller.surface.value, isA<WebAreaPlatformView>());
      expect(find.byType(AppKitView), findsOneWidget);
      final tile = await where(320);

      await tester.pumpWidget(at(const ValueKey('large'), 640, 400));
      final large = await where(640);
      expect(large['me'], tile['me']);
      expect(large['h'], 400);

      // Hidden in between (a text channel), then shown again.
      await tester.pumpWidget(const SizedBox());
      await _pumpFor(tester, const Duration(milliseconds: 300));
      await tester.pumpWidget(at(const ValueKey('tile'), 320, 200));
      final again = await where(320);
      expect(again['me'], tile['me']);
      expect(heard.where((m) => m['t'] == 'ready'), hasLength(1));
      expect(loads, hasLength(1));
      await controller.dispose();
    },
  );

  // Task 11 (Windows), and Linux compositor pages Task 4 (mutation: answer
  // `create` before the helper made the page, without its texture → the
  // surface is floating). Fails if the page isn't drawn into a Flutter
  // texture: the area falls back to a window or floating view (the log
  // says why), the area doesn't draw the texture the page is captured
  // into, or the captured frames never show the page (none, the wrong
  // size, or one colour).
  testWidgets('a_page_draws_into_its_texture', skip: !_textures, (
    tester,
  ) async {
    final logged = _logInto();
    final controller = _controller(
      'plugin--d2d2d2d2d2d2',
      _Files('opencord-plugin://plugin--d2d2d2d2d2d2', files: _redCorner),
    );
    final heard = _heard(controller);
    await tester.pumpWidget(_placed(controller, EdgeInsets.zero));
    await _until(tester, 'the page', () => heard.any((m) => m['t'] == 'ready'));
    _expectTexture(controller, logged);
    await _expectRedCorner(tester, controller, logged);
    await controller.dispose();
  });

  // Task 11 ruling 1 (Windows), and Linux compositor pages Task 4
  // (mutation: send the pointer's position in window coordinates, not the
  // page's → the press lands 150, 80 off). Fails if a page in a texture
  // away from the window's corner (where the app's pages are, right of the
  // sidebars) gets presses at the wrong place (input not taken as
  // page-relative), or is drawn shifted by its place in the window
  // (WebView2 drawing the content at the bounds' origin inside its visual).
  testWidgets(
    'a_page_away_from_the_corner_takes_presses_and_draws_in_place',
    skip: !_textures,
    (tester) async {
      final logged = _logInto();
      final controller = _controller(
        'plugin--d5d5d5d5d5d5',
        _Files('opencord-plugin://plugin--d5d5d5d5d5d5', files: _redCorner),
      );
      final heard = _heard(controller);
      const at = EdgeInsets.only(left: 150, top: 80);
      await tester.pumpWidget(_placed(controller, at));
      await _until(
        tester,
        'the page',
        () => heard.any((m) => m['t'] == 'ready'),
      );
      _expectTexture(controller, logged);

      // A mouse press at (60, 30) in the page, through Flutter as a real one.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(150 + 60, 80 + 30));
      await mouse.moveTo(const Offset(150 + 61, 80 + 30));
      await mouse.down(const Offset(150 + 60, 80 + 30));
      await mouse.up();
      await mouse.removePointer();
      await _until(
        tester,
        'the press',
        () => heard.any((m) => m['t'] == 'press'),
      ).catchError((Object error) => fail('$error; log: ${logged.join('\n')}'));
      final press = heard.firstWhere((m) => m['t'] == 'press');
      expect(
        ((press['x']! as num) - 60).abs() <= 2 &&
            ((press['y']! as num) - 30).abs() <= 2,
        isTrue,
        reason: 'the press at (60, 30) reached the page at $press',
      );

      await _expectRedCorner(tester, controller, logged);
      await controller.dispose();
    },
  );

  // CP3 round 2 Important 1. Fails if a file dropped on a Windows page in a
  // texture doesn't reach the page: the data object isn't built from the
  // path, the drop isn't handed to WebView2's composition controller, or it
  // is refused before WebView2 hears the page's answer. Not on Linux, and
  // so not with the compositor (the define) either: a Linux texture page
  // takes no dropped files yet (the settings row says so).
  testWidgets(
    'a_file_dropped_on_a_page_in_a_texture_reaches_it',
    skip: !Platform.isWindows,
    (tester) async {
      final logged = _logInto();
      final folder = Directory.systemTemp.createTempSync('oc-drop-');
      addTearDown(() => folder.deleteSync(recursive: true));
      final file = File('${folder.path}${Platform.pathSeparator}dropped.txt')
        ..writeAsStringSync('dropped');
      final controller = _controller(
        'plugin--d6d6d6d6d6d6',
        _Files(
          'opencord-plugin://plugin--d6d6d6d6d6d6',
          files: {
            '/index.html':
                '<!doctype html><html><head><style>'
                'html,body{margin:0;height:100%;background:#fff}'
                '</style><script src="app.js"></script></head><body></body></html>',
            '/app.js': '''
          addEventListener('dragenter', function (e) { e.preventDefault(); });
          addEventListener('dragover', function (e) { e.preventDefault(); });
          addEventListener('drop', function (e) {
            e.preventDefault();
            var files = e.dataTransfer && e.dataTransfer.files;
            ocPost({t: 'drop', name: files && files[0] ? files[0].name : null});
          });
          addEventListener('load', function () {
            requestAnimationFrame(function () { ocPost({t: 'ready'}); });
          });
        ''',
          },
        ),
      );
      final heard = _heard(controller);
      await tester.pumpWidget(_placed(controller, EdgeInsets.zero));
      await _until(
        tester,
        'the page',
        () => heard.any((m) => m['t'] == 'ready'),
      );
      _expectTexture(controller, logged);

      controller.drop(const Offset(50, 50), [file.path]);
      await _until(
        tester,
        'the drop',
        () => heard.any((m) => m['t'] == 'drop'),
      ).catchError((Object error) => fail('$error; log: ${logged.join('\n')}'));
      expect(heard.firstWhere((m) => m['t'] == 'drop')['name'], 'dropped.txt');
      await controller.dispose();
    },
  );

  // Review Focus 5. Fails if a note whose page is on another origin (its
  // engine state on Linux and macOS, its address on Windows) loads that
  // page, or anything but this area's entry page, or makes the area offer
  // or block a navigation on the way.
  testWidgets('a_note_off_the_origin_loads_the_entry', (tester) async {
    _freshPlatform();
    const other = 'plugin--c3c3c3c3c3c3';
    final elsewhere = _controller(
      other,
      _Files('opencord-plugin://$other', files: _notedPage),
    );
    final heard = _heard(elsewhere);
    await _show(tester, elsewhere);
    await _until(tester, 'the other page', () => heard.isNotEmpty);
    _expectSurface(elsewhere);
    final note = await _hideAndNote(tester, elsewhere);
    expect(note.url, startsWith('opencord-plugin://$other/'));
    await elsewhere.dispose();

    const id = 'plugin--d4d4d4d4d4d4';
    final files = _Files(
      'opencord-plugin://$id',
      files: {
        '/index.html': _host,
        '/app.js': "ocPost({t: 'entry', at: location.href});",
      },
    );
    final controller = _controller(id, files, restore: note);
    final back = _heard(controller);
    final events = <WebAreaEvent>[];
    controller.events.listen(events.add);
    await _show(tester, controller);
    await _until(tester, 'the entry page', () => back.isNotEmpty);
    _expectSurface(controller);
    await _pumpFor(tester, const Duration(seconds: 1));
    expect(back, [
      {'t': 'entry', 'at': 'opencord-plugin://$id/index.html'},
    ]);
    expect(events.whereType<WebAreaNavigationBlocked>(), isEmpty);
    expect(events.whereType<WebAreaOpenLink>(), isEmpty);
    expect(events.whereType<WebAreaLoadFailed>(), isEmpty);
    await controller.dispose();
  });

  // Fails if a link to another website takes the page there, or makes the
  // page look broken: it is offered to the app and the page stays.
  testWidgets('a_link_to_another_website_leaves_the_page_in_place', (
    tester,
  ) async {
    _freshPlatform();
    final site = await _Website.start();
    final url = 'https://127.0.0.1:${site.port}/clicked';
    const id = 'plugin--bebebebebebe';
    final controller = _controller(
      id,
      _Files(
        'opencord-plugin://$id',
        policy: _appPolicy,
        files: {
          '/index.html': _host,
          '/app.js':
              """
            addEventListener('DOMContentLoaded', function () {
              var anchor = document.createElement('a');
              anchor.href = '$url';
              document.body.append(anchor);
              anchor.click();
              ocPost({t: 'tried'});
            });
          """,
        },
      ),
    );
    final seen = <String>[];
    final events = <WebAreaEvent>[];
    controller.messages.listen(seen.add);
    controller.events.listen(events.add);
    await _show(tester, controller);
    await _until(tester, 'the page to try', () => seen.isNotEmpty);
    _expectSurface(controller);
    await _pumpFor(tester, const Duration(seconds: 3));

    expect(events.whereType<WebAreaOpenLink>().map((e) => e.url), [url]);
    expect(events.whereType<WebAreaLoadFailed>(), isEmpty);
    // The page is still there.
    controller.post('{"t":"ping"}');
    await _until(tester, 'the page to answer', () => seen.length > 1);
    await controller.dispose();
  });
}

/// A website on this computer that notes how much is sent to it, then
/// hangs up.
class _Website {
  _Website._(this._server);

  final ServerSocket _server;
  var received = 0;

  int get port => _server.port;

  static Future<_Website> start() async {
    final server = await ServerSocket.bind('127.0.0.1', 0);
    final website = _Website._(server);
    server.listen((socket) {
      socket.listen((bytes) {
        website.received += bytes.length;
        socket.destroy();
      }, onError: (Object _) {});
    });
    addTearDown(server.close);
    return website;
  }
}

/// Loads a page that asks a website, over [scheme], for data, a script, a
/// picture and a frame, and gives what was sent for each three seconds
/// later.
Future<({Map<String, int> sent, List<WebAreaEvent> events})> _tries(
  WidgetTester tester,
  String id,
  String scheme,
) async {
  _freshPlatform();
  final sites = {
    for (final kind in ['data', 'script', 'picture', 'frame'])
      kind: await _Website.start(),
  };
  String at(String kind) => '$scheme://127.0.0.1:${sites[kind]!.port}/';
  final controller = _controller(
    id,
    _Files(
      'opencord-plugin://$id',
      policy: _appPolicy,
      files: {
        '/index.html': _host,
        '/app.js':
            """
          addEventListener('DOMContentLoaded', function () {
            fetch('${at('data')}').catch(function () {});
            var script = document.createElement('script');
            script.src = '${at('script')}';
            document.head.append(script);
            new Image().src = '${at('picture')}';
            var frame = document.createElement('iframe');
            frame.src = '${at('frame')}';
            document.body.append(frame);
            ocPost({t: 'tried'});
          });
        """,
      },
    ),
  );
  final seen = <String>[];
  final events = <WebAreaEvent>[];
  controller.messages.listen(seen.add);
  controller.events.listen(events.add);
  await _show(tester, controller);
  await _until(tester, 'the page to try', () => seen.isNotEmpty);
  _expectSurface(controller);
  await _pumpFor(tester, const Duration(seconds: 3));
  await controller.dispose();
  return (
    sent: {
      for (final MapEntry(:key, :value) in sites.entries) key: value.received,
    },
    events: events,
  );
}
