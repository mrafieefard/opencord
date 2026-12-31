import 'dart:convert';
import 'dart:ffi' hide Size;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:opencord_web_area/opencord_web_area.dart';

import 'web_area_media_files.dart';

// Linux plugin pages drawn inside Flutter through the app's compositor
// (Linux compositor pages plan, Task 4), and the falls back to today's
// floating page. Each run of this file picks its tests by its environment,
// as CI runs it three times (Task 9):
//
//   OC_WEB_FORCE_COMPOSITOR=1 --dart-define=WEB_AREA_ENGINE=compositor
//     the pages drawn inside (the `inside` group);
//   the same and OC_WEB_HELPER_PATH=/nonexistent
//     a_plugin_whose_helper_cant_start_gets_floating_pages;
//   the same with OC_WEB_HELPER_PATH=<build>/compositor-tests/oc_hostile_helper
//   and OC_HOSTILE_MODE=exit-after-created
//     a_helper_that_dies_before_drawing_brings_its_page_back_floating;
//   ... and OC_HOSTILE_MODE=trap-after-created, and again with
//   trap-before-created (ASAN_OPTIONS=detect_leaks=0 for that helper)
//     a_helper_whose_sandbox_cant_start_shows_why;
//   ... and OC_HOSTILE_MODE=gone-again-and-again
//     a_helper_that_repeats_itself_gets_one_line_in_the_log;
//   neither variable (Xvfb is X11)
//     without_the_variable_x11_gets_floating_pages;
//   FORCE and the define with XKB_CONFIG_ROOT=<an empty directory> (the
//   compositor's first keymap won't compile, so it can't start)
//     a_compositor_that_cant_start_says_why_from_then_on.
// The first run, under tests/audio/private-sink.sh (a throwaway audio
// server), also plays sound:
//     sound_from_a_page_in_the_helper_reaches_the_audio_server.
//
// Each run, as every local run that opens a window:
//   env -u WAYLAND_DISPLAY -u DISPLAY GDK_BACKEND=x11 xvfb-run -a \
//     flutter test integration_test/web_area_inside_test.dart -d linux ...

const _inside = String.fromEnvironment('WEB_AREA_ENGINE') == 'compositor';
final _forced = Platform.environment['OC_WEB_FORCE_COMPOSITOR'] == '1';
final _noHelper = Platform.environment['OC_WEB_HELPER_PATH'] != null;
// The compositor tests' hostile helper (OC_WEB_HELPER_PATH) and how it
// dies (hostile_helper.c).
final _hostile = Platform.environment['OC_HOSTILE_MODE'];

// The page compositor can't start in this run: it builds its first keymap
// from xkbcommon's rules, which aren't there. (A root that doesn't exist
// is passed over for the system's own.)
final _noCompositor = () {
  final root = Platform.environment['XKB_CONFIG_ROOT'];
  return root != null &&
      Directory(root).existsSync() &&
      !File('$root/rules/evdev').existsSync();
}();

/// The pages drawn inside run: the define, the variable, a real helper.
final _drawnInside =
    Platform.isLinux && _inside && _forced && !_noHelper && !_noCompositor;

const _policy =
    "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; "
    "img-src 'self' data:; connect-src 'self'; object-src 'none'; "
    "base-uri 'none'; form-action 'none'";

// Stands in for the bridge: a message each way.
const _initScript = '''
(function () {
  var post = function (s) {
    window.webkit.messageHandlers.opencord.postMessage(s);
  };
  window.ocPost = function (m) { post(JSON.stringify(m)); };
  window.__opencordReceive = function (m) {
    if (window.onApp) { window.onApp(m); return; }
    window.ocPost({t: 'echo', got: m});
  };
})();
''';

class _Files implements WebAreaFiles {
  _Files(this.origin, this.files, {this.policy = _policy});

  final String origin;

  /// Text, bytes (media), or a file on disk, answered as the app answers a
  /// plugin's files: `Range` requests get pieces of it.
  final Map<String, Object> files;
  final String policy;

  @override
  Future<WebAreaResponse> fetch(String url) async {
    final path = url.startsWith(origin)
        ? url.substring(origin.length).split('#').first.split('?').first
        : '';
    final file = files[path];
    if (file case final File onDisk) {
      return WebAreaResponse.file(
        status: 200,
        headers: {
          'Content-Security-Policy': policy,
          'X-Content-Type-Options': 'nosniff',
          'Content-Type': path.endsWith('.ogg') ? 'audio/ogg' : 'video/webm',
        },
        path: onDisk.path,
      );
    }
    return WebAreaResponse.bytes(
      status: file == null ? 404 : 200,
      headers: {
        'Content-Security-Policy': policy,
        'X-Content-Type-Options': 'nosniff',
        'Content-Type': path.endsWith('.js')
            ? 'text/javascript; charset=utf-8'
            : path.endsWith('.ogg')
            ? 'audio/ogg'
            : path.endsWith('.webm')
            ? 'video/webm'
            : 'text/html; charset=utf-8',
      },
      bytes: switch (file) {
        final Uint8List bytes => bytes,
        final String text => Uint8List.fromList(utf8.encode(text)),
        _ => Uint8List(0),
      },
    );
  }
}

/// The policy the core sends with a plugin's page (`views/web/policy.rs`),
/// for the media test: its media come from the page's own address.
const _appPolicy =
    "default-src 'none'; script-src 'self' https: 'wasm-unsafe-eval'; "
    "style-src 'self' 'unsafe-inline' https:; "
    "img-src 'self' data: blob: https:; media-src 'self' data: blob: https:; "
    "font-src 'self' data: https:; connect-src 'self' https: wss:; "
    "worker-src 'self'; frame-src https:; child-src 'none'; "
    "object-src 'none'; form-action 'none'; base-uri 'none'; "
    "manifest-src 'none'; frame-ancestors 'none'";

/// A page whose colour changes every frame it draws, with a 40×20 strip at
/// its top left of black and white columns one device pixel wide each
/// (black first); any message from the app makes it report its scale and
/// size, and `{t: 'still'}` keeps its colour from then on.
const _animated = {
  '/index.html':
      '<!doctype html><html><head><meta charset="utf-8">'
      '<style>html,body{margin:0;height:100%}</style>'
      '<script src="app.js"></script></head><body></body></html>',
  '/app.js': '''
    var n = 0, strip = null, stripRatio = 0, still = false;
    function drawStrip() {
      if (!strip) {
        strip = document.createElement('canvas');
        strip.style.cssText =
            'position:fixed;left:0;top:0;width:40px;height:20px';
        document.body.appendChild(strip);
      }
      stripRatio = devicePixelRatio;
      strip.width = 40 * stripRatio;
      strip.height = 20 * stripRatio;
      var g = strip.getContext('2d');
      g.fillStyle = '#fff';
      g.fillRect(0, 0, strip.width, strip.height);
      g.fillStyle = '#000';
      for (var x = 0; x < strip.width; x += 2) g.fillRect(x, 0, 1, strip.height);
    }
    function tick() {
      n++;
      if (stripRatio !== devicePixelRatio) drawStrip();
      if (!still) document.body.style.background =
          'rgb(' + (n * 7 % 256) + ',' + (n * 13 % 256) + ',' + (n * 3 % 256) + ')';
      requestAnimationFrame(tick);
    }
    window.onApp = function (m) {
      if (m.t === 'still') still = true;
      ocPost({t: 'report', ratio: devicePixelRatio, width: innerWidth,
              height: innerHeight, frames: n});
    };
    addEventListener('load', function () {
      requestAnimationFrame(tick);
      ocPost({t: 'ready'});
    });
  ''',
};

/// A tall page that reports where it scrolled to.
const _tall = {
  '/index.html':
      '<!doctype html><html><head><meta charset="utf-8">'
      '<style>html,body{margin:0}</style>'
      '<script src="app.js"></script></head>'
      '<body><div style="height:5000px;background:'
      'linear-gradient(#fff,#00f)"></div></body></html>',
  '/app.js': '''
    var last = -1;
    setInterval(function () {
      if (scrollY !== last) { last = scrollY; ocPost({t: 'y', y: scrollY}); }
    }, 50);
    addEventListener('load', function () { ocPost({t: 'ready'}); });
  ''',
};

/// A page tall and wide, that reports where it scrolled to both ways.
const _plane = {
  '/index.html':
      '<!doctype html><html><head><meta charset="utf-8">'
      '<style>html,body{margin:0}</style>'
      '<script src="app.js"></script></head>'
      '<body><div style="width:5000px;height:5000px;background:'
      'linear-gradient(45deg,#fff,#00f)"></div></body></html>',
  '/app.js': '''
    var last = '';
    setInterval(function () {
      var now = scrollX + ',' + scrollY;
      if (now !== last) {
        last = now;
        ocPost({t: 'at', x: scrollX, y: scrollY});
      }
    }, 50);
    addEventListener('load', function () { ocPost({t: 'ready'}); });
  ''',
};

/// A `<select>` at the bottom of the page, with more options than fit.
final _select = {
  '/index.html':
      '<!doctype html><html><head><meta charset="utf-8">'
      '<style>html,body{margin:0;height:100%}'
      '#s{position:absolute;left:20px;bottom:10px;width:200px;height:30px}'
      '</style><script src="app.js"></script></head><body>'
      '<select id="s">'
      '${'<option>An option of the list</option>' * 30}'
      '</select></body></html>',
  '/app.js': '''
    addEventListener('load', function () {
      requestAnimationFrame(function () { ocPost({t: 'ready'}); });
    });
  ''',
};

/// A page with a `<select>` at (20, 20), 200×30, that says each move, press
/// and release of the pointer on it, and the option chosen.
final _pressed = {
  '/index.html':
      '<!doctype html><html><head><meta charset="utf-8">'
      '<style>html,body{margin:0;height:100%;background:#dde}'
      '#s{position:absolute;left:20px;top:20px;width:200px;height:30px}'
      '</style><script src="app.js"></script></head><body>'
      '<select id="s"><option>first</option>'
      '${'<option>another</option>' * 5}</select></body></html>',
  '/app.js': '''
    ['pointermove', 'pointerdown', 'pointerup'].forEach(function (type) {
      addEventListener(type, function (e) {
        ocPost({t: type, x: e.clientX, buttons: e.buttons});
      });
    });
    addEventListener('load', function () {
      document.getElementById('s').addEventListener('change', function (e) {
        ocPost({t: 'chosen', value: e.target.value});
      });
      requestAnimationFrame(function () { ocPost({t: 'ready'}); });
    });
  ''',
};

