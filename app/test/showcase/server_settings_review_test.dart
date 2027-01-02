// The server's settings pages, rendered from the app on the mock, for
// review. Skipped unless OPENCORD_REVIEW names a folder:
//
//   flutter test --dart-define=OPENCORD_REVIEW=<folder> \
//     --dart-define=OPENCORD_REVIEW_SCENES=voice,voice-problem \
//     --dart-define=OPENCORD_REVIEW_WIDTHS=wide,narrowest \
//     test/showcase/server_settings_review_test.dart
//
// Only OPENCORD_REVIEW is needed. Writes <scene>_<width>_<theme>_top.png,
// and _end.png when the page scrolls.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/mock/mock_hosting.dart';
import 'package:opencord/core/settings/app_settings.dart';
import 'package:opencord/features/settings/settings_dialog.dart';
import 'package:opencord/features/shell/desktop_shell.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';

import '../support/app.dart';
import '../support/floating_scenes.dart';

const _out = String.fromEnvironment('OPENCORD_REVIEW');
const _dev = 'opencord.example:7710';

const _widths = {'wide': Size(1440, 900), 'narrowest': OcSize.minWindow};

Finder _inDialog(Finder finder) =>
    find.descendant(of: find.byType(SettingsDialog), matching: finder);

/// One page of the server's settings, with the server's side set up first.
typedef _Scene = ({String page, void Function(MockHosting hosting) setUp});

void _nothing(MockHosting hosting) {}

final _scenes = <String, _Scene>{
  // Local voice running, every section at its default.
  'voice': (page: 'Voice & Video', setUp: _nothing),
  // The port is taken and the music bridge can't start either.
  'voice-problem': (
    page: 'Voice & Video',
    setUp: (hosting) {
      hosting.voiceProblem = 'UDP port 7711 is already in use on the server.';
      hosting.musicProblem = 'UDP port 7712 is already in use on the server.';
    },
  ),
  // Local voice off and no other node: the warning that nobody can join.
  'voice-off': (
    page: 'Voice & Video',
    setUp: (hosting) {
      hosting.update({'voice.local': 'false'});
    },
  ),
  // Local voice off, another node carries the calls.
  'voice-off-node': (
    page: 'Voice & Video',
    setUp: (hosting) {
      hosting.update({'voice.local': 'false'});
      hosting.otherNodesOnline = 1;
    },
  ),
  // Settings the server's environment holds, and one saved for a restart.
  'voice-held': (
    page: 'Voice & Video',
    setUp: (hosting) {
      hosting.held['voice.udp_port'] = 'OPENCORD_VOICE_UDP_PORT';
      hosting.held['voice.public_address'] = 'OPENCORD_VOICE_PUBLIC_ADDRESS';
      hosting.update({'voice.max_participants_per_channel': '40'});
    },
  ),
  'voice-restart': (
    page: 'Voice & Video',
    setUp: (hosting) {
      hosting.update({'voice.udp_port': '7790'});
    },
  ),
  'network': (page: 'Domains & network', setUp: _nothing),
  'network-held': (
    page: 'Domains & network',
    setUp: (hosting) {
      hosting.held['log.filter'] = 'OPENCORD_LOG';
      hosting.held['server.public_host'] = 'OPENCORD_PUBLIC_HOST';
    },
  ),
  'music': (page: 'Music', setUp: _nothing),
  'uploads': (page: 'Upload settings', setUp: _nothing),
  'private': (page: 'Private messages', setUp: _nothing),
  'plugins': (page: 'Plugins', setUp: _nothing),
  'plugins-held': (
    page: 'Plugins',
    setUp: (hosting) {
      hosting.held['plugins.enabled'] = 'OPENCORD_PLUGINS_ENABLED';
      hosting.update({'plugins.memory_mb': '256'});
    },
  ),
};

Future<void> _frames(WidgetTester tester, int count) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _open(WidgetTester tester, String page) async {
  await tester.tap(
    find.descendant(
      of: find.byKey(DesktopShell.sidebarKey),
      matching: find.text('Opencord Dev'),
    ),
  );
  await _frames(tester, 6);
  await tester.tap(find.text('Server settings'));
  await _frames(tester, 8);
  // The page list scrolls in a short window.
  await tester.scrollUntilVisible(
    _inDialog(find.text(page)).first,
    80,
    scrollable: _inDialog(find.byType(Scrollable)).first,
  );
  await _frames(tester, 6);
  await tester.tap(_inDialog(find.text(page)).first);
  // The page reads the server's settings, then reads them again after 5 s.
  await _frames(tester, 20);
}

void main() {
  final scenes = defineList(
    const String.fromEnvironment('OPENCORD_REVIEW_SCENES'),
  );
  final widths = defineList(
    const String.fromEnvironment('OPENCORD_REVIEW_WIDTHS'),
  );

  setUpAll(() {
    if (_out.isNotEmpty) Directory(_out).createSync(recursive: true);
  });

  for (final MapEntry(key: name, value: scene) in _scenes.entries) {
    if (scenes != null && !scenes.contains(name)) continue;
    for (final MapEntry(key: tag, value: size) in _widths.entries) {
      if (widths != null && !widths.contains(tag)) continue;
      for (final theme in [
        ThemePreference.dark,
        if (tag == 'wide') ThemePreference.light,
      ]) {
        final shot = '${name}_${tag}_${theme.name}';
        testWidgets(shot, skip: _out.isEmpty, (tester) async {
          await withRealShadows(() async {
            final app = await MockApp.pump(
              tester,
              size: size,
              platform: TargetPlatform.linux,
              settings: (s) => s.copyWith(theme: theme),
            );
            await _frames(tester, 12);
            scene.setUp(app.repository.hostingOf(_dev));
            await _open(tester, scene.page);
            await writeShot(tester, '$_out/${shot}_top.png');
            // The page's own list is the dialog's second scrollable, after the
            // page list's.
            final page = _inDialog(find.byType(Scrollable)).at(1);
            await tester.drag(page, const Offset(0, -4000));
            await _frames(tester, 10);
            await writeShot(tester, '$_out/${shot}_end.png');
            await app.dispose(tester);
          });
        });
      }
    }
  }
}
