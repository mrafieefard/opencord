import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/settings/app_settings.dart';
import 'package:opencord/features/chat/links.dart';
import 'package:opencord/features/plugins/activity_tile.dart';
import 'package:opencord/features/plugins/plugin_area.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_theme.dart';
import 'package:opencord/ui/widgets/oc_dialog.dart';
import 'package:opencord/ui/widgets/oc_spinner.dart';
import 'package:opencord_web_area/opencord_web_area.dart';

import '../../support/activities.dart';
import '../../support/app.dart';
import '../../support/floating_scenes.dart';
import '../../support/plugin_pages.dart';

/// One [PluginArea] on its own, with whether it's paused and large driven
/// from outside.
Future<void> _pumpArea(
  WidgetTester tester,
  MockApp app,
  ViewPlaceRef place, {
  ValueNotifier<bool>? paused,
  ValueNotifier<bool>? large,
  VoidCallback? onEnterLarge,
}) async {
  final pausedValue = paused ?? ValueNotifier(false);
  final largeValue = large ?? ValueNotifier(true);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: app.container,
      child: MaterialApp(
        theme: buildTheme(OcColors.dark),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: Listenable.merge([pausedValue, largeValue]),
            builder: (context, _) => PluginArea(
              place: place,
              paused: pausedValue.value,
              large: largeValue.value,
              onEnterLarge: onEnterLarge,
            ),
          ),
        ),
      ),
    ),
  );
  await pumpFor(tester);
}

