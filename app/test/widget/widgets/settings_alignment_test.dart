// A settings row on its own lines up with what is above and below it; in a
// section's box it keeps clear of the border.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_theme.dart';
import 'package:opencord/ui/widgets/settings.dart';

Future<void> _pump(WidgetTester tester, Widget child) => tester.pumpWidget(
  MaterialApp(
    theme: buildTheme(OcColors.dark),
    home: Scaffold(
      body: Center(child: SizedBox(width: 400, child: child)),
    ),
  ),
);

List<Widget> _rows() => [
  SettingsSwitchRow(title: 'Switch', value: true, onChanged: (_) {}),
  SettingsSliderRow(
    title: 'Slider',
    value: 50,
    min: 0,
    max: 100,
    shown: '50 %',
    onChanged: (_) {},
  ),
  const SettingsField(title: 'Field', child: Text('Child')),
];

void main() {
  testWidgets('outside a section, no space at the sides', (tester) async {
    await _pump(
      tester,
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: _rows(),
      ),
    );
    final left = tester.getRect(find.byType(Column).first).left;
    for (final title in ['Switch', 'Slider', 'Field']) {
      expect(tester.getRect(find.text(title)).left, left, reason: title);
    }
  });

  testWidgets('inside a section, clear of its border', (tester) async {
    await _pump(tester, SettingsSection(children: _rows()));
    final left = tester.getRect(find.byType(SettingsSection)).left;
    for (final title in ['Switch', 'Slider', 'Field']) {
      expect(
        tester.getRect(find.text(title)).left,
        greaterThanOrEqualTo(left + 16),
        reason: title,
      );
    }
  });
}
