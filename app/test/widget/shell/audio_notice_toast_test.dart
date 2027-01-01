import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/model/network.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/widgets/toast.dart';

import '../../support/app.dart';

// A voice notice's toast draws its button as an icon, so the icon has to
// say what the button does: the server notice turns local voice on, it
// doesn't unmute.

Finder _icon(String label, IconData icon) => find.descendant(
  of: find.byKey(toastActionKey(label)),
  matching: find.byIcon(icon),
);

void main() {
  testWidgets('the server notice shows its own icon, label and action', (
    tester,
  ) async {
    final app = await MockApp.pump(tester);

    // As the server sends it, through the app's own notice handling.
    app.repository.debugNotice(
      app.repository.servers.first.key,
      const ServerNotice(
        key: 'voice.offline',
        title: 'No voice node is online',
        body: 'Nobody can join a call until one connects.',
        action: NoticeAction.turnOnLocalVoice,
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 300));

    expect(
      find.text(
        'No voice node is online. Nobody can join a call until one connects.',
      ),
      findsOneWidget,
    );
    expect(_icon('Turn on local voice', OcIcons.dns), findsOneWidget);
    expect(_icon('Turn on local voice', OcIcons.mic), findsNothing);
    expect(find.byTooltip('Turn on local voice'), findsOneWidget);
    expect(find.bySemanticsLabel('Turn on local voice'), findsOneWidget);

    // Tapping asks the server to turn local voice on.
    final hosting = app.repository.hostingOf(app.repository.servers.first.key)
      ..update({'voice.local': 'false'});
    await tester.tap(find.byKey(toastActionKey('Turn on local voice')));
    await tester.pump(const Duration(seconds: 1));
    expect(hosting.read()['voice.local']!.value, 'true');
    await app.dispose(tester);
  });

  testWidgets('an Unmute notice keeps the microphone', (tester) async {
    final app = await MockApp.pump(tester);

    app.container
        .read(audioNoticeProvider.notifier)
        .show("You're muted", actionLabel: 'Unmute', onAction: () {});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(_icon('Unmute', OcIcons.mic), findsOneWidget);
    expect(find.byTooltip('Unmute'), findsOneWidget);
    await app.dispose(tester);
  });
}
