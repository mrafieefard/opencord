// What happens to a plugin's page, and to what it asked for, when the
// page reloads, the view closes, or the area goes out of sight.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/settings/local_prefs.dart';
import 'package:opencord/features/chat/links.dart';
import 'package:opencord/features/plugins/plugin_area.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_theme.dart';

import '../../support/app.dart';
import '../../support/plugin_pages.dart';

void _upload(MockApp app, int area, Object id, List<String> parts) {
  final size = parts.fold(0, (sum, part) => sum + part.length);
  app.webAreas.deliver(
    area,
    jsonEncode({'t': 'upload_start', 'id': id, 'name': 'a.txt', 'size': size}),
  );
  for (final (seq, part) in parts.indexed) {
    app.webAreas.deliver(
      area,
      jsonEncode({
        't': 'upload_chunk',
        'id': id,
        'seq': seq,
        'data': base64Encode(utf8.encode(part)),
      }),
    );
  }
  app.webAreas.deliver(area, jsonEncode({'t': 'upload_end', 'id': id}));
}

/// A disk with no room: files made under [_folder] take no bytes.
final class _FullDisk extends IOOverrides {
  _FullDisk(this._folder);

  final String _folder;
  var full = true;

  @override
  File createFile(String path) => full && path.startsWith(_folder)
      ? _FullFile(path)
      : super.createFile(path);
}

class _FullFile implements File {
  _FullFile(this.path);

  @override
  final String path;