String _id(int n) => 'plugin--${n.toRadixString(16).padLeft(12, 'e')}';

WebAreaController _controller(
  String id,
  Map<String, Object> files, {
  String policy = _policy,
}) {
  final origin = 'opencord-plugin://$id';
  final controller = WebAreaController(
    WebAreaConfig(
      storageId: id,
      origin: origin,
      entryUrl: '$origin/index.html',
      initScript: _initScript,
      devTools: false,
      files: _Files(origin, files, policy: policy),
    ),
  );
  // A test that fails before its end closes its pages here, so the next
  // test's helpers are its own.
  addTearDown(controller.dispose);
  return controller;
}

/// Counts where the app told the native part its pages are.
class _CountingPlatform extends ChannelWebAreaPlatform {
  _CountingPlatform({required super.storageRoot});

  int frames = 0;

  @override
  Future<void> setFrame(
    int area,
    Rect frame, {
    required bool visible,
    Rect? clip,
    double topRadius = 0,
    double bottomRadius = 0,
    bool interactive = true,
  }) {
    frames++;
    return super.setFrame(
      area,
      frame,
      visible: visible,
      clip: clip,
      topRadius: topRadius,
      bottomRadius: bottomRadius,
      interactive: interactive,
    );
  }
}

/// GTK's calls that a desktop's settings and window manager make: the scale
/// of the app's X display, changed while it runs, and its window's size.
/// Only from GTK's thread, which Dart's is here.
///
/// Both draw at once ([WidgetTester.pump]), and need something drawn over
/// the whole window, as the app has. When the window grows, Flutter 3.44
/// waits 100 ms for its frame at the new size, and then uploads one of that
/// size from the old frame's smaller buffer (`fl_compositor_opengl_render`,
/// where GL contexts aren't shared, as in Xvfb): with a late frame, or an
/// empty one, which it passes over, the app crashes, page or not.
class _Window {
  _Window() {
    final context = _app.lookupFunction<Pointer Function(), Pointer Function()>(
      'g_main_context_default',
    )();
    final owned = _app
        .lookupFunction<Int Function(Pointer), int Function(Pointer)>(
          'g_main_context_is_owner',
        )(context);
    if (owned == 0) fail("Dart doesn't run on GTK's thread");
  }

  final _app = DynamicLibrary.process();

  Future<void> setScale(WidgetTester tester, int scale) async {
    final display = _app.lookupFunction<Pointer Function(), Pointer Function()>(
      'gdk_display_get_default',
    )();
    _app.lookupFunction<
      Void Function(Pointer, Int),
      void Function(Pointer, int)
    >('gdk_x11_display_set_window_scale')(display, scale);
    await tester.pump();
  }

  Future<void> resize(WidgetTester tester, int width, int height) async {
    // The first of a GList of windows: the app's only one.
    final windows = _app
        .lookupFunction<
          Pointer<Pointer> Function(),
          Pointer<Pointer> Function()
        >('gtk_window_list_toplevels')();
    _app.lookupFunction<
      Void Function(Pointer, Int, Int),
      void Function(Pointer, int, int)
    >('gtk_window_resize')(windows.value, width, height);
    _app.lookupFunction<Void Function(Pointer), void Function(Pointer)>(
      'g_list_free',
    )(windows);
    await tester.pump();
  }
}

/// A platform with storage of its own, asking for pages inside Flutter;
/// the package's log lines are kept for a failure's message.
List<String> _platform() {
  final root = Directory.systemTemp.createTempSync('web-area-inside-');
  addTearDown(() {
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException {
      // A helper may still hold its files for a moment.
    }
  });
  WebAreaPlatform.instance = _CountingPlatform(storageRoot: root.path)
    ..drawInsideFlutter = true;
  final logged = <String>[];
  final before = webAreaLogger;
  webAreaLogger = (line) {
    logged.add(line);
    before(line);
  };
  addTearDown(() => webAreaLogger = before);
  return logged;
}

List<Map<String, Object?>> _heard(WebAreaController controller) {
  final heard = <Map<String, Object?>>[];
  controller.messages.listen(
    (json) => heard.add(jsonDecode(json) as Map<String, Object?>),
  );
  return heard;
}

/// What [_placed] draws: the area, as Flutter composites it (the menu is
/// outside it).
final _areaKey = GlobalKey();

/// A 400×300 area at (100, 60), maybe with a Flutter "menu" over its right
/// half, maybe hidden.
Widget _placed(
  WebAreaController controller, {
  bool menu = false,
  bool hidden = false,
}) => Directionality(
  textDirection: TextDirection.ltr,
  child: Stack(
    children: [
      Positioned(
        left: 100,
        top: 60,
        width: 400,
        height: 300,
        child: RepaintBoundary(
          key: _areaKey,
          child: WebArea(controller: controller, covered: menu, hidden: hidden),
        ),
      ),
      if (menu)
        const Positioned(
          left: 300,
          top: 80,
          width: 180,
          height: 200,
          child: ColoredBox(color: Color(0xff336699)),
        ),
    ],
  ),
);

