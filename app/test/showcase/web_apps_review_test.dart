// Plugin web apps' review scenes, rendered from the app on the mock.
// Skipped unless OPENCORD_REVIEW names a folder:
//
//   flutter test --dart-define=OPENCORD_REVIEW=<folder> \
//     test/showcase/web_apps_review_test.dart
//
// Writes <scene>_<theme>.png: the websites popup, opened to its list, a
// page's own dialog, and a menu over a page (the page shown as its picture).
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show ImageByteFormat, PictureRecorder;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart' show RawImage;
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/model/plugins.dart';
import 'package:opencord/core/settings/app_settings.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/oc_icon_button.dart';
import 'package:opencord_web_area/opencord_web_area.dart';

import '../support/app.dart';

const _out = String.fromEnvironment('OPENCORD_REVIEW');
const _serverKey = 'opencord.example:7710';
const _plugin = 'support-tickets';
const _domains = [
  'api.example.com',
  '*.cdn.example.com',
  'hooks.tickets.example.org',
];

Future<void> _pumpFor(WidgetTester tester, [int ms = 600]) async {
  for (var waited = 0; waited < ms; waited += 50) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _shoot(WidgetTester tester, String name) async {
  final boundary =
      MockApp.boundaryKey.currentContext!.findRenderObject()!
          as RenderRepaintBoundary;
  final image = (await tester.runAsync(() => boundary.toImage(pixelRatio: 2)))!;
  final bytes = (await tester.runAsync(
    () => image.toByteData(format: ImageByteFormat.png),
  ))!;
  File('$_out/$name.png').writeAsBytesSync(bytes.buffer.asUint8List());
}

Future<MockApp> _app(WidgetTester tester, ThemePreference theme) async {
  final app = await MockApp.pump(
    tester,
    size: const Size(1280, 800),
    settings: (s) => s.copyWith(theme: theme),
  );
  app.repository.mockServer(_serverKey).plugins[_plugin] = Plugin(
    id: _plugin,
    name: 'Support Tickets',
    version: '1.0.0',
    author: 'Opencord Labs',
    description: '',
    signature: PluginSignature.signed,
    githubCheck: GithubCheck.verified,
    webDomains: [
      for (final domain in _domains)
        WebDomainGrant(domain: domain, granted: true),
    ],
    userId: 9800,
    roleId: 98,
    installedAt: DateTime(2026, 12),
    updatedAt: DateTime(2026, 12),
  );
  final tickets = app.repository
      .mockServer(_serverKey)
      .channels
      .values
      .firstWhere((channel) => channel.name == 'tickets')
      .id;
  app.read(navigationProvider.notifier).openChannel(_serverKey, tickets);
  await _pumpFor(tester);
  return app;
}

/// A stand-in for a plugin's page: a ticket list, drawn as the native
/// view's picture would be.
Future<Uint8List> _pagePicture(Size size, {required bool dark}) async {
  final recorder = PictureRecorder();
  final canvas = Canvas(recorder);
  final bg = dark ? const Color(0xFF16181C) : const Color(0xFFFAFAFA);
  final fg = dark ? const Color(0xFFE6E6E6) : const Color(0xFF1A1A1A);
  final line = dark ? const Color(0xFF2A2D33) : const Color(0xFFE2E2E2);
  canvas.drawRect(Offset.zero & size, Paint()..color = bg);
  void text(String value, Offset at, double fontSize, Color color) {
    final painter = TextPainter(
      text: TextSpan(
        text: value,
        style: TextStyle(
          fontFamily: OcText.fontFamily,
          fontSize: fontSize,
          color: color,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: size.width - 48);
    painter.paint(canvas, at);
  }

  text('Open tickets', const Offset(24, 24), 20, fg);
  const tickets = [
    ('#4182', 'Login fails after update', 'High'),
    ('#4179', 'Voice drops on Wi-Fi switch', 'Medium'),
    ('#4171', 'Typo on the invite page', 'Low'),
    ('#4166', 'Export misses attachments', 'Medium'),
  ];
  var y = 72.0;
  for (final (id, title, level) in tickets) {
    canvas.drawRect(
      Rect.fromLTWH(24, y, size.width - 48, 1),
      Paint()..color = line,
    );
    text(id, Offset(24, y + 14), 14, fg.withValues(alpha: 0.6));
    text(title, Offset(88, y + 14), 14, fg);
    text(
      level,
      Offset(size.width - 100, y + 14),
      14,
      fg.withValues(alpha: 0.6),
    );
    y += 48;
  }
  final image = await recorder.endRecording().toImage(
    size.width.round(),
    size.height.round(),
  );
  final bytes = await image.toByteData(format: ImageByteFormat.png);
  return bytes!.buffer.asUint8List();
}

void main() {
  for (final theme in [ThemePreference.dark, ThemePreference.light]) {
    testWidgets('the websites popup, ${theme.name}', skip: _out.isEmpty, (
      tester,
    ) async {
      final app = await _app(tester, theme);
      await tester.tap(find.text('Show the websites (3)'));
      await _pumpFor(tester, 400);
      await _shoot(tester, 'websites-popup_${theme.name}');
      await app.dispose(tester);
    });

    testWidgets('a page dialog, ${theme.name}', skip: _out.isEmpty, (
      tester,
    ) async {
      final app = await _app(tester, theme);
      await tester.tap(find.text('Open'));
      await _pumpFor(tester);
      final area = app.webAreas.areas.keys.single;
      app.webAreas.load(area);
      await _pumpFor(tester);
      final answer = app.webAreas.askDialog(
        area,
        'confirm',
        'Close ticket #4182 and notify the reporter?',
      );
      await _pumpFor(tester);
      await _shoot(tester, 'page-dialog_${theme.name}');
      await tester.tap(find.text('Cancel'));
      await _pumpFor(tester);
      await answer;
      await app.dispose(tester);
    });
    testWidgets('a menu over a page, ${theme.name}', skip: _out.isEmpty, (
      tester,
    ) async {
      final app = await _app(tester, theme);
      await tester.tap(find.text('Open'));
      await _pumpFor(tester);
      final area = app.webAreas.areas.keys.single;
      app.webAreas.load(area);
      await _pumpFor(tester);
      final size = tester.getSize(find.byType(WebArea));
      app.webAreas.picture = (await tester.runAsync(
        () => _pagePicture(size, dark: theme == ThemePreference.dark),
      ))!;
      await tester.tap(
        find.byWidgetPredicate(
          (widget) => widget is OcIconButton && widget.tooltip == 'More',
        ),
      );
      await _pumpFor(tester);
      // The picture is decoded for real, outside the fake clock.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await _pumpFor(tester);
      expect(app.webAreas.areas[area]!.visible, isFalse);
      expect(find.byType(RawImage), findsOneWidget);
      await _shoot(tester, 'menu-over-page_${theme.name}');
      await app.dispose(tester);
    });
  }
}
