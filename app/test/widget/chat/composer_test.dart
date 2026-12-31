import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/model/message.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/features/chat/composer.dart';
import 'package:opencord/features/chat/composer_state.dart';
import 'package:opencord/features/chat/message_item.dart';
import 'package:opencord/features/chat/popup/composer_popup.dart';
import 'package:opencord/features/shell/desktop_shell.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/features/shell/shell_keys.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/widgets/oc_icon_button.dart';
import 'package:opencord/ui/widgets/toast.dart';

import '../../support/app.dart';
import '../../support/fake_view.dart';

const _server = 'opencord.example:7710';
const _priya = 1005;

Future<void> _pumpFor(WidgetTester tester, Duration total) async {
  const step = Duration(milliseconds: 50);
  for (var waited = Duration.zero; waited < total; waited += step) {
    await tester.pump(step);
  }
}

int _channelId(MockApp app, String name, {String server = _server}) => app
    .read(serverProvider(server))
    .data!
    .channels
    .values
    .firstWhere((channel) => channel.name == name)
    .id;

Future<ChannelRef> _open(
  WidgetTester tester,
  MockApp app,
  String name, {
  String server = _server,
}) async {
  final id = _channelId(app, name, server: server);
  app.read(navigationProvider.notifier).openChannel(server, id);
  await _pumpFor(tester, const Duration(milliseconds: 300));
  return (server: server, channel: id);
}

Finder get _input => find.descendant(
  of: find.byType(Composer),
  matching: find.byType(TextField),
);

String _text(WidgetTester tester) =>
    tester.widget<TextField>(_input).controller!.text;

Future<void> _type(WidgetTester tester, String text) async {
  await tester.enterText(_input, text);
  await tester.pump();
}

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pump();
}

List<Message> _messages(MockApp app, ChannelRef channel) =>
    app.read(channelMessagesProvider(channel)).all;

Finder _button(String tooltip) => find.byWidgetPredicate(
  (widget) => widget is OcIconButton && widget.tooltip == tooltip,
);

