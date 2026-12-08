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
  _Files(this.origin);

  final String origin;

  static const _files = {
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
    final path = url.startsWith(origin) ? url.substring(origin.length) : '';
    final text = _files[path];
    final type = path.endsWith('.js')
        ? 'text/javascript; charset=utf-8'
        : 'text/html; charset=utf-8';
    return WebAreaResponse.bytes(
      status: text == null ? 404 : 200,
      headers: {
        'Content-Security-Policy': _policy,
        'X-Content-Type-Options': 'nosniff',
        'Content-Type': type,
      },
      bytes: Uint8List.fromList(utf8.encode(text ?? '')),
    );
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
}
