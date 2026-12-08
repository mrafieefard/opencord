import 'dart:async';
import 'dart:convert';
import 'dart:io';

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
  _Files(this.origin, {this.files = _page, this.policy = _policy, this.hold});

  final String origin;
  final Map<String, String> files;
  final String policy;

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
    path = path.split('?').first;
    if (path == '/held') {
      held++;
      await hold;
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
  WebAreaPlatform.instance = ChannelWebAreaPlatform(storageRoot: root.path);
}

WebAreaController _controller(String id, _Files files) => WebAreaController(
  WebAreaConfig(
    storageId: id,
    origin: files.origin,
    entryUrl: '${files.origin}/index.html',
    initScript: _initScript,
    devTools: false,
    files: files,
  ),
);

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
    WebAreaPlatform.instance = ChannelWebAreaPlatform(storageRoot: root.path);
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
    await again.dispose();
  });

  // Fails if a page can make the computer connect to a website its policy
  // doesn't allow, with no request: that alone shows the website the
  // viewer's address, and the name asked for can carry anything.
  testWidgets('a_page_opens_no_connection_for_a_preconnect_link', (
    tester,
  ) async {
    await _opensNoConnection(tester, 'plugin--9e9e9e9e9e9e', (site) {
      return """
        var link = document.createElement('link');
        link.rel = 'preconnect';
        link.href = '$site';
        document.head.append(link);
      """;
    });
  });

  // The navigation is refused, and nothing may be opened for it before that.
  testWidgets('a_page_opens_no_connection_for_a_refused_link', (tester) async {
    await _opensNoConnection(tester, 'plugin--8d8d8d8d8d8d', (site) {
      return """
        var anchor = document.createElement('a');
        anchor.href = '$site/clicked';
        document.body.append(anchor);
        anchor.click();
      """;
    });
  });
}

/// Loads a page that runs what [attempt] gives for a listening address, and
/// expects nothing to have connected to it three seconds later.
Future<void> _opensNoConnection(
  WidgetTester tester,
  String id,
  String Function(String site) attempt,
) async {
  _freshPlatform();
  var connections = 0;
  final server = await ServerSocket.bind('127.0.0.1', 0);
  server.listen((socket) {
    connections++;
    socket.destroy();
  });
  addTearDown(server.close);
  final site = 'http://127.0.0.1:${server.port}';
  final controller = _controller(
    id,
    _Files(
      'opencord-plugin://$id',
      files: {
        '/index.html': _host,
        '/app.js':
            """
          addEventListener('DOMContentLoaded', function () {
            ${attempt(site)}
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
  await _pumpFor(tester, const Duration(seconds: 3));
  expect(connections, 0);
  await controller.dispose();
}
