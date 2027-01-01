// The activity picker's designs side by side, drawn from the widgets with a
// realistic list. Skipped unless OPENCORD_REVIEW names a folder:
//
//   flutter test --dart-define=OPENCORD_REVIEW=<folder> \
//     test/showcase/activity_picker_review_test.dart
//
// Writes picker_<design>_<count>_<theme>.png.
import 'dart:io';
import 'dart:ui' show ImageByteFormat;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/model/plugins.dart';
import 'package:opencord/features/plugins/activity_picker_cards.dart';
import 'package:opencord/features/plugins/activity_picker_parts.dart';
import 'package:opencord/features/plugins/activity_picker_rows.dart';
import 'package:opencord/features/plugins/activity_picker_spotlight.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_theme.dart';
import 'package:opencord/ui/widgets/oc_dialog.dart';

const _out = String.fromEnvironment('OPENCORD_REVIEW');
const _server = 'opencord.example:7710';

const _all = [
  PluginActivity(
    pluginId: 'cards',
    activityKey: 'poker',
    name: 'Poker night',
    description: 'Texas hold\'em for up to eight people in the call.',
    pluginName: 'Cards',
  ),
  PluginActivity(
    pluginId: 'cards',
    activityKey: 'uno',
    name: 'Uno',
    description: 'Match colors and numbers; first to empty their hand wins.',
    pluginName: 'Cards',
  ),
  PluginActivity(
    pluginId: 'draw',
    activityKey: 'paint',
    name: 'Paint',
    description: 'A shared canvas.',
    pluginName: 'Draw',
  ),
  PluginActivity(
    pluginId: 'draw',
    activityKey: 'guess',
    name: 'Sketch and guess',
    description: 'One draws, the rest guess the word before time runs out.',
    pluginName: 'Draw',
  ),
  PluginActivity(
    pluginId: 'watch',
    activityKey: 'together',
    name: 'Watch together',
    description: 'YouTube in the call; everyone follows the host.',
    pluginName: 'Watch Together',
  ),
  PluginActivity(
    pluginId: 'zomboid',
    activityKey: 'map',
    name: 'Zomboid Map',
    description: '',
    pluginName: 'Zomboid Map',
  ),
  PluginActivity(
    pluginId: 'chess',
    activityKey: 'chess',
    name: 'Chess',
    description: 'Two play, everyone watches.',
    pluginName: 'Chess Club',
  ),
];

ActivitySession _running(PluginActivity a) => ActivitySession(
  id: 1,
  channelId: 1,
  pluginId: a.pluginId,
  activityKey: a.activityKey,
  name: a.name,
  pluginName: a.pluginName,
  starterId: 2,
  startedAt: DateTime(2027),
  viewerIds: const [2, 3],
);

void main() {
  for (final count in [2, 7]) {
    for (final (theme, colors) in [
      ('dark', OcColors.dark),
      ('light', OcColors.light),
    ]) {
      for (final (design, width) in [
        ('rows', 460.0),
        ('cinema', 600.0),
        ('spotlight', 720.0),
      ]) {
        testWidgets('picker $design $count $theme', (tester) async {
          tester.view.physicalSize = const Size(860 * 1.5, 700 * 1.5);
          tester.view.devicePixelRatio = 1.5;
          addTearDown(tester.view.reset);
          final choices = ActivityChoices(
            server: _server,
            activities: _all.take(count).toList(),
            running: [_running(_all[count == 2 ? 1 : 2])],
          );
          void pick(PluginActivity _) {}
          final key = GlobalKey();
          await tester.pumpWidget(
            ProviderScope(
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildTheme(colors),
                home: RepaintBoundary(
                  key: key,
                  child: ColoredBox(
                    color: colors.scrim,
                    child: OcRaised(
                      child: OcDialog(
                        title: 'Start an activity',
                        width: width,
                        child: switch (design) {
                          'cinema' => ActivityCards(
                            choices: choices,
                            onPick: pick,
                          ),
                          'spotlight' => ActivitySpotlight(
                            choices: choices,
                            onPick: pick,
                          ),
                          _ => ActivityRows(choices: choices, onPick: pick),
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          for (var i = 0; i < 10; i++) {
            await tester.pump(const Duration(milliseconds: 50));
          }
          final boundary =
              key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final image = await tester.runAsync(
            () => boundary.toImage(pixelRatio: 1.5),
          );
          final bytes = await tester.runAsync(
            () => image!.toByteData(format: ImageByteFormat.png),
          );
          final file = File('$_out/picker_${design}_${count}_$theme.png');
          file.parent.createSync(recursive: true);
          file.writeAsBytesSync(bytes!.buffer.asUint8List());
        }, skip: _out.isEmpty);
      }
    }
  }
}
