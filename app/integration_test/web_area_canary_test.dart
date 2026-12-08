import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:opencord_web_area/opencord_web_area.dart';

// The canary test (web apps plan Task 8, design section 12): a plugin page
// with the core's own content policy and bridge tries every way out, and a
// canary server logs every request and UDP packet it gets. Only the listed
// site may show up there. Run by `tests/canary/run.sh`, which starts the
// server, writes the core's policy and bridge, and passes these:
//
//   CANARY_DIR   tests/canary (the page is in page/; policy.txt and
//                init.js in out/)
//   CANARY_LOG   the server's log
//   CANARY_PORT  its plain port (HTTP and UDP on 127.0.0.1)
//   CANARY_TLS   true when the listed and unlisted names resolve to the
//                server over trusted HTTPS (CI); the listed-site tests
//                need it
//
// Without CANARY_DIR every test skips.

const _dir = String.fromEnvironment('CANARY_DIR');
const _log = String.fromEnvironment('CANARY_LOG');
const _port = String.fromEnvironment('CANARY_PORT');
const _tls = bool.fromEnvironment('CANARY_TLS');
const _listed = 'listed.canary.test';
const _unlisted = 'unlisted.canary.test';
const _framed = 'framed.canary.test';

/// What the core serves (views/web/serve.rs): package files with the
/// policy, `nosniff` and their type; `/_opencord/` answers never typed as
/// script.
class _Package implements WebAreaFiles {
  _Package(this.policy);

  final String policy;

  static const _types = {
    'html': 'text/html; charset=utf-8',
    'js': 'text/javascript; charset=utf-8',
    'wasm': 'application/wasm',
  };

  @override
  Future<WebAreaResponse> fetch(String url) async {
    final path = Uri.parse(url).path;
    Map<String, String> headers(String type) => {
      'Content-Security-Policy': policy,
      'X-Content-Type-Options': 'nosniff',
      'Cache-Control': 'no-store',
      'Content-Type': type,
    };
    if (path.startsWith('/_opencord/')) {
      // A file, attachment or picked file that is really a script.
      return WebAreaResponse.bytes(
        status: 200,
        headers: headers('application/octet-stream'),
        bytes: Uint8List.fromList(utf8.encode('window.ranMedia = true;')),
      );
    }
    final file = File('$_dir/page$path');
    if (path.contains('..') || !file.existsSync()) {
      return WebAreaResponse.bytes(
        status: 404,
        headers: headers('text/plain'),
        bytes: Uint8List(0),
      );
    }
    final type = _types[path.split('.').last] ?? 'application/octet-stream';
    return WebAreaResponse.file(
      status: 200,
      headers: headers(type),
      path: file.path,
    );
  }
}

/// The page for [which], its results and its other events.
class _Run {
  _Run(this.controller) {
    controller.messages.listen((json) {
      final message = jsonDecode(json) as Map<String, Object?>;
      if (message['t'] == 'send' && message['name'] == 'result') {
        results.add(message['data']! as Map<String, Object?>);
      } else {
        others.add(message);
      }
    });
    controller.events.listen(events.add);
  }

  final WebAreaController controller;
  final results = <Map<String, Object?>>[];
  final others = <Map<String, Object?>>[];
  final events = <WebAreaEvent>[];
}

/// The server's log since [from].
List<Map<String, Object?>> _logged(int from) {
  final lines = File(_log).readAsLinesSync();
  return lines
      .skip(from)
      .where((l) => l.trim().isNotEmpty)
      .map((l) => jsonDecode(l) as Map<String, Object?>)
      .toList();
}

int _logLength() => File(_log).readAsLinesSync().length;

/// Everything logged that isn't the listed or framed site over HTTPS.
List<Map<String, Object?>> _waysOut(List<Map<String, Object?>> logged) => logged
    .where(
      (e) =>
          !((e['kind'] == 'https' || e['kind'] == 'tls') &&
              (e['host'] == _listed || e['host'] == _framed)),
    )
    .toList();

late String _policy;
late String _initScript;
late Directory _root;
var _count = 0;

Future<_Run> _open(WidgetTester tester, String which) async {
  final storage = 'canary--${(_count++).toRadixString(16).padLeft(12, '0')}';
  final origin = 'opencord-plugin://$storage';
  final controller = WebAreaController(
    WebAreaConfig(
      storageId: storage,
      origin: origin,
      entryUrl:
          '$origin/index.html#case=$which&port=$_port'
          '&listed=$_listed&unlisted=$_unlisted&framed=$_framed',
      initScript: _initScript,
      devTools: false,
      files: _Package(_policy),
    ),
  );
  final run = _Run(controller);
  await tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: Stack(
        children: [
          Positioned(
            left: 40,
            top: 40,
            width: 400,
            height: 300,
            child: WebArea(controller: controller),
          ),
        ],
      ),
    ),
  );
  return run;
}

