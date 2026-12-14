import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' hide Size;
import 'package:flutter/services.dart' hide Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:opencord_web_area/opencord_web_area.dart';

// Keys, clipboard and cursor of Linux plugin pages drawn inside Flutter
// (Linux compositor pages plan, Task 7). Real keys and pointer moves, made
// with `xdotool` in Xvfb, go through GTK to the app's toplevel window, from
// there to the page's helper or to Flutter; the cursor is read back from
// the X server (XFixes). Only in Xvfb, with the page compositor forced:
//
//   env -u WAYLAND_DISPLAY -u DISPLAY GDK_BACKEND=x11 \
//     OC_WEB_FORCE_COMPOSITOR=1 xvfb-run -a \
//     flutter test integration_test/web_area_keys_test.dart -d linux \
//     --dart-define=WEB_AREA_ENGINE=compositor
//
// and again with GDK_SCALE=2 and a screen that holds the doubled window
// (xvfb-run's own is 640×480: add -s '-screen 0 1920x1080x24'; a point off
// the screen fails the test, as the pointer would stop at its edge). Every
// test skips unless DISPLAY is served by an Xvfb process and no Wayland
// display is named: xdotool and setxkbmap never touch a real desktop.

const _inside = String.fromEnvironment('WEB_AREA_ENGINE') == 'compositor';
final _forced = Platform.environment['OC_WEB_FORCE_COMPOSITOR'] == '1';
final _noHelper = Platform.environment['OC_WEB_HELPER_PATH'] != null;

/// Whether DISPLAY is an Xvfb's (a process `Xvfb :N` of this machine) and
/// no Wayland display is set, so input made here reaches only it.
bool _inXvfb() {
  final display = Platform.environment['DISPLAY'];
  if (display == null || Platform.environment['WAYLAND_DISPLAY'] != null) {
    return false;
  }
  final number = RegExp(r'^:(\d+)(\.\d+)?$').firstMatch(display)?.group(1);
  if (number == null) return false;
  final found = Process.runSync('ps', ['-eo', 'args']);
  return RegExp(
    '^(\\S*/)?Xvfb :$number( |\$)',
    multiLine: true,
  ).hasMatch(found.stdout as String);
}

bool _tools() =>
    Process.runSync('sh', [
      '-c',
      'command -v xdotool && command -v setxkbmap',
    ]).exitCode ==
    0;

final _runs =
    Platform.isLinux &&
    _inside &&
    _forced &&
    !_noHelper &&
    _inXvfb() &&
    _tools();

const _policy =
    "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; "
    "img-src 'self' data:; connect-src 'self'; object-src 'none'; "
    "base-uri 'none'; form-action 'none'";

const _initScript = '''
(function () {
  var post = function (s) {
    window.webkit.messageHandlers.opencord.postMessage(s);
  };
  window.ocPost = function (m) { post(JSON.stringify(m)); };
  window.__opencordReceive = function (m) {
    if (window.onApp) window.onApp(m);
  };
})();
''';

/// A 16×16 opaque red PNG, the cursor of the page's `#mine` box.
const _redCursor =
    'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAYAAAAf8/9hAAAAGUlEQVR4nGP4z8DwnxLMMGrA'
    'qAGjBgwXAwAwxP4QHCfkAAAAAABJRU5ErkJggg==';

