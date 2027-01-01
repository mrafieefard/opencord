import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/model/permissions.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/features/settings/settings_dialog.dart';
import 'package:opencord/features/shell/desktop_shell.dart';
import 'package:opencord/ui/widgets/oc_button.dart';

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

Future<void> _openRoles(WidgetTester tester) async {
  await tester.tap(
    find.descendant(
      of: find.byKey(DesktopShell.sidebarKey),
      matching: find.text('Opencord Dev'),
    ),
  );
  await _pumpFor(tester, const Duration(milliseconds: 200));
  await tester.tap(find.text('Server settings'));
  await _pumpFor(tester, const Duration(milliseconds: 300));
  await tester.tap(_in(find.text('Roles')).first);
  await _pumpFor(tester, const Duration(milliseconds: 300));
}

int _roleId(MockApp app, String name) => app
    .read(serverProvider(_dev))
    .data!
    .roles
    .values
    .firstWhere((role) => role.name == name)
    .id;

void main() {
  testWidgets('roles run highest first with @everyone at the bottom', (
    tester,
  ) async {
    final app = await MockApp.pump(tester);
    await _openRoles(tester);

    final maintainer = tester.getTopLeft(_in(find.text('Maintainer')).first);
    final contributor = tester.getTopLeft(_in(find.text('Contributor')).first);
    final everyone = tester.getTopLeft(_in(find.text('@everyone')).first);
    expect(maintainer.dy, lessThan(contributor.dy));
    expect(contributor.dy, lessThan(everyone.dy));
    await app.dispose(tester);
  });

  testWidgets('a new role is created and selected', (tester) async {
    final app = await MockApp.pump(tester);
    await _openRoles(tester);

    await tester.tap(_in(find.widgetWithText(OcButton, 'Create role')));
    await _pumpFor(tester, const Duration(milliseconds: 600));

    expect(
      app.read(serverProvider(_dev)).data!.roles.values.map((r) => r.name),
      contains('New role'),
    );
    final field = tester.widget<TextField>(_in(find.byType(TextField)).first);
    expect(field.controller!.text, 'New role');
    await app.dispose(tester);
  });

  testWidgets('a permission switch changes the role once saved', (
    tester,
  ) async {
    final app = await MockApp.pump(tester);
    await _openRoles(tester);
    await tester.tap(_in(find.text('Contributor')).first);
    await _pumpFor(tester, const Duration(milliseconds: 200));
    final row = _in(find.text('Manage messages'));
    await tester.scrollUntilVisible(
      row,
      200,
      scrollable: _in(find.byType(Scrollable)).last,
    );

    // Slivers move their children at the next layout.
    await tester.pump();
    await tester.tap(row);
    await _pumpFor(tester, const Duration(milliseconds: 200));
    expect(
      app
          .read(serverProvider(_dev))
          .data!
          .roles[_roleId(app, 'Contributor')]!
          .permissions
          .has(Permissions.manageMessages),
      isFalse,
    );
    await saveSettings(tester);

    final role = app
        .read(serverProvider(_dev))
        .data!
        .roles[_roleId(app, 'Contributor')]!;
    expect(role.permissions.has(Permissions.manageMessages), isTrue);
    await app.dispose(tester);
  });

  testWidgets('an unsaved name is not dropped by picking another role', (
    tester,
  ) async {
    final app = await MockApp.pump(tester);
    await _openRoles(tester);
    await tester.tap(_in(find.text('Contributor')).first);
    await _pumpFor(tester, const Duration(milliseconds: 200));
    await tester.enterText(find.bySemanticsLabel('Role name'), 'Helpers');
    await tester.pump();

    await tester.tap(_in(find.text('Maintainer')).first);
    await _pumpFor(tester, const Duration(milliseconds: 300));
    expect(find.text('Discard your changes?'), findsOneWidget);

    // Keeping them stays on the role, name still typed.
    await tester.tap(find.widgetWithText(OcButton, 'Cancel'));
    await _pumpFor(tester, const Duration(milliseconds: 300));
    expect(find.text('Helpers'), findsOneWidget);

    // Moving to another page asks too.
    // The page's own heading is called Members too.
    // The navigation is long with the headings listed in it.
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('nav-members')),
      100,
      scrollable: _in(find.byType(Scrollable)).first,
    );
    await tester.tap(find.byKey(const ValueKey('nav-members')));
    await _pumpFor(tester, const Duration(milliseconds: 300));
    expect(find.text('Discard your changes?'), findsOneWidget);
    await app.dispose(tester);
  });

  testWidgets('a renamed role is saved with the save bar', (tester) async {
    final app = await MockApp.pump(tester);
    await _openRoles(tester);
    await tester.tap(_in(find.text('Contributor')).first);
    await _pumpFor(tester, const Duration(milliseconds: 200));

    await tester.enterText(_in(find.byType(TextField)).first, 'Helpers');
    await tester.pump();
    await saveSettings(tester);

    expect(
      app.read(serverProvider(_dev)).data!.roles.values.map((r) => r.name),
      contains('Helpers'),
    );
    await app.dispose(tester);
  });

  testWidgets('closing with an unsaved name asks first', (tester) async {
    final app = await MockApp.pump(tester);
    await _openRoles(tester);
    await tester.tap(_in(find.text('Contributor')).first);
    await _pumpFor(tester, const Duration(milliseconds: 200));
    await tester.enterText(_in(find.byType(TextField)).first, 'Unsaved');
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _pumpFor(tester, const Duration(milliseconds: 300));
    expect(find.text('Discard your changes?'), findsOneWidget);
    await tester.tap(find.widgetWithText(OcButton, 'Cancel'));
    await _pumpFor(tester, const Duration(milliseconds: 300));
    expect(find.byType(SettingsDialog), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _pumpFor(tester, const Duration(milliseconds: 300));
    // The question's Discard, over the save bar's.
    await tester.tap(find.widgetWithText(OcButton, 'Discard').last);
    await _pumpFor(tester, const Duration(milliseconds: 300));
    expect(find.byType(SettingsDialog), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('dragging a role reorders it', (tester) async {
    final app = await MockApp.pump(tester);
    await _openRoles(tester);
    final contributor = _in(find.text('Contributor')).first;
    final maintainer = _in(find.text('Maintainer')).first;

    final start = tester.getCenter(contributor);
    final end = tester.getCenter(maintainer) - const Offset(0, 24);
    final gesture = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 100));
    // Reorderable lists follow the pointer in small steps.
    for (var step = 1; step <= 10; step++) {
      await gesture.moveTo(Offset.lerp(start, end, step / 10)!);
      await tester.pump(const Duration(milliseconds: 30));
    }
    await gesture.up();
    await _pumpFor(tester, const Duration(milliseconds: 300));
    // Moved in the list, saved with the bar.
    expect(
      tester.getCenter(_in(find.text('Contributor')).first).dy,
      lessThan(tester.getCenter(_in(find.text('Maintainer')).first).dy),
    );
    await saveSettings(tester);

    final roles = app.read(serverProvider(_dev)).data!.roles;
    expect(
      roles[_roleId(app, 'Contributor')]!.position,
      greaterThan(roles[_roleId(app, 'Maintainer')]!.position),
    );
    await app.dispose(tester);
  });

  group('a new role’s name', () {
    Finder naming() => find.bySemanticsLabel('New role name');

    Future<MockApp> created(WidgetTester tester) async {
      final app = await MockApp.pump(tester);
      await _openRoles(tester);
      await tester.tap(_in(find.widgetWithText(OcButton, 'Create role')));
      await _pumpFor(tester, const Duration(milliseconds: 600));
      return app;
    }

    Iterable<String> names(MockApp app) =>
        app.read(serverProvider(_dev)).data!.roles.values.map((r) => r.name);

    String editorName(WidgetTester tester) => tester
        .widget<TextField>(
          find.descendant(
            of: find.bySemanticsLabel('Role name'),
            matching: find.byType(TextField),
          ),
        )
        .controller!
        .text;

    testWidgets('is typed in its row and kept with Enter', (tester) async {
      final app = await created(tester);
      expect(naming(), findsOneWidget);

      await tester.enterText(naming(), 'Helpers');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _pumpFor(tester, const Duration(milliseconds: 600));

      expect(naming(), findsNothing);
      expect(names(app), contains('Helpers'));
      expect(editorName(tester), 'Helpers');
      await app.dispose(tester);
    });

    testWidgets('is kept when clicking away', (tester) async {
      final app = await created(tester);
      await tester.enterText(naming(), 'Helpers');

      await tester.tap(
        _in(find.text('Maintainer')).first,
        kind: PointerDeviceKind.mouse,
      );
      await _pumpFor(tester, const Duration(milliseconds: 600));

      expect(naming(), findsNothing);
      expect(names(app), contains('Helpers'));
      expect(editorName(tester), 'Maintainer');
      await app.dispose(tester);
    });

    testWidgets('is given up with Escape, the dialog staying', (tester) async {
      final app = await created(tester);
      await tester.enterText(naming(), 'Helpers');

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _pumpFor(tester, const Duration(milliseconds: 600));

      expect(find.byType(SettingsDialog), findsOneWidget);
      expect(naming(), findsNothing);
      expect(names(app), contains('New role'));
      expect(names(app), isNot(contains('Helpers')));
      await app.dispose(tester);
    });
  });

  testWidgets('a role is deleted from its menu, after asking', (tester) async {
    final app = await MockApp.pump(tester);
    await _openRoles(tester);
    await tester.tap(_in(find.text('Contributor')).first);
    await _pumpFor(tester, const Duration(milliseconds: 200));
    final id = _roleId(app, 'Contributor');

    await tester.tap(
      _in(find.text('Contributor')).first,
      buttons: kSecondaryButton,
    );
    await _pumpFor(tester, const Duration(milliseconds: 200));
    await tester.tap(find.text('Delete role').last);
    await _pumpFor(tester, const Duration(milliseconds: 300));
    expect(find.text('Delete Contributor?'), findsOneWidget);
    await tester.tap(find.widgetWithText(OcButton, 'Delete role').last);
    await _pumpFor(tester, const Duration(milliseconds: 600));

    expect(app.read(serverProvider(_dev)).data!.roles[id], isNull);
    expect(_in(find.text('Contributor')), findsNothing);
    expect(find.text('Discard your changes?'), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('@everyone cannot be deleted from its menu', (tester) async {
    final app = await MockApp.pump(tester);
    await _openRoles(tester);

    await tester.tap(
      _in(find.text('@everyone')).first,
      buttons: kSecondaryButton,
    );
    await _pumpFor(tester, const Duration(milliseconds: 200));

    expect(find.text('Copy role ID'), findsOneWidget);
    expect(find.text('Delete role'), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('deleting a dragged role leaves nothing to save', (tester) async {
    final app = await MockApp.pump(tester);
    await _openRoles(tester);
    final start = tester.getCenter(_in(find.text('Contributor')).first);
    final end =
        tester.getCenter(_in(find.text('Maintainer')).first) -
        const Offset(0, 24);
    final gesture = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 100));
    for (var step = 1; step <= 10; step++) {
      await gesture.moveTo(Offset.lerp(start, end, step / 10)!);
      await tester.pump(const Duration(milliseconds: 30));
    }
    await gesture.up();
    await _pumpFor(tester, const Duration(milliseconds: 300));
    expect(find.text('Save changes'), findsOneWidget);

    await tester.tap(
      _in(find.text('Contributor')).first,
      buttons: kSecondaryButton,
    );
    await _pumpFor(tester, const Duration(milliseconds: 200));
    await tester.tap(find.text('Delete role').last);
    await _pumpFor(tester, const Duration(milliseconds: 300));
    await tester.tap(find.widgetWithText(OcButton, 'Delete role').last);
    await _pumpFor(tester, const Duration(milliseconds: 900));

    expect(find.text('Save changes'), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('the roles stay put while the role scrolls', (tester) async {
    final app = await MockApp.pump(tester);
    await _openRoles(tester);
    final create = _in(find.widgetWithText(OcButton, 'Create role'));
    final top = tester.getTopLeft(create).dy;
    final label = _in(find.text('ROLE NAME'));
    final before = tester.getTopLeft(label).dy;

    await tester.drag(label, const Offset(0, -600));
    await _pumpFor(tester, const Duration(milliseconds: 300));

    expect(tester.getTopLeft(create).dy, top);
    expect(
      label.evaluate().isEmpty || tester.getTopLeft(label).dy < before,
      isTrue,
    );
    await app.dispose(tester);
  });
}