Future<void> _until(
  WidgetTester tester,
  String what,
  bool Function() done, {
  List<String> logged = const [],
}) async {
  final end = DateTime.now().add(const Duration(seconds: 30));
  while (!done()) {
    if (DateTime.now().isAfter(end)) {
      fail('timed out waiting for $what; log:\n${logged.join('\n')}');
    }
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _pumpFor(WidgetTester tester, Duration time) async {
  final end = DateTime.now().add(time);
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void _expectTexture(WebAreaController controller, List<String> logged) {
  final surface = controller.surface.value;
  expect(surface, isA<WebAreaTexture>(), reason: logged.join('\n'));
  final id = (surface as WebAreaTexture).textureId;
  expect(
    find.byWidgetPredicate((w) => w is Texture && w.textureId == id),
    findsOneWidget,
  );
}

/// What Flutter drew of [_placed]'s area, in device pixels (RGBA, its
/// width and height): the textures as composited, not the page's own copy
/// of its frame. Null before the area is laid out.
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

/// What Flutter drew of the area, once it shows something of the page (not
/// all transparent).
Future<Uint8List?> _frame(WidgetTester tester, WebAreaController c) async {
  final drawn = await _drawn(tester);
  if (drawn == null || drawn.$1.every((byte) => byte == 0)) return null;
  return drawn.$1;
}

/// Two pictures of what Flutter drew, a second apart, differ: the page
/// goes on drawing, and its frames reach the texture.
Future<void> _expectMoving(
  WidgetTester tester,
  WebAreaController controller,
  List<String> logged,
) async {
  Uint8List? first;
  final end = DateTime.now().add(const Duration(seconds: 20));
  while (first == null) {
    first = await _frame(tester, controller);
    if (DateTime.now().isAfter(end)) fail('no frame; ${logged.join('\n')}');
    await tester.pump(const Duration(milliseconds: 50));
  }
  await _pumpFor(tester, const Duration(seconds: 1));
  final second = await _frame(tester, controller);
  expect(second, isNotNull);
  expect(
    listEquals(first, second),
    isFalse,
    reason: 'the frames a second apart are the same: the page stopped',
  );
}

/// Why what Flutter drew isn't `_animated`'s strip, pixel for pixel, at
/// [ratio]: null when its columns alternate black and white one device
/// pixel each.
String? _stripWrong((Uint8List, int, int) drawn, double ratio) {
  final (rgba, width, height) = drawn;
  if ((width, height) != ((400 * ratio).round(), (300 * ratio).round())) {
    return 'Flutter drew $width×$height at a device pixel ratio of $ratio';
  }
  final y = (10 * ratio).round();
  final columns = <int>[];
  for (var x = 0; x < (40 * ratio).round(); x++) {
    columns.add(rgba[(y * width + x) * 4]);
  }
  for (var x = 0; x < columns.length; x++) {
    final sharp = x.isEven ? columns[x] < 40 : columns[x] > 215;
    if (!sharp) return 'the strip\'s columns are $columns';
  }
  return null;
}

/// The page helpers this app runs (its children), by process id: not the
/// one that only says whether the page library loads.
Future<List<int>> _helperPids() async {
  final found = await Process.run('pgrep', [
    '-P',
    '$pid',
    '-f',
    'opencord_web_helper',
  ]);
  final pids = <int>[];
  for (final line in (found.stdout as String).trim().split('\n')) {
    final helper = int.tryParse(line.trim());
    if (helper == null) continue;
    try {
      final args = File('/proc/$helper/cmdline').readAsStringSync();
      if (args.contains('--check-library')) continue;
    } on FileSystemException {
      continue; // gone meanwhile
    }
    pids.add(helper);
  }
  return pids;
}

/// The page helper this app started (its child), by process id.
Future<int> _helperPid() async {
  final pids = await _helperPids();
  if (pids.length != 1) fail('the helpers of $pid: $pids');
  return pids.single;
}

/// The soft core limit of process [pid], in bytes, or `unlimited`.
String _softCoreLimit(int pid) {
  final limits = File('/proc/$pid/limits').readAsStringSync();
  final line = RegExp(r'^Max core file size\s+(\S+)', multiLine: true);
  return line.firstMatch(limits)!.group(1)!;
}

/// The log's lines about pages that stopped.
List<String> _stops(List<String> logged) => [
  for (final line in logged)
    if (line.contains('its page stopped')) line,
];

/// The WebKit web processes under [root], by process id.
List<int> _webProcesses(int root) => [
  for (final MapEntry(key: id, value: name) in _tree(root).entries)
    // The kernel cuts a program's name to 15 characters.
    if (name == 'WebKitWebProces') id,
];

/// Kills every WebKit web process under [root].
void _killWebProcesses(int root) {
  final killed = _webProcesses(root);
  expect(killed, isNotEmpty);
  for (final id in killed) {
    Process.killPid(id, ProcessSignal.sigkill);
  }
}

/// Pumps until this app runs [count] page helpers (a closed plugin's
/// takes up to 2 s to go); gives their ids.
Future<List<int>> _untilHelpers(
  WidgetTester tester,
  int count,
  List<String> logged,
) async {
  final end = DateTime.now().add(const Duration(seconds: 30));
  while (true) {
    final pids = (await tester.runAsync(_helperPids))!;
    if (pids.length == count) return pids;
    if (DateTime.now().isAfter(end)) {
      fail('$count page helpers wanted, $pids run; ${logged.join('\n')}');
    }
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// The test run's own audio server (tests/audio/private-sink.sh), when the
/// app's sound goes there (the run's XDG_RUNTIME_DIR is the server's, and
/// nothing points elsewhere): null otherwise, and then no test plays sound.
String? _privateAudioServer() {
  final env = Platform.environment;
  final server = env['OC_TEST_AUDIO_SERVER'];
  if (server == null || server.isEmpty) return null;
  if (server != 'unix:${env['XDG_RUNTIME_DIR']}/pulse/native') return null;
  if (env.containsKey('PULSE_SERVER')) return null;
  if (env.containsKey('PIPEWIRE_REMOTE')) return null;
  return server;
}

/// `pactl list <what>` on [server], as JSON.
Future<List<Map<String, Object?>>> _pactl(String server, String what) async {
  final listed = await Process.run('pactl', [
    '--server',
    server,
    '-f',
    'json',
    'list',
    what,
  ]);
  if (listed.exitCode != 0) fail('pactl list $what: ${listed.stderr}');
  return (jsonDecode(listed.stdout as String) as List)
      .cast<Map<String, Object?>>();
}

/// [root] and every process under it: process id → program name.
Map<int, String> _tree(int root) {
  final found = <int, String>{};
  final todo = [root];
  while (todo.isNotEmpty) {
    final at = todo.removeLast();
    try {
      found[at] = File('/proc/$at/comm').readAsStringSync().trim();
      for (final task in Directory('/proc/$at/task').listSync()) {
        final children = File('${task.path}/children').readAsStringSync();
        todo.addAll(children.trim().split(' ').map(int.tryParse).nonNulls);
      }
    } on FileSystemException {
      continue; // gone meanwhile
    }
  }
  return found;
}

/// The streams on [server] played by [helper] or a process under it. In
/// WebKit's sandbox a process says its id in its own namespace, so a
/// stream counts by its id, or by its program's name when only the
/// helper's processes run that program.
Future<List<Map<String, Object?>>> _helperStreams(
  String server,
  int helper,
) async {
  final helpers = _tree(helper);
  final others = Map.of(_tree(pid))
    ..removeWhere((id, _) => helpers.containsKey(id));
  final names = helpers.values.toSet().difference(others.values.toSet());
  return [
    for (final stream in await _pactl(server, 'sink-inputs'))
      if (stream['properties'] case final Map<String, Object?> props)
        if (helpers.containsKey(
              int.tryParse('${props['application.process.id']}'),
            ) ||
            names.any(
              (name) =>
                  '${props['application.process.binary']}'.startsWith(name),
            ))
          stream,
  ];
}

/// Two areas side by side, each 300×200: [left] at (20, 40), [right] at
/// (360, 40); either may be absent.
Widget _two(WebAreaController? left, WebAreaController? right) =>
    Directionality(
      textDirection: TextDirection.ltr,
      child: Stack(
        children: [
          if (left != null)
            Positioned(
              left: 20,
              top: 40,
              width: 300,
              height: 200,
              child: WebArea(key: ObjectKey(left), controller: left),
            ),
          if (right != null)
            Positioned(
              left: 360,
              top: 40,
              width: 300,
              height: 200,
              child: WebArea(key: ObjectKey(right), controller: right),
            ),
        ],
      ),
    );

/// A page that answers `{t: 'ping'}` with `{t: 'pong'}`, writes
/// `{t: 'write', value}` to its `localStorage` and answers `{t: 'read'}`
/// with what it holds.
const _talker = {
  '/index.html':
      '<!doctype html><html><head><meta charset="utf-8">'
      '<style>html,body{margin:0;height:100%;background:#2080c0}</style>'
      '<script src="app.js"></script></head><body></body></html>',
  '/app.js': '''
    window.onApp = function (m) {
      if (m.t === 'write') {
        localStorage.setItem('kept', m.value);
        ocPost({t: 'written'});
      } else if (m.t === 'read') {
        ocPost({t: 'read', value: localStorage.getItem('kept')});
      } else {
        ocPost({t: 'pong'});
      }
    };
    addEventListener('load', function () {
      requestAnimationFrame(function () { ocPost({t: 'ready'}); });
    });
  ''',
};

/// Pumps until the page that [heard] listens to says it's ready.
Future<void> _ready(
  WidgetTester tester,
  List<Map<String, Object?>> heard,
  List<String> logged,
) => _until(
  tester,
  'the page',
  () => heard.any((m) => m['t'] == 'ready'),
  logged: logged,
);

/// Asks [controller]'s page a question and waits for its answer [t].
Future<Map<String, Object?>> _ask(
  WidgetTester tester,
  WebAreaController controller,
  List<Map<String, Object?>> heard,
  Map<String, Object?> question,
  String t,
  List<String> logged,
) async {
  final before = heard.where((m) => m['t'] == t).length;
  controller.post(jsonEncode(question));
  await _until(
    tester,
    'the page\'s $t',
    () => heard.where((m) => m['t'] == t).length > before,
    logged: logged,
  );
  return heard.lastWhere((m) => m['t'] == t);
}

/// After a plugin's pages fell back to floating: the settings row is told
/// [reason], from the platform's kept answer and from a new question to the
/// native part, and other plugins may still be drawn inside.
Future<void> _expectFloatReason(WidgetTester tester, String reason) async {
  for (final platform in [
    WebAreaPlatform.instance,
    ChannelWebAreaPlatform(storageRoot: Directory.systemTemp.path),
  ]) {
    final status = await tester.runAsync(platform.insideStatus);
    expect(status!.available, isTrue);
    expect(status.reason, reason);
  }
}

Map<String, Object?> _report(List<Map<String, Object?>> heard) =>
    heard.lastWhere((m) => m['t'] == 'report');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  group('inside', skip: !_drawnInside, () {
    // Mutation: make populate skip its upload (or never present after it) →
    // the compositor holds the view and its frames stop. Fails if a page
    // under a Flutter menu stops moving, as the floating page's still
    // picture does.
    testWidgets('a_menu_over_the_page_leaves_it_moving', (tester) async {
      final logged = _platform();
      final controller = _controller(_id(1), _animated);
      final heard = _heard(controller);
      await tester.pumpWidget(_placed(controller));
      await _until(
        tester,
        'the page',
        () => heard.any((m) => m['t'] == 'ready'),
        logged: logged,
      );
      _expectTexture(controller, logged);
      await tester.pumpWidget(_placed(controller, menu: true));
      _expectTexture(controller, logged);
      await _expectMoving(tester, controller, logged);
      await controller.dispose();
    });

    // Mutation: AxisUnits' step floor(pow(side, 2/3)) → 40 → the page
    // moves 132 for 120. Fails if a wheel turn moves the page by another
    // distance than the app's own lists move for it.
    testWidgets('the_wheel_scrolls_the_page_the_way_the_app_scrolls', (
      tester,
    ) async {
      final logged = _platform();
      final controller = _controller(_id(2), _tall);
      final heard = _heard(controller);
      await tester.pumpWidget(_placed(controller));
      await _until(
        tester,
        'the page',
        () => heard.any((m) => m['t'] == 'ready'),
        logged: logged,
      );
      _expectTexture(controller, logged);
      // The app's own list, for the same wheel.
      final list = ScrollController();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            children: [
              Positioned(
                left: 100,
                top: 60,
                width: 400,
                height: 300,
                // As [_placed] has it: the page's widget isn't made again.
                child: RepaintBoundary(
                  key: _areaKey,
                  child: WebArea(controller: controller),
                ),
              ),
              Positioned(
                left: 600,
                top: 60,
                width: 100,
                height: 300,
                child: ListView(
                  controller: list,
                  children: [const SizedBox(height: 5000)],
                ),
              ),
            ],
          ),
        ),
      );
      const delta = Offset(0, 120);
      final mouse = TestPointer(1, PointerDeviceKind.mouse);
      for (final at in [const Offset(300, 200), const Offset(650, 200)]) {
        await tester.sendEventToBinding(mouse.hover(at));
        await tester.sendEventToBinding(mouse.scroll(delta));
      }
      await tester.pump();
      expect(list.offset, 120, reason: "the app's list");
      await _until(
        tester,
        'the page to scroll',
        () => heard.any((m) => m['t'] == 'y' && (m['y']! as num) > 0),
        logged: logged,
      );
      // Smooth scrolling ends where it was going.
      await _pumpFor(tester, const Duration(seconds: 1));
      final y = heard.lastWhere((m) => m['t'] == 'y')['y']! as num;
      expect(
        (y - list.offset).abs() <= 2,
        isTrue,
        reason:
            'the page scrolled $y for a wheel the app scrolls '
            '${list.offset}',
      );
      await controller.dispose();
    });

    // Mutation: kAxisPerPixel follows the page's side, as a wheel's step
    // (AxisUnits) → the page moves another distance than the fingers; or
    // pointer_finger_axis sends parts of a pixel → WebKitGTK drops
    // the sideways 0.4 px of each step.
    testWidgets('two_fingers_scroll_the_page_the_way_the_app_scrolls', (
      tester,
    ) async {
      final logged = _platform();
      final controller = _controller(_id(18), _plane);
      final heard = _heard(controller);
      await tester.pumpWidget(_placed(controller));
      await _until(
        tester,
        'the page',
        () => heard.any((m) => m['t'] == 'ready'),
        logged: logged,
      );
      _expectTexture(controller, logged);
      // The app's own lists, for the same gesture.
      final down = ScrollController(), right = ScrollController();
      Widget list(ScrollController controller, double left, Axis axis) =>
          Positioned(
            left: left,
            top: 60,
            width: 100,
            height: 300,
            child: ListView(
              controller: controller,
              scrollDirection: axis,
              children: const [SizedBox(width: 5000, height: 5000)],
            ),
          );
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            children: [
              Positioned(
                left: 100,
                top: 60,
                width: 400,
                height: 300,
                // As [_placed] has it: the page's widget isn't made again.
                child: RepaintBoundary(
                  key: _areaKey,
                  child: WebArea(controller: controller),
                ),
              ),
              list(down, 520, Axis.vertical),
              list(right, 640, Axis.horizontal),
            ],
          ),
        ),
      );
      var pointer = 1;
      var time = Duration.zero;
      // 100 small steps, then the fingers rest before they lift: nothing is
      // left to coast on.
      Future<void> pan(Offset at, Offset step) async {
        final touchpad = TestPointer(pointer++, PointerDeviceKind.trackpad);
        await tester.sendEventToBinding(
          touchpad.panZoomStart(at, timeStamp: time),
        );
        for (var i = 1; i <= 100; i++) {
          time += const Duration(milliseconds: 8);
          await tester.sendEventToBinding(
            touchpad.panZoomUpdate(
              at,
              pan: step * i.toDouble(),
              timeStamp: time,
            ),
          );
          await tester.pump(const Duration(milliseconds: 8));
        }
        time += const Duration(milliseconds: 400);
        await _pumpFor(tester, const Duration(milliseconds: 400));
        await tester.sendEventToBinding(touchpad.panZoomEnd(timeStamp: time));
        await _pumpFor(tester, const Duration(seconds: 1));
      }

      (num, num) pageAt() {
        final at = heard.lastWhere(
          (m) => m['t'] == 'at',
          orElse: () => const {'x': 0, 'y': 0},
        );
        return (at['x']! as num, at['y']! as num);
      }

      for (final (step, x, y) in [
        (const Offset(-0.4, -1.2), 40, 120),
        (const Offset(0.1, 0.9), 30, 30),
      ]) {
        for (final at in [
          const Offset(300, 200),
          const Offset(570, 200),
          const Offset(690, 200),
        ]) {
          await pan(at, step);
        }
        final (pageX, pageY) = pageAt();
        debugPrint(
          'two fingers: the page is at $pageX,$pageY, '
          "the app's lists at ${right.offset},${down.offset}",
        );
        expect((pageX - x).abs() <= 1, isTrue, reason: '$pageX, not $x right');
        expect((pageY - y).abs() <= 1, isTrue, reason: '$pageY, not $y down');
        // Flutter's lists don't count the way until they know a scroll from
        // a press: a few pixels at each gesture's start.
        expect(down.offset, closeTo(y, 5), reason: "the app's list");
        expect(right.offset, closeTo(x, 5), reason: "the app's list");
      }
      await controller.dispose();
    });

    // Mutation: the controller's `drop` lets MissingPluginException through
    // → the test ends with that error, unhandled.
    testWidgets('a_file_dropped_on_the_page_does_nothing', (tester) async {
      final logged = _platform();
      final controller = _controller(_id(17), _animated);
      final heard = _heard(controller);
      await tester.pumpWidget(_placed(controller));
      await _until(
        tester,
        'the page',
        () => heard.any((m) => m['t'] == 'ready'),
        logged: logged,
      );
      _expectTexture(controller, logged);
      // As desktop_drop tells the page's drop target on Linux.
      Future<void> drag(String method, Object? arguments) =>
          tester.binding.defaultBinaryMessenger.handlePlatformMessage(
            'desktop_drop',
            const StandardMethodCodec().encodeMethodCall(
              MethodCall(method, arguments),
            ),
            (_) {},
          );
      await drag('entered', [200.0, 200.0]);
      await drag('updated', [200.0, 200.0]);
      await drag('exited', null);
      await drag('performOperation_linux', [
        'file:///a.png',
        [200.0, 200.0],
      ]);
      await _pumpFor(tester, const Duration(milliseconds: 500));
      await _expectMoving(tester, controller, logged);
      await controller.dispose();
    });

    // Mutation: send the popup's place unclamped (the compositor's
    // positioner constraint off) → the list hangs below the area. Fails if
    // a `<select>` near the bottom opens a list that isn't drawn inside the
    // page's area, or never reaches Dart as a popup.
    testWidgets('a_select_opens_inside_the_area', (tester) async {
      final logged = _platform();
      final controller = _controller(_id(3), _select);
      final heard = _heard(controller);
      await tester.pumpWidget(_placed(controller));
      await _until(
        tester,
        'the page',
        () => heard.any((m) => m['t'] == 'ready'),
        logged: logged,
      );
      _expectTexture(controller, logged);
      // The select is at (20..220, 260..290) in the page.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(100 + 100, 60 + 270));
      await mouse.moveTo(const Offset(100 + 101, 60 + 275));
      await mouse.down(const Offset(100 + 101, 60 + 275));
      await tester.pump(const Duration(milliseconds: 50));
      await mouse.up();
      await _until(
        tester,
        'the list',
        () => controller.popups.value.isNotEmpty,
        logged: logged,
      );
      final popup = controller.popups.value.first;
      // Its shadow may reach a little past; the list itself is inside.
      final area = const Rect.fromLTWH(0, 0, 400, 300).inflate(32);
      expect(
        area.contains(popup.rect.topLeft) &&
            area.contains(popup.rect.bottomRight),
        isTrue,
        reason: 'the list at ${popup.rect} leaves the 400×300 area',
      );
      final drawn = find.byWidgetPredicate(
        (w) => w is Texture && w.textureId == popup.textureId,
      );
      expect(drawn, findsOneWidget);
      await mouse.removePointer();
      await controller.dispose();
    });

    // Mutation: the plugin's `blur` leaves the popups (no dismiss_popups in
    // `Pages::blur`) → the list stays over the page. Fails if a page that
    // gives the keyboard up, here to a menu, keeps its list open.
    testWidgets('a_menu_over_the_page_closes_its_list', (tester) async {
      final logged = _platform();
      final controller = _controller(_id(11), _select);
      final heard = _heard(controller);
      await tester.pumpWidget(_placed(controller));
      await _until(
        tester,
        'the page',
        () => heard.any((m) => m['t'] == 'ready'),
        logged: logged,
      );
      _expectTexture(controller, logged);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(100 + 100, 60 + 270));
      await mouse.down(const Offset(100 + 101, 60 + 275));
      await tester.pump(const Duration(milliseconds: 50));
      await mouse.up();
      await _until(
        tester,
        'the list',
        () => controller.popups.value.isNotEmpty,
        logged: logged,
      );
      // The list stays by itself: only what comes next closes it.
      await _pumpFor(tester, const Duration(seconds: 1));
      expect(controller.popups.value, isNotEmpty);

      await tester.pumpWidget(_placed(controller, menu: true));
      await _until(
        tester,
        'the list to close',
        () => controller.popups.value.isEmpty,
        logged: logged,
      );
      await mouse.removePointer();
      await controller.dispose();
    });

    // Mutation: `Pages::remove_page` doesn't release the page's buttons, and
    // the compositor keeps one count of held buttons for all pages (each fix
    // alone is enough here; the compositor's own tests cover its half) → the
    // next page is held as if pressed, and its list never gets the pointer.
    // Fails if a page closed under a pressed button, whose release then goes
    // nowhere, leaves the next page without moves, clicks or a list to
    // choose from.
    testWidgets('a_page_closed_while_pressed_leaves_the_next_one_its_clicks', (
      tester,
    ) async {
      final logged = _platform();
      final first = _controller(_id(40), _pressed);
      final second = _controller(_id(41), _pressed);
      final heardFirst = _heard(first);
      final heardSecond = _heard(second);
      await tester.pumpWidget(_two(first, second));
      await _ready(tester, heardFirst, logged);
      await _ready(tester, heardSecond, logged);
      _expectTexture(first, logged);
      _expectTexture(second, logged);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(20 + 100, 40 + 150));
      await mouse.down(const Offset(20 + 101, 40 + 151));
      await _until(
        tester,
        'the press on the first page',
        () => heardFirst.any((m) => m['t'] == 'pointerdown'),
        logged: logged,
      );
      await first.dispose();
      await tester.pumpWidget(_two(null, second));
      await mouse.up(); // nobody is left to hear it
      await _pumpFor(tester, const Duration(milliseconds: 500));

      await mouse.moveTo(const Offset(360 + 250, 40 + 150));
      await mouse.moveTo(const Offset(360 + 251, 40 + 150));
      await _until(
        tester,
        'a move with no button held',
        () => heardSecond.any(
          (m) => m['t'] == 'pointermove' && m['buttons'] == 0,
        ),
        logged: logged,
      );
      await mouse.down(const Offset(360 + 252, 40 + 150));
      await tester.pump(const Duration(milliseconds: 50));
      await mouse.up();
      await _until(
        tester,
        'a click',
        () => heardSecond.any((m) => m['t'] == 'pointerup'),
        logged: logged,
      );
      // Its list opens, and an option of it can be chosen.
      await mouse.moveTo(const Offset(360 + 100, 40 + 35));
      await mouse.down(const Offset(360 + 101, 40 + 35));
      await tester.pump(const Duration(milliseconds: 50));
      await mouse.up();
      await _until(
        tester,
        'the list',
        () => second.popups.value.isNotEmpty,
        logged: logged,
      );
      await _pumpFor(tester, const Duration(milliseconds: 500));
      final option =
          const Offset(360, 40) + second.popups.value.first.rect.center;
      await mouse.moveTo(option);
      await tester.pump(const Duration(milliseconds: 50));
      await mouse.moveTo(option + const Offset(1, 0));
      await tester.pump(const Duration(milliseconds: 50));
      await mouse.down(option + const Offset(1, 0));
      await tester.pump(const Duration(milliseconds: 50));
      await mouse.up();
      await _until(
        tester,
        'the option chosen',
        () => heardSecond.any((m) => m['t'] == 'chosen'),
        logged: logged,
      );
      expect(
        heardSecond.lastWhere((m) => m['t'] == 'chosen')['value'],
        'another',
      );
      await mouse.removePointer();
      await second.dispose();
    });

    // Mutation: the plugin never chooses the texture (create_area's
    // `plugin.texture = false && …`) → the last page floats. Fails if an
    // animating page created and closed again and again, mid-frame, takes
    // the app down or leaves the next one without a live texture. (Dropping
    // the PresentLater of a closed page's frame, or the grace before a
    // texture's unref, isn't caught: the compositor lets a view's held frame
    // go with the view, and no crash showed under Xvfb's read-back.)
    testWidgets('a_page_closed_mid_frame_is_quiet', (tester) async {
      final logged = _platform();
      for (var i = 0; i < 20; i++) {
        final controller = _controller(_id(4), _animated);
        await tester.pumpWidget(_placed(controller));
        await tester.pump(Duration(milliseconds: 20 + i * 10));
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(controller.dispose);
      }
      final last = _controller(_id(4), _animated);
      final heard = _heard(last);
      await tester.pumpWidget(_placed(last));
      await _until(
        tester,
        'the last page',
        () => heard.any((m) => m['t'] == 'ready'),
        logged: logged,
      );
      _expectTexture(last, logged);
      last.post('{"t":"ping"}');
      await _until(
        tester,
        'the last page to answer',
        () => heard.any((m) => m['t'] == 'report'),
        logged: logged,
      );
      await last.dispose();
    });

    // Mutation: a page once hidden stays hidden to the pages (place()'s
    // `page->visible = visible` → `page->visible = page->visible && visible`)
    // → its frames are acknowledged and dropped, and the texture shown again
    // keeps its old picture. Fails if a page hidden and shown again doesn't
    // go on drawing. (WebKit itself stops drawing a page while it's hidden:
    // its visibilityState is "hidden".)
    testWidgets('a_page_hidden_and_shown_goes_on_drawing', (tester) async {
      final logged = _platform();
      final controller = _controller(_id(5), _animated);
      final heard = _heard(controller);
      await tester.pumpWidget(_placed(controller));
      await _until(
        tester,
        'the page',
        () => heard.any((m) => m['t'] == 'ready'),
        logged: logged,
      );
      await _expectMoving(tester, controller, logged);
      await tester.pumpWidget(_placed(controller, hidden: true));
      await _pumpFor(tester, const Duration(seconds: 1));
      await tester.pumpWidget(_placed(controller));
      _expectTexture(controller, logged);
      await _expectMoving(tester, controller, logged);
      await controller.dispose();
    });

    // Mutation: set_size at scale 1 whatever the view's (GDK_SCALE=2) → the
    // page's devicePixelRatio is 1, and it looks soft; or populate uploads
    // the frame at half its size → the strip is stretched. Fails if the page
    // isn't laid out at the area's logical size and the screen's scale, or
    // if what Flutter draws of it isn't that frame, pixel for pixel.
    // Run again with GDK_SCALE=2.
    testWidgets('a_texture_page_draws_at_the_screens_scale', (tester) async {
      final logged = _platform();
      final controller = _controller(_id(6), _animated);
      final heard = _heard(controller);
      await tester.pumpWidget(_placed(controller));
      await _until(
        tester,
        'the page',
        () => heard.any((m) => m['t'] == 'ready'),
        logged: logged,
      );
      _expectTexture(controller, logged);
      final ratio = tester.view.devicePixelRatio;
      await _until(tester, 'the page at its size', () {
        if (heard.any((m) => m['t'] == 'report') &&
            _report(heard)['width'] == 400 &&
            _report(heard)['ratio'] == ratio) {
          return true;
        }
        controller.post('{"t":"ask"}');
        return false;
      }, logged: logged);
      final report = _report(heard);
      debugPrint('page at scale: $report, Flutter $ratio');
      expect(report['ratio'], ratio);
      expect(report['width'], 400);
      expect(report['height'], 300);
      // What Flutter draws of the texture is the page at that scale, pixel
      // for pixel: the strip's one-pixel columns come out sharp (a frame of
      // another size, stretched to the area, blurs or widens them).
      final end = DateTime.now().add(const Duration(seconds: 20));
      while (true) {
        final drawn = await _drawn(tester);
        final strip = drawn == null
            ? 'nothing drawn'
            : _stripWrong(drawn, ratio);
        if (strip == null) break;
        if (DateTime.now().isAfter(end)) fail(strip);
        await tester.pump(const Duration(milliseconds: 100));
      }
      await controller.dispose();
    });

    // Mutation: the pages don't listen to the view's `scale-factor` → Dart
    // has nothing new to say (the page's logical frame is the same), and the
    // page keeps the old scale. Fails if a page open while the screen's
    // scale changes isn't drawn at the new one, pixel for pixel, or a page
    // hidden meanwhile isn't when it is shown again.
    testWidgets('a_page_follows_a_change_of_the_screens_scale', (tester) async {
      final logged = _platform();
      final counting = WebAreaPlatform.instance as _CountingPlatform;
      final controller = _controller(_id(42), _animated);
      final heard = _heard(controller);
      Widget page({bool hidden = false}) => ColoredBox(
        color: const Color(0xff202020),
        child: _placed(controller, hidden: hidden),
      );
      await tester.pumpWidget(page());
      await _ready(tester, heard, logged);
      _expectTexture(controller, logged);
      final before = tester.view.devicePixelRatio;
      final after = before == 1 ? 2.0 : 1.0;
      final size = tester.view.physicalSize / before;
      final window = _Window();
      // Small, so that a frame at twice the scale is as quick as any other.
      await window.resize(tester, 640, 400);
      await _until(
        tester,
        'the small window',
        () => tester.view.physicalSize / before == const Size(640, 400),
        logged: logged,
      );

      // The page draws at [ratio], and Flutter draws that pixel for pixel.
      Future<void> drawnAt(double ratio) async {
        await _until(
          tester,
          'Flutter at $ratio',
          () => tester.view.devicePixelRatio == ratio,
          logged: logged,
        );
        final end = DateTime.now().add(const Duration(seconds: 20));
        while (true) {
          final report = await _ask(
            tester,
            controller,
            heard,
            {'t': 'ask'},
            'report',
            logged,
          );
          final drawn = await _drawn(tester);
          final wrong = report['ratio'] != ratio
              ? 'the page draws at ${report['ratio']}, the screen is at $ratio'
              : drawn == null
              ? 'nothing drawn'
              : _stripWrong(drawn, ratio);
          if (wrong == null) {
            expect((report['width'], report['height']), (400, 300));
            return;
          }
          if (DateTime.now().isAfter(end)) fail(wrong);
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      await drawnAt(before);
      final told = counting.frames;
      await window.setScale(tester, after.round());
      await drawnAt(after);
      expect(counting.frames, told, reason: 'Dart told it: not what is tried');

      // Changed back while the page is hidden, and its picture stands still.
      await _ask(tester, controller, heard, {'t': 'still'}, 'report', logged);
      await tester.pumpWidget(page(hidden: true));
      await _pumpFor(tester, const Duration(milliseconds: 500));
      await window.setScale(tester, before.round());
      await _pumpFor(tester, const Duration(milliseconds: 500));
      await tester.pumpWidget(page());
      await drawnAt(before);
      await window.resize(tester, size.width.round(), size.height.round());
      await _until(
        tester,
        'the window as it was',
        () => tester.view.physicalSize / before == size,
        logged: logged,
      );
      await controller.dispose();
    });

    // Mutation: on_failed taking every death for one before the first frame
    // (`drew` ignored) → the page that drew comes back floating, and its
    // plugin's pages float. Fails if a helper that dies (here by SIGTRAP)
    // after its page drew doesn't leave the page stopped, as before: a
    // `processGone`, the texture kept, nothing floating.
    // Mutation: the helper's `main` without LimitCoreDumps() → its soft
    // core limit isn't 1, and where the kernel pipes dumps to a slow program
    // (core_pattern) the page stops only once the dump is handed over, about
    // 30 s on GitHub's Ubuntu runner. Fails if a crashed helper can dump
    // core, or if its page takes 10 s or more to stop.
    testWidgets('a_helper_that_dies_after_drawing_leaves_its_page_stopped', (
      tester,
    ) async {
      final logged = _platform();
      final controller = _controller(_id(10), _animated);
      final heard = _heard(controller);
      final events = <WebAreaEvent>[];
      final listening = controller.events.listen(events.add);
      await tester.pumpWidget(_placed(controller));
      await _until(
        tester,
        'the page',
        () => heard.any((m) => m['t'] == 'ready'),
        logged: logged,
      );
      _expectTexture(controller, logged);
      await _expectMoving(tester, controller, logged);
      final helper = (await tester.runAsync(_helperPid))!;
      expect(_softCoreLimit(helper), '1');
      final corePattern = File(
        '/proc/sys/kernel/core_pattern',
      ).readAsStringSync().trim();
      final sinceSignal = Stopwatch()..start();
      expect(Process.killPid(helper, ProcessSignal.sigtrap), isTrue);
      await _until(
        tester,
        'the page to stop',
        () => events.any((e) => e is WebAreaGone),
        logged: logged,
      );
      sinceSignal.stop();
      debugPrint(
        'page stopped ${sinceSignal.elapsedMilliseconds} ms after the '
        "helper's SIGTRAP, core_pattern: $corePattern",
      );
      expect(sinceSignal.elapsed, lessThan(const Duration(seconds: 10)));
      await _pumpFor(tester, const Duration(seconds: 1));
      expect(events.whereType<WebAreaLoadFailed>(), isEmpty);
      expect(controller.surface.value, isA<WebAreaTexture>());
      expect(logged.where((line) => line.contains('its pages float')), isEmpty);
      await listening.cancel();
      await controller.dispose();
    });

    // Step 4's mutation: the media extension taken out of the bundle
    // (lib/opencord_web_extensions) → the helper's WebKit can't play the
    // plugin's own address. Fails if `<audio>` and `<video>` in a page in
    // the helper can't play the plugin's files or Opencord's attachments,
    // as the floating page can. Muted, as the floating page's test: the
    // sound itself is sound_from_a_page_in_the_helper_reaches_the_audio_server.
    testWidgets('audio_and_video_play_from_the_plugins_own_address', (
      tester,
    ) async {
      final logged = _platform();
      // The helpers of the tests before have gone.
      await _untilHelpers(tester, 0, logged);
      final tone = base64Decode(toneOggBase64);
      final clip = base64Decode(clipWebmBase64);
      final controller = _controller(_id(12), policy: _appPolicy, {
        '/index.html':
            '<!doctype html><html><head><meta charset="utf-8">'
            '<script src="app.js"></script></head><body>'
            '<video id="written" src="clip.webm" muted autoplay></video>'
            '</body></html>',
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
            // Muted: this test runs on any desktop, and its sound mustn't
            // reach the speakers.
            el.muted = true;
            document.body.append(el);
            const result = playing(el);
            el.src = src;
            // A refused play() says why, as an answer the test shows.
            const refused = el.play().then(
                function () { return new Promise(function () {}); },
                function (e) { return {rejected: e.name}; });
            return Promise.race([result, refused]);
          }
          window.addEventListener('DOMContentLoaded', async function () {
            ocPost({t: 'played',
                    written: await playing(document.getElementById('written')),
                    audio: await made('audio', 'tone.ogg'),
                    video: await made('video', 'clip.webm'),
                    attachment: await made('audio',
                        '/_opencord/attachment/7.ogg')});
          });
        ''',
      });
      final heard = _heard(controller);
      await tester.pumpWidget(_placed(controller));
      await _until(
        tester,
        'playback',
        () => heard.any((m) => m['t'] == 'played'),
        logged: logged,
      );
      _expectTexture(controller, logged);
      expect(await tester.runAsync(_helperPids), hasLength(1));
      expect(heard.lastWhere((m) => m['t'] == 'played'), {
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

    // Sound through the helper, into the test run's own audio server
    // (tests/audio/private-sink.sh: a null sink, no hardware). Played only
    // when that server is there: never on the desktop's speakers. WebKit
    // plays sound only after a press (an unpressed play() is refused with
    // NotAllowedError), so the test presses the page, through the app.
    // Mutation: the media extension taken out of the bundle, as above →
    // the tone can't load. Fails if an unmuted `<audio>` in a page in the
    // helper doesn't play, or its sound doesn't reach the audio server
    // from the helper's processes.
    // Mutation: the helper's g_set_application_name taken out → the sound is
    // named opencord_web_helper. Fails if a volume mixer wouldn't show it as
    // Opencord's.
    testWidgets('sound_from_a_page_in_the_helper_reaches_the_audio_server', (
      tester,
    ) async {
      final server = _privateAudioServer();
      if (server == null) {
        markTestSkipped(
          'no private audio server: run it under tests/audio/private-sink.sh '
          '(sound never goes to the desktop\'s own)',
        );
        return;
      }
      final logged = _platform();
      // The helpers of the tests before have gone.
      await _untilHelpers(tester, 0, logged);
      // A file on disk, as the app's own: the looping tone seeks back to
      // its start with a `Range` request, which only a file answer takes.
      final media = Directory.systemTemp.createTempSync('web-area-sound-');
      addTearDown(() => media.deleteSync(recursive: true));
      final tone = File('${media.path}/tone.ogg')
        ..writeAsBytesSync(base64Decode(toneOggBase64));
      final controller = _controller(_id(22), policy: _appPolicy, {
        '/index.html':
            '<!doctype html><html><head><meta charset="utf-8">'
            '<script src="app.js"></script></head><body></body></html>',
        '/tone.ogg': tone,
        '/app.js': '''
          function play() {
            const el = document.createElement('audio');
            el.loop = true;
            document.body.append(el);
            let told = false;
            function tell(more) {
              if (told) return;
              told = true;
              ocPost(Object.assign({t: 'sounding'}, more));
            }
            el.onerror = function () { tell({error: el.error.code}); };
            el.ontimeupdate = function () {
              if (el.currentTime < 0.5) return;
              tell({muted: el.muted, volume: el.volume, paused: el.paused});
            };
            el.src = 'tone.ogg';
            el.play().catch(function (e) { tell({rejected: e.name}); });
          }
          document.addEventListener('click', play, {once: true});
          window.addEventListener('DOMContentLoaded', function () {
            ocPost({t: 'ready'});
          });
        ''',
      });
      final heard = _heard(controller);
      await tester.pumpWidget(_placed(controller));
      await _ready(tester, heard, logged);
      _expectTexture(controller, logged);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(100 + 200, 60 + 150));
      await mouse.moveTo(const Offset(100 + 201, 60 + 151));
      await mouse.down(const Offset(100 + 201, 60 + 151));
      await tester.pump(const Duration(milliseconds: 50));
      await mouse.up();
      await mouse.removePointer();
      await _until(
        tester,
        'sound',
        () => heard.any((m) => m['t'] == 'sounding'),
        logged: logged,
      );
      _expectTexture(controller, logged);
      expect(heard.firstWhere((m) => m['t'] == 'sounding'), {
        't': 'sounding',
        'muted': false,
        'volume': 1,
        'paused': false,
      });
      final helper = (await tester.runAsync(_helperPid))!;
      // The tone loops: its stream stays while the page is open.
      List<Map<String, Object?>> streams = const [];
      final end = DateTime.now().add(const Duration(seconds: 10));
      while (true) {
        streams = (await tester.runAsync(
          () => _helperStreams(server, helper),
        ))!;
        if (streams.isNotEmpty || DateTime.now().isAfter(end)) break;
        await tester.pump(const Duration(milliseconds: 200));
      }
      final all = (await tester.runAsync(() => _pactl(server, 'sink-inputs')))!;
      expect(
        streams,
        hasLength(1),
        reason: "the private server's streams: $all; ${logged.join('\n')}",
      );
      expect(streams.single['mute'], isFalse);
      expect(streams.single['corked'], isFalse);
      // What a volume mixer shows.
      final properties = streams.single['properties']! as Map<String, Object?>;
      expect(properties['application.name'], 'Opencord');
      await controller.dispose();
    });

    // Mutation: the remote engine's Create never reuses the directory's
    // helper (`found != engine->helpers.end()` → `false`) → a second
    // helper on the same directory. Fails if two pages of one plugin open at
    // once don't run in one helper, or don't share `localStorage`.
    testWidgets('two_pages_of_one_plugin_share_one_helper_and_one_storage', (
      tester,
    ) async {
      final logged = _platform();
      // The helpers of the tests before have gone.
      await _untilHelpers(tester, 0, logged);
      final first = _controller(_id(13), _talker);
      final second = _controller(_id(13), _talker);
      final heardFirst = _heard(first);
      final heardSecond = _heard(second);
      await tester.pumpWidget(_two(first, second));
      await _ready(tester, heardFirst, logged);
      await _ready(tester, heardSecond, logged);
      _expectTexture(first, logged);
      _expectTexture(second, logged);
      expect(await tester.runAsync(_helperPids), hasLength(1));

      await _ask(
        tester,
        first,
        heardFirst,
        {'t': 'write', 'value': 'from the first page'},
        'written',
        logged,
      );
      final read = await _ask(
        tester,
        second,
        heardSecond,
        {'t': 'read'},
        'read',
        logged,
      );
      expect(read['value'], 'from the first page');
      await tester.pumpWidget(const SizedBox());
      await first.dispose();
      await second.dispose();
      await _untilHelpers(tester, 0, logged);
    });

    // Mutation: the remote engine's Die not telling the pages
    // (`process_gone` dropped) → they never hear they stopped. Fails if a
    // helper killed under two pages doesn't stop both (`processGone`), or
    // the plugin's next page, opened while they still show, doesn't start
    // a new helper and draw.
    // Mutation: on_failed not logging a page that drew, or not marking the
    // helper's other pages (`stop_told`) → no line, or one per page. Fails
    // if the log doesn't say once which plugin's page stopped, and how.
    testWidgets(
      'a_killed_helper_ends_its_pages_and_the_next_page_starts_a_new_one',
      (tester) async {
        final logged = _platform();
        // The helpers of the tests before have gone.
        await _untilHelpers(tester, 0, logged);
        final first = _controller(_id(14), _talker);
        final second = _controller(_id(14), _talker);
        final heardFirst = _heard(first);
        final heardSecond = _heard(second);
        final gone = <WebAreaController>{};
        first.events.listen((e) {
          if (e is WebAreaGone) gone.add(first);
        });
        second.events.listen((e) {
          if (e is WebAreaGone) gone.add(second);
        });
        await tester.pumpWidget(_two(first, second));
        await _ready(tester, heardFirst, logged);
        await _ready(tester, heardSecond, logged);
        _expectTexture(first, logged);
        _expectTexture(second, logged);
        final killed = (await tester.runAsync(_helperPid))!;
        expect(Process.killPid(killed, ProcessSignal.sigkill), isTrue);
        await _until(
          tester,
          'both pages to stop',
          () => gone.length == 2,
          logged: logged,
        );
        expect(
          logged.where((line) => line.contains('its pages float')),
          isEmpty,
        );
        await _pumpFor(tester, const Duration(milliseconds: 500));
        expect(_stops(logged), [
          'native: plugin ${_id(14)}: its page stopped: '
              'the page helper exited on signal 9',
        ]);

        final next = _controller(_id(14), _talker);
        final heardNext = _heard(next);
        await tester.pumpWidget(_two(first, next));
        await _ready(tester, heardNext, logged);
        _expectTexture(next, logged);
        await _ask(tester, next, heardNext, {'t': 'ping'}, 'pong', logged);
        final helpers = await _untilHelpers(tester, 1, logged);
        expect(helpers.single, isNot(killed));
        await tester.pumpWidget(const SizedBox());
        await first.dispose();
        await second.dispose();
        await next.dispose();
      },
    );

    // Mutation: on_process_gone not logging → no line; not told WebKit's
    // reason (watch_web_process_ends) → "ended" instead of "crashed"; reload
    // not clearing `stop_told` → the second death is missing. Fails if a
    // page whose web process dies, in a helper or floating, isn't in the log
    // once per death, with its plugin and WebKit's reason.
    testWidgets('a_page_whose_web_process_dies_is_in_the_log', (tester) async {
      final logged = _platform();
      await _untilHelpers(tester, 0, logged);
      final platform = WebAreaPlatform.instance as ChannelWebAreaPlatform;
      for (final (inside, plugin) in [(true, 23), (false, 24)]) {
        logged.clear();
        platform.drawInsideFlutter = inside;
        final controller = _controller(_id(plugin), _talker);
        final heard = _heard(controller);
        var gone = 0;
        controller.events.listen((e) {
          if (e is WebAreaGone) gone++;
        });
        await tester.pumpWidget(_two(controller, null));
        await _ready(tester, heard, logged);
        expect(
          controller.surface.value,
          inside ? isA<WebAreaTexture>() : isA<WebAreaFloating>(),
        );
        final line =
            'native: plugin ${_id(plugin)}: its page stopped: '
            "the page's web process crashed";
        for (var death = 1; death <= 2; death++) {
          if (inside) {
            _killWebProcesses((await tester.runAsync(_helperPid))!);
          } else {
            await _untilHelpers(tester, 0, logged);
            _killWebProcesses(pid);
          }
          await _until(
            tester,
            'the page to stop',
            () => gone == death,
            logged: logged,
          );
          await _pumpFor(tester, const Duration(milliseconds: 500));
          expect(_stops(logged), List.filled(death, line));
          if (death == 1) {
            heard.clear();
            await controller.reload();
            await _ready(tester, heard, logged);
          }
        }
        await tester.pumpWidget(const SizedBox());
        await controller.dispose();
      }
    });

    // Mutation: on_failed marking the helper's pages though the page it was
    // told of had stopped before (`!a->stop_told` dropped) → the second page's
    // stop is missing. Fails if a helper's death isn't in the log because one
    // of its pages had already stopped, or one page's web process dying is
    // told for both.
    testWidgets('a_helper_dying_after_one_of_its_pages_is_in_the_log', (
      tester,
    ) async {
      final logged = _platform();
      await _untilHelpers(tester, 0, logged);
      final gone = <String>[];
      WebAreaController open(String name) {
        final controller = _controller(_id(26), _talker);
        controller.events.listen((e) {
          if (e is WebAreaGone) gone.add(name);
        });
        return controller;
      }

      final first = open('first');
      final heardFirst = _heard(first);
      await tester.pumpWidget(_two(first, null));
      await _ready(tester, heardFirst, logged);
      final helper = (await tester.runAsync(_helperPid))!;
      final firsts = _webProcesses(helper);
      final second = open('second');
      final heardSecond = _heard(second);
      await tester.pumpWidget(_two(first, second));
      await _ready(tester, heardSecond, logged);
      _expectTexture(second, logged);

      for (final id in firsts) {
        Process.killPid(id, ProcessSignal.sigkill);
      }
      await _until(
        tester,
        'the first page to stop',
        () => gone.isNotEmpty,
        logged: logged,
      );
      await _ask(tester, second, heardSecond, {'t': 'ping'}, 'pong', logged);
      expect(gone, ['first']);
      final plugin = 'native: plugin ${_id(26)}: its page stopped:';
      expect(_stops(logged), ["$plugin the page's web process crashed"]);

      Process.killPid(helper, ProcessSignal.sigkill);
      await _until(
        tester,
        'the second page to stop',
        () => gone.contains('second'),
        logged: logged,
      );
      await _pumpFor(tester, const Duration(milliseconds: 500));
      expect(_stops(logged), [
        "$plugin the page's web process crashed",
        '$plugin the page helper exited on signal 9',
      ]);
      await tester.pumpWidget(const SizedBox());
      await first.dispose();
      await second.dispose();
    });

    // Mutation: no_window in oc_webkit.cc not offering the address
    // (`leaving` dropped) → the app hears nothing. Fails if a `window.open`
    // or a link to a new window, pressed in a page in the helper, isn't
    // offered to the app as a pressed link, or shows anything: a popup, a
    // texture, another page. (A toplevel the helper makes without an area
    // is closed by the compositor: its test
    // a_toplevel_without_an_area_is_closed_and_never_reported.)
    testWidgets('a_window_the_page_opens_is_closed_and_never_shown', (
      tester,
    ) async {
      final logged = _platform();
      // The helpers of the tests before have gone.
      await _untilHelpers(tester, 0, logged);
      const fill = 'position:fixed;left:0;width:100%;height:50%';
      final controller = _controller(_id(15), {
        '/index.html':
            '<!doctype html><html><head><meta charset="utf-8">'
            '<script src="app.js"></script></head><body>'
            '<button id="open" style="$fill;top:0">open</button>'
            '<a href="https://example.com/blank" target="_blank" '
            'style="$fill;top:50%">link</a></body></html>',
        '/app.js': '''
          window.onApp = function () { ocPost({t: 'pong'}); };
          document.addEventListener('DOMContentLoaded', function () {
            var button = document.getElementById('open');
            button.addEventListener('click', function () {
              window.open('https://example.com/opened');
            });
            requestAnimationFrame(function () { ocPost({t: 'ready'}); });
          });
        ''',
      });
      final heard = _heard(controller);
      final links = <WebAreaOpenLink>[];
      controller.events.listen((e) {
        if (e is WebAreaOpenLink) links.add(e);
      });
      await tester.pumpWidget(_placed(controller));
      await _ready(tester, heard, logged);
      _expectTexture(controller, logged);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      // The button fills the area's top half, the link its bottom half.
      for (final y in [60 + 75.0, 60 + 225.0]) {
        await mouse.addPointer(location: Offset(300, y));
        await mouse.moveTo(Offset(301, y));
        await mouse.down(Offset(301, y));
        await tester.pump(const Duration(milliseconds: 50));
        await mouse.up();
        await mouse.removePointer();
        final want = links.length + 1;
        await _until(
          tester,
          'the window offered',
          () => links.length >= want,
          logged: logged,
        );
      }
      await _pumpFor(tester, const Duration(seconds: 1));
      expect(links.map((e) => e.url), [
        'https://example.com/opened',
        'https://example.com/blank',
      ]);
      for (final link in links) {
        expect(link.sincePressMs, isNotNull, reason: link.url);
      }
      expect(controller.popups.value, isEmpty);
      expect(find.byType(Texture), findsOneWidget);
      expect(await tester.runAsync(_helperPids), hasLength(1));
      _expectTexture(controller, logged);
      await _ask(tester, controller, heard, {'t': 'ping'}, 'pong', logged);
      await controller.dispose();
    });

    // Mutation: make the choice per page, not per plugin (create_area's
    // `if (plugin.pages == 0)` → `if (true)`) → the helper plugin's page
    // opened with the switch off floats, an in-app WebKit beside its
    // helper on one directory. Fails if each plugin's pages don't keep the
    // kind its first page got while it has pages open, or a plugin whose
    // pages float gets a helper.
    testWidgets(
      'each_plugin_keeps_its_choice_and_only_its_helper_plugins_get_helpers',
      (tester) async {
        final logged = _platform();
        // The helpers of the tests before have gone.
        await _untilHelpers(tester, 0, logged);
        final platform = WebAreaPlatform.instance as ChannelWebAreaPlatform;
        Future<(WebAreaController, List<Map<String, Object?>>)> open(
          int plugin, {
          required bool inside,
          required List<WebAreaController> shown,
        }) async {
          platform.drawInsideFlutter = inside;
          final controller = _controller(_id(plugin), _talker);
          final heard = _heard(controller);
          await tester.pumpWidget(
            Directionality(
              textDirection: TextDirection.ltr,
              child: Stack(
                children: [
                  for (final (i, c) in [...shown, controller].indexed)
                    Positioned(
                      left: 10.0 + (i % 3) * 220,
                      top: 10.0 + (i ~/ 3) * 160,
                      width: 200,
                      height: 140,
                      child: WebArea(key: ObjectKey(c), controller: c),
                    ),
                ],
              ),
            ),
          );
          await _ready(tester, heard, logged);
          return (controller, heard);
        }

        final shown = <WebAreaController>[];
        // A plugin opened with the switch on: in a helper.
        final (a1, _) = await open(16, inside: true, shown: shown);
        shown.add(a1);
        _expectTexture(a1, logged);
        await _untilHelpers(tester, 1, logged);
        // Another opened with it off: floating, no helper.
        final (b1, heardB) = await open(17, inside: false, shown: shown);
        shown.add(b1);
        expect(b1.surface.value, isA<WebAreaFloating>());
        // The first plugin's next page, the switch still off: in its helper.
        final (a2, _) = await open(16, inside: false, shown: shown);
        shown.add(a2);
        expect(a2.surface.value, isA<WebAreaTexture>(), reason: logged.join());
        // The floating plugin's next page, the switch on: still floating.
        final (b2, _) = await open(17, inside: true, shown: shown);
        shown.add(b2);
        expect(b2.surface.value, isA<WebAreaFloating>());
        // A third plugin with the switch on: a helper of its own.
        final (c1, _) = await open(18, inside: true, shown: shown);
        shown.add(c1);
        _expectTexture(c1, logged);
        await _untilHelpers(tester, 2, logged);
        await _ask(tester, b1, heardB, {'t': 'ping'}, 'pong', logged);

        await tester.pumpWidget(const SizedBox());
        for (final c in shown) {
          await c.dispose();
        }
        await _untilHelpers(tester, 0, logged);
      },
    );

    // CP2 review minor 3. Mutation: a page asked for floating made a
    // texture once the compositor runs (create_area's
    // `bool_of(args, "inside")` → `|| self->pages != nullptr`) → the
    // floating plugin's page is drawn inside. Fails if a plugin
    // whose pages float and one whose pages are drawn inside, open in one
    // window, don't both load and answer, or closing either stops the
    // other.
    testWidgets('a_floating_page_and_a_texture_page_share_the_window', (
      tester,
    ) async {
      final logged = _platform();
      final platform = WebAreaPlatform.instance as ChannelWebAreaPlatform;
      platform.drawInsideFlutter = false;
      final floating = _controller(_id(19), _talker);
      final heardFloating = _heard(floating);
      await tester.pumpWidget(_two(floating, null));
      await _ready(tester, heardFloating, logged);
      platform.drawInsideFlutter = true;
      final texture = _controller(_id(20), _talker);
      final heardTexture = _heard(texture);
      await tester.pumpWidget(_two(floating, texture));
      await _ready(tester, heardTexture, logged);
      expect(floating.surface.value, isA<WebAreaFloating>());
      _expectTexture(texture, logged);
      await _ask(
        tester,
        floating,
        heardFloating,
        {'t': 'ping'},
        'pong',
        logged,
      );
      await _ask(tester, texture, heardTexture, {'t': 'ping'}, 'pong', logged);

      // The floating page closes: the texture page goes on.
      await tester.pumpWidget(_two(null, texture));
      await floating.dispose();
      await _pumpFor(tester, const Duration(milliseconds: 500));
      _expectTexture(texture, logged);
      await _ask(tester, texture, heardTexture, {'t': 'ping'}, 'pong', logged);

      // And the other way round.
      platform.drawInsideFlutter = false;
      final floatingAgain = _controller(_id(19), _talker);
      final heardAgain = _heard(floatingAgain);
      await tester.pumpWidget(_two(floatingAgain, texture));
      await _ready(tester, heardAgain, logged);
      expect(floatingAgain.surface.value, isA<WebAreaFloating>());
      await tester.pumpWidget(_two(floatingAgain, null));
      await texture.dispose();
      await _pumpFor(tester, const Duration(milliseconds: 500));
      await _ask(
        tester,
        floatingAgain,
        heardAgain,
        {'t': 'ping'},
        'pong',
        logged,
      );
      await floatingAgain.dispose();
    });
  });

  // Mutation: answer the remote engine's failed `create` with an error
  // instead of falling back (settle's `if (others)` → `if (others ||
  // true)`) → the page fails and never loads. Fails if a plugin whose
  // helper can't start doesn't get today's floating page.
  // Mutation: settle() not telling Dart why pages float → the settings row
  // goes on as if nothing happened. Fails if the status doesn't say so, or
  // takes the choice from the other plugins (`available: false`).
  testWidgets(
    'a_plugin_whose_helper_cant_start_gets_floating_pages',
    skip:
        !(Platform.isLinux &&
            _inside &&
            _forced &&
            _noHelper &&
            _hostile == null),
    (tester) async {
      final logged = _platform();
      final status = await tester.runAsync(
        WebAreaPlatform.instance.insideStatus,
      );
      // The bundled helper is there: drawing inside is offered, and the
      // helper the test names instead fails as the page is made.
      expect(status!.available, isTrue, reason: status.reason);
      expect(status.reason, isNull);
      final controller = _controller(_id(7), _animated);
      final heard = _heard(controller);
      await tester.pumpWidget(_placed(controller));
      await _until(
        tester,
        'the page',
        () => heard.any((m) => m['t'] == 'ready'),
        logged: logged,
      );
      expect(controller.surface.value, isA<WebAreaFloating>());
      controller.post('{"t":"ping"}');
      await _until(
        tester,
        'the echo',
        () => heard.any((m) => m['t'] == 'report'),
        logged: logged,
      );
      await controller.dispose();
      await _expectFloatReason(tester, 'the page helper is missing.');
    },
  );

  // Mutation: drop compositor_failed() in ensure_pages and the
  // `pages_tried` check in inside_status (the ledger's Task 4 gap: the
  // failure written to pages_why and read by no one) → the status stays
  // "usable" for the rest of the run. Fails if a compositor that fails to
  // start once the switch is used doesn't float the page, or the status
  // doesn't say why from then on: the platform's kept answer and a new
  // question to the native part.
  testWidgets(
    'a_compositor_that_cant_start_says_why_from_then_on',
    skip: !(Platform.isLinux && _inside && _forced && _noCompositor),
    (tester) async {
      const why = "the page compositor couldn't start.";
      final logged = _platform();
      final platform = WebAreaPlatform.instance as ChannelWebAreaPlatform;
      final before = await tester.runAsync(platform.insideStatus);
      // Only starting it shows it can't start.
      expect(before!.available, isTrue, reason: before.reason);
      final controller = _controller(_id(21), _talker);
      final heard = _heard(controller);
      await tester.pumpWidget(_two(controller, null));
      await _ready(tester, heard, logged);
      expect(controller.surface.value, isA<WebAreaFloating>());
      expect(
        logged.any((line) => line.contains("the page compositor couldn't")),
        isTrue,
        reason: logged.join('\n'),
      );
      final kept = await tester.runAsync(platform.insideStatus);
      expect(kept!.available, isFalse);
      expect(kept.reason, why);
      expect(await tester.runAsync(_helperPids), isEmpty);
      await tester.pumpWidget(const SizedBox());
      await controller.dispose();
      // A new question, as the settings row of a new platform would ask.
      final asked = await tester.runAsync(
        ChannelWebAreaPlatform(
          storageRoot: Directory.systemTemp.path,
        ).insideStatus,
      );
      expect(asked!.available, isFalse);
      expect(asked.reason, why);
    },
  );

  // Mutation: let OC_WEB_FORCE_COMPOSITOR's check pass on X11 (`is_x11_only`
  // false) → the status says yes and the page goes to a helper. Fails if an
  // X11 session, without the test's variable, doesn't keep today's floating
  // pages and say why.
  testWidgets(
    'without_the_variable_x11_gets_floating_pages',
    skip: !(Platform.isLinux && !_forced),
    (tester) async {
      final logged = _platform();
      final status = await tester.runAsync(
        WebAreaPlatform.instance.insideStatus,
      );
      expect(status!.available, isFalse);
      expect(status.reason, "X11 sessions aren't supported yet.");
      final controller = _controller(_id(8), _animated);
      final heard = _heard(controller);
      await tester.pumpWidget(_placed(controller));
      await _until(
        tester,
        'the page',
        () => heard.any((m) => m['t'] == 'ready'),
        logged: logged,
      );
      expect(controller.surface.value, isA<WebAreaFloating>());
      controller.post('{"t":"ping"}');
      await _until(
        tester,
        'the echo',
        () => heard.any((m) => m['t'] == 'report'),
        logged: logged,
      );
      await controller.dispose();
    },
  );

  // Mutation: on_failed handling only a page not yet made (`a->state !=
  // AreaState::kMaking` → return, as before) → the page stays "Its page
  // stopped"; or the plugin's fallback forgotten when its pages close
  // (create_area not asking `fell_back`) → its next page goes to a helper
  // again. Fails if a page whose helper dies after `created` but before its
  // first frame doesn't come back floating by itself, with the log saying
  // why, or if the plugin's next page in the run isn't floating from the
  // start.
  testWidgets(
    'a_helper_that_dies_before_drawing_brings_its_page_back_floating',
    skip:
        !(Platform.isLinux &&
            _inside &&
            _forced &&
            _hostile == 'exit-after-created'),
    (tester) async {
      final logged = _platform();
      for (var round = 0; round < 2; round++) {
        final controller = _controller(_id(8), _animated);
        final heard = _heard(controller);
        final surfaces = <WebAreaSurface>[];
        controller.surface.addListener(
          () => surfaces.add(controller.surface.value),
        );
        await tester.pumpWidget(_placed(controller));
        await _until(
          tester,
          'the page, floating',
          () => heard.any((m) => m['t'] == 'ready'),
          logged: logged,
        );
        expect(controller.surface.value, isA<WebAreaFloating>());
        if (round == 0) {
          expect(
            surfaces.first,
            isA<WebAreaTexture>(),
            reason: 'the page was first made inside Flutter',
          );
          expect(
            logged.any(
              (line) =>
                  line.contains('its pages float') &&
                  line.contains('exited with 7'),
            ),
            isTrue,
            reason: logged.join('\n'),
          );
        } else {
          expect(
            surfaces.whereType<WebAreaTexture>(),
            isEmpty,
            reason: 'the plugin went to a helper again',
          );
        }
        controller.post('{"t":"ping"}');
        await _until(
          tester,
          'the echo',
          () => heard.any((m) => m['t'] == 'report'),
          logged: logged,
        );
        await tester.pumpWidget(const SizedBox());
        await controller.dispose();
      }
      await _expectFloatReason(tester, 'the page helper failed.');
    },
  );

  // Mutation: on_process_gone logging whatever `stop_told` says → a line per
  // message; tell_log passing a line on as it is → the helper's control
  // characters are in it. Fails if a helper that says fifty times that its
  // page's process ended fills the log, its page doesn't stop, or its words
  // can start a line of their own in the log.
  testWidgets(
    'a_helper_that_repeats_itself_gets_one_line_in_the_log',
    skip:
        !(Platform.isLinux &&
            _inside &&
            _forced &&
            _hostile == 'gone-again-and-again'),
    (tester) async {
      final logged = _platform();
      final controller = _controller(_id(25), _animated);
      var gone = 0;
      controller.events.listen((e) {
        if (e is WebAreaGone) gone++;
      });
      await tester.pumpWidget(_placed(controller));
      await _until(tester, 'fifty messages', () => gone == 50, logged: logged);
      expect(_stops(logged), [
        'native: plugin ${_id(25)}: its page stopped: '
            "the page's web process ended",
      ]);
      // Then it breaks a rule, with a message named by itself.
      await _until(
        tester,
        'the page to float',
        () => logged.any((line) => line.contains('its pages float')),
        logged: logged,
      );
      expect(
        logged.singleWhere((line) => line.contains('its pages float')),
        'native: plugin ${_id(25)}: its pages float, the page helper failed: '
        'a bad x   [31mACTION forged',
      );
      await tester.pumpWidget(const SizedBox());
      await controller.dispose();
    },
  );

  // Mutation: on_failed falling back on SIGTRAP too (the `signal ==
  // SIGTRAP` branch taken out) → the page floats in the app, whose WebKit
  // would hit the same fatal error; or its reason sent and then the
  // engine's processGone let through → "Its page stopped" replaces it.
  // Fails if a helper killed by SIGTRAP, before or after `created`, doesn't
  // leave its page in its error state with the sandbox's reason (a
  // loadFailed, no processGone), or if the plugin's next page floats.
  testWidgets(
    'a_helper_whose_sandbox_cant_start_shows_why',
    skip:
        !(Platform.isLinux &&
            _inside &&
            _forced &&
            (_hostile == 'trap-after-created' ||
                _hostile == 'trap-before-created')),
    (tester) async {
      const reason =
          "the page's sandbox couldn't start (this system may block "
          'unprivileged user namespaces).';
      final logged = _platform();
      for (var round = 0; round < 2; round++) {
        final controller = _controller(_id(9), _animated);
        final events = <WebAreaEvent>[];
        final listening = controller.events.listen(events.add);
        await tester.pumpWidget(_placed(controller));
        await _until(
          tester,
          'the page to fail',
          () => events.any((e) => e is WebAreaLoadFailed),
          logged: logged,
        );
        expect(events.whereType<WebAreaLoadFailed>().single.message, reason);
        await _pumpFor(tester, const Duration(seconds: 1));
        expect(
          events.whereType<WebAreaGone>(),
          isEmpty,
          reason: 'the reason was replaced by "Its page stopped"',
        );
        expect(controller.surface.value, isA<WebAreaTexture>());
        expect(
          logged.where((line) => line.contains('its pages float')),
          isEmpty,
        );
        await listening.cancel();
        await tester.pumpWidget(const SizedBox());
        await controller.dispose();
      }
    },
  );
}
