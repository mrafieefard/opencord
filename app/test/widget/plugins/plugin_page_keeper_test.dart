import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/model/channel.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/features/tabs/voice_tabs.dart';
import 'package:opencord_web_area/opencord_web_area.dart';

import '../../support/app.dart';
import '../../support/plugin_pages.dart';

Future<void> _open(WidgetTester tester, MockApp app, int channel) async {
  app.read(navigationProvider.notifier).openChannel(pluginServerKey, channel);
  await pumpFor(tester);
}

int _general(MockApp app) => app.repository
    .mockServer(pluginServerKey)
    .channels
    .values
    .firstWhere(
      (channel) =>
          channel.kind == ChannelKind.text && channel.name == 'general',
    )
    .id;

/// A second plugin channel of the tickets type.
Future<int> _second(WidgetTester tester, MockApp app) async {
  final channel = await app.repository.createPluginChannel(
    pluginServerKey,
    pluginId: 'support-tickets',
    typeKey: 'tickets',
    name: 'tickets-2',
  );
  await pumpFor(tester);
  return channel.id;
}

Iterable<String> _calls(MockApp app, String kind) =>
    app.webAreas.calls.where((call) => call.startsWith('$kind:'));

FakeWebArea _page(OpenedPage opened) => opened.app.webAreas.areas[opened.area]!;

VoiceTabsNotifier _tabs(MockApp app) => app.read(voiceTabsProvider.notifier);

void main() {
  // Fails if PluginPageKeeper doesn't keep the front tab's page: leaving for
  // a text channel would destroy it.
  testWidgets('a_tab_keeps_its_plugin_page_while_it_shows_a_text_channel', (
    tester,
  ) async {
    final opened = await openTickets(tester);
    final app = opened.app;
    await _open(tester, app, _general(app));
    expect(_calls(app, 'dispose'), isEmpty);
    expect(_page(opened).visible, isFalse);

    await _open(tester, app, opened.channel);
    expect(_calls(app, 'create'), ['create:${opened.area}']);
    expect(_page(opened).visible, isTrue);
    await app.dispose(tester);
  });

  // Fails if PluginArea attaches to a kept view that lost its page without
  // opening it again: the tab would be stuck on the error for good.
  testWidgets('coming_back_to_a_view_that_failed_opens_it_again', (
    tester,
  ) async {
    final opened = await openTickets(tester);
    final app = opened.app;
    app.webAreas.fail(opened.area, 'gone');
    await pumpFor(tester);
    expect(find.text('Reload'), findsOneWidget);
    // Staying on it tries nothing by itself.
    expect(_calls(app, 'create'), hasLength(1));

    await _open(tester, app, _general(app));
    await _open(tester, app, opened.channel);
    expect(_calls(app, 'create'), hasLength(2));
    expect(find.text('Reload'), findsNothing);
    await app.dispose(tester);
  });

  // Fails if the keeper reads only the front tab.
  testWidgets('a_page_in_a_back_tab_stays_alive', (tester) async {
    final opened = await openTickets(tester);
    final app = opened.app;
    await _open(tester, app, _general(app));
    await _open(tester, app, opened.channel);
    _tabs(app).add();
    await pumpFor(tester);
    expect(_calls(app, 'dispose'), isEmpty);
    expect(_page(opened).visible, isFalse);

    _tabs(app).activate(1);
    await pumpFor(tester);
    expect(_calls(app, 'create'), ['create:${opened.area}']);
    expect(_page(opened).visible, isTrue);
    await app.dispose(tester);
  });

  // Fails if _release doesn't close the subscription: the old page, and its
  // server view, would stay for good.
  testWidgets('opening_another_plugin_in_the_tab_releases_the_old_page', (
    tester,
  ) async {
    final opened = await openTickets(tester);
    final app = opened.app;
    final second = await _second(tester, app);
    await _open(tester, app, second);
    expect(_calls(app, 'dispose'), ['dispose:${opened.area}']);
    expect(app.repository.closedViews, contains(opened.viewId));
    await app.dispose(tester);
  });

  // Fails if the keeper only ever adds places, and never drops one whose
  // tab has gone.
  testWidgets('closing_a_tab_releases_its_page', (tester) async {
    final opened = await openTickets(tester);
    final app = opened.app;
    _tabs(app).add();
    await pumpFor(tester);
    expect(_calls(app, 'dispose'), isEmpty);

    _tabs(app).close(1);
    await pumpFor(tester);
    expect(_calls(app, 'dispose'), ['dispose:${opened.area}']);
    expect(app.repository.closedViews, contains(opened.viewId));
    await app.dispose(tester);
  });

  // Fails if the keeper releases by the tab that moved on rather than by
  // which places any tab still wants.
  testWidgets('a_page_another_tab_shows_is_not_released', (tester) async {
    final opened = await openTickets(tester);
    final app = opened.app;
    final second = await _second(tester, app);
    _tabs(app).add();
    await pumpFor(tester);
    // Tab 2 on the same channel, then on the other one.
    await _open(tester, app, opened.channel);
    expect(_calls(app, 'create'), hasLength(1));
    await _open(tester, app, second);
    expect(_calls(app, 'dispose'), isEmpty);

    _tabs(app).activate(1);
    await pumpFor(tester);
    expect(_page(opened).visible, isTrue);
    await app.dispose(tester);
  });
}
