// What a plugin's page may do only after a press, and what it may name or
// ask for on each system.
import 'dart:convert';

import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/features/plugins/plugin_area.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_theme.dart';

import '../../support/activities.dart';
import '../../support/app.dart';
import '../../support/floating_scenes.dart';
import '../../support/plugin_pages.dart';

/// The file picker with Windows' rule (file_selector_windows): a filter
/// must name extensions, or nothing opens.
class _WindowsPicker extends FileSelectorPlatform {
  List<XTypeGroup> asked = const [];

  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async {
    asked = acceptedTypeGroups ?? const [];
    for (final group in asked) {
      if (!group.allowsAny && (group.extensions?.isEmpty ?? true)) {
        throw ArgumentError('"extensions" must be non-empty for Windows');
      }
    }
    return XFile('C:/picked.png');
  }
}

/// Opens the Windows picker for [accept]; gives the extensions it filters
/// by, empty when it shows every file.
Future<Set<String>> _askWindows(List<String> accept) async {
  final before = FileSelectorPlatform.instance;
  final picker = _WindowsPicker();
  FileSelectorPlatform.instance = picker;
  debugDefaultTargetPlatformOverride = TargetPlatform.windows;
  try {
    expect(await pickFilesForPage(multiple: false, accept: accept), [
      'C:/picked.png',
    ]);
  } finally {
    debugDefaultTargetPlatformOverride = null;
    FileSelectorPlatform.instance = before;
  }
  return {for (final group in picker.asked) ...?group.extensions};
}

void main() {
  // Fails if `accept="image/*"` opens nothing on Windows.
  test('a_mime_only_accept_opens_the_windows_picker', () async {
    expect(await _askWindows(['image/*']), containsAll(['png', 'jpg']));
    expect(await _askWindows(['application/pdf']), {'pdf'});
    expect(await _askWindows(['.txt', 'image/png']), {'txt', 'png'});
  });

  // Fails if a type Windows can't filter by hides the file the page wants.
  test('an_unknown_type_shows_every_file_on_windows', () async {
    expect(await _askWindows(['application/x-save-game']), isEmpty);
    expect(await _askWindows(['.png', 'application/x-save-game']), isEmpty);
  });

  // Fails if a page can take the call's large view without a press.
  testWidgets('fullscreen_without_a_press_leaves_the_grid', (tester) async {
    final app = await MockApp.pump(tester);
    await openVoicePage(SceneDriver(tester));
    final session = await startPaint(tester, app);
    var entered = 0;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: app.container,
        child: MaterialApp(
          theme: buildTheme(OcColors.dark),
          home: Scaffold(
            body: PluginArea(
              place: ActivityPlace(activityServer, session),
              large: false,
              onEnterLarge: () => entered++,
            ),
          ),
        ),
      ),
    );
    await pumpFor(tester);
    final area = app.webAreas.areas.keys.single;
    app.webAreas.load(area);
    await pumpFor(tester);

    app.webAreas.deliver(area, '{"t":"fullscreen","on":true}');
    app.webAreas.deliver(
      area,
      '{"t":"fullscreen","on":true}',
      sincePressMs: 5000,
    );
    await pumpFor(tester);
    expect(entered, 0);

    app.webAreas.deliver(
      area,
      '{"t":"fullscreen","on":true}',
      sincePressMs: 80,
    );
    await pumpFor(tester);
    expect(entered, 1);
    await tester.pumpWidget(const SizedBox());
    await app.dispose(tester);
  });

  // Fails if a page's file name can reach a Windows device (the printer, a
  // serial port), or ends as Windows won't keep it.
  testWidgets('an_upload_name_windows_cannot_hold_is_changed', (tester) async {
    final (:app, :area, viewId: _, channel: _) = await openTickets(tester);
    const names = {
      'COM1.txt': '_COM1.txt',
      'nul': '_nul',
      'COM¹.txt': '_COM¹.txt',
      'lpt³': '_lpt³',
      'report. . ': 'report',
      'console.log': 'console.log',
    };
    var id = 0;
    for (final name in names.keys) {
      id++;
      app.webAreas.deliver(
        area,
        jsonEncode({'t': 'upload_start', 'id': id, 'name': name, 'size': 0}),
      );
      app.webAreas.deliver(area, jsonEncode({'t': 'upload_end', 'id': id}));
      await pumpFor(tester, 200);
    }
    expect([
      for (final (_, path) in app.repository.uploadedViews)
        path.split('/').last,
    ], names.values.toList());
    await app.dispose(tester);
  });
}
