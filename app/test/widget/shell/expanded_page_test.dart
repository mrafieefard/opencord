import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/features/shell/expanded_page.dart';
import 'package:opencord/features/shell/navigation.dart';
import 'package:opencord/features/shell/shell_keys.dart';

import '../../support/app.dart';
import '../../support/floating_scenes.dart';

/// Whether the voice and user panels of the expanded page are up.
bool _panelsUp(WidgetTester tester) => !tester
    .widget<IgnorePointer>(
      find
          .ancestor(
            of: find.byKey(ShellKeys.me),
            matching: find.byType(IgnorePointer),
          )
          .first,
    )
    .ignoring;

void main() {
  testWidgets('a pane opening or closing raises nothing', (tester) async {
    final app = await MockApp.pump(tester, size: const Size(1280, 800));
    final scene = SceneDriver(tester);
    await playTextPaneClosed(scene);
    app.read(pageExpandedProvider.notifier).toggle();
    // Long enough for the panels to have left.
    await scene.settle(1500);
    expect(_panelsUp(tester), isFalse);

    // The member pane, opened and then closed.
    for (final press in [
      scene.tapPaneButton,
      () => scene.tap('the pane\'s close button', scene.paneClose),
    ]) {
      await press();
      await tester.pump();
      expect(_panelsUp(tester), isFalse);
      await scene.settle(1500);
    }

    await app.dispose(tester);
  });

  testWidgets('leaving the server and coming back raises nothing', (
    tester,
  ) async {
    final app = await MockApp.pump(tester, size: const Size(1280, 800));
    final scene = SceneDriver(tester);
    await playText(scene);
    app.read(pageExpandedProvider.notifier).toggle();
    // Expanding lowers them: they are up as they leave.
    await tester.pump();
    expect(_panelsUp(tester), isTrue);
    await scene.settle(1500);

    final navigation = app.read(navigationProvider.notifier);
    navigation.openHome();
    await scene.settle(1500);
    navigation.openServer('opencord.example:7710');
    await tester.pump();
    expect(_panelsUp(tester), isFalse);

    await app.dispose(tester);
  });
}
