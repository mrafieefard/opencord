import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/core/model/plugins.dart';
import 'package:opencord/features/plugins/activity_picker_parts.dart';

PluginActivity _activity(
  String key, {
  List<String> tags = const [],
  String description = '',
}) => PluginActivity(
  pluginId: 'games',
  activityKey: key,
  name: key,
  description: description,
  pluginName: 'Games',
  tags: tags,
);

ActivityChoices _choices(List<PluginActivity> activities) =>
    ActivityChoices(server: 's', activities: activities, running: const []);

void main() {
  final chess = _activity('chess', tags: ['Game', 'Board']);
  final uno = _activity('uno', tags: ['game', 'Cards']);
  final paint = _activity('paint', tags: ['Creative']);
  final plain = _activity('plain');

  group('tags', () {
    test('each tag once, the most used first, then by name', () {
      final choices = _choices([chess, uno, paint, plain]);

      // "Game" and "game" are one tag, spelt the way it was first met.
      expect(choices.tags, ['Game', 'Board', 'Cards', 'Creative']);
    });

    test('an activity without tags adds none', () {
      expect(_choices([plain]).tags, isEmpty);
    });

    test('a filter is offered from three activities with a tag', () {
      expect(_choices([chess, uno]).filterable, isFalse);
      expect(_choices([plain, plain, plain]).filterable, isFalse);
      expect(_choices([chess, uno, paint]).filterable, isTrue);
    });
  });

  group('matching', () {
    final choices = _choices([chess, uno, paint, plain]);

    test('a tag keeps what carries it, whatever its case', () {
      expect(choices.matching('', tag: 'game'), [chess, uno]);
      expect(choices.matching('', tag: 'Creative'), [paint]);
      expect(choices.matching('', tag: 'none'), isEmpty);
    });

    test('the search finds a tag too', () {
      expect(choices.matching('board'), [chess]);
      expect(choices.matching('cre'), [paint]);
    });

    test('a tag and a search both have to hold', () {
      expect(choices.matching('uno', tag: 'game'), [uno]);
      expect(choices.matching('paint', tag: 'game'), isEmpty);
    });

    test('nothing asked shows everything', () {
      expect(choices.matching(''), choices.activities);
    });
  });
}
