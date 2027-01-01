import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/model/channel.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/features/shell/desktop_shell.dart';
import 'package:opencord/features/shell/navigation.dart';

import '../../support/app.dart';

const _dev = 'opencord.example:7710';
const _berlin = 'rust-berlin.example:7710';

Future<void> _pumpFor(WidgetTester tester, Duration total) async {
  const step = Duration(milliseconds: 50);
  for (var waited = Duration.zero; waited < total; waited += step) {
    await tester.pump(step);
  }
}

Finder _row(String text) => find
    .descendant(
      of: find.byKey(DesktopShell.sidebarKey),
      matching: find.text(text),
    )
    .first;

Future<void> _drag(WidgetTester tester, Finder from, Offset to) async {
  final start = tester.getCenter(from);
  final gesture = await tester.startGesture(start);
  await tester.pump(const Duration(milliseconds: 100));
  // Reorderable lists follow the pointer in small steps.
  for (var step = 1; step <= 10; step++) {
    await gesture.moveTo(Offset.lerp(start, to, step / 10)!);
    await tester.pump(const Duration(milliseconds: 30));
  }
  await gesture.up();
  await _pumpFor(tester, const Duration(milliseconds: 800));
}

/// Starts dragging [from], waits for the list to settle around the drag,
/// then drops on where [to] says, measured then.
Future<void> _dragTo(
  WidgetTester tester,
  Finder from,
  Offset Function() to,
) async {
  final start = tester.getCenter(from);
  final gesture = await tester.startGesture(start);
  await tester.pump(const Duration(milliseconds: 100));
  await gesture.moveBy(const Offset(0, -20));
  await _pumpFor(tester, const Duration(milliseconds: 400));
  final here = start - const Offset(0, 20);
  final end = to();
  for (var step = 1; step <= 10; step++) {
    await gesture.moveTo(Offset.lerp(here, end, step / 10)!);
    await tester.pump(const Duration(milliseconds: 30));
  }
  await gesture.up();
  await _pumpFor(tester, const Duration(milliseconds: 800));
}

Channel _named(MockApp app, String server, String name) => app
    .read(serverProvider(server))
    .data!
    .channels
    .values
    .firstWhere((channel) => channel.name == name);

void main() {
  testWidgets('channels drag into a new order in the sidebar (§16)', (
    tester,
  ) async {
    final app = await MockApp.pump(tester);

    await _dragTo(
      tester,
      _row('off-topic'),
      () => tester.getTopLeft(_row('general')) + const Offset(0, 4),
    );

    expect(
      _named(app, _dev, 'off-topic').position,
      lessThan(_named(app, _dev, 'general').position),
    );
    await app.dispose(tester);
  });

  testWidgets('a voice channel drags by its own line', (tester) async {
    final app = await MockApp.pump(tester, size: const Size(1440, 1300));

    await _dragTo(
      tester,
      _row('Pairing'),
      () => tester.getTopLeft(_row('General')) + const Offset(0, 2),
    );

    expect(
      _named(app, _dev, 'Pairing').position,
      lessThan(_named(app, _dev, 'General').position),
    );
    await app.dispose(tester);
  });

  testWidgets('categories drag as blocks', (tester) async {
    final app = await MockApp.pump(tester);

    await _drag(
      tester,
      _row('VOICE'),
      tester.getCenter(_row('INFORMATION')) - const Offset(0, 16),
    );

    expect(
      _named(app, _dev, 'Voice').position,
      lessThan(_named(app, _dev, 'Information').position),
    );
    await app.dispose(tester);
  });

  testWidgets('a channel drags into another category (§16)', (tester) async {
    final app = await MockApp.pump(tester);

    await _dragTo(
      tester,
      _row('help'),
      () => tester.getCenter(_row('welcome')) + const Offset(0, 8),
    );

    final help = _named(app, _dev, 'help');
    final information = _named(app, _dev, 'Information');
    expect(help.parentId, information.id);
    expect(help.position, greaterThan(_named(app, _dev, 'welcome').position));
    expect(
      help.position,
      greaterThan(_named(app, _dev, 'announcements').position),
    );
    await app.dispose(tester);
  });

  testWidgets('a channel drags out of every category', (tester) async {
    final app = await MockApp.pump(tester);
    expect(
      find.text('No category'),
      findsNothing,
      reason: 'only shown while a channel is dragged',
    );

    await _dragTo(
      tester,
      _row('off-topic'),
      () => tester.getCenter(find.text('No category')),
    );

    expect(_named(app, _dev, 'off-topic').parentId, isNull);
    final groups = channelTree(
      app.read(serverProvider(_dev)).data!.channels.values,
    );
    expect(groups.first.category, isNull);
    expect(groups.first.channels.map((c) => c.name), ['off-topic']);
    expect(find.text('No category'), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('a channel drops into a collapsed category by its name', (
    tester,
  ) async {
    final app = await MockApp.pump(tester);
    await tester.tap(_row('INFORMATION'));
    await _pumpFor(tester, const Duration(milliseconds: 400));
    expect(find.text('welcome'), findsNothing);

    await _dragTo(
      tester,
      _row('help'),
      () => tester.getCenter(_row('INFORMATION')),
    );

    final help = _named(app, _dev, 'help');
    expect(help.parentId, _named(app, _dev, 'Information').id);
    expect(
      help.position,
      greaterThan(_named(app, _dev, 'welcome').position),
      reason: 'at the end of the category',
    );
    await app.dispose(tester);
  });

  testWidgets('a text channel dropped among voice channels stays before them', (
    tester,
  ) async {
    final app = await MockApp.pump(tester, size: const Size(1440, 1300));

    await _dragTo(
      tester,
      _row('help'),
      () => tester.getCenter(_row('Pairing')) + const Offset(0, 8),
    );

    final help = _named(app, _dev, 'help');
    expect(help.parentId, _named(app, _dev, 'Voice').id);
    final voiceGroup = channelTree(
      app.read(serverProvider(_dev)).data!.channels.values,
    ).firstWhere((group) => group.category?.name == 'Voice');
    expect(voiceGroup.channels.first.name, 'help');
    await app.dispose(tester);
  });

  testWidgets('without Manage channels nothing moves', (tester) async {
    final app = await MockApp.pump(tester);
    app.read(navigationProvider.notifier).openServer(_berlin);
    await _pumpFor(tester, const Duration(milliseconds: 500));
    final channels =
        app
            .read(serverProvider(_berlin))
            .data!
            .channels
            .values
            .where((channel) => !channel.isCategory && channel.kind.isTextLike)
            .toList()
          ..sort((a, b) => a.position.compareTo(b.position));
    final before = {
      for (final channel in channels) channel.id: channel.position,
    };

    await _drag(
      tester,
      _row(channels.last.name),
      tester.getCenter(_row(channels.first.name)) - const Offset(0, 20),
    );

    expect({
      for (final channel in channels)
        channel.id: _named(app, _berlin, channel.name).position,
    }, before);
    await app.dispose(tester);
  });

  testWidgets('a click on a channel still opens it', (tester) async {
    final app = await MockApp.pump(tester);

    await tester.tap(_row('help'));
    await _pumpFor(tester, const Duration(milliseconds: 300));

    expect(app.read(currentChannelProvider), _named(app, _dev, 'help').id);
    await app.dispose(tester);
  });
}