  @override
  RandomAccessFile openSync({FileMode mode = FileMode.read}) =>
      _FullHandle(path);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FullHandle implements RandomAccessFile {
  _FullHandle(this.path);

  @override
  final String path;

  @override
  void writeFromSync(List<int> buffer, [int start = 0, int? end]) =>
      throw FileSystemException('No space left on device', path);

  @override
  void closeSync() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  // Fails if a view the server closed leaves its page running, with its
  // network and its sound.
  testWidgets('a_view_the_server_closed_destroys_its_page', (tester) async {
    final (:app, :area, :viewId, channel: _) = await openTickets(tester);
    app.repository.sendToView(
      viewId,
      '{"t":"state","state":"closed","reason":"plugin_stopped"}',
    );
    await pumpFor(tester);
    expect(find.text('This plugin stopped'), findsOneWidget);
    expect(app.webAreas.areas[area]!.disposed, isTrue);
    await app.dispose(tester);
  });

  // Fails if a close that comes before the page is up leaves the page, or
  // is later covered by "taking too long".
  testWidgets('a_view_closed_while_loading_stays_closed', (tester) async {
    final (:app, :area, :viewId, channel: _) = await openTickets(
      tester,
      load: false,
    );
    app.repository.sendToView(
      viewId,
      '{"t":"state","state":"closed","reason":"plugin_stopped"}',
    );
    await pumpFor(tester);
    await tester.pump(pluginLoadWait);
    await tester.pump();
    expect(find.text('This plugin stopped'), findsOneWidget);
    expect(app.webAreas.areas[area]!.disposed, isTrue);
    await app.dispose(tester);
  });

  // Fails if a view the server closed before its script was made reads as a
  // broken plugin: the core no longer has it, so asking for it fails.
  testWidgets('a_view_gone_before_its_script_says_it_closed', (tester) async {
    final page = await openTickets(
      tester,
      load: false,
      before: (app) => app.repository.onInitScript = (viewId) {
        throw const RepoException(
          RepoErrorKind.pluginUnavailable,
          'no such view',
        );
      },
    );

    expect(page.area, -1);
    expect(find.text('This plugin closed its view'), findsOneWidget);
    expect(find.text('This plugin hit an error'), findsNothing);
    await page.app.dispose(tester);
  });

  // Fails if an upload the old page left half done blocks the new page's.
  testWidgets('a_reload_drops_the_upload_the_page_left', (tester) async {
    final (:app, :area, viewId: _, channel: _) = await openTickets(tester);
    app.webAreas.deliver(
      area,
      '{"t":"upload_start","id":1,"name":"a.txt","size":10}',
    );
    await pumpFor(tester);
    // The page reloads: it loads again, and counts its ids from 1 again.
    app.webAreas.load(area);
    await pumpFor(tester);
    _upload(app, area, 1, ['hello']);
    await pumpFor(tester);
    // Before it came the answer that dropped the old one.
    expect(postedTo(app, area, 'uploaded').last['error'], isNull);
    expect(utf8.decode(app.repository.uploadedBytes.single), 'hello');
    expect(app.uploadsDir.listSync(), isEmpty);
    await app.dispose(tester);
  });

  // Fails if one write that failed leaves every later upload unanswered.
  testWidgets('a_failed_write_answers_and_the_next_upload_works', (
    tester,
  ) async {
    final (:app, :area, viewId: _, channel: _) = await openTickets(tester);
    final disk = _FullDisk(app.uploadsDir.path);
    IOOverrides.global = disk;
    addTearDown(() => IOOverrides.global = null);
    _upload(app, area, 1, ['hello']);
    await pumpFor(tester);
    expect(postedTo(app, area, 'uploaded').single['error'], isA<String>());

    disk.full = false;
    _upload(app, area, 2, ['again']);
    await pumpFor(tester);
    expect(postedTo(app, area, 'uploaded').last['id'], 2);
    expect(postedTo(app, area, 'uploaded').last['error'], isNull);
    expect(app.uploadsDir.listSync(), isEmpty);
    await app.dispose(tester);
  });

  // Fails if a second upload waits, with its chunks held, while the first
  // is on its way to the server.
  testWidgets('a_second_upload_is_refused_while_one_is_sent', (tester) async {
    final (:app, :area, viewId: _, channel: _) = await openTickets(tester);
    final gate = app.repository.uploadGate = Completer<void>();
    _upload(app, area, 1, ['hello']);
    await pumpFor(tester);
    app.webAreas.deliver(
      area,
      '{"t":"upload_start","id":2,"name":"b.txt","size":5}',
    );
    await pumpFor(tester);
    expect(postedTo(app, area, 'uploaded').single['id'], 2);
    expect(postedTo(app, area, 'uploaded').single['error'], isA<String>());
    gate.complete();
    await pumpFor(tester);
    expect(postedTo(app, area, 'uploaded').last['id'], 1);
    expect(postedTo(app, area, 'uploaded').last['error'], isNull);
    await app.dispose(tester);
  });

  // Fails if a reloaded page keeps the theme it was first opened with.
  testWidgets('a_reload_sends_the_theme_again', (tester) async {
    final (:app, :area, viewId: _, :channel) = await openTickets(tester);
    final controller = app.read(
      pluginViewProvider(ChannelPlace(pluginServerKey, channel)),
    );
    controller.setTheme({'mode': 'light', 'vars': <String, Object?>{}});
    await pumpFor(tester);
    final before = postedTo(app, area, 'theme').length;
    app.webAreas.load(area);
    await pumpFor(tester);
    final themes = postedTo(app, area, 'theme');
    expect(themes.length, greaterThan(before));
    await app.dispose(tester);
  });

  // Fails if a dialog that waited while the area was out of sight (under
  // the settings) never shows once it's back.
  testWidgets('a_dialog_shows_when_the_area_comes_back_into_sight', (
    tester,
  ) async {
    final app = await MockApp.pump(tester);
    final place = ChannelPlace(pluginServerKey, ticketsChannel(app));
    final inSight = ValueNotifier(true);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: app.container,
        child: MaterialApp(
          theme: buildTheme(OcColors.dark),
          home: Scaffold(
            body: ValueListenableBuilder(
              valueListenable: inSight,
              child: PluginArea(place: place),
              builder: (context, enabled, child) =>
                  TickerMode(enabled: enabled, child: child!),
            ),
          ),
        ),
      ),
    );
    await pumpFor(tester);
    final area = app.webAreas.areas.keys.single;
    app.webAreas.load(area);
    await pumpFor(tester);

    inSight.value = false;
    await pumpFor(tester);
    unawaited(app.webAreas.askDialog(area, 'alert', 'Waiting'));
    await pumpFor(tester);
    expect(find.text('Waiting'), findsNothing);

    inSight.value = true;
    await pumpFor(tester);
    expect(find.text('Waiting'), findsOneWidget);
    await tester.tap(find.text('OK'));
    await pumpFor(tester);
    await tester.pumpWidget(const SizedBox());
    await app.dispose(tester);
  });

  // Fails if a page's link skips the dialog because messages may.
  testWidgets('a_page_link_asks_even_for_a_trusted_domain', (tester) async {
    final launched = <Uri>[];
    final (:app, :area, viewId: _, channel: _) = await openTickets(
      tester,
      overrides: [
        linkLauncherProvider.overrideWithValue((uri) async {
          launched.add(uri);
          return true;
        }),
      ],
      before: (app) =>
          app.read(trustedLinkDomainsProvider.notifier).trust('example.com'),
    );
    app.webAreas.clickLink(area, 'https://example.com/a', 100);
    await pumpFor(tester);
    expect(find.text('Leave Opencord?'), findsOneWidget);
    expect(find.textContaining('without asking'), findsNothing);
    expect(launched, isEmpty);
    await tester.tap(find.text('Open link'));
    await pumpFor(tester);
    expect(launched, [Uri.parse('https://example.com/a')]);
    await app.dispose(tester);
  });

  // Fails if a page can move the app with an app link.
  testWidgets('a_page_link_cannot_open_an_app_link', (tester) async {
    final launched = <Uri>[];
    final (:app, :area, viewId: _, channel: _) = await openTickets(
      tester,
      overrides: [
        linkLauncherProvider.overrideWithValue((uri) async {
          launched.add(uri);
          return true;
        }),
      ],
    );
    (String?, bool, String?) where() {
      final at = app.read(navigationProvider);
      return (at.server, at.home, at.peer);
    }

    final before = where();
    app.webAreas.clickLink(area, 'opencord://friends', 100);
    await pumpFor(tester);
    expect(where(), before);
    expect(find.text('Leave Opencord?'), findsNothing);
    expect(launched, isEmpty);
    await app.dispose(tester);
  });

  // Fails if one press can stack up clipboard questions.
  testWidgets('one_clipboard_question_at_a_time_per_page', (tester) async {
    final (:app, :area, viewId: _, channel: _) = await openTickets(tester);
    for (var id = 1; id <= 3; id++) {
      app.webAreas.deliver(
        area,
        '{"t":"read_clipboard","id":$id}',
        sincePressMs: 80,
      );
    }
    await pumpFor(tester);
    await tester.tap(find.text("Don't allow"));
    await pumpFor(tester);
    expect(find.textContaining('wants to read your clipboard'), findsNothing);
    expect(
      {for (final answer in postedTo(app, area, 'clipboard')) answer['id']},
      {1, 2, 3},
    );
    await app.dispose(tester);
  });

  // Fails if one press can stack up "Leave Opencord?" dialogs.
  testWidgets('one_link_question_at_a_time_per_page', (tester) async {
    final (:app, :area, viewId: _, channel: _) = await openTickets(tester);
    for (var i = 0; i < 3; i++) {
      app.webAreas.clickLink(area, 'https://example.com/$i', 100);
    }
    await pumpFor(tester);
    await tester.tap(find.text('Cancel'));
    await pumpFor(tester);
    expect(find.text('Leave Opencord?'), findsNothing);
    // Once answered, the next press may ask again.
    app.webAreas.clickLink(area, 'https://example.com/later', 100);
    await pumpFor(tester);
    expect(find.text('https://example.com/later'), findsOneWidget);
    await app.dispose(tester);
  });

  // Fails if a page can open one file picker over another.
  testWidgets('one_file_picker_at_a_time_per_page', (tester) async {
    final answer = Completer<List<String>>();
    var opened = 0;
    final (:app, :area, viewId: _, channel: _) = await openTickets(
      tester,
      pickFiles: ({required multiple, required accept}) {
        opened++;
        return answer.future;
      },
    );
    app.webAreas.deliver(area, '{"t":"pick_files","id":1}');
    app.webAreas.deliver(area, '{"t":"pick_files","id":2}');
    await pumpFor(tester);
    expect(opened, 1);
    expect(postedTo(app, area, 'picked'), [
      {'t': 'picked', 'id': 2, 'cancelled': true},
    ]);
    answer.complete([]);
    await pumpFor(tester);
    await app.dispose(tester);
  });
}
