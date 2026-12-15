import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/model/channel.dart';
import 'package:opencord/core/model/permissions.dart';
import 'package:opencord/core/model/server.dart';
import 'package:opencord/core/model/user.dart';
import 'package:opencord/core/model/web_apps.dart';
import 'package:opencord/core/providers/plugin_views.dart';
import 'package:opencord/core/repository/events.dart';
import 'package:opencord/core/settings/app_settings.dart';
import 'package:opencord/features/plugins/plugin_area.dart';
import 'package:opencord/features/shell/navigation.dart';

import '../support/app.dart';

const _serverKey = 'opencord.example:7710';

/// Frames without settling: a loading area's spinner never stops.
Future<void> _pumpFor(WidgetTester tester, [int ms = 600]) async {
  for (var waited = 0; waited < ms; waited += 50) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

int _channel(MockApp app, String name) => app.repository
    .mockServer(_serverKey)
    .channels
    .values
    .firstWhere((channel) => channel.name == name)
    .id;

/// The page's area, and its view's id.
typedef _Opened = ({int area, String? viewId});

void main() {
  for (final themeName in ['dark', 'light']) {
    final themePref = themeName == 'dark'
        ? ThemePreference.dark
        : ThemePreference.light;

    for (final width in [800.0, 360.0]) {
      final wLabel = width.toInt();

      /// Opens [channel] (tickets unless named), lets [before] set up the
      /// mock first and [drive] put the view in a state, then compares the
      /// area with `goldens/plugin_area_<name>_<width>_<theme>.png`.
      void shot(
        String description,
        String name, {
        String channel = 'tickets',
        Future<void> Function(WidgetTester tester, MockApp app)? before,
        void Function(MockApp app, _Opened opened)? drive,
      }) {
        testWidgets('plugin area $description (${wLabel}w, $themeName)', (
          tester,
        ) async {
          final app = await MockApp.pump(
            tester,
            size: Size(width, 600),
            settings: (s) => s.copyWith(theme: themePref),
          );
          await before?.call(tester, app);
          final id = _channel(app, channel);
          app.read(navigationProvider.notifier).openChannel(_serverKey, id);
          await _pumpFor(tester);
          final areas = app.webAreas.areas.keys;
          final opened = (
            area: areas.isEmpty ? -1 : areas.last,
            viewId: app
                .read(pluginViewProvider(ChannelPlace(_serverKey, id)))
                .viewId,
          );
          drive?.call(app, opened);
          await _pumpFor(tester);

          await expectLater(
            find.byType(PluginArea),
            matchesGoldenFile(
              'goldens/plugin_area_${name}_${wLabel}_$themeName.png',
            ),
          );
          await app.dispose(tester);
        });
      }

      void closed(String reason, String name) => shot(
        'closed $reason',
        name,
        drive: (app, opened) {
          app.webAreas.load(opened.area);
          app.repository.sendToView(
            opened.viewId!,
            jsonEncode({'t': 'state', 'state': 'closed', 'reason': reason}),
          );
        },
      );

      shot(
        'running',
        'running',
        drive: (app, opened) => app.webAreas.load(opened.area),
      );
      shot(
        'error with details',
        'error_details',
        drive: (app, opened) => app.webAreas.fail(
          opened.area,
          'Crash: Division by zero at line 42',
        ),
      );
      shot(
        'error without details',
        'error_no_details',
        before: (tester, app) async {
          final server = app.repository.mockServer(_serverKey);
          server.info = ServerInfo(
            serverIdHex: server.info.serverIdHex,
            name: server.info.name,
            ownerId: 999999,
            everyoneRoleId: server.info.everyoneRoleId,
          );
          server.roles[server.info.everyoneRoleId] = Role(
            id: server.info.everyoneRoleId,
            name: '@everyone',
            permissions: Permissions.viewChannel,
            position: 0,
          );
          server.members[server.selfId] = server.members[server.selfId]!
              .copyWith(roleIds: []);
          app.repository.emit(Ready(_serverKey, server.snapshot()));
          await _pumpFor(tester);
        },
        drive: (app, opened) => app.webAreas.fail(
          opened.area,
          'Crash: Division by zero at line 42',
        ),
      );
      shot(
        'too old',
        'too_old',
        before: (tester, app) async =>
            app.repository.openAs = (_, viewId) => ViewOpenTooOld(viewId),
      );
      shot(
        'needs update',
        'needs_update',
        before: (tester, app) async =>
            app.repository.openAs = (_, viewId) => ViewOpenNeedsUpdate(viewId),
      );
      shot(
        'no screen',
        'no_screen',
        before: (tester, app) async =>
            app.repository.openAs = (_, viewId) => ViewOpenNoScreen(viewId),
      );
      closed('plugin_stopped', 'closed_stopped');
      closed('lost_access', 'closed_lost_access');
      closed('channel_deleted', 'closed_deleted');
      closed('unavailable', 'closed_unavailable');
      shot(
        'unavailable typeGone',
        'type_gone',
        before: (tester, app) async {
          final server = app.repository.mockServer(_serverKey);
          final tickets = _channel(app, 'tickets');
          server.channels[tickets] = server.channels[tickets]!.copyWith(
            pluginState: () => PluginChannelState.typeGone,
          );
          app.repository.emit(Ready(_serverKey, server.snapshot()));
          await _pumpFor(tester);
        },
      );
      shot(
        'unavailable pluginStopped',
        'plugin_stopped',
        channel: 'legacy-help',
      );
    }
  }
}