void main() {
  // Fails if the page shows before it loaded, or the spinner stays after.
  testWidgets('the_area_shows_loading_until_loaded', (tester) async {
    final opened = await openTickets(tester, load: false);
    expect(find.byType(OcSpinner), findsOneWidget);
    // Placed so it loads at its size, but not shown until it has loaded.
    expect(opened.app.webAreas.areas[opened.area]!.visible, isFalse);

    opened.app.webAreas.load(opened.area);
    await pumpFor(tester);
    expect(find.byType(OcSpinner), findsNothing);
    expect(find.byType(WebArea), findsOneWidget);
    expect(opened.app.webAreas.areas[opened.area]!.visible, isTrue);
    await opened.app.dispose(tester);
  });

  // Fails if a page that never loads spins for good.
  testWidgets('a_page_that_never_loads_says_so', (tester) async {
    final opened = await openTickets(tester, load: false);
    await tester.pump(pluginLoadWait);
    await tester.pump();
    expect(find.text('This plugin is taking too long'), findsOneWidget);
    expect(find.text('Reload'), findsOneWidget);
    await opened.app.dispose(tester);
  });

  // Fails if `send` and `error` don't reach the core, a server event doesn't
  // reach the page, another view's event does, or a page action doesn't
  // reach the app.
  testWidgets('messages_route_to_the_server_and_actions_to_the_app', (
    tester,
  ) async {
    final asked = <List<String>>[];
    final opened = await openTickets(
      tester,
      pickFiles: ({required multiple, required accept}) async {
        asked.add(accept);
        return const [];
      },
    );
    final (:app, :area, :viewId, channel: _) = opened;
    const send = '{"t":"send","name":"save","data":{"n":1}}';
    const error = '{"t":"error","message":"boom","stack":""}';
    app.webAreas.deliver(area, send);
    app.webAreas.deliver(area, error);
    expect(
      app.repository.viewInputs,
      containsAll([(viewId, send), (viewId, error)]),
    );

    app.repository.sendToView(viewId, '{"t":"event","name":"saved","data":1}');
    app.repository.sendToView('another', '{"t":"event","name":"x","data":2}');
    await tester.pump();
    expect(postedTo(app, area, 'event'), [
      {'t': 'event', 'name': 'saved', 'data': 1},
    ]);

    app.webAreas.deliver(
      area,
      '{"t":"pick_files","id":"p","accept":["image/*"],"multiple":false}',
    );
    await pumpFor(tester);
    expect(asked, [
      ['image/*'],
    ]);
    expect(postedTo(app, area, 'picked'), [
      {'t': 'picked', 'id': 'p', 'cancelled': true},
    ]);
    await app.dispose(tester);
  });

  // Fails if the page doesn't get the theme once loaded, or a change.
  testWidgets('theme_reaches_the_page', (tester) async {
    final opened = await openTickets(
      tester,
      settings: (s) => s.copyWith(theme: ThemePreference.dark),
    );
    final (:app, :area, viewId: _, channel: _) = opened;
    final first = postedTo(app, area, 'theme').single;
    expect(first['mode'], 'dark');
    final vars = (first['vars']! as Map).cast<String, Object?>();
    expect(
      vars.keys,
      containsAll([
        '--opencord-bg',
        '--opencord-text',
        '--opencord-accent',
        '--opencord-radius',
        '--opencord-font',
      ]),
    );

    app
        .read(appSettingsProvider.notifier)
        .update((s) => s.copyWith(theme: ThemePreference.light));
    await pumpFor(tester);
    expect(postedTo(app, area, 'theme').map((theme) => theme['mode']), [
      'dark',
      'light',
    ]);
    await app.dispose(tester);
  });

  // Fails if a dev push's reload doesn't reload the page.
  testWidgets('a_dev_push_reloads_the_page', (tester) async {
    final opened = await openTickets(tester);
    final (:app, :area, :viewId, channel: _) = opened;
    app.repository.sendToView(viewId, '{"t":"state","state":"reload"}');
    await tester.pump();
    expect(app.webAreas.calls, contains('reload:$area'));
    expect(postedTo(app, area, 'state'), isEmpty);
    await app.dispose(tester);
  });

  // Fails if the server closing the view leaves the page up.
  testWidgets('a_closed_view_says_so', (tester) async {
    final opened = await openTickets(tester);
    final (:app, :area, :viewId, channel: _) = opened;
    app.repository.sendToView(
      viewId,
      '{"t":"state","state":"closed","reason":"script"}',
    );
    await pumpFor(tester);
    expect(find.text('This plugin closed its view'), findsOneWidget);
    expect(find.text('Reload'), findsOneWidget);
    expect(app.webAreas.areas[area]!.visible, isFalse);
    await app.dispose(tester);
  });

  // Fails if a link after a press opens without the leave dialog, or the
  // dialog's Open doesn't open it.
  testWidgets('a_link_asks_before_leaving', (tester) async {
    final launched = <Uri>[];
    final opened = await openTickets(
      tester,
      overrides: [
        linkLauncherProvider.overrideWithValue((uri) async {
          launched.add(uri);
          return true;
        }),
      ],
    );
    final (:app, :area, viewId: _, channel: _) = opened;
    app.webAreas.clickLink(area, 'https://example.com/help', 120);
    await pumpFor(tester);
    expect(find.text('Leave Opencord?'), findsOneWidget);
    expect(find.text('https://example.com/help'), findsOneWidget);
    expect(launched, isEmpty);
    await tester.tap(find.text('Open link'));
    await pumpFor(tester);
    expect(launched, [Uri.parse('https://example.com/help')]);
    await app.dispose(tester);
  });

  // Fails if a link without a press, or a press too long ago, asks or
  // opens.
  testWidgets('a_link_without_a_press_is_dropped', (tester) async {
    final opened = await openTickets(tester);
    final (:app, :area, viewId: _, channel: _) = opened;
    app.webAreas.clickLink(area, 'https://example.com/a', null);
    app.webAreas.clickLink(area, 'https://example.com/b', 5000);
    await pumpFor(tester);
    expect(find.text('Leave Opencord?'), findsNothing);
    await app.dispose(tester);
  });

  // Fails if two dialogs show at once, or the second never shows.
  testWidgets('dialogs_queue_one_at_a_time', (tester) async {
    final opened = await openTickets(tester);
    final (:app, :area, viewId: _, channel: _) = opened;
    final first = app.webAreas.askDialog(area, 'alert', 'First message');
    final second = app.webAreas.askDialog(area, 'confirm', 'Second message');
    await pumpFor(tester);
    expect(find.text('First message'), findsOneWidget);
    expect(find.text('Second message'), findsNothing);

    await tester.tap(find.text('OK'));
    await pumpFor(tester);
    expect(await first, (ok: true, text: null));
    expect(find.text('Second message'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await pumpFor(tester);
    expect(await second, (ok: false, text: null));
    await app.dispose(tester);
  });

  // Fails if turned-off dialogs show, or ticking the switch doesn't turn
  // them off.
  testWidgets('turned_off_dialogs_answer_at_once', (tester) async {
    final opened = await openTickets(tester);
    final (:app, :area, viewId: _, :channel) = opened;
    final pluginId = app.repository
        .mockServer(pluginServerKey)
        .channels[channel]!
        .pluginId!;

    final first = app.webAreas.askDialog(area, 'alert', 'Once');
    await pumpFor(tester);
    await tester.tap(find.textContaining("Don't show dialogs from"));
    await tester.pump();
    await tester.tap(find.text('OK'));
    await pumpFor(tester);
    expect(await first, (ok: true, text: null));
    expect(app.repository.dialogsOff, contains((pluginServerKey, pluginId)));

    final alert = app.webAreas.askDialog(area, 'alert', 'Again');
    final confirm = app.webAreas.askDialog(area, 'confirm', 'Sure?');
    final prompt = app.webAreas.askDialog(area, 'prompt', 'Name?');
    await pumpFor(tester);
    expect(find.text('Again'), findsNothing);
    expect(await alert, (ok: true, text: null));
    expect(await confirm, (ok: false, text: null));
    expect(await prompt, (ok: false, text: null));
    await app.dispose(tester);
  });

  // Fails if an area that can't be seen shows its page's dialog, or the
  // dialog never shows once it can.
  testWidgets('a_hidden_area_waits_to_show_its_dialog', (tester) async {
    final app = await MockApp.pump(tester);
    final place = ChannelPlace(pluginServerKey, ticketsChannel(app));
    final paused = ValueNotifier(true);
    await _pumpArea(tester, app, place, paused: paused);
    final area = app.webAreas.areas.keys.single;
    app.webAreas.load(area);
    await pumpFor(tester);

    final answer = app.webAreas.askDialog(area, 'alert', 'Waiting');
    await pumpFor(tester);
    expect(find.text('Waiting'), findsNothing);

    paused.value = false;
    await pumpFor(tester);
    expect(find.text('Waiting'), findsOneWidget);
    await tester.tap(find.text('OK'));
    await pumpFor(tester);
    expect(await answer, (ok: true, text: null));
    await tester.pumpWidget(const SizedBox());
    await app.dispose(tester);
  });

  // Fails if a prompt's typed text doesn't come back.
  testWidgets('prompt_returns_the_typed_text', (tester) async {
    final opened = await openTickets(tester);
    final (:app, :area, viewId: _, channel: _) = opened;
    final answer = app.webAreas.askDialog(area, 'prompt', 'Your name?');
    await pumpFor(tester);
    await tester.enterText(
      find.descendant(
        of: find.byType(OcDialog),
        matching: find.byType(EditableText),
      ),
      'Ada',
    );
    await tester.tap(find.text('OK'));
    await pumpFor(tester);
    expect(await answer, (ok: true, text: 'Ada'));
    await app.dispose(tester);
  });

  // Fails if a prompt's suggested text goes into the field whole: laying
  // out millions of characters freezes the app.
  testWidgets('a_huge_prompt_default_is_cut', (tester) async {
    final opened = await openTickets(tester);
    final (:app, :area, viewId: _, channel: _) = opened;
    final answer = app.webAreas.askDialog(
      area,
      'prompt',
      'Your name?',
      defaultText: 'x' * 100000,
    );
    await pumpFor(tester);
    await tester.tap(find.text('OK'));
    await pumpFor(tester);
    expect((await answer).text, 'x' * 2000);
    await app.dispose(tester);
  });

  // Fails if an upload past the size it declared goes on.
  testWidgets('an_upload_past_its_declared_size_is_aborted', (tester) async {
    final opened = await openTickets(tester);
    final (:app, :area, viewId: _, channel: _) = opened;
    app.webAreas.deliver(
      area,
      '{"t":"upload_start","id":"u","name":"a.txt","size":3,"type":"text/plain"}',
    );
    app.webAreas.deliver(
      area,
      jsonEncode({
        't': 'upload_chunk',
        'id': 'u',
        'seq': 0,
        'data': base64Encode(utf8.encode('hello')),
      }),
    );
    app.webAreas.deliver(area, '{"t":"upload_end","id":"u"}');
    await pumpFor(tester);
    final answer = postedTo(app, area, 'uploaded').single;
    expect(answer['id'], 'u');
    expect(answer['error'], isA<String>());
    expect(app.repository.uploadedViews, isEmpty);
    expect(app.uploadsDir.listSync(), isEmpty);
    await app.dispose(tester);
  });

  // Fails if an upload bigger than the server takes is started.
  testWidgets('an_upload_over_the_server_limit_is_refused', (tester) async {
    final opened = await openTickets(tester);
    final (:app, :area, viewId: _, channel: _) = opened;
    app.webAreas.deliver(
      area,
      jsonEncode({
        't': 'upload_start',
        'id': 'big',
        'name': 'big.bin',
        'size': 1 << 40,
        'type': 'application/octet-stream',
      }),
    );
    await pumpFor(tester);
    final answer = postedTo(app, area, 'uploaded').single;
    expect(answer['id'], 'big');
    expect(answer['error'], isA<String>());
    expect(app.uploadsDir.listSync(), isEmpty);
    await app.dispose(tester);
  });

  // Fails if an upload's bytes don't reach the core whole, the page isn't
  // answered, or the waiting file stays.
  testWidgets('an_upload_reaches_the_server_and_answers', (tester) async {
    final opened = await openTickets(tester);
    final (:app, :area, :viewId, channel: _) = opened;
    app.webAreas.deliver(
      area,
      '{"t":"upload_start","id":"u","name":"hello.txt","size":10,"type":"text/plain"}',
    );
    for (final (seq, part) in [(0, 'hello'), (1, 'world')]) {
      app.webAreas.deliver(
        area,
        jsonEncode({
          't': 'upload_chunk',
          'id': 'u',
          'seq': seq,
          'data': base64Encode(utf8.encode(part)),
        }),
      );
    }
    app.webAreas.deliver(area, '{"t":"upload_end","id":"u"}');
    await pumpFor(tester);
    expect(app.repository.uploadedViews.single.$1, viewId);
    expect(app.repository.uploadedViews.single.$2, endsWith('hello.txt'));
    expect(utf8.decode(app.repository.uploadedBytes.single), 'helloworld');
    expect(postedTo(app, area, 'uploaded'), [
      {'t': 'uploaded', 'id': 'u', 'name': 'hello.txt', 'size': 0},
    ]);
    expect(app.uploadsDir.listSync(), isEmpty);
    await app.dispose(tester);
  });

  // Fails if reading the clipboard after a press doesn't ask.
  testWidgets('reading_the_clipboard_asks_first', (tester) async {
    final opened = await openTickets(tester);
    final (:app, :area, viewId: _, channel: _) = opened;
    app.webAreas.deliver(
      area,
      '{"t":"read_clipboard","id":1}',
      sincePressMs: 80,
    );
    await pumpFor(tester);
    expect(find.textContaining('wants to read your clipboard'), findsOneWidget);
    expect(find.text('It will see whatever you last copied.'), findsOneWidget);
    expect(find.text("Don't allow"), findsOneWidget);
    expect(find.text('Allow'), findsOneWidget);
    await app.dispose(tester);
  });

  // Fails if a page's dialog or the clipboard question shows initials for a
  // plugin that has a picture.
  testWidgets('a_pages_dialogs_show_the_plugins_picture', (tester) async {
    final opened = await openTickets(tester);
    final (:app, :area, viewId: _, channel: _) = opened;
    givePluginPicture(app, 'support-tickets', 'c0ffee');
    await pumpFor(tester);

    final answer = app.webAreas.askDialog(area, 'alert', 'Hello');
    await pumpFor(tester);
    expect(pictureIn(tester, find.byType(OcDialog)), 'mock-avatars/c0ffee.png');
    await tester.tap(find.text('OK'));
    await pumpFor(tester);
    await answer;

    app.webAreas.deliver(
      area,
      '{"t":"read_clipboard","id":1}',
      sincePressMs: 80,
    );
    await pumpFor(tester);
    expect(pictureIn(tester, find.byType(OcDialog)), 'mock-avatars/c0ffee.png');
    await app.dispose(tester);
  });

  // Fails if the clipboard is read while the modal is open, after Don't
  // allow, or not after Allow.
  testWidgets('the_clipboard_is_read_only_after_allow', (tester) async {
    final opened = await openTickets(
      tester,
      before: (app) => app.repository.clipboardText = 'copied text',
    );
    final (:app, :area, viewId: _, channel: _) = opened;
    app.webAreas.deliver(
      area,
      '{"t":"read_clipboard","id":1}',
      sincePressMs: 80,
    );
    await pumpFor(tester);
    expect(app.repository.clipboardReads, 0);
    await tester.tap(find.text("Don't allow"));
    await pumpFor(tester);
    expect(app.repository.clipboardReads, 0);
    expect(postedTo(app, area, 'clipboard'), [
      {'t': 'clipboard', 'id': 1, 'text': null},
    ]);

    app.webAreas.deliver(
      area,
      '{"t":"read_clipboard","id":2}',
      sincePressMs: 80,
    );
    await pumpFor(tester);
    expect(app.repository.clipboardReads, 0);
    await tester.tap(find.text('Allow'));
    await pumpFor(tester);
    expect(app.repository.clipboardReads, 1);
    expect(postedTo(app, area, 'clipboard').last, {
      't': 'clipboard',
      'id': 2,
      'text': 'copied text',
    });
    await app.dispose(tester);
  });

  // Fails if any of the clipboard's text shows in the modal.
  testWidgets('the_modal_shows_no_clipboard_text', (tester) async {
    final opened = await openTickets(
      tester,
      before: (app) => app.repository.clipboardText = 'secret-4417',
    );
    final (:app, :area, viewId: _, channel: _) = opened;
    app.webAreas.deliver(
      area,
      '{"t":"read_clipboard","id":1}',
      sincePressMs: 10,
    );
    await pumpFor(tester);
    expect(find.textContaining('wants to read your clipboard'), findsOneWidget);
    expect(find.textContaining('secret'), findsNothing);
    expect(find.textContaining('4417'), findsNothing);
    await app.dispose(tester);
  });

  // Fails if a read without a press, or long after one, asks or reads.
  testWidgets('a_clipboard_read_without_a_press_returns_null', (tester) async {
    final opened = await openTickets(
      tester,
      before: (app) => app.repository.clipboardText = 'copied',
    );
    final (:app, :area, viewId: _, channel: _) = opened;
    app.webAreas.deliver(area, '{"t":"read_clipboard","id":"a"}');
    app.webAreas.deliver(
      area,
      '{"t":"read_clipboard","id":"b"}',
      sincePressMs: 1500,
    );
    await pumpFor(tester);
    expect(find.textContaining('wants to read your clipboard'), findsNothing);
    expect(app.repository.clipboardReads, 0);
    expect(postedTo(app, area, 'clipboard'), [
      {'t': 'clipboard', 'id': 'a', 'text': null},
      {'t': 'clipboard', 'id': 'b', 'text': null},
    ]);
    await app.dispose(tester);
  });

  // Fails if Don't allow answers anything but null.
  testWidgets('a_refused_clipboard_read_returns_null', (tester) async {
    final opened = await openTickets(
      tester,
      before: (app) => app.repository.clipboardText = 'copied',
    );
    final (:app, :area, viewId: _, channel: _) = opened;
    app.webAreas.deliver(
      area,
      '{"t":"read_clipboard","id":7}',
      sincePressMs: 900,
    );
    await pumpFor(tester);
    await tester.tap(find.text("Don't allow"));
    await pumpFor(tester);
    expect(postedTo(app, area, 'clipboard'), [
      {'t': 'clipboard', 'id': 7, 'text': null},
    ]);
    await app.dispose(tester);
  });

  // Fails if a picked file doesn't reach the page as a token, or the
  // engine's own chooser doesn't get the picked paths.
  testWidgets('a_picked_file_reaches_the_page', (tester) async {
    final picks = [
      ['/home/me/cat.png'],
      ['/home/me/a.txt', '/home/me/b.txt'],
    ];
    final opened = await openTickets(
      tester,
      pickFiles: ({required multiple, required accept}) async =>
          picks.removeAt(0),
    );
    final (:app, :area, viewId: _, channel: _) = opened;
    app.webAreas.deliver(
      area,
      '{"t":"pick_files","id":"p","accept":[".png"],"multiple":false}',
    );
    await pumpFor(tester);
    final picked = postedTo(app, area, 'picked').single;
    expect(picked['id'], 'p');
    final files = (picked['files']! as List).cast<Map<String, Object?>>();
    expect(files.single['name'], 'cat.png');
    expect(files.single['token'], startsWith('mock-pick-'));

    final chosen = app.webAreas.chooseFiles(area, multiple: true);
    await pumpFor(tester);
    expect(await chosen, ['/home/me/a.txt', '/home/me/b.txt']);
    await app.dispose(tester);
  });

  // Fails if an old plugin's view isn't told apart.
  testWidgets('an_api_1_plugin_shows_needs_update', (tester) async {
    final opened = await openTickets(
      tester,
      load: false,
      before: (app) =>
          app.repository.openAs = (_, viewId) => ViewOpenNeedsUpdate(viewId),
    );
    expect(find.text('This plugin needs an update'), findsOneWidget);
    expect(find.byType(WebArea), findsNothing);
    await opened.app.dispose(tester);
  });

  // Fails if a plugin without a page opens one, or says nothing.
  testWidgets('a_plugin_without_a_screen_says_so', (tester) async {
    final opened = await openTickets(
      tester,
      load: false,
      before: (app) =>
          app.repository.openAs = (_, viewId) => ViewOpenNoScreen(viewId),
    );
    expect(find.text('This plugin has no screen'), findsOneWidget);
    expect(opened.app.webAreas.areas, isEmpty);
    await opened.app.dispose(tester);
  });

  // Fails if page errors show to viewers who don't see errors, or not to
  // those who do.
  testWidgets('errors_show_only_to_those_who_see_errors', (tester) async {
    for (final showErrors in [true, false]) {
      final opened = await openTickets(
        tester,
        before: (app) =>
            app.repository.openAs = (pluginId, viewId) => ViewOpenWeb(
              viewId: viewId,
              storageId: 'mock-$pluginId',
              origin: 'opencord-plugin://mock-$pluginId',
              entryUrl: 'opencord-plugin://mock-$pluginId/web/index.html',
              showErrors: showErrors,
            ),
      );
      final (:app, :area, :viewId, channel: _) = opened;
      const error = '{"t":"error","message":"Cannot read x of undefined"}';
      app.webAreas.deliver(area, error);
      await pumpFor(tester);
      expect(
        find.textContaining('Cannot read x of undefined'),
        showErrors ? findsOneWidget : findsNothing,
      );
      // With the strip under it, the page isn't what meets the panel's
      // corners.
      expect(
        app.webAreas.areas[area]!.bottomRadius,
        showErrors ? 0 : OcFloats.radius - 1,
      );
      // The core reports it either way.
      expect(app.repository.viewInputs, contains((viewId, error)));
      await app.dispose(tester);
    }
  });

  // Fails if a page that fills the screen doesn't move its activity to the
  // large view, or isn't told when the large view goes.
  testWidgets('fullscreen_moves_an_activity_to_its_large_view', (tester) async {
    final app = await MockApp.pump(tester);
    await openVoicePage(SceneDriver(tester));
    final session = await startPaint(tester, app);
    final place = ActivityPlace(activityServer, session);
    final large = ValueNotifier(false);
    var entered = 0;
    await _pumpArea(
      tester,
      app,
      place,
      large: large,
      onEnterLarge: () {
        entered++;
        large.value = true;
      },
    );
    final area = app.webAreas.areas.keys.single;
    app.webAreas.load(area);
    await pumpFor(tester);

    app.webAreas.deliver(
      area,
      '{"t":"fullscreen","on":true}',
      sincePressMs: 80,
    );
    await pumpFor(tester);
    expect(entered, 1);

    large.value = false;
    await pumpFor(tester);
    expect(postedTo(app, area, 'fullscreen_exit'), hasLength(1));
    await tester.pumpWidget(const SizedBox());
    await app.dispose(tester);
  });

  // A channel's page reaches the bottom of the main panel, whose corners
  // are round: the native view has to round with it. With the error strip
  // under the page, the page's own corners are inside the panel.
  testWidgets('a_channel_page_rounds_with_the_panel', (tester) async {
    final opened = await openTickets(tester);
    final view = opened.app.webAreas.areas[opened.area]!;
    expect(view.bottomRadius, OcFloats.radius - 1);
    expect(view.interactive, isTrue);
    await opened.app.dispose(tester);
  });

  // Fails if opening a tile doesn't make its page, or closing it leaves
  // the page or the view behind.
  testWidgets('an_activity_tile_opens_and_closes_its_own_view', (tester) async {
    final app = await MockApp.pump(tester, size: const Size(1440, 900));
    await openVoicePage(SceneDriver(tester));
    final session = await startPaint(tester, app);
    await pumpFor(tester, 800);
    expect(app.webAreas.areas, isEmpty);

    app.read(openActivitiesProvider.notifier).open(session.id);
    await pumpFor(tester, 800);
    final area = app.webAreas.areas.keys.single;
    app.webAreas.load(area);
    await pumpFor(tester);
    expect(
      find.descendant(
        of: find.byType(ActivityTile),
        matching: find.byType(WebArea),
      ),
      findsOneWidget,
    );

    app.read(openActivitiesProvider.notifier).close(session.id);
    await pumpFor(tester, 800);
    expect(app.webAreas.calls, contains('dispose:$area'));
    expect(app.repository.closedViews, isNotEmpty);
    await app.dispose(tester);
  });

  // Fails if making the tile large makes a new page, or drops the old one.
  testWidgets('the_page_survives_moving_to_the_large_view', (tester) async {
    final app = await MockApp.pump(tester, size: const Size(1440, 900));
    await openVoicePage(SceneDriver(tester));
    final session = await startPaint(tester, app);
    app.read(openActivitiesProvider.notifier).open(session.id);
    await pumpFor(tester, 800);
    final area = app.webAreas.areas.keys.single;
    app.webAreas.load(area);
    await pumpFor(tester);
    final small = app.webAreas.areas[area]!.frame;

    // In the grid the whole tile makes it large.
    await tester.tapAt(small!.topCenter + const Offset(0, 20));
    await pumpFor(tester, 1200);
    expect(app.webAreas.areas.keys, [area]);
    expect(app.webAreas.calls.where((call) => call.startsWith('create')), [
      'create:$area',
    ]);
    expect(app.webAreas.calls, isNot(contains('dispose:$area')));
    expect(app.webAreas.areas[area]!.visible, isTrue);
    expect(app.webAreas.areas[area]!.frame, isNot(small));
    await app.dispose(tester);
  });
}
