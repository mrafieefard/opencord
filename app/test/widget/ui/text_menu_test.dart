import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/features/chat/composer.dart';
import 'package:opencord/features/chat/message_list.dart';
import 'package:opencord/features/onboarding/startup_failed_app.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/ui/widgets/oc_menu.dart';

import '../../support/app.dart';

const _server = 'opencord.example:7710';

Future<void> _pumpFor(WidgetTester tester, Duration total) async {
  const step = Duration(milliseconds: 50);
  for (var waited = Duration.zero; waited < total; waited += step) {
    await tester.pump(step);
  }
}

Future<void> _settle(WidgetTester tester) =>
    _pumpFor(tester, const Duration(milliseconds: 300));

Future<int> _open(WidgetTester tester, MockApp app, String name) async {
  final id = app
      .read(serverProvider(_server))
      .data!
      .channels
      .values
      .firstWhere((channel) => channel.name == name)
      .id;
  app.read(navigationProvider.notifier).openChannel(_server, id);
  await _settle(tester);
  return id;
}

Future<void> _rightClickAt(
  WidgetTester tester,
  Offset at, {
  Duration held = Duration.zero,
}) async {
  final press = await tester.startGesture(
    at,
    buttons: kSecondaryMouseButton,
    kind: PointerDeviceKind.mouse,
  );
  await tester.pump(held);
  await press.up();
  await _settle(tester);
}

List<List<String>> _panels(WidgetTester tester) => [
  for (final panel in tester.widgetList<OcMenuPanel>(find.byType(OcMenuPanel)))
    [
      for (final entry in panel.entries)
        if (entry is OcMenuItem) entry.label else '—',
    ],
];

Future<void> _choose(WidgetTester tester, String label) async {
  await tester.tap(
    find.descendant(of: find.byType(OcMenuPanel), matching: find.text(label)),
    kind: PointerDeviceKind.mouse,
  );
  await _settle(tester);
}

/// What the clipboard holds, as the app sets and reads it.
List<String?> _clipboard(WidgetTester tester, [String? initial]) {
  final held = <String?>[initial];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      switch (call.method) {
        case 'Clipboard.setData':
          held[0] = (call.arguments as Map)['text'] as String?;
        case 'Clipboard.getData':
          return {'text': held[0]};
        case 'Clipboard.hasStrings':
          return {'value': held[0]?.isNotEmpty ?? false};
      }
      return null;
    },
  );
  return held;
}

Finder get _composer => find.descendant(
  of: find.byType(Composer),
  matching: find.byType(TextField),
);

EditableTextState _editable(WidgetTester tester, Finder field) =>
    tester.state<EditableTextState>(
      find.descendant(of: field, matching: find.byType(EditableText)),
    );

/// The point on the character at [offset] of the field's text.
Offset _caretAt(EditableTextState field, int offset) {
  final render = field.renderEditable;
  final rect = render.getLocalRectForCaret(TextPosition(offset: offset));
  return render.localToGlobal(rect.center + const Offset(1, 0));
}

Future<EditableTextState> _typed(
  WidgetTester tester,
  Finder field,
  String text,
  TextSelection selection,
) async {
  await tester.tap(field, kind: PointerDeviceKind.mouse);
  await tester.enterText(field, text);
  await tester.pump(const Duration(milliseconds: 400));
  final editable = _editable(tester, field);
  editable.widget.controller.selection = selection;
  await tester.pump();
  return editable;
}

const _word = TextSelection(baseOffset: 6, extentOffset: 11);

/// The app as on the desktop: right-clicks differ by platform, and a test's
/// is Android unless told.
Future<MockApp> _app(WidgetTester tester) =>
    MockApp.pump(tester, platform: TargetPlatform.linux);

/// What is highlighted inside [area], to the character.
String _lit(WidgetTester tester, Finder area) => [
  for (final paragraph in tester.renderObjectList<RenderParagraph>(
    find.descendant(of: area, matching: find.byType(RichText)),
  ))
    for (final s in paragraph.selections)
      if (!s.isCollapsed) '${s.start}-${s.end}',
].join(' ');

