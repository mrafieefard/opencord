import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:opencord_web_area/opencord_web_area.dart';

import 'web_area_media_files.dart';

// The Linux web area (web apps plan Task 5): WebKitGTK in the runner's
// overlay, through the `opencord/web_area` channel, run in Xvfb by CI
// (`xvfb-run -a flutter test integration_test/web_area_linux_test.dart -d
// linux`). Typing and clicking use `xdotool` inside that display; where it
// isn't installed, those tests skip with a note. Nothing here touches a
// real desktop session: without Xvfb's DISPLAY the xdotool tests skip too.

/// The policy the core sends with a plugin's page.
const _policy =
    "default-src 'none'; script-src 'self' https: 'wasm-unsafe-eval'; "
    "style-src 'self' 'unsafe-inline' https:; "
    "img-src 'self' data: blob: https:; media-src 'self' data: blob: https:; "
    "font-src 'self' data: https:; connect-src 'self' https: wss:; "
    "worker-src 'self'; frame-src https:; child-src 'none'; "
    "object-src 'none'; form-action 'none'; base-uri 'none'; "
    "manifest-src 'none'; frame-ancestors 'none'";

/// The bridge's way out, enough for these tests (the real bridge is the
/// canary test's).
const _initScript = '''
window.ocPost = function (m) {
  window.webkit.messageHandlers.opencord.postMessage(JSON.stringify(m));
};
window.__opencordReceive = function (m) {
  window.ocPost({t: 'echo', got: m});
  if (m && m.t === 'event' && typeof window.onOpencord === 'function') {
    window.onOpencord(m);
  }
};
''';

const _wait = Duration(seconds: 20);

/// `--dart-define=WEB_AREA_ENGINE=compositor` (with
/// `OC_WEB_FORCE_COMPOSITOR=1` under Xvfb): the pages are drawn inside
/// Flutter through the app's compositor and its helper, and each test
/// checks they are, so a page that silently fell back to floating fails.
/// The floating page's own tests skip then, each saying why.
const _inside = String.fromEnvironment('WEB_AREA_ENGINE') == 'compositor';

/// The surface the run asked for: a texture with the define, a floating
/// view without it.
void _expectSurface(WebAreaController controller) => expect(
  controller.surface.value,
  _inside ? isA<WebAreaTexture>() : isA<WebAreaFloating>(),
  reason: _inside ? 'the page fell back to floating' : null,
);

/// With the define, xdotool's presses reach a texture page through
/// Flutter, whose test binding drops the window's own pointer events
/// unless told otherwise (a floating page gets them from GTK itself).
void _pointerThroughFlutter() {
  if (!_inside) return;
  final binding = IntegrationTestWidgetsFlutterBinding.instance;
  binding.shouldPropagateDevicePointerEvents = true;
  // A test that fails before its end gives it back here, for the next.
  addTearDown(_pointerBack);
}

/// Gives the binding back as the test found it: it checks, as the test's
/// body ends.
void _pointerBack() =>
    IntegrationTestWidgetsFlutterBinding
            .instance
            .shouldPropagateDevicePointerEvents =
        false;

/// A page's files, by path: strings or a file on disk.
class _Files implements WebAreaFiles {
  _Files(this.origin, this.files);

  final String origin;
  final Map<String, Object> files;
  final asked = <String>[];

  @override
  Future<WebAreaResponse> fetch(String url) async {
    asked.add(url);
    final path = url.startsWith(origin) ? url.substring(origin.length) : '';
    final file = files[path.split('?').first];
    final type = path.endsWith('.js')
        ? 'text/javascript; charset=utf-8'
        : path.endsWith('.html')
        ? 'text/html; charset=utf-8'
        : path.endsWith('.ogg')
        ? 'audio/ogg'
        : path.endsWith('.webm')
        ? 'video/webm'
        : path.endsWith('.wav')
        ? 'audio/wav'
        : 'application/octet-stream';
    final headers = {
      'Content-Security-Policy': _policy,
      'X-Content-Type-Options': 'nosniff',
      'Content-Type': type,
    };
    return switch (file) {
      final String text => WebAreaResponse.bytes(
        status: 200,
        headers: headers,
        bytes: Uint8List.fromList(utf8.encode(text)),
      ),
      final File disk => WebAreaResponse.file(
        status: 200,
        headers: headers,
        path: disk.path,
      ),
      _ => WebAreaResponse.bytes(
        status: 404,
        headers: headers,
        bytes: Uint8List(0),
      ),
    };
  }
}

/// `<html>` with `app.js` as its only script.
String _page({String body = ''}) =>
    '<!doctype html><html><head><meta charset="utf-8">'
    '<style>html,body{margin:0;height:100%;background:#c02020}</style>'
    '<script>window.inlineRan = true;</script>'
    '<script src="app.js"></script></head>'
    // Something to see: a picture of a page all one colour counts as none.
    '<body><h1 style="color:#fff">Web area</h1>$body</body></html>';

late Directory _root;
var _storageCount = 0;

/// A controller for a page made of [files] in storage [storage].
({WebAreaController controller, _Files files}) _area(
  Map<String, Object> files, {
  String? storage,
}) {
  final id = storage ?? 'plugin--${(_storageCount++).toRadixString(16)}';
  final origin = 'opencord-plugin://$id';
  final served = _Files(origin, files);
  final controller = WebAreaController(
    WebAreaConfig(
      storageId: id,
      origin: origin,
      entryUrl: '$origin/index.html',
      initScript: _initScript,
      devTools: false,
      files: served,
    ),
  );
  return (controller: controller, files: served);
}