/// The test page, 400×300: a text field over its top half; under it a
/// link, a box with no cursor of its own and a box with [_redCursor]. It
/// reports each key it sees, focus, the field's text, and on any message
/// from the app all of that and what it could read of the clipboard.
const _page = {
  '/index.html':
      '<!doctype html><html><head><meta charset="utf-8">'
      '<style>html,body{margin:0;height:100%;cursor:default}'
      '#t{position:fixed;left:0;top:0;width:400px;height:150px;'
      'box-sizing:border-box;font-size:20px}'
      '#link{position:fixed;left:0;top:150px;width:130px;height:150px;'
      'display:block;background:#ddf}'
      '#plain{position:fixed;left:135px;top:150px;width:130px;height:150px;'
      'background:#dfd}'
      '#mine{position:fixed;left:270px;top:150px;width:130px;height:150px;'
      'background:#fdd;cursor:url(data:image/png;base64,$_redCursor) 3 5,'
      'auto}</style>'
      '<script src="app.js"></script></head><body>'
      '<input id="t"><a id="link" href="#nowhere">a link</a>'
      '<div id="plain"></div><div id="mine"></div></body></html>',
  '/app.js': '''
    var keys = [];
    addEventListener('keydown', function (e) {
      keys.push({key: e.key, ctrl: e.ctrlKey, repeat: e.repeat});
    }, true);
    document.addEventListener('DOMContentLoaded', function () {
      var t = document.getElementById('t');
      t.addEventListener('focus', function () { ocPost({t: 'focused'}); });
      t.addEventListener('input', function () {
        ocPost({t: 'typed', value: t.value});
      });
      window.onApp = function () {
        var report = function (read) {
          ocPost({t: 'report', value: t.value, keys: keys, read: read});
        };
        if (navigator.clipboard && navigator.clipboard.readText) {
          navigator.clipboard.readText().then(
              function (s) { report('read: ' + s); },
              function (e) { report('refused'); });
        } else {
          report('refused');
        }
      };
      ocPost({t: 'ready'});
    });
  ''',
};

class _Files implements WebAreaFiles {
  _Files(this.origin, this.files);

  final String origin;
  final Map<String, String> files;

  @override
  Future<WebAreaResponse> fetch(String url) async {
    final path = url.startsWith(origin)
        ? url.substring(origin.length).split('#').first.split('?').first
        : '';
    final text = files[path];
    return WebAreaResponse.bytes(
      status: text == null ? 404 : 200,
      headers: {
        'Content-Security-Policy': _policy,
        'X-Content-Type-Options': 'nosniff',
        'Content-Type': path.endsWith('.js')
            ? 'text/javascript; charset=utf-8'
            : 'text/html; charset=utf-8',
      },
      bytes: Uint8List.fromList(utf8.encode(text ?? '')),
    );
  }
}

String _id(int n) => 'plugin--${n.toRadixString(16).padLeft(12, 'f')}';

/// A page of its own plugin, with Ctrl+K as the app's shortcut.
WebAreaController _controller(int n) {
  final id = _id(n);
  final origin = 'opencord-plugin://$id';
  return WebAreaController(
      WebAreaConfig(
        storageId: id,
        origin: origin,
        entryUrl: '$origin/index.html',
        initScript: _initScript,
        devTools: false,
        files: _Files(origin, _page),
      ),
    )
    ..shortcuts = const [
      SingleActivator(LogicalKeyboardKey.keyK, control: true),
    ];
}

