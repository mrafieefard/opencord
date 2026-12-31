import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/model/channel.dart';
import 'package:opencord/core/model/permissions.dart';
import 'package:opencord/core/model/server.dart';
import 'package:opencord/core/model/user.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/events.dart';
import 'package:opencord/features/channels/channel_row.dart';
import 'package:opencord/features/settings/server/channel_icon_picker.dart';
import 'package:opencord/features/shell/desktop_shell.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/features/settings/settings_dialog.dart';
import 'package:opencord/ui/theme/oc_channel_icons.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/widgets/channel_glyph.dart';
import 'package:opencord/ui/widgets/oc_button.dart';
import 'package:opencord/ui/widgets/oc_dialog.dart';
import 'package:opencord/ui/widgets/settings.dart';
import 'package:opencord/ui/widgets/tri_state.dart';

import '../../support/app.dart';
import '../../support/save_bar.dart';

const _dev = 'opencord.example:7710';

Future<void> _pumpFor(WidgetTester tester, Duration total) async {
  const step = Duration(milliseconds: 50);
  for (var waited = Duration.zero; waited < total; waited += step) {
    await tester.pump(step);
  }
}

Finder _in(Finder finder) =>
    find.descendant(of: find.byType(SettingsDialog), matching: finder);

Finder _inSidebar(String text) => find.descendant(
  of: find.byKey(DesktopShell.sidebarKey),
  matching: find.text(text),
);

/// Right-clicks a row of the channel list and picks [item] from its menu.
Future<void> _menu(WidgetTester tester, String row, String item) async {
  await tester.ensureVisible(_inSidebar(row));
  await tester.tap(_inSidebar(row), buttons: kSecondaryButton);
  await _pumpFor(tester, const Duration(milliseconds: 300));
  await tester.tap(find.text(item));
  await _pumpFor(tester, const Duration(milliseconds: 400));
}

Future<void> _open(WidgetTester tester, String channel) =>
    _menu(tester, channel, 'Edit channel');

Future<void> _permissions(WidgetTester tester) async {
  await tester.tap(_in(find.text('Permissions')).first);
  await _pumpFor(tester, const Duration(milliseconds: 200));
}

Map<int, Channel> _channels(MockApp app) =>
    app.read(serverProvider(_dev)).data!.channels;

Channel _named(MockApp app, String name) =>
    _channels(app).values.firstWhere((channel) => channel.name == name);

int _roleId(MockApp app, String name) => app
    .read(serverProvider(_dev))
    .data!
    .roles
    .values
    .firstWhere((role) => role.name == name)
    .id;