/// Shows [controller] at [frame] in a plain app.
Future<void> _show(
  WidgetTester tester,
  WebAreaController controller, {
  Rect frame = const Rect.fromLTWH(40, 40, 400, 300),
  bool covered = false,
}) async {
  await tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: Stack(
        children: [
          Positioned.fromRect(
            rect: frame,
            child: WebArea(controller: controller, covered: covered),
          ),
        ],
      ),
    ),
  );
  await tester.pump();
}

/// Pumps until [done] or [_wait].
Future<void> _until(
  WidgetTester tester,
  String what,
  bool Function() done,
) async {
  final end = DateTime.now().add(_wait);
  while (!done()) {
    if (DateTime.now().isAfter(end)) fail('timed out waiting for $what');
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// The page's messages, decoded.
List<Map<String, Object?>> _collect(WebAreaController controller) {
  final seen = <Map<String, Object?>>[];
  controller.messages.listen(
    (json) => seen.add(jsonDecode(json) as Map<String, Object?>),
  );
  return seen;
}

bool _xdotool() =>
    Platform.environment['DISPLAY'] != null &&
    Process.runSync('sh', ['-c', 'command -v xdotool']).exitCode == 0;

/// Runs xdotool on the app's window.
Future<void> _xdo(List<String> args) async {
  final result = await Process.run('xdotool', args);
  if (result.exitCode != 0) {
    fail('xdotool ${args.join(' ')}: ${result.stderr}');
  }
}

bool _xmodmap() =>
    Process.runSync('sh', ['-c', 'command -v xmodmap']).exitCode == 0;

/// Puts [keysym] on a free keycode of the display, and gives back what
/// takes it off. xdotool types a character missing from the keymap by
/// mapping a spare keycode for that one key and unmapping it at once; the
/// app reads the key against whichever map it has by then, so the
/// character came through only sometimes. A key already in the map is
/// pressed like any other.
Future<Future<void> Function()> _mapKey(String keysym) async {
  final table = await Process.run('xmodmap', ['-pke']);
  final free = RegExp(
    r'^keycode\s+(\d+)\s*=\s*$',
    multiLine: true,
  ).allMatches(table.stdout as String).map((m) => m.group(1)!).toList();
  if (free.isEmpty) fail('no free keycode for $keysym');
  final code = free.last;
  final set = await Process.run('xmodmap', ['-e', 'keycode $code = $keysym']);
  if (set.exitCode != 0) fail('xmodmap: ${set.stderr}');
  return () async {
    await Process.run('xmodmap', ['-e', 'keycode $code =']);
  };
}

Future<String> _window() async {
  final found = await Process.run('xdotool', [
    'search',
    '--onlyvisible',
    '--pid',
    '$pid',
  ]);
  final ids = (found.stdout as String).trim().split('\n');
  if (ids.first.isEmpty) fail('no window of this process');
  return ids.last;
}

/// A file of [megabytes] zero MiB under the test's root.
File _bigFile(String name, int megabytes) {
  final file = File('${_root.path}/$name');
  final out = file.openSync(mode: FileMode.write);
  final block = Uint8List(1 << 20);
  for (var i = 0; i < megabytes; i++) {
    out.writeFromSync(block);
  }
  out.closeSync();
  return file;
}

/// A file under the test's root holding [base64Text]'s bytes.
File _mediaFile(String name, String base64Text) =>
    File('${_root.path}/$name')..writeAsBytesSync(base64Decode(base64Text));

/// A silent stereo WAV of [megabytes] MiB, 192 kHz 32-bit: heavy, so that
/// 8 MiB of it last only 5.5 s.
File _longRecording(String name, int megabytes) {
  final data = megabytes << 20;
  final header = ByteData(44);
  void text(int at, String value) {
    for (var i = 0; i < value.length; i++) {
      header.setUint8(at + i, value.codeUnitAt(i));
    }
  }

  text(0, 'RIFF');
  header.setUint32(4, data + 36, Endian.little);
  text(8, 'WAVE');
  text(12, 'fmt ');
  header.setUint32(16, 16, Endian.little);
  header.setUint16(20, 1, Endian.little);
  header.setUint16(22, 2, Endian.little);
  header.setUint32(24, 192000, Endian.little);
  header.setUint32(28, 1536000, Endian.little);
  header.setUint16(32, 8, Endian.little);
  header.setUint16(34, 32, Endian.little);
  text(36, 'data');
  header.setUint32(40, data, Endian.little);
  final file = File('${_root.path}/$name');
  final out = file.openSync(mode: FileMode.write)
    ..writeFromSync(header.buffer.asUint8List());
  final block = Uint8List(1 << 20);
  for (var i = 0; i < megabytes; i++) {
    out.writeFromSync(block);
  }
  out.closeSync();
  return file;
}

/// Shows the area, waits for its page's `ready`, lets the app settle, and
/// gives the app's resident memory then; then tells the page to start.
Future<int> _readyThenGo(
  WidgetTester tester,
  WebAreaController controller,
  List<Map<String, Object?>> seen,
) async {
  await _show(tester, controller);
  await _until(tester, 'the page', () => seen.any((m) => m['t'] == 'ready'));
  _expectSurface(controller);
  await tester.pump(const Duration(seconds: 1));
  final before = _residentBytes();
  controller.post('{"t":"event","name":"go","data":null}');
  return before;
}

/// The app's highest resident memory until [done], pumping; fails after
/// 400 s. Standalone, WebKitGTK reads 300 MB in 10-18 s under Xvfb; in the
/// app the GTK main loop shares its time with Flutter's software rendering
/// there, and a loaded machine is slower still. The point is the memory.
Future<int> _peakUntil(
  WidgetTester tester,
  int start,
  bool Function() done,
  List<Map<String, Object?>> seen,
) async {
  var peak = start;
  final end = DateTime.now().add(const Duration(seconds: 400));
  while (!done()) {
    if (DateTime.now().isAfter(end)) fail('never finished ($seen)');
    await tester.pump(const Duration(milliseconds: 100));
    final now = _residentBytes();
    if (now > peak) peak = now;
  }
  return peak;
}

int _residentBytes() {
  final status = File('/proc/self/status').readAsLinesSync();
  final line = status.firstWhere((l) => l.startsWith('VmRSS:'));
  return int.parse(line.split(RegExp(r'\s+'))[1]) * 1024;
}

/// Clips the area to [forced] while it's set, whatever the widget says
/// (web apps CP1 finding 3).
class _ClipPlatform extends ChannelWebAreaPlatform {
  _ClipPlatform({required super.storageRoot});

  static Rect? forced;

  @override
  Future<void> setFrame(
    int area,
    Rect frame, {
    Rect? clip,
    required bool visible,
    double topRadius = 0,
    double bottomRadius = 0,
    bool interactive = true,
  }) => super.setFrame(
    area,
    frame,
    clip: forced ?? clip,
    visible: visible,
    topRadius: topRadius,
    bottomRadius: bottomRadius,
    interactive: interactive,
  );
}

bool _import() =>
    Process.runSync('sh', ['-c', 'command -v import']).exitCode == 0;

/// The colour on the screen at [point] of the app's window, as `#RRGGBB`:
/// what Flutter and the native views draw together.
Future<String> _pixel(String window, Offset point) async {
  final result = await Process.run('import', [
    '-window',
    window,
    '-crop',
    '1x1+${point.dx.round()}+${point.dy.round()}',
    '-depth',
    '8',
    'txt:-',
  ]);
  if (result.exitCode != 0) fail('import: ${result.stderr}');
  final colour = RegExp(
    r'#[0-9A-F]{6}',
  ).firstMatch(result.stdout as String)?.group(0);
  return colour ?? fail('no colour in ${result.stdout}');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    _root = Directory.systemTemp.createTempSync('web-area-');
    WebAreaPlatform.instance = _ClipPlatform(storageRoot: _root.path)
      ..drawInsideFlutter = _inside;
  });

  tearDownAll(() {
    if (_root.existsSync()) _root.deleteSync(recursive: true);
  });

  // Fails if the page isn't loaded from the app's answers, or the policy
  // header doesn't apply (the inline script and `eval` would run).
  testWidgets('it_loads_a_page_with_its_policy_header', (tester) async {
    final (:controller, :files) = _area({
      '/index.html': _page(),
      '/app.js': '''
        var evalRan = false;
        try { eval('evalRan = true'); } catch (e) {}
        ocPost({t: 'ran', inline: window.inlineRan === true, eval: evalRan});
      ''',
    });
    final seen = _collect(controller);
    var loaded = false;
    controller.events.listen((e) => loaded |= e is WebAreaLoaded);
    await _show(tester, controller);

    await _until(tester, 'the page', () => loaded && seen.isNotEmpty);

    _expectSurface(controller);
    expect(controller.availability.value, WebAreaAvailability.ready);
    expect(seen.first, {'t': 'ran', 'inline': false, 'eval': false});
    expect(files.asked.first, endsWith('/index.html'));
    await controller.dispose();
  });

  // Fails if a page paused by its own dialog has no picture: WebKit's
  // snapshot waits for the web process, which waits for the dialog.
  // Skipped with the compositor (the define): the picture stands in for a
  // floating page under a menu; a texture page is drawn by Flutter under it
  // and is never replaced by a picture.
  testWidgets('a_paused_page_still_has_a_picture', skip: _inside, (
    tester,
  ) async {
    final (:controller, files: _) = _area({
      '/index.html': _page(),
      '/app.js': '''
        window.onOpencord = function () { alert('paused'); };
        ocPost({t: 'ready'});
      ''',
    });
    final seen = _collect(controller);
    WebAreaDialogRequest? dialog;
    controller.events.listen((e) {
      if (e is WebAreaDialog) dialog = e.request;
    });
    await _show(tester, controller);
    await _until(tester, 'the page', () => seen.isNotEmpty);
    // Let it draw once.
    await tester.pump(const Duration(milliseconds: 500));

    controller.post('{"t":"event","name":"go","data":null}');
    await _until(tester, 'the alert', () => dialog != null);
    final began = DateTime.now();
    final picture = await controller.snapshot();
    final took = DateTime.now().difference(began);
    // Even when an expectation fails: a page left paused in its dialog
    // would hold up the tests after this one.
    addTearDown(() async {
      picture?.dispose();
      dialog!.answer(ok: true);
      await controller.dispose();
    });

    expect(dialog!.kind, 'alert');
    expect(dialog!.message, 'paused');
    expect(picture, isNotNull, reason: 'no picture after $took');
    expect(took, lessThan(webAreaSnapshotWait));
  });

  // Fails if a big file comes whole without `Range`, a piece is bigger
  // than one answer, or what a page slower than the disk hasn't read piles
  // up in the app (owner, 2026-12-07: large files only in pieces). 600 MB:
  // without the plugin's fixed mmap threshold glibc kept 85 MB here.
  testWidgets('a_large_file_is_read_in_bounded_pieces', (tester) async {
    final big = _bigFile('big.bin', 600);
    final (:controller, files: _) = _area({
      '/index.html': _page(),
      '/big.bin': big,
      '/app.js': '''
        // Starts on the app's word, once the area is up: the app's memory
        // is measured from then.
        window.onOpencord = async function () {
          const whole = await fetch('big.bin');
          ocPost({t: 'whole', status: whole.status,
                  range: whole.headers.get('Content-Range'),
                  accept: whole.headers.get('Accept-Ranges')});
          let total = 0, pieces = 0, largest = 0, size = null;
          while (size === null || total < size) {
            const piece = await fetch('big.bin', {headers: {Range: 'bytes=' + total + '-'}});
            if (piece.status !== 206) throw new Error('a piece came as ' + piece.status);
            size = Number(piece.headers.get('Content-Range').split('/')[1]);
            const got = (await piece.arrayBuffer()).byteLength;
            // A page slower than the disk.
            await new Promise(function (done) { setTimeout(done, 50); });
            total += got;
            pieces++;
            largest = Math.max(largest, got);
          }
          ocPost({t: 'read', total: total, pieces: pieces, largest: largest});
        };
        ocPost({t: 'ready'});
        window.addEventListener('unhandledrejection', function (e) {
          ocPost({t: 'failed', error: String(e.reason)});
        });
      ''',
    });
    final seen = _collect(controller);
    final before = await _readyThenGo(tester, controller, seen);
    final peak = await _peakUntil(
      tester,
      before,
      () => seen.any((m) => m['t'] == 'read' || m['t'] == 'failed'),
      seen,
    );

    expect(seen.firstWhere((m) => m['t'] == 'whole', orElse: () => {}), {
      't': 'whole',
      'status': 416,
      'range': 'bytes */${600 << 20}',
      'accept': 'bytes',
    });
    expect(seen.last, {
      't': 'read',
      'total': 600 << 20,
      'pieces': 75,
      'largest': webAreaPieceBytes,
    });
    expect(peak - before, lessThan(50 << 20));
    await controller.dispose();
    big.deleteSync();
  });

  // Fails if a page that asks for a file and then doesn't read it gets
  // more than one piece held for it in the app.
  testWidgets('a_page_that_stops_reading_holds_one_piece', (tester) async {
    final big = _bigFile('stalled.bin', 300);
    final (:controller, files: _) = _area({
      '/index.html': _page(),
      '/stalled.bin': big,
      '/app.js': '''
        window.onOpencord = async function () {
          const piece = await fetch('stalled.bin', {headers: {Range: 'bytes=0-'}});
          ocPost({t: 'piece', status: piece.status,
                  range: piece.headers.get('Content-Range')});
          window.kept = piece; // Never read.
        };
        ocPost({t: 'ready'});
      ''',
    });
    final seen = _collect(controller);
    final before = await _readyThenGo(tester, controller, seen);
    await _until(
      tester,
      'the answer',
      () => seen.any((m) => m['t'] == 'piece' || m['t'] == 'failed'),
    );
    final watchUntil = DateTime.now().add(const Duration(seconds: 8));
    final peak = await _peakUntil(
      tester,
      before,
      () => DateTime.now().isAfter(watchUntil),
      seen,
    );

    expect(seen.last, {
      't': 'piece',
      'status': 206,
      'range': 'bytes 0-${webAreaPieceBytes - 1}/${300 << 20}',
    });
    expect(peak - before, lessThan(50 << 20));
    await controller.dispose();
    big.deleteSync();
  });

  // Fails if `<audio>` and `<video>` can't play the plugin's own files or
  // Opencord's: WebKitGTK's player takes only the schemes it knows.
  testWidgets('audio_and_video_play_from_the_plugins_own_address', (
    tester,
  ) async {
    final tone = _mediaFile('tone.ogg', toneOggBase64);
    final clip = _mediaFile('clip.webm', clipWebmBase64);
    final (:controller, files: _) = _area({
      '/index.html': _page(
        body: '<video id="written" src="clip.webm" muted autoplay></video>',
      ),
      '/tone.ogg': tone,
      '/clip.webm': clip,
      '/_opencord/attachment/7.ogg': tone,
      '/app.js': '''
        function playing(el) {
          return new Promise(function (done) {
            function answer(more) {
              el.ontimeupdate = el.onerror = null;
              done(more);
            }
            el.onerror = function () { answer({error: el.error.code}); };
            el.ontimeupdate = function () {
              if (el.currentTime < 0.2) return;
              answer({path: new URL(el.currentSrc).pathname,
                      seconds: Math.round(el.duration),
                      width: el.videoWidth || 0});
            };
            if (el.error) el.onerror();
          });
        }
        function made(tag, src) {
          const el = document.createElement(tag);
          el.muted = true;
          document.body.append(el);
          const result = playing(el);
          el.src = src;
          el.play().catch(function () {});
          return result;
        }
        window.addEventListener('DOMContentLoaded', async function () {
          ocPost({t: 'played',
                  written: await playing(document.getElementById('written')),
                  audio: await made('audio', 'tone.ogg'),
                  video: await made('video', 'clip.webm'),
                  attachment: await made('audio', '/_opencord/attachment/7.ogg')});
        });
      ''',
    });
    final seen = _collect(controller);
    await _show(tester, controller);
    await _until(tester, 'playback', () => seen.any((m) => m['t'] == 'played'));

    _expectSurface(controller);
    expect(seen.last, {
      't': 'played',
      'written': {'path': '/clip.webm', 'seconds': 2, 'width': 64},
      'audio': {'path': '/tone.ogg', 'seconds': 2, 'width': 0},
      'video': {'path': '/clip.webm', 'seconds': 2, 'width': 64},
      'attachment': {
        'path': '/_opencord/attachment/7.ogg',
        'seconds': 2,
        'width': 0,
      },
    });
    await controller.dispose();
  });

  // Fails if a media element gets only one piece of a file after a seek: its
  // player takes the end of an answer for the end of the file.
  testWidgets('a_long_recording_plays_to_its_end_after_a_seek', (tester) async {
    final long = _longRecording('long.wav', 24);
    final (:controller, files: _) = _area({
      '/index.html': _page(),
      '/long.wav': long,
      '/app.js': '''
        window.addEventListener('DOMContentLoaded', function () {
          const el = document.createElement('audio');
          el.muted = true;
          let heard = 0;
          el.onerror = function () { ocPost({t: 'ended', error: el.error.code}); };
          el.onloadedmetadata = function () {
            el.onloadedmetadata = null;
            el.currentTime = el.duration / 4;
            el.play().catch(function () {});
          };
          el.ontimeupdate = function () {
            if (el.currentTime < el.duration - 0.5) heard = el.currentTime;
          };
          el.onended = function () {
            ocPost({t: 'ended', seconds: Math.round(el.duration),
                    heard: Math.round(heard)});
          };
          document.body.append(el);
          el.src = 'long.wav';
        });
      ''',
    });
    final seen = _collect(controller);
    await _show(tester, controller);
    await _until(tester, 'the end', () => seen.any((m) => m['t'] == 'ended'));

    _expectSurface(controller);
    expect(seen.last['error'], isNull);
    expect(seen.last['seconds'], 16);
    // One 8 MiB piece from the quarter would stop near 10 s.
    expect(seen.last['heard'], greaterThan(14));
    await controller.dispose();
    long.deleteSync();
  });

  // Fails if the engine's file chooser doesn't go through the app, or the
  // page doesn't get the picked file from disk.
  testWidgets('a_picked_file_is_a_disk_backed_file', (tester) async {
    if (!_xdotool()) {
      markTestSkipped('xdotool or DISPLAY missing: picking needs a click');
      return;
    }
    _pointerThroughFlutter();
    final picked = File('${_root.path}/notes.txt')..writeAsStringSync('hello');
    final (:controller, files: _) = _area({
      '/index.html': _page(
        body:
            '<input id="f" type="file" '
            'style="position:fixed;left:0;top:0;width:100%;height:100%">',
      ),
      '/app.js': '''
        document.addEventListener('DOMContentLoaded', function () {
          const input = document.getElementById('f');
          input.addEventListener('change', async function () {
            const file = input.files[0];
            ocPost({t: 'picked', name: file.name, size: file.size,
                    text: await file.text()});
          });
          ocPost({t: 'ready'});
        });
      ''',
    });
    final seen = _collect(controller);
    WebAreaFileRequest? request;
    controller.events.listen((e) {
      if (e is WebAreaChooseFiles) request = e.request;
    });
    const frame = Rect.fromLTWH(40, 40, 400, 300);
    await _show(tester, controller, frame: frame);
    await _until(tester, 'the page', () => seen.isNotEmpty);
    _expectSurface(controller);
    await tester.pump(const Duration(milliseconds: 300));

    final window = await _window();
    await _xdo(['mousemove', '--window', window, '200', '150']);
    await _xdo(['click', '1']);
    await _until(tester, 'the chooser', () => request != null);
    request!.answer([picked.path]);
    await _until(tester, 'the picked file', () => seen.length > 1);

    expect(seen[1], {
      't': 'picked',
      'name': 'notes.txt',
      'size': 5,
      'text': 'hello',
    });
    _pointerBack();
    await controller.dispose();
  });

  // Fails if a clicked `window.open` reaches no one: WebKit asks for a
  // window for it, not for a navigation. A clicked link that targets a new
  // window must be offered once, not twice.
  testWidgets('a_clicked_new_window_is_offered_to_the_app', (tester) async {
    if (!_xdotool()) {
      markTestSkipped('xdotool or DISPLAY missing: needs a click');
      return;
    }
    _pointerThroughFlutter();
    const fill = 'position:fixed;left:0;width:100%;height:50%';
    final (:controller, files: _) = _area({
      '/index.html': _page(
        body:
            '<button id="open" style="$fill;top:0">open</button>'
            '<a href="https://example.com/blank" target="_blank" '
            'style="$fill;top:50%">link</a>',
      ),
      '/app.js': '''
        document.addEventListener('DOMContentLoaded', function () {
          document.getElementById('open').addEventListener('click', function () {
            window.open('https://example.com/opened');
          });
          ocPost({t: 'ready'});
        });
      ''',
    });
    final seen = _collect(controller);
    final links = <WebAreaOpenLink>[];
    controller.events.listen((e) {
      if (e is WebAreaOpenLink) links.add(e);
    });
    await _show(tester, controller);
    await _until(tester, 'the page', () => seen.isNotEmpty);
    _expectSurface(controller);
    await tester.pump(const Duration(milliseconds: 300));

    final window = await _window();
    await _xdo(['mousemove', '--window', window, '200', '90']);
    await _xdo(['click', '1']);
    await _until(tester, 'the window.open', () => links.isNotEmpty);
    await _xdo(['mousemove', '--window', window, '200', '270']);
    await _xdo(['click', '1']);
    await _until(tester, 'the link', () => links.length > 1);
    await tester.pump(const Duration(milliseconds: 500));

    expect(links.map((e) => e.url), [
      'https://example.com/opened',
      'https://example.com/blank',
    ]);
    for (final link in links) {
      expect(link.sincePressMs, isNotNull, reason: link.url);
    }
    _pointerBack();
    await controller.dispose();
  });

  // Fails if typing (an accented letter too) doesn't reach the page, or an
  // app shortcut reaches it instead of the app.
  testWidgets('keystrokes_reach_the_page_and_app_shortcuts_do_not', (
    tester,
  ) async {
    if (!_xdotool() || !_xmodmap()) {
      markTestSkipped('xdotool, xmodmap or DISPLAY missing: typing needs it');
      return;
    }
    _pointerThroughFlutter();
    addTearDown(await _mapKey('eacute'));
    final (:controller, files: _) = _area({
      '/index.html': _page(
        body:
            '<input id="t" style="position:fixed;left:0;top:0;'
            'width:100%;height:100%">',
      ),
      '/app.js': '''
        document.addEventListener('DOMContentLoaded', function () {
          const input = document.getElementById('t');
          const keys = [];
          input.addEventListener('focus', function () {
            ocPost({t: 'focused'});
          });
          input.addEventListener('keydown', function (e) {
            keys.push((e.ctrlKey ? 'ctrl+' : '') + e.key);
          });
          input.addEventListener('input', function () {
            ocPost({t: 'typed', value: input.value, keys: keys.join(' ')});
          });
          window.onOpencord = function () {
            ocPost({t: 'keys', value: input.value, keys: keys.join(' ')});
          };
          ocPost({t: 'ready'});
        });
      ''',
    });
    controller.shortcuts = const [
      SingleActivator(LogicalKeyboardKey.keyK, control: true),
    ];
    final seen = _collect(controller);
    final shortcuts = <int>[];
    controller.events.listen((e) {
      if (e is WebAreaShortcut) shortcuts.add(e.index);
    });
    await _show(tester, controller);
    await _until(tester, 'the page', () => seen.isNotEmpty);
    _expectSurface(controller);
    await tester.pump(const Duration(milliseconds: 300));

    final window = await _window();
    await _xdo(['mousemove', '--window', window, '200', '150']);
    await _xdo(['click', '1']);
    // Typing before the click has put the focus in the page lost the
    // first letter now and then.
    await _until(
      tester,
      'the focus',
      () => seen.any((m) => m['t'] == 'focused'),
    );
    await _xdo(['type', '--delay', '50', 'hé']);
    await _xdo(['key', 'ctrl+k']);
    await _until(tester, 'the shortcut', () => shortcuts.isNotEmpty);
    controller.post('{"t":"event","name":"report","data":null}');
    await _until(tester, 'the report', () => seen.any((m) => m['t'] == 'keys'));

    final report = seen.lastWhere((m) => m['t'] == 'keys');
    expect(report['value'], 'hé');
    expect(report['keys'], isNot(contains('ctrl+k')));
    expect(shortcuts, [0]);
    _pointerBack();
    await controller.dispose();
  });

  // Fails if two storage ids share `localStorage`, or a storage loses it
  // when its context goes and comes back.
  // Fails if a hidden or closed area keeps the keyboard: keys would go
  // nowhere while an Opencord dialog or menu is over the page.
  testWidgets('a_hidden_page_gives_the_keyboard_back', (tester) async {
    if (!_xdotool()) {
      markTestSkipped('xdotool or DISPLAY missing: typing needs it');
      return;
    }
    _pointerThroughFlutter();
    final app = <LogicalKeyboardKey>[];
    bool record(KeyEvent event) {
      if (event is KeyDownEvent) app.add(event.logicalKey);
      return false;
    }

    HardwareKeyboard.instance.addHandler(record);
    addTearDown(() => HardwareKeyboard.instance.removeHandler(record));
    final (:controller, files: _) = _area({
      '/index.html': _page(
        body:
            '<input id="i" '
            'style="position:fixed;left:0;top:0;width:100%;height:100%">',
      ),
      '/app.js': '''
        document.addEventListener('DOMContentLoaded', function () {
          const input = document.getElementById('i');
          input.addEventListener('input', function () {
            ocPost({t: 'text', value: input.value});
          });
          ocPost({t: 'ready'});
        });
      ''',
    });
    final seen = _collect(controller);
    String? typed() =>
        seen.lastWhere((m) => m['t'] == 'text', orElse: () => {})['value']
            as String?;
    await _show(tester, controller);
    await _until(tester, 'the page', () => seen.isNotEmpty);
    _expectSurface(controller);
    await tester.pump(const Duration(milliseconds: 300));

    final window = await _window();
    await _xdo(['mousemove', '--window', window, '200', '150']);
    await _xdo(['click', '1']);
    await _until(tester, 'the page focused', () => controller.pageFocused);
    await _xdo(['key', 'a']);
    await _until(tester, 'a in the page', () => typed() == 'a');
    expect(app, isNot(contains(LogicalKeyboardKey.keyA)));

    // The page hides only once its picture is on screen, which takes frames
    // that only pumping draws here: wait for that, not for a length of time.
    // A texture page (the define) isn't hidden: it gives the keyboard back
    // as it is covered, and the line says when the native part has that.
    final steps = <String>[];
    final logger = webAreaLogger;
    webAreaLogger = steps.add;
    addTearDown(() => webAreaLogger = logger);
    await _show(tester, controller, covered: true);
    final hidden = _inside
        ? 'keys ${controller.area} back to the app'
        : 'view-hidden';
    await _until(
      tester,
      'the page hidden',
      () => steps.any((step) => step.contains(hidden)),
    );
    await _xdo(['key', 'b']);
    await _until(
      tester,
      'b in the app while covered',
      () => app.contains(LogicalKeyboardKey.keyB),
    );

    await _show(tester, controller);
    await tester.pump(const Duration(milliseconds: 500));
    await _xdo(['key', 'c']);
    await _until(tester, 'c back in the page', () => typed() == 'ac');

    await tester.pumpWidget(const SizedBox());
    await controller.dispose();
    await tester.pump(const Duration(milliseconds: 300));
    await _xdo(['key', 'd']);
    await _until(
      tester,
      'd in the app once the page is gone',
      () => app.contains(LogicalKeyboardKey.keyD),
    );
    _pointerBack();
  });

  testWidgets('storage_is_per_storage_id', (tester) async {
    Map<String, Object> files() => {
      '/index.html': _page(),
      '/app.js': '''
        const before = localStorage.getItem('x');
        localStorage.setItem('x', 'kept');
        ocPost({t: 'storage', before: before});
      ''',
    };
    Future<Object?> visit(String storage) async {
      final (:controller, files: _) = _area(files(), storage: storage);
      final seen = _collect(controller);
      await _show(tester, controller);
      await _until(tester, 'the page', () => seen.isNotEmpty);
      _expectSurface(controller);
      // localStorage reaches the disk shortly after the write.
      await tester.pump(const Duration(seconds: 1));
      await controller.dispose();
      await tester.pumpWidget(const SizedBox());
      return seen.first['before'];
    }

    expect(await visit('plugin--aaaaaaaaaaaa'), isNull);
    expect(await visit('plugin--bbbbbbbbbbbb'), isNull);
    expect(await visit('plugin--aaaaaaaaaaaa'), 'kept');
    expect(
      await WebAreaPlatform.storageSize('plugin--aaaaaaaaaaaa'),
      greaterThan(0),
    );
    await WebAreaPlatform.clearStorage('plugin--aaaaaaaaaaaa');
    expect(await WebAreaPlatform.storageSize('plugin--aaaaaaaaaaaa'), 0);
    expect(await visit('plugin--aaaaaaaaaaaa'), isNull);
  });

  // Fails if the native view doesn't take its widget's size when the
  // widget moves and grows.
  testWidgets('the_area_follows_its_widget', (tester) async {
    final (:controller, files: _) = _area({
      '/index.html': _page(),
      '/app.js': '''
        function size() {
          ocPost({t: 'size', w: window.innerWidth, h: window.innerHeight});
        }
        window.addEventListener('resize', size);
        size();
      ''',
    });
    final seen = _collect(controller);
    await _show(
      tester,
      controller,
      frame: const Rect.fromLTWH(40, 40, 400, 300),
    );
    await _until(
      tester,
      'the first size',
      () => seen.any((m) => m['w'] == 400 && m['h'] == 300),
    );
    _expectSurface(controller);

    await _show(
      tester,
      controller,
      frame: const Rect.fromLTWH(200, 120, 500, 260),
    );

    await _until(
      tester,
      'the new size',
      () => seen.any((m) => m['w'] == 500 && m['h'] == 260),
    );
    await controller.dispose();
  });

  // Fails if a covered area doesn't show a picture of the page in its
  // place (a menu over it would show a hole).
  // Fails if a clipped area reflows to the clip instead of keeping its
  // size, or shows (and takes clicks) outside the clip.
  // Skipped with the compositor (the define): Flutter clips a texture page
  // as any widget, and the forced clip here is the floating view's own.
  testWidgets('a_clipped_area_is_cropped_not_reflowed', skip: _inside, (
    tester,
  ) async {
    final (:controller, files: _) = _area({
      '/index.html': _page(),
      '/app.js': '''
        document.addEventListener('mousedown', function (e) {
          ocPost({t: 'press', x: e.clientX});
        });
        ocPost({t: 'size', w: window.innerWidth, h: window.innerHeight});
      ''',
    });
    final seen = _collect(controller);
    const frame = Rect.fromLTWH(40, 40, 400, 300);
    _ClipPlatform.forced = const Rect.fromLTWH(40, 40, 200, 300);
    addTearDown(() => _ClipPlatform.forced = null);
    await _show(tester, controller, frame: frame);
    await _until(tester, 'the size', () => seen.isNotEmpty);

    expect(seen.first, {'t': 'size', 'w': 400, 'h': 300});
    if (_xdotool()) {
      final window = await _window();
      // Outside the clip: nothing reaches the page.
      await _xdo(['mousemove', '--window', window, '340', '150']);
      await _xdo(['click', '1']);
      await tester.pump(const Duration(milliseconds: 500));
      expect(seen.where((m) => m['t'] == 'press'), isEmpty);
      // Inside it: the page gets the press where it is.
      await _xdo(['mousemove', '--window', window, '140', '150']);
      await _xdo(['click', '1']);
      await _until(
        tester,
        'the press',
        () => seen.any((m) => m['t'] == 'press'),
      );
      expect(seen.lastWhere((m) => m['t'] == 'press')['x'], 100);
    } else {
      markTestSkipped(
        'xdotool or DISPLAY missing: the crop is checked by a click',
      );
    }
    await controller.dispose();
  });

  // Skipped with the compositor (the define): a covered texture page goes
  // on being drawn under the cover; no picture stands in for it.
  testWidgets('a_covered_area_shows_a_picture', skip: _inside, (tester) async {
    final (:controller, files: _) = _area({
      '/index.html': _page(),
      '/app.js': "ocPost({t: 'ready'});",
    });
    final seen = _collect(controller);
    await _show(tester, controller);
    await _until(tester, 'the page', () => seen.isNotEmpty);
    await tester.pump(const Duration(milliseconds: 500));

    await _show(tester, controller, covered: true);
    await _until(tester, 'the picture', () {
      final images = tester.widgetList<RawImage>(find.byType(RawImage));
      return images.any((image) => image.image != null);
    });
    await controller.dispose();
  });

  // The view floats above Flutter, so a Flutter clip can't round it. Fails
  // if the bottom corners stay square, or the top ones are cut too. Skipped
  // with the compositor (the define): a texture page is clipped by Flutter
  // like any widget, so the floating view's own rounding isn't used.
  testWidgets('the_corners_are_round', skip: _inside, (tester) async {
    if (!_xdotool() || !_import()) {
      markTestSkipped('needs xdotool and ImageMagick in the display');
      return;
    }
    final (:controller, files: _) = _area({
      '/index.html': _page(),
      '/app.js': "ocPost({t: 'ready'});",
    });
    final seen = _collect(controller);
    const frame = Rect.fromLTWH(40, 40, 400, 300);
    Future<void> show(double radius, {double top = 0}) => tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ColoredBox(
          color: const Color(0xFF20C020),
          child: Stack(
            children: [
              Positioned.fromRect(
                rect: frame,
                child: WebArea(
                  controller: controller,
                  topRadius: top,
                  bottomRadius: radius,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await show(40);
    await _until(tester, 'the page', () => seen.isNotEmpty);
    await tester.pump(const Duration(seconds: 1));
    final window = await _window();

    const page = '#C02020', behind = '#20C020';
    expect(
      await _pixel(window, frame.bottomLeft + const Offset(3, -3)),
      behind,
    );
    expect(
      await _pixel(window, frame.bottomRight + const Offset(-3, -3)),
      behind,
    );
    expect(await _pixel(window, frame.topLeft + const Offset(3, 3)), page);
    expect(
      await _pixel(window, frame.bottomCenter + const Offset(0, -3)),
      page,
    );

    // All four, as an activity's tile has them.
    await show(40, top: 40);
    await tester.pump(const Duration(seconds: 1));
    for (final corner in [
      frame.topLeft + const Offset(3, 3),
      frame.topRight + const Offset(-3, 3),
      frame.bottomLeft + const Offset(3, -3),
    ]) {
      expect(await _pixel(window, corner), behind, reason: '$corner');
    }
    expect(await _pixel(window, frame.topCenter + const Offset(0, 3)), page);

    // Square again when the radius goes.
    await show(0);
    await tester.pump(const Duration(seconds: 1));
    expect(await _pixel(window, frame.bottomLeft + const Offset(3, -3)), page);
    await controller.dispose();
  });

  // A page that isn't interactive is a preview. Fails if a press reaches
  // it, doesn't reach the Flutter widget under it, or counts as a press in
  // the page (which would let it open links and read the clipboard).
  testWidgets('a_preview_leaves_presses_to_the_app', (tester) async {
    if (!_xdotool()) {
      markTestSkipped('needs xdotool in the display');
      return;
    }
    final (:controller, files: _) = _area({
      '/index.html': _page(),
      '/app.js': """
        addEventListener('mousedown', function () { ocPost({t: 'down'}); });
        window.onOpencord = function () { ocPost({t: 'pong'}); };
        ocPost({t: 'ready'});
      """,
    });
    final seen = _collect(controller);
    final pressed = <int?>[];
    controller.messagesWithPress.listen((message) {
      if (message.json.contains('pong')) pressed.add(message.sincePressMs);
    });
    var taps = 0;
    // The test binding keeps the system's own clicks from the app unless
    // told otherwise.
    final binding = IntegrationTestWidgetsFlutterBinding.instance;
    binding.shouldPropagateDevicePointerEvents = true;
    Future<void> show({required bool interactive}) => tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => taps++,
              ),
            ),
            Positioned.fromRect(
              rect: const Rect.fromLTWH(40, 40, 400, 300),
              child: WebArea(controller: controller, interactive: interactive),
            ),
          ],
        ),
      ),
    );
    int downs() => seen.where((m) => m['t'] == 'down').length;
    await show(interactive: false);
    await _until(tester, 'the page', () => seen.isNotEmpty);
    _expectSurface(controller);
    await tester.pump(const Duration(milliseconds: 500));
    final window = await _window();
    Future<void> click() async {
      await _xdo(['mousemove', '--window', window, '200', '150']);
      await _xdo(['click', '1']);
      await tester.pump(const Duration(milliseconds: 500));
    }

    await click();
    expect(taps, 1);
    expect(downs(), 0);
    controller.post('{"t":"event","name":"ping","data":null}');
    await _until(tester, 'the pong', () => pressed.isNotEmpty);
    expect(pressed.last, isNull);

    await show(interactive: true);
    await tester.pump(const Duration(milliseconds: 300));
    await click();
    await _until(tester, 'the press in the page', () => downs() == 1);
    expect(taps, 1);

    // A preview again: the press made a moment ago doesn't count either.
    await show(interactive: false);
    await tester.pump(const Duration(milliseconds: 300));
    controller.post('{"t":"event","name":"ping","data":null}');
    await _until(tester, 'the second pong', () => pressed.length > 1);
    expect(pressed.last, isNull);
    await click();
    expect(taps, 2);
    expect(downs(), 1);
    // Before the test ends: the binding checks it's as it was.
    binding.shouldPropagateDevicePointerEvents = false;
    await controller.dispose();
  });
}
