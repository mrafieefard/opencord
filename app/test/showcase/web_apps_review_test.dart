// Plugin web apps' review scenes, rendered from the app on the mock.
// Skipped unless OPENCORD_REVIEW names a folder:
//
//   flutter test --dart-define=OPENCORD_REVIEW=<folder> \
//     test/showcase/web_apps_review_test.dart
//
// Writes <scene>_<theme>.png: the websites popup, opened to its list, and a
// page's own dialog.
import 'dart:io';
import 'dart:ui';

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/model/plugins.dart';
import 'package:opencord/core/settings/app_settings.dart';
import 'package:opencord/features/shell/navigation.dart';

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
  }
}