void main() {
  testWidgets('server settings have no Channels page', (tester) async {
    final app = await MockApp.pump(tester);
    await tester.tap(_inSidebar('Opencord Dev'));
    await _pumpFor(tester, const Duration(milliseconds: 200));
    await tester.tap(find.text('Server settings'));
    await _pumpFor(tester, const Duration(milliseconds: 300));

    expect(_in(find.text('Roles')), findsOneWidget);
    expect(_in(find.text('Channels')), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('both pages fit the smallest window at large text', (
    tester,
  ) async {
    final app = await MockApp.pump(
      tester,
      size: OcSize.minWindow,
      textScale: 1.5,
    );
    await _open(tester, 'announcements');
    await _permissions(tester);
    await tester.tap(_in(find.widgetWithText(OcButton, 'Add role or member')));
    await _pumpFor(tester, const Duration(milliseconds: 300));

    expect(tester.takeException(), isNull);
    await app.dispose(tester);
  });

  testWidgets('a renamed channel is saved with Save changes', (tester) async {
    final app = await MockApp.pump(tester);
    await _open(tester, 'help');

    await tester.enterText(_in(find.byType(TextField)).first, 'Support Desk');
    await tester.enterText(_in(find.byType(TextField)).at(1), 'Ask away');
    await tester.pump();
    await saveSettings(tester);

    final channel = _named(app, 'support-desk');
    expect(channel.topic, 'Ask away');
    // The heading follows.
    expect(_in(find.text('support-desk')), findsWidgets);
    await app.dispose(tester);
  });

  testWidgets('a channel moves to another category from its settings', (
    tester,
  ) async {
    final app = await MockApp.pump(tester);
    await _open(tester, 'help');

    await tester.tap(_in(find.text('Category')));
    await _pumpFor(tester, const Duration(milliseconds: 300));
    await tester.tap(find.text('Information'));
    await _pumpFor(tester, const Duration(milliseconds: 300));
    expect(_named(app, 'help').parentId, isNot(_named(app, 'Information').id));
    await saveSettings(tester);

    final information = _named(app, 'Information');
    expect(_named(app, 'help').parentId, information.id);
    await app.dispose(tester);
  });

  testWidgets('deleting a channel asks first, then closes its settings', (
    tester,
  ) async {
    final app = await MockApp.pump(tester);
    await _open(tester, 'off-topic');

    await tester.tap(_in(find.text('Delete channel')));
    await _pumpFor(tester, const Duration(milliseconds: 300));
    expect(find.text('Delete #off-topic?'), findsOneWidget);
    await tester.tap(find.widgetWithText(OcButton, 'Delete channel'));
    await _pumpFor(tester, const Duration(milliseconds: 800));

    expect(
      _channels(app).values.map((channel) => channel.name),
      isNot(contains('off-topic')),
    );
    expect(find.byType(SettingsDialog), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('a channel deleted elsewhere closes its settings', (
    tester,
  ) async {
    final app = await MockApp.pump(tester);
    await _open(tester, 'help');

    // The mock answers after a delay, which only pumping lets pass.
    unawaited(app.repository.deleteChannel(_dev, _named(app, 'help').id));
    await _pumpFor(tester, const Duration(milliseconds: 800));

    expect(find.byType(SettingsDialog), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('a channel is given an icon and goes back to the default', (
    tester,
  ) async {
    final app = await MockApp.pump(tester);
    await _open(tester, 'help');
    final sidebar = find.byKey(DesktopShell.sidebarKey);
    Finder drawn(String name) => find.descendant(
      of: sidebar,
      matching: find.byIcon(channelIconSet[name]!),
    );
    expect(drawn('rocket'), findsNothing);

    await tester.tap(_in(find.text('Change icon')));
    await _pumpFor(tester, const Duration(milliseconds: 400));
    await tester.enterText(
      find.descendant(
        of: find.byType(OcDialog),
        matching: find.byType(TextField),
      ),
      'rocket',
    );
    await tester.pump();
    await tester.tap(find.byIcon(channelIconSet['rocket']!));
    await _pumpFor(tester, const Duration(milliseconds: 300));
    // A draft until saved.
    expect(_named(app, 'help').icon, '');
    await saveSettings(tester);

    expect(_named(app, 'help').icon, 'rocket');
    expect(drawn('rocket'), findsOneWidget);
    expect(_in(find.text('Rocket')), findsOneWidget);

    await tester.tap(_in(find.text('Use default')));
    await tester.pump();
    await saveSettings(tester);

    expect(_named(app, 'help').icon, '');
    expect(drawn('rocket'), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('a server too old for icons says so, and the save bar goes', (
    tester,
  ) async {
    final app = await MockApp.pump(tester);
    app.repository.keepsChannelIcons = false;
    await _open(tester, 'off-topic');

    await tester.tap(_in(find.text('Use default')));
    await tester.pump();
    await saveSettings(tester);

    expect(_named(app, 'off-topic').icon, 'gamepad');
    expect(_in(find.textContaining('too old for channel icons')), findsOne);
    // The draft is dropped, so there is nothing left to save.
    expect(_in(find.text('Gamepad')), findsOneWidget);
    await _pumpFor(tester, const Duration(milliseconds: 600));
    expect(saveBarButton('Save changes').hitTestable(), findsNothing);
    await app.dispose(tester);
  });

  test('icons are found by their tags, names before looser matches', () {
    // By tag, not in the name.
    expect(searchChannelIcons('controller'), contains('gamepad'));
    expect(searchChannelIcons('spaceship'), contains('rocket'));
    // Both words have to be found.
    expect(searchChannelIcons('game joystick'), contains('gamepad'));
    expect(searchChannelIcons('game spaceship'), isNot(contains('gamepad')));
    // A tag says more than a name that only happens to hold the letters.
    final art = searchChannelIcons('art');
    expect(art.indexOf('palette'), lessThan(art.indexOf('heart')));
    expect(searchChannelIcons('rocket').first, 'rocket');
    expect(searchChannelIcons('  '), channelIconSet.keys);
    expect(searchChannelIcons('zzzz'), isEmpty);
  });

  test('a channel icon this build does not know shows the kind\'s', () {
    expect(
      channelIcon(ChannelKind.voice, 'gamepad'),
      channelIconSet['gamepad'],
    );
    expect(channelIcon(ChannelKind.voice, 'from-the-future'), OcIcons.volumeUp);
    expect(channelIcon(ChannelKind.text), OcIcons.tag);
  });

  group('permissions', () {
    testWidgets('the roles stay put while the permissions scroll', (
      tester,
    ) async {
      final app = await MockApp.pump(tester);
      await _open(tester, 'general');
      await _permissions(tester);
      final everyone = _in(find.text('ROLES'));
      final card = _in(find.text('Private channel'));
      final before = tester.getTopLeft(everyone).dy;

      await tester.drag(
        _in(find.text('Send messages')),
        const Offset(0, -600),
        kind: PointerDeviceKind.trackpad,
      );
      await _pumpFor(tester, const Duration(seconds: 1));

      // The switch has scrolled away; the list moved up only to the top.
      expect(card.hitTestable(), findsNothing);
      final pinned = tester.getTopLeft(everyone).dy;
      expect(everyone.hitTestable(), findsOneWidget);
      expect(pinned, lessThan(before));
      await tester.drag(
        _in(find.byType(TriStateControl)).last,
        const Offset(0, -200),
        kind: PointerDeviceKind.trackpad,
      );
      await _pumpFor(tester, const Duration(seconds: 1));
      expect(tester.getTopLeft(everyone).dy, pinned);
      await app.dispose(tester);
    });

    testWidgets('someone who would be shut out is let in, and it is taken back '
        'with the switch', (tester) async {
      final app = await MockApp.pump(tester);
      // Manages channels and roles, but neither owns the server nor is an
      // administrator.
      final server = app.repository.mockServer(_dev);
      server.info = ServerInfo(
        serverIdHex: server.info.serverIdHex,
        name: server.info.name,
        ownerId: 999999,
        everyoneRoleId: server.info.everyoneRoleId,
      );
      server.roles[server.info.everyoneRoleId] = Role(
        id: server.info.everyoneRoleId,
        name: '@everyone',
        permissions: Permissions.all - Permissions.administrator,
        position: 0,
      );
      server.members[server.selfId] = server.members[server.selfId]!.copyWith(
        roleIds: [],
      );
      app.repository.emit(Ready(_dev, server.snapshot()));
      await _pumpFor(tester, const Duration(milliseconds: 500));
      await _open(tester, 'general');
      await _permissions(tester);

      await tester.tap(_in(find.text('Private channel')));
      await _pumpFor(tester, const Duration(milliseconds: 300));
      expect(_in(find.text('MEMBERS')), findsOneWidget);
      await tester.tap(_in(find.text('Private channel')));
      await _pumpFor(tester, const Duration(seconds: 1));

      expect(_in(find.text('MEMBERS')), findsNothing);
      expect(find.text('Careful — you have unsaved changes!'), findsNothing);
      await app.dispose(tester);
    });

    testWidgets('Private channel shuts @everyone out, and lets in whom you '
        'add', (tester) async {
      final app = await MockApp.pump(tester);
      await _open(tester, 'general');
      await _permissions(tester);

      await tester.tap(_in(find.text('Private channel')));
      await _pumpFor(tester, const Duration(milliseconds: 300));
      await tester.tap(
        _in(find.widgetWithText(OcButton, 'Add role or member')),
      );
      await _pumpFor(tester, const Duration(milliseconds: 300));
      await tester.enterText(find.byType(TextField).last, 'contri');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _pumpFor(tester, const Duration(milliseconds: 300));
      await saveSettings(tester);

      final data = app.read(serverProvider(_dev)).data!;
      final overwrites = _named(app, 'general').overwrites;
      PermissionOverwrite of(int role) => overwrites.singleWhere(
        (o) => o.targets(OverwriteTargetKind.role, role),
      );
      expect(
        of(data.info.everyoneRoleId).deny.has(Permissions.viewChannel),
        isTrue,
      );
      expect(
        of(_roleId(app, 'Contributor')).allow.has(Permissions.viewChannel),
        isTrue,
      );
      await app.dispose(tester);
    });

    testWidgets('switched on and off again, nothing is left to save', (
      tester,
    ) async {
      final app = await MockApp.pump(tester);
      await _open(tester, 'general');
      await _permissions(tester);

      await tester.tap(_in(find.text('Private channel')));
      await _pumpFor(tester, const Duration(milliseconds: 300));
      await tester.tap(_in(find.text('Private channel')));
      await _pumpFor(tester, const Duration(seconds: 1));

      expect(find.textContaining('visible to everyone'), findsNothing);
      expect(find.text('Careful — you have unsaved changes!'), findsNothing);
      await app.dispose(tester);
    });

    testWidgets('Deny on @everyone writes an overwrite once saved', (
      tester,
    ) async {
      final app = await MockApp.pump(tester);
      await _open(tester, 'general');
      await _permissions(tester);

      final deny = find.bySemanticsLabel('Deny Send messages');
      await tester.ensureVisible(deny);
      await tester.tap(deny);
      await _pumpFor(tester, const Duration(milliseconds: 300));
      expect(_named(app, 'general').overwrites, isEmpty);
      await saveSettings(tester);

      final everyone = app.read(serverProvider(_dev)).data!.info.everyoneRoleId;
      final overwrite = _named(app, 'general').overwrites.singleWhere(
        (o) => o.targets(OverwriteTargetKind.role, everyone),
      );
      expect(overwrite.deny.has(Permissions.sendMessages), isTrue);
      await app.dispose(tester);
    });

    testWidgets('a role picked from the search gets its own overwrite', (
      tester,
    ) async {
      final app = await MockApp.pump(tester);
      await _open(tester, 'general');
      await _permissions(tester);

      await tester.tap(
        _in(find.widgetWithText(OcButton, 'Add role or member')),
      );
      await _pumpFor(tester, const Duration(milliseconds: 300));
      await tester.enterText(find.byType(TextField).last, 'contri');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _pumpFor(tester, const Duration(milliseconds: 300));
      expect(_in(find.text('Remove Contributor')), findsOneWidget);
      await saveSettings(tester);

      final contributor = _roleId(app, 'Contributor');
      expect(
        _named(app, 'general').overwrites.any(
          (o) => o.targets(OverwriteTargetKind.role, contributor),
        ),
        isTrue,
      );
      expect(_in(find.text('Remove Contributor')), findsOneWidget);
      await app.dispose(tester);
    });

    testWidgets('making a private channel public asks first', (tester) async {
      final app = await MockApp.pump(tester);
      await _open(tester, 'maintainers');
      await _permissions(tester);

      final reset = _in(find.text('Reset to inherit'));
      await tester.ensureVisible(reset);
      await tester.tap(reset);
      await _pumpFor(tester, const Duration(milliseconds: 300));
      expect(
        find.text('Make #maintainers visible to everyone?'),
        findsOneWidget,
      );

      await tester.tap(find.widgetWithText(OcButton, 'Cancel'));
      await _pumpFor(tester, const Duration(milliseconds: 600));
      final everyone = app.read(serverProvider(_dev)).data!.info.everyoneRoleId;
      expect(
        _named(
          app,
          'maintainers',
        ).overwrites.any((o) => o.targets(OverwriteTargetKind.role, everyone)),
        isTrue,
      );
      await app.dispose(tester);
    });

    testWidgets('Remove drops a role overwrite', (tester) async {
      final app = await MockApp.pump(tester);
      await _open(tester, 'announcements');
      await _permissions(tester);

      await tester.tap(_in(find.text('Maintainer')));
      await _pumpFor(tester, const Duration(milliseconds: 200));
      final remove = _in(find.text('Remove Maintainer'));
      await tester.ensureVisible(remove);
      await tester.tap(remove);
      await saveSettings(tester);

      final maintainer = _roleId(app, 'Maintainer');
      expect(
        _named(app, 'announcements').overwrites.any(
          (o) => o.targets(OverwriteTargetKind.role, maintainer),
        ),
        isFalse,
      );
      await app.dispose(tester);
    });
  });

  testWidgets('an unsaved name asks before another page or closing', (
    tester,
  ) async {
    final app = await MockApp.pump(tester);
    await _open(tester, 'help');
    await tester.enterText(_in(find.byType(TextField)).first, 'helpdesk');
    await tester.pump();

    await _permissions(tester);
    expect(find.text('Discard your changes?'), findsOneWidget);
    await tester.tap(find.widgetWithText(OcButton, 'Cancel'));
    await _pumpFor(tester, const Duration(milliseconds: 600));

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _pumpFor(tester, const Duration(milliseconds: 300));
    expect(find.text('Discard your changes?'), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('Edit channel in a channel menu opens its settings', (
    tester,
  ) async {
    final app = await MockApp.pump(tester);

    await _open(tester, 'dev-core');

    final field = tester.widget<TextField>(_in(find.byType(TextField)).first);
    expect(field.controller!.text, 'dev-core');
    await app.dispose(tester);
  });

  group('a category', () {
    testWidgets('is renamed from the gear on its row', (tester) async {
      final app = await MockApp.pump(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(
        location: tester.getCenter(_inSidebar('TEXT CHANNELS')),
      );
      addTearDown(mouse.removePointer);
      await _pumpFor(tester, const Duration(milliseconds: 300));

      await tester.tap(find.bySemanticsLabel('Edit Text channels'));
      await _pumpFor(tester, const Duration(milliseconds: 400));
      await tester.enterText(_in(find.byType(TextField)).first, 'Chat');
      await tester.pump();
      await saveSettings(tester);

      expect(_named(app, 'Chat').isCategory, isTrue);
      await app.dispose(tester);
    });

    testWidgets('is deleted from its menu, its channels staying', (
      tester,
    ) async {
      final app = await MockApp.pump(tester);
      final help = _named(app, 'help').id;

      await _menu(tester, 'TEXT CHANNELS', 'Delete category');
      await tester.tap(find.widgetWithText(OcButton, 'Delete category'));
      await _pumpFor(tester, const Duration(milliseconds: 800));

      expect(
        _channels(app).values.map((channel) => channel.name),
        isNot(contains('Text channels')),
      );
      expect(_channels(app).keys, contains(help));
      await app.dispose(tester);
    });
  });

  group('the gear on a channel row', () {
    Finder rowOf(String name) =>
        find.byWidgetPredicate((w) => w is ChannelRowView && w.name == name);
    Finder gearOf(String name) => find.descendant(
      of: rowOf(name),
      matching: find.byKey(const ValueKey('channel-settings')),
    );

    Future<TestGesture> hover(WidgetTester tester, String name) async {
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: tester.getCenter(rowOf(name)));
      addTearDown(mouse.removePointer);
      await _pumpFor(tester, const Duration(milliseconds: 300));
      return mouse;
    }

    testWidgets('shows only while the row is hovered', (tester) async {
      final app = await MockApp.pump(tester);

      expect(gearOf('help').hitTestable(), findsNothing);
      expect(tester.getSize(gearOf('help')).width, 0, reason: 'no room');
      final mouse = await hover(tester, 'help');
      expect(gearOf('help').hitTestable(), findsOneWidget);
      expect(
        tester.getRect(gearOf('help')).right,
        closeTo(tester.getRect(rowOf('help')).right - 8 - 10, 0.5),
        reason: 'at the end of the row, inside its padding',
      );
      await mouse.moveTo(Offset.zero);
      await _pumpFor(tester, const Duration(milliseconds: 300));
      expect(gearOf('help').hitTestable(), findsNothing);
      await app.dispose(tester);
    });

    testWidgets('opens a text channel in settings', (tester) async {
      final app = await MockApp.pump(tester);
      final before = app.read(currentChannelProvider);

      await hover(tester, 'dev-core');
      await tester.tap(gearOf('dev-core'));
      await _pumpFor(tester, const Duration(milliseconds: 400));

      final field = tester.widget<TextField>(_in(find.byType(TextField)).first);
      expect(field.controller!.text, 'dev-core');
      expect(
        app.read(currentChannelProvider),
        before,
        reason: 'the gear does not open the channel itself',
      );
      await app.dispose(tester);
    });

    testWidgets('opens a voice channel in settings without joining', (
      tester,
    ) async {
      final app = await MockApp.pump(tester, size: const Size(1440, 1300));

      await hover(tester, 'Pairing');
      await tester.tap(gearOf('Pairing'));
      await _pumpFor(tester, const Duration(milliseconds: 400));

      final field = tester.widget<TextField>(_in(find.byType(TextField)).first);
      expect(field.controller!.text, 'Pairing');
      expect(app.read(voiceSessionProvider).channelId, isNull);
      await app.dispose(tester);
    });

    testWidgets('is not there without Manage channels', (tester) async {
      final app = await MockApp.pump(tester);
      app
          .read(navigationProvider.notifier)
          .openServer('rust-berlin.example:7710');
      await _pumpFor(tester, const Duration(milliseconds: 500));
      final names = [
        for (final element in find.byType(ChannelRowView).evaluate())
          (element.widget as ChannelRowView).name,
      ];
      expect(names, isNotEmpty);

      await hover(tester, names.first);
      expect(find.byKey(const ValueKey('channel-settings')), findsNothing);
      await app.dispose(tester);
    });
  });

  testWidgets('a voice channel saves its limit, voice chat and push-to-talk', (
    tester,
  ) async {
    final app = await MockApp.pump(tester, size: const Size(1440, 1300));
    await _open(tester, 'Pairing');

    final limit = find.byWidgetPredicate(
      (widget) => widget is SettingsSliderRow && widget.title == 'User limit',
    );
    tester
        .widget<Slider>(
          find.descendant(of: limit, matching: find.byType(Slider)),
        )
        .onChanged!(5);
    await tester.pump();
    await tester.tap(_in(find.text('Text chat in this channel')));
    await tester.tap(_in(find.text('Push-to-talk required')));
    // The number rolls to its new value.
    await _pumpFor(tester, const Duration(milliseconds: 300));
    expect(_in(find.text('5 people')), findsOneWidget);
    await saveSettings(tester);

    final pairing = _named(app, 'Pairing');
    expect(pairing.userLimit, 5);
    expect(pairing.textInVoice, isFalse);
    final everyone = app.read(serverProvider(_dev)).data!.info.everyoneRoleId;
    final overwrite = pairing.overwrites.singleWhere(
      (o) => o.targets(OverwriteTargetKind.role, everyone),
    );
    expect(overwrite.deny.has(Permissions.useVoiceActivity), isTrue);
    // All saved: the bar goes.
    expect(find.text('Careful — you have unsaved changes!'), findsNothing);
    await app.dispose(tester);
  });
}
