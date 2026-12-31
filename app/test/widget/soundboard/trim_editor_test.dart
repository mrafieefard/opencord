// The upload dialog's time line: the mock opens every file as 48 s, all of it
// shown, with the first 5 s chosen.

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/features/shell/desktop_shell.dart';
import 'package:opencord/features/soundboard/sound_timeline.dart';
import 'package:opencord/features/soundboard/trim_editor.dart';
import 'package:opencord/ui/widgets/oc_dialog.dart';

import '../../support/app.dart';

/// The open editor, and where times are on its time line.
class _Editor {
  _Editor(this.tester, this.app);

  final WidgetTester tester;
  final MockApp app;

  Rect get line => tester.getRect(find.byKey(SoundTimeline.mainKey));

  /// Where [seconds] is while the view is the whole file.
  Offset at(double seconds, {double y = 60}) =>
      Offset(line.left + seconds / 48 * line.width, line.top + y);

  void chosen(String from, String to) => expect(
    find.textContaining('0:$from – 0:$to'),
    findsOneWidget,
    reason: 'chosen',
  );

  Future<void> drag(Offset from, List<Offset> to) async {
    final mouse = await tester.startGesture(
      from,
      kind: PointerDeviceKind.mouse,
    );
    // No frame between the moves: nothing may be lost.
    for (final point in to) {
      await mouse.moveTo(point);
    }
    await mouse.up();
    await tester.pump();
  }

  /// Pinches to half the file about its middle: 12 to 36 s.
  Future<void> pinch() async {
    final pad = TestPointer(9, PointerDeviceKind.trackpad);
    await tester.sendEventToBinding(pad.panZoomStart(at(24)));
    await tester.sendEventToBinding(pad.panZoomUpdate(at(24), scale: 2));
    await tester.sendEventToBinding(pad.panZoomEnd());
    await tester.pump();
  }

  /// Three notches in, about the start.
  Future<void> zoomIn() async {
    final mouse = TestPointer(1, PointerDeviceKind.mouse);
    mouse.hover(at(0));
    for (var i = 0; i < 3; i++) {
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, -53)));
    }
    await tester.pump();
  }

  Future<void> close() async {
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await app.dispose(tester);
  }
}

Future<_Editor> _open(
  WidgetTester tester, {
  Size size = const Size(1280, 860),
}) async {
  final app = await MockApp.pump(tester, size: size);
  final server = app.repository.servers.first.key;
  final draft = await app.repository.openSoundDraft('horn.wav');
  unawaited(
    showOcDialog<void>(
      context: tester.element(find.byType(DesktopShell)),
      builder: (_) => TrimEditor(serverKey: server, draft: draft),
    ),
  );
  await tester.pumpAndSettle();
  return _Editor(tester, app);
}

