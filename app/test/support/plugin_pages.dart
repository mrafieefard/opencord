import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/model/plugins.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/events.dart';
import 'package:opencord/core/settings/app_settings.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/ui/widgets/avatar.dart';

import 'app.dart';

/// The mock tickets plugin's page, as widget tests open and drive it.
const pluginServerKey = 'opencord.example:7710';

/// Gives [pluginId] a profile picture, as the server's plugin users say.
void givePluginPicture(MockApp app, String pluginId, String hash) {
  final server = app.repository.mockServer(pluginServerKey);
  server.pluginUsers[9800] = PluginUser(
    userId: 9800,
    pluginId: pluginId,
    name: 'Support Tickets',
    avatarHash: hash,
  );
  app.repository.emit(
    PluginUsersUpdated(pluginServerKey, server.pluginUsers.values.toList()),
  );
}

/// The picture file of the one avatar inside [of]; null for initials.
String? pictureIn(WidgetTester tester, Finder of) {
  final avatar = tester.widget<OcAvatar>(
    find.descendant(of: of, matching: find.byType(OcAvatar)),
  );
  return switch (avatar.image) {
    FileImage(:final file) => file.path,
    _ => null,
  };
}

/// Frames without settling: a loading area's spinner never stops.
Future<void> pumpFor(WidgetTester tester, [int ms = 600]) async {
  for (var waited = 0; waited < ms; waited += 50) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// The mock server's `tickets` plugin channel.
int ticketsChannel(MockApp app) => app.repository
    .mockServer(pluginServerKey)
    .channels
    .values
    .firstWhere((channel) => channel.name == 'tickets')
    .id;

/// What the app posted to [area]'s page, decoded.
List<Map<String, Object?>> postedTo(MockApp app, int area, [String? type]) => [
  for (final json in app.webAreas.areas[area]!.posted)
    if ((jsonDecode(json) as Map).cast<String, Object?>() case final message
        when type == null || message['t'] == type)
      message,
];

typedef OpenedPage = ({MockApp app, int area, String viewId, int channel});

/// Opens the tickets channel in the app and, when [load], loads its page.
Future<OpenedPage> openTickets(
  WidgetTester tester, {
  bool load = true,
  Future<List<String>> Function({
    required bool multiple,
    required List<String> accept,
  })?
  pickFiles,
  AppSettings Function(AppSettings settings)? settings,
  List<Override> overrides = const [],
  void Function(MockApp app)? before,
}) async {
  final app = await MockApp.pump(
    tester,
    size: const Size(1440, 1000),
    pickFiles: pickFiles,
    settings: settings,
    overrides: overrides,
  );
  before?.call(app);
  final channel = ticketsChannel(app);
  app.read(navigationProvider.notifier).openChannel(pluginServerKey, channel);
  await pumpFor(tester);
  // A view that opens no page (an old plugin's) has no area: -1.
  final area = app.webAreas.areas.keys.singleOrNull ?? -1;
  if (load) {
    app.webAreas.load(area);
    await pumpFor(tester);
  }
  final viewId = app
      .read(pluginViewProvider(ChannelPlace(pluginServerKey, channel)))
      .viewId;
  // A view that closed before its page was up has no id left.
  return (app: app, area: area, viewId: viewId ?? '', channel: channel);
}
