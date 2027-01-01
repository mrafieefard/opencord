import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/model/channel.dart';
import 'package:opencord/features/channels/channel_row.dart';
import 'package:opencord/features/servers/server_rail.dart';
import 'package:opencord/ui/widgets/badges.dart';

import '../support/pump.dart';

void main() {
  for (final (name, colors) in themes) {
    testWidgets('server rail item states ($name)', (tester) async {
      await pumpThemed(
        tester,
        colors: colors,
        background: (c) => c.rail,
        surface: const Size(7 * 62, 58),
        const Padding(
          padding: EdgeInsets.only(top: 3),
          child: Row(
            children: [
              RailItemView(id: 'a', name: 'Opencord Dev'),
              RailItemView(id: 'b', name: 'Hovered', hovered: true),
              RailItemView(id: 'c', name: 'Selected', selected: true),
              RailItemView(id: 'd', name: 'Unread', unread: true),
              RailItemView(
                id: 'e',
                name: 'Mentions',
                unread: true,
                mentions: 3,
              ),
              RailItemView(
                id: 'f',
                name: 'Homelab',
                connection: RailConnection.connecting,
              ),
              RailItemView(
                id: 'g',
                name: 'Failed',
                connection: RailConnection.failed,
              ),
            ],
          ),
        ),
      );

      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/rail_items_$name.png'),
      );
    });

    testWidgets('channel row states ($name)', (tester) async {
      await pumpThemed(
        tester,
        colors: colors,
        background: (c) => c.sidebar,
        surface: const Size(304, 11 * 38 + 8),
        const Padding(
          padding: EdgeInsets.only(top: 4),
          child: Column(
            children: [
              ChannelRowView(kind: ChannelKind.text, name: 'help'),
              ChannelRowView(
                kind: ChannelKind.text,
                name: 'hovered',
                hovered: true,
                onSettings: _noop,
              ),
              ChannelRowView(
                kind: ChannelKind.text,
                name: 'selected',
                selected: true,
                onSettings: _noop,
              ),
              ChannelRowView(
                kind: ChannelKind.text,
                name: 'dev-core',
                unread: 3,
              ),
              ChannelRowView(
                kind: ChannelKind.text,
                name: 'general',
                unread: 1250,
                mentions: 1,
                hovered: true,
                onSettings: _noop,
              ),
              ChannelRowView(
                kind: ChannelKind.text,
                name: 'off-topic',
                unread: 12,
                muted: true,
              ),
              ChannelRowView(
                kind: ChannelKind.announcement,
                name: 'announcements',
                locked: true,
                unread: 1,
              ),
              ChannelRowView(
                kind: ChannelKind.text,
                name: 'a-very-long-channel-name-that-will-not-fit-in-the-row',
              ),
              // Every kind is one line with its icon (§4.2).
              ChannelRowView(
                kind: ChannelKind.voice,
                name: 'General',
                hovered: true,
                onChat: _noop,
                onSettings: _noop,
              ),
              ChannelRowView(
                kind: ChannelKind.voice,
                name: 'Lounge',
                trailing: LimitBadge(count: 2, limit: 5),
              ),
              ChannelRowView(
                kind: ChannelKind.plugin,
                name: 'tickets',
                locked: true,
              ),
            ],
          ),
        ),
      );

      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/channel_rows_$name.png'),
      );
    });

    testWidgets('plugin channel row states ($name)', (tester) async {
      await pumpThemed(
        tester,
        colors: colors,
        background: (c) => c.sidebar,
        surface: const Size(304, 5 * 38 + 8),
        const Padding(
          padding: EdgeInsets.only(top: 4),
          child: Column(
            children: [
              ChannelRowView(kind: ChannelKind.plugin, name: 'tickets'),
              ChannelRowView(
                kind: ChannelKind.plugin,
                name: 'tickets-selected',
                selected: true,
              ),
              ChannelRowView(
                kind: ChannelKind.plugin,
                name: 'tickets-hovered',
                hovered: true,
              ),
              ChannelRowView(
                kind: ChannelKind.plugin,
                name: 'legacy-help',
                unavailable: true,
              ),
              ChannelRowView(
                kind: ChannelKind.plugin,
                name: 'defunct-channel',
                unavailable: true,
              ),
            ],
          ),
        ),
      );

      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/plugin_channel_rows_$name.png'),
      );
    });
  }
}

void _noop() {}