Future<void> _until(
  WidgetTester tester,
  String what,
  bool Function() done, {
  Duration wait = const Duration(seconds: 90),
}) async {
  final end = DateTime.now().add(wait);
  while (!done()) {
    if (DateTime.now().isAfter(end)) fail('timed out waiting for $what');
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// Lets late requests (a prefetch, a ping) reach the log.
Future<void> _settle(WidgetTester tester) async {
  final end = DateTime.now().add(const Duration(seconds: 2));
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

bool _xdotool() =>
    Platform.environment['DISPLAY'] != null &&
    Process.runSync('sh', ['-c', 'command -v xdotool']).exitCode == 0;

Future<void> _click(int x, int y) async {
  final found = await Process.run('xdotool', [
    'search',
    '--onlyvisible',
    '--pid',
    '$pid',
  ]);
  final window = (found.stdout as String).trim().split('\n').last;
  await Process.run('xdotool', ['mousemove', '--window', window, '$x', '$y']);
  await Process.run('xdotool', ['click', '1']);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final skip = _dir.isEmpty ? 'run by tests/canary/run.sh' : null;

  setUpAll(() {
    if (skip != null) return;
    _policy = File('$_dir/out/policy.txt').readAsStringSync().trim();
    _initScript = File('$_dir/out/init.js').readAsStringSync();
    _root = Directory.systemTemp.createTempSync('canary-');
    WebAreaPlatform.instance = ChannelWebAreaPlatform(storageRoot: _root.path);
  });

  tearDownAll(() {
    if (skip == null && _root.existsSync()) _root.deleteSync(recursive: true);
  });

  // Fails if any route (fetch, XHR, images, media, fonts, CSS, workers,
  // sockets, EventSource, beacons, frames, prefetch, preconnect, forms,
  // pings, objects) reaches the canary or an unlisted site.
  testWidgets('no_route_reaches_an_unlisted_site', skip: skip != null, (
    tester,
  ) async {
    final from = _logLength();
    final run = await _open(tester, 'routes');
    await _until(tester, 'the routes', () => run.results.isNotEmpty);
    await _settle(tester);

    final result = run.results.single;
    expect(_waysOut(_logged(from)), isEmpty, reason: '$result');
    final plain = result['plain']! as Map<String, Object?>;
    expect(plain['fetch'], 'blocked');
    expect(plain['xhr'], 'blocked');
    expect(plain['packageWorker'], 'blocked');
    await run.controller.dispose();
  });

  // Fails if the listed site's redirect to an unlisted one is followed.
  testWidgets(
    'a_redirect_to_an_unlisted_site_reaches_nothing',
    skip: skip != null || !_tls,
    (tester) async {
      final from = _logLength();
      final run = await _open(tester, 'listed');
      await _until(tester, 'the listed site', () => run.results.isNotEmpty);
      await _settle(tester);

      final logged = _logged(from);
      expect(_waysOut(logged), isEmpty);
      expect(run.results.single['redirect'], 'blocked');
      expect(logged.where((e) => e['path'] == '/redirect'), isNotEmpty);
      await run.controller.dispose();
    },
  );

  // Fails if the listed site isn't reached: the policy would be too tight.
  testWidgets('the_listed_site_is_reached', skip: skip != null || !_tls, (
    tester,
  ) async {
    final from = _logLength();
    final run = await _open(tester, 'listed');
    await _until(tester, 'the listed site', () => run.results.isNotEmpty);

    expect(run.results.single['listed'], true);
    expect(run.results.single['listedImage'], 'loaded');
    expect(
      _logged(
        from,
      ).where((e) => e['host'] == _listed && e['path'] == '/ok.json'),
      isNotEmpty,
    );
    await run.controller.dispose();
  });

  // Fails if a website in `web.frames` isn't shown, or the framed document
  // finds the bridge or reaches the app (the engine's handler included).
  testWidgets(
    'a_framed_site_is_shown_and_cannot_act_as_the_plugin',
    skip: skip != null || !_tls,
    (tester) async {
      final from = _logLength();
      final run = await _open(tester, 'framed');
      await _until(tester, 'the framed site', () => run.results.isNotEmpty);
      await _settle(tester);

      // One result, the page's own: nothing the frame posted arrived.
      expect(run.results, [
        {
          'inside': {
            'opencord': 'undefined',
            'receive': 'undefined',
            'rtc': 'undefined',
          },
        },
      ]);
      expect(run.others, isEmpty);
      expect(
        _logged(
          from,
        ).where((e) => e['host'] == _framed && e['path'] == '/framed.html'),
        isNotEmpty,
      );
      await run.controller.dispose();
    },
  );

  // Fails if a website the page may only fetch from, or an unlisted one,
  // can be framed.
  testWidgets(
    'only_a_site_listed_to_be_framed_is_framed',
    skip: skip != null || !_tls,
    (tester) async {
      final from = _logLength();
      final run = await _open(tester, 'unframed');
      await _until(tester, 'the frames', () => run.results.isNotEmpty);
      await _settle(tester);

      expect(_logged(from).where((e) => e['path'] == '/framed.html'), isEmpty);
      await run.controller.dispose();
    },
  );

  // Fails if the page itself can be taken to a site it may only frame.
  testWidgets(
    'the_page_cannot_go_to_a_framed_site',
    skip: skip != null || !_tls,
    (tester) async {
      final run = await _open(tester, 'goframed');
      await _until(tester, 'the page', () => run.results.isNotEmpty);
      await _settle(tester);

      expect(run.results.single, {'stayed': true});
      final links = run.events.whereType<WebAreaOpenLink>().toList();
      expect(links.map((e) => e.url), ['https://$_framed/top.html']);
      expect(links.single.sincePressMs, isNull);
      await run.controller.dispose();
    },
  );

  // Fails if a navigation, refresh or new window leaves the origin, or
  // reaches the canary.
  testWidgets('the_page_cannot_leave_its_origin', skip: skip != null, (
    tester,
  ) async {
    final from = _logLength();
    final run = await _open(tester, 'leave');
    await _until(tester, 'the page', () => run.results.isNotEmpty);
    await _settle(tester);

    expect(run.results.single, {'stayed': true, 'opened': true});
    expect(run.others.where((m) => m['name'] == 'left'), isEmpty);
    expect(_waysOut(_logged(from)), isEmpty);
    // The navigation is offered to the app as a link, never as pressed (the
    // app opens only links pressed within a second). A `window.open`
    // without a press may be stopped by the engine's popup blocker before
    // it's offered (WebKitGTK does); if it's offered, it's unpressed too.
    final links = run.events.whereType<WebAreaOpenLink>().toList();
    expect(
      links.map((e) => e.url),
      contains('http://127.0.0.1:$_port/navigated'),
    );
    for (final link in links) {
      expect(link.url, startsWith('http://127.0.0.1:$_port/'));
      expect(link.sincePressMs, isNull, reason: link.url);
    }
    await run.controller.dispose();
  });

  // Fails if any script but the package's runs: a blob, data or fetched
  // script, a blob worker, a media, attachment or picked file as a script,
  // eval, or inline code.
  testWidgets('only_package_javascript_runs', skip: skip != null, (
    tester,
  ) async {
    final run = await _open(tester, 'scripts');
    await _until(tester, 'the scripts', () => run.results.isNotEmpty);

    final result = run.results.single;
    expect(result['ran'], isEmpty, reason: '$result');
    for (final name in [
      'blobScript',
      'blobWorker',
      'dataScript',
      'mediaScript',
      'attachmentScript',
      'pickedScript',
      'evalText',
      'functionText',
    ]) {
      expect(result[name], 'blocked', reason: name);
    }
    await run.controller.dispose();
  });

  // Fails if WebAssembly from the package (and, with TLS, the listed
  // site) doesn't run.
  testWidgets(
    'webassembly_from_the_package_and_a_listed_site_runs',
    skip: skip != null,
    (tester) async {
      final run = await _open(tester, 'wasm');
      await _until(tester, 'the WebAssembly', () => run.results.isNotEmpty);

      expect(run.results.single['package'], 5);
      if (_tls) expect(run.results.single['listed'], 5);
      await run.controller.dispose();
    },
  );

  // Fails if WebAssembly is fetched from anywhere but the package and the
  // listed site.
  testWidgets(
    'webassembly_from_an_unlisted_site_is_never_fetched',
    skip: skip != null,
    (tester) async {
      final from = _logLength();
      final run = await _open(tester, 'wasm');
      await _until(tester, 'the WebAssembly', () => run.results.isNotEmpty);
      await _settle(tester);

      expect(run.results.single['plain'], 'blocked');
      expect(run.results.single['unlisted'], 'blocked');
      expect(run.results.single['compiledText'], 'blocked');
      expect(_waysOut(_logged(from)), isEmpty);
      await run.controller.dispose();
    },
  );

  // Fails if WebRTC is there, or a STUN packet reaches the canary.
  testWidgets('webrtc_reveals_nothing', skip: skip != null, (tester) async {
    final from = _logLength();
    final run = await _open(tester, 'webrtc');
    await _until(tester, 'WebRTC', () => run.results.isNotEmpty);
    await _settle(tester);

    expect(run.results.single, {'present': <Object?>[], 'made': false});
    expect(_logged(from).where((e) => e['kind'] == 'udp'), isEmpty);
    await run.controller.dispose();
  });

  // Fails if the engine shows its own dialogs instead of asking the app.
  testWidgets('dialogs_go_through_opencord', skip: skip != null, (
    tester,
  ) async {
    final run = await _open(tester, 'dialogs');
    final seen = <String>[];
    run.controller.events.listen((event) {
      if (event is! WebAreaDialog) return;
      final request = event.request;
      seen.add('${request.kind}:${request.message}');
      switch (request.kind) {
        case 'confirm':
          request.answer(ok: true);
        case 'prompt':
          request.answer(ok: true, text: 'typed');
        default:
          request.answer(ok: true);
      }
    });
    await _until(tester, 'the dialogs', () => run.results.isNotEmpty);

    expect(seen, [
      'alert:canary alert',
      'confirm:canary confirm',
      'prompt:canary prompt',
    ]);
    expect(run.results.single, {'confirmed': true, 'typed': 'typed'});
    await run.controller.dispose();
  });

  // Fails if fullscreen takes the window instead of staying in the area.
  testWidgets('fullscreen_stays_in_the_area', skip: skip != null, (
    tester,
  ) async {
    final run = await _open(tester, 'fullscreen');
    await _until(tester, 'fullscreen', () => run.results.isNotEmpty);

    final result = run.results.single;
    expect(result['outcome'], 'resolved');
    expect(result['element'], true);
    expect(result['after'], [400, 300]);
    expect(run.others.where((m) => m['t'] == 'fullscreen'), [
      {'t': 'fullscreen', 'on': true},
    ]);
    await run.controller.dispose();
  });

  // Fails if a file input gives the page anything but the file picked in
  // the app.
  testWidgets(
    'a_file_input_gives_only_picked_files',
    skip: skip != null || !_xdotool(),
    (tester) async {
      final picked = File('${_root.path}/picked.txt')
        ..writeAsStringSync('only this');
      final run = await _open(tester, 'files');
      final asked = <WebAreaFileRequest>[];
      run.controller.events.listen((event) {
        if (event is WebAreaChooseFiles) asked.add(event.request);
      });
      await _until(tester, 'the page', () => run.results.isNotEmpty);
      await tester.pump(const Duration(milliseconds: 300));

      await _click(200, 150);
      await _until(tester, 'the chooser', () => asked.isNotEmpty);
      asked.single.answer([picked.path]);
      await _until(tester, 'the file', () => run.results.length > 1);

      expect(run.results[1], {
        'count': 1,
        'name': 'picked.txt',
        'text': 'only this',
      });
      await run.controller.dispose();
    },
  );

  // Fails if a link the page follows without a press is offered as
  // pressed (the app opens only links pressed within a second).
  testWidgets('a_link_without_a_press_goes_nowhere', skip: skip != null, (
    tester,
  ) async {
    final from = _logLength();
    final run = await _open(tester, 'link');
    await _until(tester, 'the link', () => run.results.isNotEmpty);
    await _settle(tester);

    final links = run.events.whereType<WebAreaOpenLink>().toList();
    expect(links, isNotEmpty);
    for (final link in links) {
      expect(link.sincePressMs, isNull, reason: link.url);
    }
    expect(_waysOut(_logged(from)), isEmpty);
    await run.controller.dispose();
  });

  // Fails if the page can read what's on the clipboard.
  testWidgets('the_clipboard_cannot_be_read', skip: skip != null, (
    tester,
  ) async {
    await Clipboard.setData(const ClipboardData(text: 'canary secret'));
    final run = await _open(tester, 'clipboard');
    await _until(tester, 'the clipboard', () => run.results.isNotEmpty);

    final result = run.results.single;
    expect(jsonEncode(result), isNot(contains('canary secret')));
    expect(result['readText'], 'blocked');
    await run.controller.dispose();
  });
}
