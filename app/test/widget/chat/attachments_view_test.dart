import 'package:flutter/gestures.dart';
import 'dart:convert';
import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/mock/mock_repository.dart';
import 'package:opencord/core/model/attachment.dart';
import 'package:opencord/core/model/message.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/features/chat/attachments/attachment_bytes.dart';
import 'package:opencord/features/chat/attachments/attachment_view.dart';
import 'package:opencord/features/chat/attachments/file_card.dart';
import 'package:opencord/features/chat/attachments/numbered_text.dart';
import 'package:opencord/features/chat/attachments/text_preview_dialog.dart';
import 'package:opencord/features/chat/attachments/text_snippet.dart';
import 'package:opencord/features/chat/attachments/image_grid.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_syntax_colors.dart';
import 'package:opencord/ui/theme/oc_theme.dart';

Message _msg(List<Attachment> attachments) => Message(
  id: 1,
  channelId: 10,
  authorId: 100,
  content: '',
  createdAt: DateTime(2026, 1, 1),
  attachments: attachments,
);

void main() {
  testWidgets('one_image_reserves_its_box_before_loading', (tester) async {
    final completer = Completer<Uint8List>();
    final attachment = const Attachment(
      id: 10,
      filename: 'wide.png',
      contentType: 'image/png',
      sizeBytes: 50000,
      kind: AttachmentKind.image,
      width: 1600,
      height: 900,
      hasThumbnail: true,
      thumbnailWidth: 800,
      thumbnailHeight: 450,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          attachmentBytesProvider.overrideWith((ref, arg) => completer.future),
        ],
        child: MaterialApp(
          theme: buildTheme(OcColors.dark),
          home: Scaffold(
            body: AttachmentsView(
              serverKey: 'server.example:7710',
              message: _msg([attachment]),
            ),
          ),
        ),
      ),
    );

    // Box size is 400x225 BEFORE the future completes
    final gridFinder = find.byType(ImageGrid);
    expect(gridFinder, findsOneWidget);
    final size = tester.getSize(gridFinder);
    expect(size.width, 400.0);
    expect(size.height, 225.0);

    // Completer finishes
    completer.complete(Uint8List(0));
    await tester.pump();
  });

  testWidgets('four_plus_images_show_the_counter', (tester) async {
    final attachments = [
      for (var i = 1; i <= 6; i++)
        Attachment(
          id: i,
          filename: 'photo_$i.png',
          contentType: 'image/png',
          sizeBytes: 10000,
          kind: AttachmentKind.image,
          width: 800,
          height: 600,
          hasThumbnail: true,
        ),
    ];

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          attachmentBytesProvider.overrideWith(
            (ref, arg) async => Uint8List(0),
          ),
        ],
        child: MaterialApp(
          theme: buildTheme(OcColors.dark),
          home: Scaffold(
            body: AttachmentsView(
              serverKey: 'server.example:7710',
              message: _msg(attachments),
            ),
          ),
        ),
      ),
    );

    await tester.pump();

    // 6 images -> 4th cell shows +2
    expect(find.text('+2'), findsOneWidget);
  });

  testWidgets('file_card_shows_the_start_of_small_text_only', (tester) async {
    final smallText = const Attachment(
      id: 1,
      filename: 'readme.txt',
      contentType: 'text/plain',
      sizeBytes: 100 * 1024, // 100 KiB <= 256 KiB
      kind: AttachmentKind.file,
    );
    final largeText = const Attachment(
      id: 2,
      filename: 'huge.txt',
      contentType: 'text/plain',
      sizeBytes: 300 * 1024, // 300 KiB > 256 KiB
      kind: AttachmentKind.file,
    );
    final binaryFile = const Attachment(
      id: 3,
      filename: 'archive.zip',
      contentType: 'application/zip',
      sizeBytes: 50 * 1024,
      kind: AttachmentKind.file,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          // The cards watch download progress, which comes from it.
          repositoryProvider.overrideWithValue(
            MockRepository(random: Random(1), simulateLife: false),
          ),
        ],
        child: MaterialApp(
          theme: buildTheme(OcColors.dark),
          home: Scaffold(
            body: Column(
              children: [
                FileCard(serverKey: 'server', attachment: smallText),
                FileCard(serverKey: 'server', attachment: largeText),
                FileCard(serverKey: 'server', attachment: binaryFile),
              ],
            ),
          ),
        ),
      ),
    );

    // The mock answers after a moment.
    await tester.pump(const Duration(milliseconds: 200));

    // Only smallText shows its start, with Expand under it
    expect(find.byType(TextSnippet), findsOneWidget);
    expect(find.byTooltip('Expand'), findsOneWidget);
    // All 3 get a Download button, the text one as an icon beside Expand
    expect(find.text('Download'), findsNWidgets(2));
    expect(find.byTooltip('Download'), findsOneWidget);
    expect(
      tester.getCenter(find.byTooltip('Download')).dx,
      lessThan(tester.getCenter(find.byTooltip('Expand')).dx),
    );
    // Its name is between its text and its buttons.
    expect(
      tester.getBottomLeft(find.text('readme.txt')).dy,
      lessThan(tester.getTopLeft(find.byTooltip('Expand')).dy),
    );
  });

  testWidgets('a long preview scrolls, and its text can be selected', (
    tester,
  ) async {
    String? selected;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [repositoryProvider.overrideWithValue(_LongFile())],
        child: MaterialApp(
          theme: buildTheme(OcColors.dark),
          home: Scaffold(
            body: Center(
              child: FileCard(
                serverKey: 'server',
                attachment: const Attachment(
                  id: 1,
                  filename: 'long.txt',
                  contentType: 'text/plain',
                  sizeBytes: 1000,
                  kind: AttachmentKind.file,
                ),
                onSelectionChanged: (value) => selected = value,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final scrollable = tester.state<ScrollableState>(
      find.descendant(
        of: find.byType(TextSnippet),
        matching: find.byType(Scrollable),
      ),
    );
    final box = tester.getRect(
      find.descendant(
        of: find.byType(TextSnippet),
        matching: find.byType(SingleChildScrollView),
      ),
    );

    final drag = await tester.startGesture(
      box.topLeft + const Offset(1, 4),
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveTo(box.topLeft + const Offset(300, 30));
    await drag.up();
    await tester.pump();
    expect(selected, startsWith('line 0'));

    expect(scrollable.position.pixels, 0);
    final wheel = TestPointer(9, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(wheel.hover(box.center));
    await tester.sendEventToBinding(wheel.scroll(const Offset(0, 100)));
    await tester.pump();
    expect(scrollable.position.pixels, greaterThan(0));
  });

  testWidgets('Expand opens the text over a bar with the name, the size, '
      'Download and Close', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [repositoryProvider.overrideWithValue(_LongFile())],
        child: MaterialApp(
          theme: buildTheme(OcColors.dark),
          home: const Scaffold(
            body: FileCard(
              serverKey: 'server',
              attachment: Attachment(
                id: 1,
                filename: 'long.txt',
                contentType: 'text/plain',
                sizeBytes: 1000,
                kind: AttachmentKind.file,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Expand'));
    await tester.pumpAndSettle();

    final dialog = find.byType(TextPreviewDialog);
    Finder within(Finder finder) =>
        find.descendant(of: dialog, matching: finder);
    final text = tester.getRect(within(find.byType(NumberedText)));
    final icon = tester.getRect(within(find.byIcon(OcIcons.article)));
    final name = tester.getRect(within(find.text('long.txt')));
    expect(within(find.text('40 lines · 1000 B')), findsOneWidget);
    expect(name.top, greaterThan(text.top));
    expect(icon.left, text.left);

    // The × is out of sight until the pointer nears its corner.
    final close = within(find.byTooltip('Close'));
    double opacity() => tester
        .widget<AnimatedOpacity>(
          find
              .ancestor(of: close, matching: find.byType(AnimatedOpacity))
              .first,
        )
        .opacity;
    expect(opacity(), 0);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(close) + const Offset(-50, 30));
    await tester.pumpAndSettle();
    expect(opacity(), 1);
    await mouse.moveTo(text.centerLeft + const Offset(20, 0));
    await tester.pumpAndSettle();
    expect(opacity(), 0);
    await mouse.moveTo(tester.getCenter(close));
    await tester.pumpAndSettle();
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);
  });

  testWidgets('the menu turns wrapping off and copies the whole file', (
    tester,
  ) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final content = 'x = "${'long ' * 80}"\n\tdef f():\n';
    await _openPreview(tester, 'long.py', content);

    Finder sideways() => find.descendant(
      of: find.byType(NumberedText),
      matching: find.byWidgetPredicate(
        (w) =>
            w is SingleChildScrollView && w.scrollDirection == Axis.horizontal,
      ),
    );
    final gutter = find
        .descendant(of: find.byType(NumberedText), matching: find.byType(Text))
        .first;
    Future<void> choose(String label) async {
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    // The long line wraps to begin with.
    expect(sideways(), findsNothing);
    expect(tester.widget<Text>(gutter).data, startsWith('1\n\n'));

    await choose('Wrap text');
    expect(sideways(), findsOneWidget);
    expect(tester.widget<Text>(gutter).data, '1\n2');
    final left = tester.getTopLeft(gutter);
    await tester.drag(
      sideways(),
      const Offset(-200, 0),
      kind: PointerDeviceKind.touch,
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .state<ScrollableState>(
            find.descendant(of: sideways(), matching: find.byType(Scrollable)),
          )
          .position
          .pixels,
      greaterThan(0),
    );
    expect(tester.getTopLeft(gutter), left);

    await choose('Copy all');
    // As the file is, tabs and all.
    expect(copied, content);
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('text that runs sideways can still be selected and copied', (
    tester,
  ) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await _openPreview(tester, 'a.txt', 'first line\nsecond line\n');
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Wrap text'));
    await tester.pumpAndSettle();

    final text = tester.getRect(
      find.descendant(
        of: find.byType(NumberedText),
        matching: find.byWidgetPredicate(
          (w) =>
              w is SingleChildScrollView &&
              w.scrollDirection == Axis.horizontal,
        ),
      ),
    );
    final drag = await tester.startGesture(
      text.topLeft + const Offset(1, 4),
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveTo(text.bottomLeft + const Offset(300, -4));
    await drag.up();
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();

    expect(copied, 'first line\nsecond line');
  });

  testWidgets('code is in colour, in the card and the dialog; text is not', (
    tester,
  ) async {
    Set<Color> colorsIn(Finder finder) {
      final found = <Color>{};
      for (final text in tester.widgetList<Text>(
        find.descendant(of: finder, matching: find.byType(Text)),
      )) {
        text.textSpan?.visitChildren((span) {
          if (span.style?.color case final color?) found.add(color);
          return true;
        });
      }
      return found;
    }

    await _openPreview(tester, 'a.py', 'def f():\n    return "a"\n');
    for (final shown in [TextSnippet, NumberedText]) {
      expect(
        colorsIn(find.byType(shown)),
        containsAll([SyntaxColors.dark.keyword, SyntaxColors.dark.string]),
        reason: '$shown',
      );
    }

    await tester.pumpWidget(const SizedBox());
    await _openPreview(tester, 'a.txt', 'def f():\n    return "a"\n');
    expect(
      colorsIn(find.byType(NumberedText)),
      isNot(contains(SyntaxColors.dark.keyword)),
    );
  });

  testWidgets('a long file gets its colours from another isolate', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await _openPreview(tester, 'big.py', 'def f():\n    pass\n' * 3000);
      bool colored() =>
          tester.widget<NumberedText>(find.byType(NumberedText)).colored !=
          null;
      for (var i = 0; i < 100 && !colored(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await tester.pump();
      }
      expect(colored(), isTrue);
    });
  });

  testWidgets('a line number stays with the first row of a wrapped line', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(OcColors.dark),
        home: const Scaffold(
          body: SizedBox(
            width: 200,
            child: NumberedText(
              text:
                  'one\n\n'
                  'three is long enough to wrap onto more than one row here\n'
                  'four',
            ),
          ),
        ),
      ),
    );

    final texts = find.descendant(
      of: find.byType(NumberedText),
      matching: find.byType(Text),
    );
    final numbers = tester.widget<Text>(texts.first).data!.split('\n');
    // A blank under 3 for each further row of its line.
    expect(numbers.where((n) => n.isNotEmpty), ['1', '2', '3', '4']);
    expect(numbers.length, greaterThan(4));
    expect(numbers.sublist(0, 3), ['1', '2', '3']);
    expect(numbers.last, '4');
    expect(
      tester.getSize(texts.first).height,
      tester.getSize(texts.last).height,
    );
  });

  test('a preview holds the whole of a short file, and the whole lines of a '
      'long one', () {
    final short = previewText(utf8.encode('a\n\tb\r\nc\n\n'));
    expect(short, (text: 'a\n    b\nc', isCut: false));
    expect(previewText(Uint8List(0)), (text: '', isCut: false));

    final long = previewText(utf8.encode('0123456789abcde\n' * 4000));
    expect(long.isCut, isTrue);
    expect(long.text, endsWith('0123456789abcde'));
    expect(long.text.length, lessThan(snippetMaxBytes));
  });
}

class _LongFile extends MockRepository {
  _LongFile() : super(random: Random(1), simulateLife: false);

  @override
  Future<Uint8List> attachmentBytes(
    String serverKey,
    int attachmentId, {
    bool thumbnail = false,
  }) async => utf8.encode(List.generate(40, (i) => 'line $i').join('\n'));
}

/// A card for [filename] holding [content], with its dialog open over it.
Future<void> _openPreview(
  WidgetTester tester,
  String filename,
  String content,
) async {
  await tester.pumpWidget(
    ProviderScope(
      key: UniqueKey(),
      overrides: [repositoryProvider.overrideWithValue(_File(content))],
      child: MaterialApp(
        theme: buildTheme(OcColors.dark),
        home: Scaffold(
          body: FileCard(
            serverKey: 'server',
            attachment: Attachment(
              id: 1,
              filename: filename,
              contentType: 'application/octet-stream',
              sizeBytes: content.length,
              kind: AttachmentKind.file,
            ),
          ),
        ),
      ),
    ),
  );
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  await tester.tap(find.byTooltip('Expand'));
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

class _File extends MockRepository {
  _File(this.content) : super(random: Random(1), simulateLife: false);

  final String content;

  @override
  Future<Uint8List> attachmentBytes(
    String serverKey,
    int attachmentId, {
    bool thumbnail = false,
  }) async => utf8.encode(content);
}