void main() {
  testWidgets('Enter sends; the composer empties and the message shows', (
    tester,
  ) async {
    final app = await MockApp.pump(tester);
    final general = await _open(tester, app, 'general');
    expect(find.text('Message #general'), findsOneWidget);
    expect(_button('Voice message'), findsOneWidget);

    await _type(tester, 'Hello from the composer');
    expect(_button('Send'), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.enter);
    await _pumpFor(tester, const Duration(milliseconds: 600));

    expect(_text(tester), isEmpty);
    expect(_messages(app, general).last.content, 'Hello from the composer');
    expect(_messages(app, general).last.sendState, SendState.sent);
    await app.dispose(tester);
  });

  testWidgets('the input turns right-to-left with a Persian first letter, '
      'as on Telegram', (tester) async {
    final app = await MockApp.pump(tester);
    await _open(tester, app, 'general');
    TextDirection? direction() =>
        tester.widget<TextField>(_input).textDirection;

    expect(direction(), isNull);
    await _type(tester, '12 سلام دنیا');
    expect(direction(), TextDirection.rtl);
    await _type(tester, 'hello سلام');
    expect(direction(), TextDirection.ltr);
    await _type(tester, '');
    expect(direction(), isNull);
    await app.dispose(tester);
  });

  testWidgets('a_toast_sits_above_the_composer_float', (tester) async {
    final app = await MockApp.pump(tester);
    await _open(tester, app, 'general');
    showOcToast(tester.element(find.byType(Composer)), 'Copied');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    final float = tester.getRect(find.byKey(ShellKeys.composer));
    final pill = tester.getRect(find.byKey(const Key('toast-pill')));
    final close = tester.getRect(find.byKey(const Key('toast-close')));
    expect(pill.bottom, float.top - toastGap);
    expect((close.left + pill.right) / 2, closeTo(float.center.dx, 0.5));
    await _pumpFor(tester, const Duration(seconds: 3));
    await app.dispose(tester);
  });

  testWidgets('every_page_shows_toasts_at_the_same_height', (tester) async {
    final app = await MockApp.pump(tester);

    /// Where the toast shows, from the window's bottom, and how far its
    /// middle is from the main panel's.
    Future<(double, double)> toastOn(void Function() go) async {
      go();
      await _pumpFor(tester, const Duration(milliseconds: 300));
      showOcToast(tester.element(find.byType(DesktopShell)), 'Copied');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      final close = tester.getRect(find.byKey(const Key('toast-close')));
      final pill = tester.getRect(find.byKey(const Key('toast-pill')));
      final main = tester.getRect(find.byKey(ShellKeys.main));
      await _pumpFor(tester, const Duration(seconds: 3));
      final toast = close.expandToInclude(pill);
      return (900 - toast.bottom, toast.center.dx - main.center.dx);
    }

    final text = await toastOn(
      () => app
          .read(navigationProvider.notifier)
          .openChannel(_server, _channelId(app, 'general')),
    );
    final voice = await toastOn(
      () => app
          .read(navigationProvider.notifier)
          .openChannel(_server, _channelId(app, 'General')),
    );
    final home = await toastOn(
      () => app.read(navigationProvider.notifier).openHome(),
    );

    expect(find.byType(Composer), findsNothing);
    expect(text.$2, closeTo(0, 0.5));
    expect(voice, text);
    expect(home, text);
    await app.dispose(tester);
  });

  testWidgets('the input fills the width, with its buttons in the bar', (
    tester,
  ) async {
    final app = await MockApp.pump(tester);
    await _open(tester, app, 'general');
    final bar = tester.getRect(find.byType(Composer));
    final input = tester.getRect(_input);
    final attach = tester.getRect(
      find.byWidgetPredicate(
        (widget) =>
            widget is OcIconButton && widget.tooltip.startsWith('Attach files'),
      ),
    );
    final emoji = tester.getRect(_button('Emoji'));
    expect(attach.right, lessThanOrEqualTo(input.left));
    expect(emoji.left, greaterThanOrEqualTo(input.right));
    // Edge to edge: only the buttons and a small inset beside the field.
    expect(input.width, greaterThan(bar.width - 4 * OcSize.hitDefault - 40));
    await app.dispose(tester);
  });

  testWidgets('a reply shows above the input and is sent as a reply', (
    tester,
  ) async {
    final app = await MockApp.pump(tester);
    final general = await _open(tester, app, 'general');
    final original = _messages(
      app,
      general,
    ).lastWhere((m) => m.authorId == _priya);
    app.read(composerProvider(general).notifier).reply(original);
    await tester.pump();
    expect(find.text('Reply to Priya Shah'), findsOneWidget);

    await _type(tester, 'Sure');
    await _press(tester, LogicalKeyboardKey.enter);
    await _pumpFor(tester, const Duration(milliseconds: 600));

    expect(find.text('Reply to Priya Shah'), findsNothing);
    expect(_messages(app, general).last.replyToId, original.id);
    await app.dispose(tester);
  });

  testWidgets('Escape cancels the reply and keeps the text', (tester) async {
    final app = await MockApp.pump(tester);
    final general = await _open(tester, app, 'general');
    app
        .read(composerProvider(general).notifier)
        .reply(_messages(app, general).first);
    await _type(tester, 'half');

    await _press(tester, LogicalKeyboardKey.escape);

    expect(app.read(composerProvider(general)).replyTo, isNull);
    expect(_text(tester), 'half');
    await app.dispose(tester);
  });

  testWidgets('↑ in an empty composer edits your last message', (tester) async {
    final app = await MockApp.pump(tester);
    final general = await _open(tester, app, 'general');
    final mine = _messages(app, general).lastWhere((m) => m.authorId == 1000);
    await tester.tap(_input);
    await tester.pump();

    await _press(tester, LogicalKeyboardKey.arrowUp);
    expect(find.text('Edit message'), findsOneWidget);
    expect(_text(tester), isNotEmpty);
    expect(_text(tester), isNot(contains('<@')));

    await _type(tester, 'Edited by hand');
    await _press(tester, LogicalKeyboardKey.enter);
    await _pumpFor(tester, const Duration(milliseconds: 600));

    final edited = _messages(app, general).firstWhere((m) => m.id == mine.id);
    expect(edited.content, 'Edited by hand');
    expect(edited.edited, isTrue);
    expect(_text(tester), isEmpty);
    await app.dispose(tester);
  });

  testWidgets('an edit that fails keeps what was written, still editing', (
    tester,
  ) async {
    final app = await MockApp.pump(tester);
    await _open(tester, app, 'general');
    await tester.tap(_input);
    await tester.pump();
    await _press(tester, LogicalKeyboardKey.arrowUp);
    app.repository.debugRateLimit(const Duration(seconds: 5));

    await _type(tester, 'Edited by hand');
    await _press(tester, LogicalKeyboardKey.enter);
    await _pumpFor(tester, const Duration(milliseconds: 600));

    expect(find.text('Edit message'), findsOneWidget);
    expect(_text(tester), 'Edited by hand');
    await _pumpFor(tester, const Duration(seconds: 5));
    await app.dispose(tester);
  });

  testWidgets('@ suggests members and sends the pick as a mention', (
    tester,
  ) async {
    final app = await MockApp.pump(tester);
    final general = await _open(tester, app, 'general');

    await _type(tester, 'hey @Pri');
    expect(find.byType(ComposerPopup), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(ComposerPopup),
        matching: find.text('Priya Shah'),
      ),
      findsOneWidget,
    );
    await _press(tester, LogicalKeyboardKey.enter);
    expect(_text(tester), 'hey @Priya Shah ');
    expect(find.byType(ComposerPopup), findsNothing);

    await _type(tester, '${_text(tester)}thanks');
    await _press(tester, LogicalKeyboardKey.enter);
    await _pumpFor(tester, const Duration(milliseconds: 600));

    expect(_messages(app, general).last.content, 'hey <@$_priya> thanks');
    await app.dispose(tester);
  });

  testWidgets(': suggests emoji; Tab picks; Escape closes', (tester) async {
    final app = await MockApp.pump(tester);
    await _open(tester, app, 'general');

    await _type(tester, 'party :tada');
    await _press(tester, LogicalKeyboardKey.tab);
    expect(_text(tester), 'party 🎉 ');

    await _type(tester, 'more :fir');
    expect(find.byType(ComposerPopup), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.escape);
    expect(find.byType(ComposerPopup), findsNothing);
    expect(_text(tester), 'more :fir');
    await app.dispose(tester);
  });

  testWidgets('each channel keeps its own draft', (tester) async {
    final app = await MockApp.pump(tester);
    await _open(tester, app, 'general');
    await _type(tester, 'unfinished thought');

    await _open(tester, app, 'help');
    expect(_text(tester), isEmpty);
    await _open(tester, app, 'general');

    expect(_text(tester), 'unfinished thought');
    await app.dispose(tester);
  });

  testWidgets('without permission the composer says so', (tester) async {
    final app = await MockApp.pump(tester);
    const berlin = 'rust-berlin.example:7710';
    app.read(navigationProvider.notifier).openServer(berlin);
    await _pumpFor(tester, const Duration(milliseconds: 300));
    await _open(tester, app, 'announcements', server: berlin);

    expect(
      find.text('You do not have permission to send messages in this channel.'),
      findsOneWidget,
    );
    expect(_input, findsNothing);
    await app.dispose(tester);
  });

  testWidgets('a rate limit shows a countdown until sending works again', (
    tester,
  ) async {
    final app = await MockApp.pump(tester);
    await _open(tester, app, 'general');
    app.repository.debugRateLimit(const Duration(seconds: 5));

    await _type(tester, 'too fast');
    await _press(tester, LogicalKeyboardKey.enter);
    await _pumpFor(tester, const Duration(milliseconds: 600));

    final countdown = find.textContaining(RegExp(r'^\d+ s$'));
    expect(countdown, findsOneWidget);
    final first = tester.widget<Text>(countdown).data;
    await _pumpFor(tester, const Duration(seconds: 2));
    // It counts down.
    expect(tester.widget<Text>(countdown).data, isNot(first));
    await _pumpFor(tester, const Duration(seconds: 3));
    expect(countdown, findsNothing);
    await app.dispose(tester);
  });

  testWidgets('typing tells others at most every eight seconds', (
    tester,
  ) async {
    final app = await MockApp.pump(tester);
    await _open(tester, app, 'general');
    final before = app.repository.typingSignals;

    await _type(tester, 'h');
    await _type(tester, 'he');
    await _type(tester, 'hey');
    expect(app.repository.typingSignals, before + 1);

    await _pumpFor(tester, const Duration(seconds: 9));
    await _type(tester, 'hey!');
    expect(app.repository.typingSignals, before + 2);
    await app.dispose(tester);
  });

  testWidgets('typing anywhere goes to the composer', (tester) async {
    final app = await MockApp.pump(tester);
    await _open(tester, app, 'general');
    Focus.of(
      tester.element(
        find
            .descendant(
              of: find.byType(MessageItem).first,
              matching: find.byType(Listener),
            )
            .first,
      ),
    ).requestFocus();
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.keyH);
    await tester.pump();

    expect(_text(tester), 'h');
    final field = tester.widget<TextField>(_input);
    expect(field.focusNode!.hasFocus, isTrue);
    await app.dispose(tester);
  });

  // The media viewer's window types into itself: its Esc still closes it.
  testWidgets('typing_in_another_window_stays_there', (tester) async {
    final otherFocus = FocusNode();
    addTearDown(otherFocus.dispose);
    final app = await MockApp.pump(
      tester,
      otherView: (
        FakeFlutterView(
          2,
          display: tester.view.display,
          platformDispatcher: tester.platformDispatcher,
        ),
        MaterialApp(
          home: Focus(focusNode: otherFocus, child: const SizedBox()),
        ),
      ),
    );
    await _open(tester, app, 'general');
    otherFocus.requestFocus();
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.keyH);
    await tester.pump();

    expect(_text(tester), '');
    expect(otherFocus.hasPrimaryFocus, isTrue);
    await app.dispose(tester);
  });

  testWidgets('enter_inside_an_open_fence_adds_a_line', (tester) async {
    final app = await MockApp.pump(tester);
    final general = await _open(tester, app, 'general');
    final initialCount = _messages(app, general).length;

    await _type(tester, '```py ');
    expect(_button('Send'), findsOneWidget);

    // Enter inside open fence inserts a line and sends nothing
    await _press(tester, LogicalKeyboardKey.enter);
    await _pumpFor(tester, const Duration(milliseconds: 300));
    expect(_messages(app, general).length, initialCount);

    // Continue typing code and closing fence
    await _type(tester, '${_text(tester)}x = 1\n```');
    // After closing fence, Enter sends
    await _press(tester, LogicalKeyboardKey.enter);
    await _pumpFor(tester, const Duration(milliseconds: 600));

    expect(_messages(app, general).length, initialCount + 1);
    expect(_messages(app, general).last.content, '```py \nx = 1\n```');
    await app.dispose(tester);
  });

  testWidgets('the_cursor_decides', (tester) async {
    final app = await MockApp.pump(tester);
    final general = await _open(tester, app, 'general');
    final initialCount = _messages(app, general).length;

    // Focus input and set cursor before the opening fence
    await _type(tester, 'temp');
    final controller = tester.widget<TextField>(_input).controller!;
    controller.value = const TextEditingValue(
      text: '```py\ncode\n```',
      selection: TextSelection.collapsed(offset: 0),
    );
    await tester.pump();

    await _press(tester, LogicalKeyboardKey.enter);
    await _pumpFor(tester, const Duration(milliseconds: 600));

    expect(_messages(app, general).length, initialCount + 1);
    expect(_messages(app, general).last.content, '```py\ncode\n```');
    await app.dispose(tester);
  });

  testWidgets('a_suggestion_still_takes_enter_first', (tester) async {
    final app = await MockApp.pump(tester);
    await _open(tester, app, 'general');

    await _type(tester, '```py\n@Pri');
    expect(find.byType(ComposerPopup), findsOneWidget);

    await _press(tester, LogicalKeyboardKey.enter);
    expect(_text(tester), '```py\n@Priya Shah ');
    expect(find.byType(ComposerPopup), findsNothing);
    await app.dispose(tester);
  });

  testWidgets('shift_enter_is_unchanged', (tester) async {
    final app = await MockApp.pump(tester);
    final general = await _open(tester, app, 'general');
    final initialCount = _messages(app, general).length;

    await _type(tester, 'hello');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();

    expect(_messages(app, general).length, initialCount);
    await app.dispose(tester);
  });

  testWidgets('the_send_button_sends_an_open_fence_as_it_is', (tester) async {
    final app = await MockApp.pump(tester);
    final general = await _open(tester, app, 'general');
    final initialCount = _messages(app, general).length;

    await _type(tester, '```py\nunclosed');
    expect(_button('Send'), findsOneWidget);

    await tester.tap(_button('Send'));
    await _pumpFor(tester, const Duration(milliseconds: 600));

    expect(_messages(app, general).length, initialCount + 1);
    expect(_messages(app, general).last.content, '```py\nunclosed');
    await app.dispose(tester);
  });
}