void main() {
  testWidgets('a text field’s right-click opens the app’s menu and keeps '
      'the selection lit', (tester) async {
    final clipboard = _clipboard(tester, 'there');
    final app = await _app(tester);
    await _open(tester, app, 'general');
    final field = await _typed(tester, _composer, 'hello world', _word);

    await _rightClickAt(tester, _caretAt(field, 8));

    expect(find.byType(AdaptiveTextSelectionToolbar), findsNothing);
    expect(_panels(tester), [
      ['Cut', 'Copy', 'Paste', 'Select all'],
    ]);
    expect(field.widget.controller.selection, _word);
    expect(field.widget.focusNode.hasFocus, isTrue);
    expect(field.renderEditable.selectionColor, isNotNull);

    await _choose(tester, 'Copy');
    expect(clipboard.single, 'world');
    expect(find.byType(OcMenuPanel), findsNothing);
    expect(field.widget.controller.selection, _word);
    await app.dispose(tester);
  });

  testWidgets('cut and paste work on what was selected', (tester) async {
    final clipboard = _clipboard(tester, 'there');
    final app = await _app(tester);
    await _open(tester, app, 'general');
    final field = await _typed(tester, _composer, 'hello world', _word);

    await _rightClickAt(tester, _caretAt(field, 8));
    await _choose(tester, 'Paste');
    expect(field.widget.controller.text, 'hello there');

    field.widget.controller.selection = _word;
    await tester.pump();
    await _rightClickAt(tester, _caretAt(field, 8));
    await _choose(tester, 'Cut');
    expect(field.widget.controller.text, 'hello ');
    expect(clipboard.single, 'there');
    await app.dispose(tester);
  });

  testWidgets('the menu opens again on the next right-click, and Escape '
      'leaves the selection', (tester) async {
    _clipboard(tester);
    final app = await _app(tester);
    await _open(tester, app, 'general');
    final field = await _typed(tester, _composer, 'hello world', _word);

    for (var i = 0; i < 2; i++) {
      await _rightClickAt(tester, _caretAt(field, 8));
      expect(find.byType(OcMenuPanel), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      expect(find.byType(OcMenuPanel), findsNothing);
      expect(field.widget.controller.selection, _word);
      expect(field.widget.focusNode.hasPrimaryFocus, isTrue);
    }
    await app.dispose(tester);
  });

  testWidgets('keys work the menu and reach neither the field nor the '
      'composer', (tester) async {
    final clipboard = _clipboard(tester);
    final app = await _app(tester);
    final channel = await _open(tester, app, 'general');
    final sent = app
        .read(channelMessagesProvider((server: _server, channel: channel)))
        .all
        .length;
    final field = await _typed(tester, _composer, 'hello world', _word);

    await _rightClickAt(tester, _caretAt(field, 8));
    // Down to Copy, the second item.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _settle(tester);

    expect(find.byType(OcMenuPanel), findsNothing);
    expect(clipboard.single, 'world');
    expect(field.widget.controller.text, 'hello world');
    expect(
      app
          .read(channelMessagesProvider((server: _server, channel: channel)))
          .all
          .length,
      sent,
    );
    await app.dispose(tester);
  });

  testWidgets('a one-line field keeps a part selected through its menu', (
    tester,
  ) async {
    final clipboard = _clipboard(tester);
    final app = await _app(tester);
    await _open(tester, app, 'general');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await _settle(tester);
    final search = find.byWidgetPredicate(
      (w) =>
          w is TextField &&
          (w.decoration?.hintText?.startsWith('Jump to') ?? false),
    );
    final field = await _typed(tester, search, 'hello world', _word);

    await _rightClickAt(tester, _caretAt(field, 8));
    expect(field.widget.controller.selection, _word);
    await _choose(tester, 'Copy');

    expect(clipboard.single, 'world');
    expect(field.widget.controller.selection, _word);
    await app.dispose(tester);
  });

  testWidgets('a message’s selected words come first in its menu and stay '
      'selected', (tester) async {
    final clipboard = _clipboard(tester);
    final app = await _app(tester);
    await _open(tester, app, 'design-review');
    await tester.drag(find.byType(MessageList), const Offset(0, -300));
    await _settle(tester);
    final title = tester.getRect(find.textContaining('# Theme cards'));
    final from = title.topLeft + const Offset(1, 6);
    final drag = await tester.startGesture(from, kind: PointerDeviceKind.mouse);
    await drag.moveTo(from + const Offset(200, 0));
    await drag.up();
    await _settle(tester);

    final selected = _lit(tester, find.byType(SelectionArea));
    expect(selected, isNotEmpty);

    for (final held in [Duration.zero, const Duration(milliseconds: 300)]) {
      await _rightClickAt(tester, from + const Offset(40, 0), held: held);
      final menu = _panels(tester).single;
      expect(menu.take(2), ['Copy selection', '—']);
      expect(menu, containsAll(['Save file as…', 'Reply']));
      expect(
        _lit(tester, find.byType(SelectionArea)),
        selected,
        reason: 'held $held',
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      expect(
        _lit(tester, find.byType(SelectionArea)),
        selected,
        reason: 'after Escape, held $held',
      );
    }

    await _rightClickAt(tester, from + const Offset(40, 0));
    await _choose(tester, 'Copy selection');
    expect(clipboard.single, contains('Theme'));
    expect(_lit(tester, find.byType(SelectionArea)), selected);

    // Pressed off the selection, the text lets go of it, as any text does,
    // and the menu offers nothing for it.
    await _rightClickAt(tester, title.topLeft + const Offset(260, 6));
    expect(_panels(tester).single, isNot(contains('Copy selection')));
    expect(_panels(tester).single, contains('Reply'));
    await app.dispose(tester);
  });

  testWidgets('the screen shown when the app can’t start has the menu too', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    final clipboard = _clipboard(tester);
    await tester.pumpWidget(
      StartupFailedApp(reason: 'The data folder is locked.', onQuit: () {}),
    );
    final reason = find.text('The data folder is locked.');
    await _rightClickAt(tester, tester.getCenter(reason));
    await _choose(tester, 'Select all');
    await _rightClickAt(tester, tester.getCenter(reason));
    await _choose(tester, 'Copy');
    expect(clipboard.single, 'The data folder is locked.');
    await tester.pumpWidget(const SizedBox());
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('selectable text offers copy and select all, and stays '
      'selected', (tester) async {
    final clipboard = _clipboard(tester);
    final app = await _app(tester);
    await _open(tester, app, 'design-review');
    await tester.drag(find.byType(MessageList), const Offset(0, -300));
    await _settle(tester);
    final expand = find.byTooltip('Expand');
    if (expand.evaluate().isEmpty) {
      await tester.tap(find.bySemanticsLabel('Expand').first);
    } else {
      await tester.tap(expand.first);
    }
    await _settle(tester);
    final area = find.byType(SelectionArea).last;
    final from = tester.getTopLeft(area) + const Offset(10, 16);
    final drag = await tester.startGesture(from, kind: PointerDeviceKind.mouse);
    await drag.moveTo(from + const Offset(150, 0));
    await drag.up();
    await _settle(tester);

    final selected = _lit(tester, area);
    expect(selected, isNotEmpty);
    await _rightClickAt(tester, from + const Offset(40, 0));
    expect(find.byType(AdaptiveTextSelectionToolbar), findsNothing);
    expect(_panels(tester), [
      ['Copy', 'Select all'],
    ]);
    expect(_lit(tester, area), selected);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
    expect(_lit(tester, area), selected);
    await _rightClickAt(tester, from + const Offset(40, 0));
    await _choose(tester, 'Copy');
    expect(clipboard.single, isNotEmpty);
    expect(_lit(tester, area), selected);
    await app.dispose(tester);
  });
}
