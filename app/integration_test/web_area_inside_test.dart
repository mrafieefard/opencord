import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:opencord_web_area/opencord_web_area.dart';

// Linux plugin pages drawn inside Flutter through the app's compositor
// (Linux compositor pages plan, Task 4), and the falls back to today's
// floating page. Each run of this file picks its tests by its environment,
// as CI runs it three times (Task 9):
//
//   OC_WEB_FORCE_COMPOSITOR=1 --dart-define=WEB_AREA_ENGINE=compositor
//     the pages drawn inside (the `inside` group);
//   the same and OC_WEB_HELPER_PATH=/nonexistent
//     a_plugin_whose_helper_cant_start_gets_floating_pages;
//   neither variable (Xvfb is X11)
//     without_the_variable_x11_gets_floating_pages.
//
// Each run, as every local run that opens a window:
//   env -u WAYLAND_DISPLAY -u DISPLAY GDK_BACKEND=x11 xvfb-run -a \
//     flutter test integration_test/web_area_inside_test.dart -d linux ...

const _inside = String.fromEnvironment('WEB_AREA_ENGINE') == 'compositor';
final _forced = Platform.environment['OC_WEB_FORCE_COMPOSITOR'] == '1';
final _noHelper = Platform.environment['OC_WEB_HELPER_PATH'] != null;

/// The pages drawn inside run: the define, the variable, a real helper.
final _drawnInside = Platform.isLinux && _inside && _forced && !_noHelper;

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

/// A page whose colour changes every frame it draws; any message from the
/// app makes it report its scale, width and scroll position.
const _animated = {
  '/index.html':
      '<!doctype html><html><head><meta charset="utf-8">'
      '<style>html,body{margin:0;height:100%}</style>'
      '<script src="app.js"></script></head><body></body></html>',
  '/app.js': '''
    var n = 0;
    function tick() {
      n++;
      document.body.style.background =
          'rgb(' + (n * 7 % 256) + ',' + (n * 13 % 256) + ',' + (n * 3 % 256) + ')';
      requestAnimationFrame(tick);
    }
    window.onApp = function () {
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

String _id(int n) => 'plugin--${n.toRadixString(16).padLeft(12, 'e')}';

WebAreaController _controller(String id, Map<String, String> files) {
  final origin = 'opencord-plugin://$id';
  return WebAreaController(
    WebAreaConfig(
      storageId: id,
      origin: origin,
      entryUrl: '$origin/index.html',
      initScript: _initScript,
      devTools: false,
      files: _Files(origin, files),
    ),
  );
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
        child: WebArea(controller: controller, covered: menu, hidden: hidden),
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

/// The page's last frame drawn, as bytes (the texture page's own pixels).
Future<Uint8List?> _frame(WidgetTester tester, WebAreaController c) async {
  final picture = await tester.runAsync(c.snapshot);
  if (picture == null) return null;
  final bytes = await tester.runAsync(picture.toByteData);
  picture.dispose();
  return bytes?.buffer.asUint8List();
}

/// Two frames a second apart differ: the page goes on drawing, and its
/// frames reach the texture.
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
                child: WebArea(controller: controller),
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
    // page's devicePixelRatio is 1, and it looks soft. Fails if the page
    // isn't laid out at the area's logical size and the screen's scale.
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
      // Its frames are the area's size at that scale.
      final picture = await tester.runAsync(controller.snapshot);
      expect(
        (picture!.width, picture.height),
        ((400 * ratio).round(), (300 * ratio).round()),
      );
      picture.dispose();
      await controller.dispose();
    });
  });

  // Mutation: answer the remote engine's failed `create` with an error
  // instead of falling back (settle's `if (others)` → `if (others ||
  // true)`) → the page fails and never loads. Fails if a plugin whose
  // helper can't start doesn't get today's floating page.
  testWidgets(
    'a_plugin_whose_helper_cant_start_gets_floating_pages',
    skip: !(Platform.isLinux && _inside && _forced && _noHelper),
    (tester) async {
      final logged = _platform();
      final status = await tester.runAsync(
        WebAreaPlatform.instance.insideStatus,
      );
      // The bundled helper is there: drawing inside is offered, and the
      // helper the test names instead fails as the page is made.
      expect(status!.available, isTrue, reason: status.reason);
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
}