void main() {
  testWidgets('dragging the selection moves it, exactly', (tester) async {
    final editor = await _open(tester);
    editor.chosen('00.0', '05.0');
    await editor.drag(editor.at(2), [editor.at(3), editor.at(5), editor.at(9)]);
    editor.chosen('07.0', '12.0');
    // All of the file is there to reach.
    await editor.drag(editor.at(40), [editor.at(43)]);
    editor.chosen('40.0', '43.0');
    await editor.close();
  });

  testWidgets('an edge stops at its limit and the other stays', (tester) async {
    final editor = await _open(tester);
    final beside = const Offset(5, 0);
    await editor.drag(editor.at(5) + beside, [editor.at(14) + beside]);
    editor.chosen('00.0', '05.0');
    await editor.drag(editor.at(5) + beside, [editor.at(3) + beside]);
    editor.chosen('00.0', '03.0');
    await editor.drag(editor.at(0) - Offset(-1, 0), [
      editor.at(1) + const Offset(1, 0),
    ]);
    editor.chosen('01.0', '03.0');
    await editor.close();
  });

  testWidgets('dragging elsewhere selects anew, a click moves', (tester) async {
    final editor = await _open(tester);
    await editor.drag(editor.at(10), [editor.at(13)]);
    editor.chosen('10.0', '13.0');
    await editor.drag(editor.at(16), []);
    editor.chosen('16.0', '19.0');
    await editor.close();
  });

  testWidgets('the wheel zooms about the pointer', (tester) async {
    final editor = await _open(tester);
    await editor.zoomIn();
    // 48 s across the line became 48 / 1.25³: the same drag is less time.
    await editor.drag(editor.at(4.8), [editor.at(14.4)]);
    editor.chosen('04.9', '09.9');
    await editor.close();
  });

  testWidgets('a little scrolling zooms a little', (tester) async {
    final editor = await _open(tester);
    final mouse = TestPointer(1, PointerDeviceKind.mouse);
    mouse.hover(editor.at(0));
    // One notch in ten events, as a fine wheel sends it.
    for (var i = 0; i < 10; i++) {
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, -5.3)));
    }
    await tester.pump();
    // 48 s became 38.4 s: a third of the line is 12.8 s.
    await editor.drag(editor.at(2), [editor.at(18)]);
    editor.chosen('12.8', '17.8');
    await editor.close();
  });

  testWidgets('a touchpad swipe moves along the file', (tester) async {
    final editor = await _open(tester);
    await editor.pinch();
    final pad = TestPointer(1, PointerDeviceKind.trackpad);
    final at = editor.at(24);
    await tester.sendEventToBinding(pad.panZoomStart(at));
    // Fingers to the left, half the line: 12 s later in the file.
    final pan = Offset(-editor.line.width / 2, 0);
    await tester.sendEventToBinding(pad.panZoomUpdate(at, pan: pan));
    await tester.sendEventToBinding(pad.panZoomEnd());
    await tester.pump();
    // The view is 24 to 48 s.
    await editor.drag(editor.at(24), []);
    editor.chosen('36.0', '41.0');
    await editor.close();
  });

  testWidgets('a swipe on the time line leaves the dialog still', (
    tester,
  ) async {
    final editor = await _open(tester, size: const Size(1280, 440));
    final before = editor.line.top;
    final at = editor.line.topCenter + const Offset(0, 40);
    // A real gesture, so that the dialog's scrolling competes for it.
    final swipe = await tester.createGesture(kind: PointerDeviceKind.trackpad);
    await swipe.panZoomStart(at);
    for (var i = 1; i <= 5; i++) {
      await swipe.panZoomUpdate(at, pan: Offset(0, -20.0 * i));
    }
    await swipe.panZoomEnd();
    await tester.pumpAndSettle();
    expect(editor.line.top, before);
    await editor.close();
  });

  testWidgets('the handle at the start of the file is grabbed', (tester) async {
    final editor = await _open(tester);
    // Drawn inside the part, there being no room before it.
    await editor.drag(editor.at(0) + const Offset(8, 0), [
      editor.at(2) + const Offset(8, 0),
    ]);
    editor.chosen('02.0', '05.0');
    await editor.close();
  });

  testWidgets('closing while a play starts leaves nothing playing', (
    tester,
  ) async {
    final editor = await _open(tester);
    await tester.tap(find.text('Play'));
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(editor.app.repository.soundsPreviewed.last, 'stop');
    await editor.app.dispose(tester);
  });

  testWidgets('a drag past the end scrolls along the file', (tester) async {
    final editor = await _open(tester);
    await editor.zoomIn();
    final mouse = await tester.startGesture(
      editor.at(2),
      kind: PointerDeviceKind.mouse,
    );
    await mouse.moveTo(editor.at(48) + const Offset(60, 0));
    for (var i = 0; i < 120; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await mouse.up();
    await tester.pump();
    editor.chosen('43.0', '48.0');
    await editor.close();
  });

  testWidgets('the ruler moves along the file', (tester) async {
    final editor = await _open(tester);
    await editor.pinch();
    await editor.drag(editor.at(24, y: 8), [editor.at(0, y: 8)]);
    await editor.drag(editor.at(24), []);
    editor.chosen('36.0', '41.0');
    await editor.close();
  });

  testWidgets('Space plays and stops, and a change stops', (tester) async {
    final editor = await _open(tester);
    final played = editor.app.repository.soundsPreviewed;
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Stop'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(find.text('Play'), findsOneWidget);
    expect(played, ['draft:1', 'stop']);

    await tester.tap(find.text('Play'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    editor.chosen('00.1', '05.1');
    expect(find.text('Play'), findsOneWidget);
    expect(played.last, 'stop');

    // Played to its end, it rests.
    await tester.tap(find.text('Play'));
    await tester.pumpAndSettle();
    expect(find.text('Play'), findsOneWidget);
    await editor.close();
  });
}