List<String> _platform() {
  final root = Directory.systemTemp.createTempSync('web-area-keys-');
  addTearDown(() {
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException {
      // A helper may still hold its files for a moment.
    }
  });
  WebAreaPlatform.instance = ChannelWebAreaPlatform(storageRoot: root.path)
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

/// The page at (left, 60), 400×300; the app's text field at (520, 60),
/// 200×40, or, as a menu, over the page's right half (and the page
/// covered); the rest of the window is the app's, with its own arrow.
Widget _placed(
  WebAreaController controller,
  TextEditingController field, {
  double left = 100,
  bool menu = false,
}) => MaterialApp(
  home: Scaffold(
    body: Stack(
      children: [
        Positioned(
          left: left,
          top: 60,
          width: 400,
          height: 300,
          child: WebArea(controller: controller, covered: menu),
        ),
        Positioned(
          left: menu ? 300 : 520,
          top: menu ? 80 : 60,
          width: 200,
          height: 40,
          child: Material(
            child: TextField(key: const Key('field'), controller: field),
          ),
        ),
      ],
    ),
  ),
);

Future<void> _until(
  WidgetTester tester,
  String what,
  bool Function() done, {
  List<String> logged = const [],
  Duration within = const Duration(seconds: 30),
}) async {
  final end = DateTime.now().add(within);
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
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Future<void> _xdo(List<String> args) async {
  final result = await Process.run('xdotool', args);
  if (result.exitCode != 0) fail('xdotool ${args.join(' ')}: ${result.stderr}');
}

Future<void> _layout(String layout) async {
  final result = await Process.run('setxkbmap', [layout]);
  if (result.exitCode != 0) fail('setxkbmap $layout: ${result.stderr}');
}

/// The app's window, given X's keyboard focus (there is no window manager
/// in Xvfb to give it).
Future<String> _window() async {
  final found = await Process.run('xdotool', [
    'search',
    '--onlyvisible',
    '--pid',
    '$pid',
  ]);
  final ids = (found.stdout as String).trim().split('\n');
  if (ids.first.isEmpty) fail('no window of this process');
  await _xdo(['windowfocus', '--sync', ids.last]);
  return ids.last;
}

(int, int)? _screen;

/// (x, y) in the window's logical pixels, as the X window's own (physical)
/// pixels: GDK_SCALE=2 doubles them. Fails if that is off the screen.
Future<List<String>> _at(int x, int y) async {
  if (_screen == null) {
    final result = await Process.run('xdotool', ['getdisplaygeometry']);
    final size = (result.stdout as String).trim().split(' ');
    _screen = (int.parse(size[0]), int.parse(size[1]));
  }
  final ratio =
      WidgetsBinding.instance.platformDispatcher.views.first.devicePixelRatio;
  final (px, py) = ((x * ratio).round(), (y * ratio).round());
  final (w, h) = _screen!;
  if (px >= w || py >= h) {
    fail('($px, $py) is off the $w×$h screen: give Xvfb a bigger one');
  }
  return ['$px', '$py'];
}

/// Moves the pointer to (x, y) of the window and clicks there.
Future<void> _click(String window, int x, int y) async {
  await _xdo(['mousemove', '--window', window, ...await _at(x, y)]);
  await _xdo(['click', '1']);
}

/// The page's last report, after asking for a new one.
Future<Map<String, Object?>> _report(
  WidgetTester tester,
  WebAreaController controller,
  List<Map<String, Object?>> heard,
  List<String> logged,
) async {
  final before = heard.where((m) => m['t'] == 'report').length;
  controller.post('{"t":"report"}');
  await _until(
    tester,
    'the page\'s report',
    () => heard.where((m) => m['t'] == 'report').length > before,
    logged: logged,
  );
  return heard.lastWhere((m) => m['t'] == 'report');
}

List<String> _keysOf(Map<String, Object?> report) => [
  for (final k in report['keys']! as List<Object?>)
    if (k case {'ctrl': final ctrl, 'key': final key})
      '${ctrl == true ? 'ctrl+' : ''}$key',
];

/// A page shown and loaded, with the window focused.
Future<
  ({
    WebAreaController controller,
    List<Map<String, Object?>> heard,
    List<String> logged,
    TextEditingController field,
    String window,
  })
>
_open(WidgetTester tester, int n) async {
  // The window's own pointer events reach the app (a test's binding drops
  // them otherwise); the test sets it back when it ends.
  final binding = IntegrationTestWidgetsFlutterBinding.instance;
  binding.shouldPropagateDevicePointerEvents = true;
  // One that fails before its end gives it back here, for the next.
  addTearDown(_done);
  final logged = _platform();
  final controller = _controller(n);
  final heard = _heard(controller);
  final field = TextEditingController();
  addTearDown(field.dispose);
  await tester.pumpWidget(_placed(controller, field));
  await _until(
    tester,
    'the page',
    () => heard.any((m) => m['t'] == 'ready'),
    logged: logged,
  );
  expect(
    controller.surface.value,
    isA<WebAreaTexture>(),
    reason: logged.join('\n'),
  );
  // The page has drawn (its toplevel is mapped) once Flutter has had time
  // to show it.
  await _pumpFor(tester, const Duration(milliseconds: 500));
  final window = await _window();
  return (
    controller: controller,
    heard: heard,
    logged: logged,
    field: field,
    window: window,
  );
}

// --- The X server's cursor (XFixes), through dart:ffi ------------------------

final class _CursorImage extends Struct {
  @Int16()
  external int x;
  @Int16()
  external int y;
  @Uint16()
  external int width;
  @Uint16()
  external int height;
  @Uint16()
  external int xhot;
  @Uint16()
  external int yhot;
  @UnsignedLong()
  external int serial;
  external Pointer<UnsignedLong> pixels;
  @UnsignedLong()
  external int atom;
  external Pointer<Char> name;
}

typedef _Cursor = ({int width, int height, int xhot, int yhot, List<int> argb});

/// The cursor the X server shows now.
_Cursor _cursor() {
  final x11 = DynamicLibrary.open('libX11.so.6');
  final xfixes = DynamicLibrary.open('libXfixes.so.3');
  final open = x11
      .lookupFunction<
        Pointer<Void> Function(Pointer<Char>),
        Pointer<Void> Function(Pointer<Char>)
      >('XOpenDisplay');
  final close = x11
      .lookupFunction<Int Function(Pointer<Void>), int Function(Pointer<Void>)>(
        'XCloseDisplay',
      );
  final free = x11
      .lookupFunction<Int Function(Pointer<Void>), int Function(Pointer<Void>)>(
        'XFree',
      );
  final image = xfixes
      .lookupFunction<
        Pointer<_CursorImage> Function(Pointer<Void>),
        Pointer<_CursorImage> Function(Pointer<Void>)
      >('XFixesGetCursorImage');
  final display = open(nullptr);
  if (display == nullptr) fail('no X display');
  try {
    final got = image(display);
    if (got == nullptr) fail('XFixes gave no cursor');
    final c = got.ref;
    final argb = [
      for (var i = 0; i < c.width * c.height; i++) c.pixels[i] & 0xffffffff,
    ];
    final cursor = (
      width: c.width,
      height: c.height,
      xhot: c.xhot,
      yhot: c.yhot,
      argb: argb,
    );
    free(got.cast());
    return cursor;
  } finally {
    close(display);
  }
}

/// The X server's key repeat: its delay and interval in milliseconds.
(int, int) _repeat() {
  final x11 = DynamicLibrary.open('libX11.so.6');
  final libc = DynamicLibrary.process();
  final malloc = libc
      .lookupFunction<
        Pointer<Void> Function(Size),
        Pointer<Void> Function(int)
      >('malloc');
  final freeC = libc
      .lookupFunction<
        Void Function(Pointer<Void>),
        void Function(Pointer<Void>)
      >('free');
  final open = x11
      .lookupFunction<
        Pointer<Void> Function(Pointer<Char>),
        Pointer<Void> Function(Pointer<Char>)
      >('XOpenDisplay');
  final close = x11
      .lookupFunction<Int Function(Pointer<Void>), int Function(Pointer<Void>)>(
        'XCloseDisplay',
      );
  final rate = x11
      .lookupFunction<
        Int Function(
          Pointer<Void>,
          UnsignedInt,
          Pointer<UnsignedInt>,
          Pointer<UnsignedInt>,
        ),
        int Function(
          Pointer<Void>,
          int,
          Pointer<UnsignedInt>,
          Pointer<UnsignedInt>,
        )
      >('XkbGetAutoRepeatRate');
  final display = open(nullptr);
  if (display == nullptr) fail('no X display');
  final values = malloc(8).cast<UnsignedInt>();
  try {
    const useCoreKeyboard = 0x100;
    if (rate(display, useCoreKeyboard, values, values + 1) == 0) {
      fail('the X server gave no key repeat');
    }
    return (values[0], values[1]);
  } finally {
    freeC(values.cast());
    close(display);
  }
}

String _describe(_Cursor c) => '${c.width}×${c.height} hot ${c.xhot},${c.yhot}';

/// The cursor once the pointer has rested at (x, y) of the window.
Future<_Cursor> _cursorAt(
  WidgetTester tester,
  String window,
  int x,
  int y,
) async {
  await _xdo(['mousemove', '--window', window, ...await _at(x, y)]);
  await _pumpFor(tester, const Duration(milliseconds: 150));
  await _xdo(['mousemove', '--window', window, ...await _at(x + 1, y + 1)]);
  await _pumpFor(tester, const Duration(milliseconds: 600));
  return _cursor();
}

/// Gives the binding back as the test found it (it checks).
void _done() {
  IntegrationTestWidgetsFlutterBinding
          .instance
          .shouldPropagateDevicePointerEvents =
      false;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  group('keys', skip: !_runs, () {
    // Mutation: the toplevel's key handler forwards a key to the page and
    // then lets Flutter have it too (returns FALSE) → the app's keyboard
    // sees the page's letters and the K of Ctrl+K. Fails if a key typed in
    // the page reaches anything of the app, if one typed in the app's field
    // reaches the page, or if the app's shortcut doesn't come from the page.
    testWidgets('typing_reaches_the_page_or_the_field_never_both', (
      tester,
    ) async {
      final o = await _open(tester, 1);
      final app = <String>[];
      bool record(KeyEvent event) {
        if (event is KeyDownEvent) app.add(event.logicalKey.keyLabel);
        return false;
      }

      HardwareKeyboard.instance.addHandler(record);
      addTearDown(() => HardwareKeyboard.instance.removeHandler(record));
      final shortcuts = <int>[];
      o.controller.events.listen((e) {
        if (e is WebAreaShortcut) shortcuts.add(e.index);
      });

      // Into the page.
      await _click(o.window, 100 + 200, 60 + 75);
      await _until(
        tester,
        'the page\'s field to have the focus',
        () => o.heard.any((m) => m['t'] == 'focused'),
        logged: o.logged,
      );
      await _pumpFor(tester, const Duration(milliseconds: 300));
      await _xdo(['type', '--delay', '60', 'abc']);
      await _until(
        tester,
        'the page to get abc',
        () =>
            app.isNotEmpty ||
            o.heard.any((m) => m['t'] == 'typed' && m['value'] == 'abc'),
        logged: o.logged,
      );
      expect(app, isEmpty, reason: 'the app heard the page\'s keys');
      await _xdo(['key', 'ctrl+k']);
      await _until(
        tester,
        'the app\'s shortcut',
        () => shortcuts.isNotEmpty,
        logged: o.logged,
      );
      var report = await _report(tester, o.controller, o.heard, o.logged);
      expect(report['value'], 'abc');
      expect(_keysOf(report), isNot(contains('ctrl+k')));
      expect(shortcuts, [0]);
      expect(app, isEmpty, reason: 'the app heard the page\'s keys');
      expect(o.field.text, isEmpty);

      // Into the app's field.
      await _click(o.window, 520 + 100, 60 + 20);
      await _until(
        tester,
        'the app\'s field to have the focus',
        () => tester
            .widget<EditableText>(find.byType(EditableText))
            .focusNode
            .hasFocus,
        logged: o.logged,
      );
      final pageKeys = _keysOf(report).length;
      await _pumpFor(tester, const Duration(milliseconds: 300));
      await _xdo(['type', '--delay', '60', 'xyz']);
      await _until(
        tester,
        'the field to get xyz',
        () => o.field.text == 'xyz',
        logged: o.logged,
      );
      report = await _report(tester, o.controller, o.heard, o.logged);
      expect(report['value'], 'abc');
      expect(
        _keysOf(report).length,
        pageKeys,
        reason: 'the page heard ${_keysOf(report)}',
      );

      // Into the page again, then a press on a bare part of the app (no
      // text field, no cover): spec §4.3, the way out is a click elsewhere.
      // Mutation: no `onTapOutside` around the page → its node keeps
      // Flutter's focus and the page types the q.
      await _click(o.window, 100 + 200, 60 + 75);
      await _pumpFor(tester, const Duration(milliseconds: 300));
      await _xdo(['type', '--delay', '60', 'd']);
      await _until(
        tester,
        'the page to get abcd',
        () => o.heard.any((m) => m['t'] == 'typed' && m['value'] == 'abcd'),
        logged: o.logged,
      );
      await _click(o.window, 50, 200);
      await _pumpFor(tester, const Duration(milliseconds: 300));
      app.clear();
      await _xdo(['type', '--delay', '60', 'q']);
      await _until(
        tester,
        'the app or the page to get the q',
        () =>
            app.isNotEmpty ||
            o.heard.any((m) => m['t'] == 'typed' && m['value'] == 'abcdq'),
        logged: o.logged,
      );
      report = await _report(tester, o.controller, o.heard, o.logged);
      expect(report['value'], 'abcd', reason: 'the page typed the q');
      expect(app, ['Q']);
      expect(o.field.text, 'xyz');
      await o.controller.dispose();
      _done();
    });

    // Mutation: Pages::UpdateKeyboard gives the keys to any page shown
    // (`page.wants_keys` and `page.interactive` dropped) → the page under the
    // menu types what goes into the menu's field. Fails if typing in a menu
    // over the page reaches the page.
    testWidgets('typing_in_a_menu_over_the_page_stays_in_the_menu', (
      tester,
    ) async {
      final o = await _open(tester, 6);
      await _click(o.window, 100 + 100, 60 + 75);
      await _until(
        tester,
        'the page\'s field to have the focus',
        () => o.heard.any((m) => m['t'] == 'focused'),
        logged: o.logged,
      );
      await _pumpFor(tester, const Duration(milliseconds: 300));
      await _xdo(['type', '--delay', '60', 'a']);
      await _until(
        tester,
        'the page to get a',
        () => o.heard.any((m) => m['t'] == 'typed' && m['value'] == 'a'),
        logged: o.logged,
      );
      await tester.pumpWidget(_placed(o.controller, o.field, menu: true));
      await _pumpFor(tester, const Duration(milliseconds: 300));
      await _click(o.window, 300 + 100, 80 + 20);
      await _pumpFor(tester, const Duration(milliseconds: 300));
      await _xdo(['type', '--delay', '60', 'xyz']);
      await _until(
        tester,
        'the menu\'s field to get xyz',
        () => o.field.text == 'xyz',
        logged: o.logged,
      );
      final report = await _report(tester, o.controller, o.heard, o.logged);
      expect(report['value'], 'a');
      expect(_keysOf(report), [
        'a',
      ], reason: 'the page heard ${_keysOf(report)}');
      await o.controller.dispose();
      _done();
    });

    // Mutation: Pages::UpdateKeyboard leaves the keys with a page that isn't
    // shown (`page.visible` dropped) → the page scrolled out of the window
    // types the b. Fails if a page that isn't on screen gets keys while it
    // still has Flutter's focus (no blur comes: nothing covers it), or
    // doesn't get them back once it is on screen again.
    testWidgets('a_page_out_of_sight_gets_no_keys_until_it_is_back', (
      tester,
    ) async {
      final o = await _open(tester, 7);
      await _click(o.window, 100 + 100, 60 + 75);
      await _until(
        tester,
        'the page\'s field to have the focus',
        () => o.heard.any((m) => m['t'] == 'focused'),
        logged: o.logged,
      );
      await _pumpFor(tester, const Duration(milliseconds: 300));
      await _xdo(['type', '--delay', '60', 'a']);
      await _until(
        tester,
        'the page to get a',
        () => o.heard.any((m) => m['t'] == 'typed' && m['value'] == 'a'),
        logged: o.logged,
      );
      await tester.pumpWidget(_placed(o.controller, o.field, left: -2000));
      await _pumpFor(tester, const Duration(milliseconds: 300));
      expect(o.controller.focusNode.hasPrimaryFocus, isTrue);
      await _xdo(['type', '--delay', '60', 'b']);
      await _pumpFor(tester, const Duration(milliseconds: 500));
      await tester.pumpWidget(_placed(o.controller, o.field));
      await _pumpFor(tester, const Duration(milliseconds: 300));
      await _xdo(['type', '--delay', '60', 'c']);
      await _until(
        tester,
        'the page to get c',
        () => o.heard.any((m) => m['t'] == 'typed' && m['value'] != 'a'),
        logged: o.logged,
      );
      final report = await _report(tester, o.controller, o.heard, o.logged);
      expect(report['value'], 'ac');
      await o.controller.dispose();
      _done();
    });

    // Mutation: the host sends its compositor a fixed US keymap (never
    // set_keymap) → the key of ö types ';' and the key of é types '2'.
    // Fails if a page types other letters than the app's layout makes.
    testWidgets('a_non_us_layout_types_the_right_letters', (tester) async {
      addTearDown(() => Process.runSync('setxkbmap', ['us']));
      final o = await _open(tester, 2);
      await _click(o.window, 100 + 200, 60 + 75);
      await _until(
        tester,
        'the page\'s field to have the focus',
        () => o.heard.any((m) => m['t'] == 'focused'),
        logged: o.logged,
      );
      for (final (layout, keysym, letter) in [
        ('de', 'odiaeresis', 'ö'),
        ('fr', 'eacute', 'é'),
      ]) {
        await _layout(layout);
        await _pumpFor(tester, const Duration(milliseconds: 500));
        await _xdo(['key', keysym]);
        await _pumpFor(tester, const Duration(milliseconds: 500));
        final report = await _report(tester, o.controller, o.heard, o.logged);
        expect(
          (report['value']! as String).characters.last,
          letter,
          reason: 'with $layout the page got ${report['value']}',
        );
      }
      await o.controller.dispose();
      _done();
    });

    // Mutation: the compositor tells its pages not to repeat (repeat_info
    // 0, 0), as before → a held key types once. Fails if a press reaches
    // the page more than once, or a held key doesn't repeat at the app's
    // rate from one place (the page's own toolkit; the host's repeated
    // presses are dropped).
    testWidgets('a_key_is_pressed_once_and_repeats_once', (tester) async {
      final o = await _open(tester, 3);
      await _click(o.window, 100 + 200, 60 + 75);
      await _until(
        tester,
        'the page\'s field to have the focus',
        () => o.heard.any((m) => m['t'] == 'focused'),
        logged: o.logged,
      );
      await _pumpFor(tester, const Duration(milliseconds: 300));
      await _xdo(['key', 'a']);
      await _pumpFor(tester, const Duration(milliseconds: 1000));
      var report = await _report(tester, o.controller, o.heard, o.logged);
      expect(report['value'], 'a');

      final (delay, interval) = _repeat();
      const held = Duration(milliseconds: 1500);
      await _xdo(['keydown', 'b']);
      await _pumpFor(tester, held);
      await _xdo(['keyup', 'b']);
      await _pumpFor(tester, const Duration(milliseconds: 500));
      report = await _report(tester, o.controller, o.heard, o.logged);
      final bs = (report['value']! as String).replaceAll('a', '').length;
      final expected = 1 + (held.inMilliseconds - delay) ~/ interval;
      expect(
        bs,
        inInclusiveRange(expected * 0.6, expected * 1.4),
        reason:
            'held ${held.inMilliseconds} ms with a $delay ms delay and a '
            '$interval ms interval, the page typed $bs b, not about $expected',
      );
      await o.controller.dispose();
      _done();
    });

    // Mutation: the page's copies never reach the app's clipboard (no
    // selection_text callback) → the field pastes nothing. Fails if text
    // copied in the page doesn't paste in the app's field, if text copied in
    // the field doesn't paste in the page, or if the page's script can read
    // the clipboard by itself.
    testWidgets('copying_in_the_page_pastes_in_the_field_and_back', (
      tester,
    ) async {
      final o = await _open(tester, 4);
      await _click(o.window, 100 + 200, 60 + 75);
      await _until(
        tester,
        'the page\'s field to have the focus',
        () => o.heard.any((m) => m['t'] == 'focused'),
        logged: o.logged,
      );
      await _pumpFor(tester, const Duration(milliseconds: 300));
      await _xdo(['type', '--delay', '40', 'from page']);
      await _until(
        tester,
        'the page to get its text',
        () =>
            o.heard.any((m) => m['t'] == 'typed' && m['value'] == 'from page'),
        logged: o.logged,
      );
      await _xdo(['key', 'ctrl+a']);
      await _xdo(['key', 'ctrl+c']);
      await _pumpFor(tester, const Duration(milliseconds: 500));

      await _click(o.window, 520 + 100, 60 + 20);
      await _pumpFor(tester, const Duration(milliseconds: 300));
      await _xdo(['key', 'ctrl+v']);
      await _until(
        tester,
        'the field to paste the page\'s text',
        () => o.field.text == 'from page',
        logged: o.logged,
      );

      o.field.text = 'from app';
      await _pumpFor(tester, const Duration(milliseconds: 100));
      await _xdo(['key', 'ctrl+a']);
      await _xdo(['key', 'ctrl+c']);
      await _pumpFor(tester, const Duration(milliseconds: 500));
      await _click(o.window, 100 + 200, 60 + 75);
      await _pumpFor(tester, const Duration(milliseconds: 300));
      await _xdo(['key', 'ctrl+a']);
      await _xdo(['key', 'ctrl+v']);
      await _until(
        tester,
        'the page to paste the app\'s text',
        () => o.heard.any((m) => m['t'] == 'typed' && m['value'] == 'from app'),
        logged: o.logged,
      );
      final report = await _report(tester, o.controller, o.heard, o.logged);
      expect(report['read'], 'refused');
      await o.controller.dispose();
      _done();
    });

    // Mutation: the host leaves the page's cursor unset (no
    // gdk_window_set_cursor in the cursor callback) → the window keeps the
    // app's arrow over the link and over the page's own image. At
    // GDK_SCALE=2, also: the host hands GDK the page's 1× image as it is
    // (no whole-pixel scaling in HostInput::Cursor) → GDK smooths it to 2×
    // and its edges aren't all red. Fails if the
    // window's cursor over the page isn't the page's: a hand over a link,
    // another shape than its arrow, and over a box with a cursor image of
    // its own, exactly that image; or if the app doesn't take the cursor
    // back once the pointer leaves the page. XFixes names only cursors made
    // from a theme's name, and the page's come as images, so the shapes are
    // told apart by their pictures.
    testWidgets('the_cursor_over_a_link_is_a_hand', (tester) async {
      final o = await _open(tester, 5);
      final app = await _cursorAt(tester, o.window, 40, 400);
      final arrow = await _cursorAt(tester, o.window, 100 + 200, 60 + 225);
      final hand = await _cursorAt(tester, o.window, 100 + 65, 60 + 225);
      final mine = await _cursorAt(tester, o.window, 100 + 335, 60 + 225);
      final back = await _cursorAt(tester, o.window, 40, 400);

      expect(
        listEquals(hand.argb, arrow.argb),
        isFalse,
        reason:
            'the same cursor over the link (${_describe(hand)}) as over the '
            'page (${_describe(arrow)})',
      );
      // The page's own image: 16×16 red, its hotspot at (3, 5), at the
      // screen's scale.
      expect(mine.width, mine.height);
      expect(mine.width % 16, 0, reason: _describe(mine));
      final scale = mine.width ~/ 16;
      expect((mine.xhot, mine.yhot), (3 * scale, 5 * scale));
      expect(
        mine.argb.every((p) => p == 0xffff0000),
        isTrue,
        reason:
            'the cursor over the page\'s image isn\'t all red: '
            '${mine.argb.toSet().map((p) => p.toRadixString(16)).join(' ')}',
      );
      expect(
        listEquals(back.argb, mine.argb),
        isFalse,
        reason: 'the app kept the page\'s cursor once the pointer left',
      );
      expect(listEquals(back.argb, app.argb), isTrue);
      await o.controller.dispose();
      _done();
    });
  });
}
