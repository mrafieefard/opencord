import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// No text shows Flutter's own right-click menu: every widget that has one
/// is given the app's (see `ui/widgets/text_menu.dart`).
void main() {
  test('every text widget is given its right-click menu', () {
    final widgets = RegExp(
      r'(?<![\w.])(TextField|TextFormField|SelectableText(\.rich)?|SelectionArea|'
      r'SelectableRegion|EditableText|CupertinoTextField)\(',
    );
    final missing = <String>[];
    final roots = [
      Directory('lib'),
      for (final package in Directory('packages').listSync())
        Directory('${package.path}/lib'),
    ];
    for (final file in [
      for (final root in roots)
        if (root.existsSync()) ...root.listSync(recursive: true),
    ]) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      final source = file.readAsStringSync();
      for (final match in widgets.allMatches(source)) {
        final line = source.lastIndexOf('\n', match.start) + 1;
        if (source.substring(line, match.start).trimLeft().startsWith('//')) {
          continue;
        }
        if (!_call(source, match.end - 1).contains('contextMenuBuilder:')) {
          final number = '\n'.allMatches(source.substring(0, line)).length + 1;
          missing.add('${file.path}:$number ${match[1]}');
        }
      }
    }
    expect(missing, isEmpty);
  });
}

/// From the bracket at [open] to the one that closes it.
String _call(String source, int open) {
  var depth = 0;
  for (var i = open; i < source.length; i++) {
    if (source[i] == '(') depth++;
    if (source[i] == ')' && --depth == 0) return source.substring(open, i);
  }
  return source.substring(open);
}
