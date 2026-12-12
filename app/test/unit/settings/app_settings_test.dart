import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/app_start.dart';
import 'package:opencord/core/settings/app_settings.dart';
import 'package:opencord/core/settings/key_value_store.dart';
import 'package:opencord_web_area/opencord_web_area.dart';

void main() {
  group('AppSettings', () {
    test('defaults follow the plan', () {
      final linux = AppSettings.defaults(TargetPlatform.linux);
      final mac = AppSettings.defaults(TargetPlatform.macOS);

      expect(linux.theme, ThemePreference.system);
      expect(linux.fontSize, 14);
      expect(linux.reduceMotion, isFalse);
      expect(linux.closeToTray, isTrue);
      expect(mac.closeToTray, isFalse);
      expect(linux.restoreWindowPosition, isTrue);
      expect(linux.desktopNotifications, isTrue);
      // A computer whose graphics card can't encode still sends video.
      expect(linux.ciscoOpenH264, isTrue);
    });

    test('an_old_comfortable_choice_opens_as_compact', () {
      final json = {'density': 'comfortable'};
      final restored = AppSettings.fromJson(json, TargetPlatform.linux);
      expect(restored, AppSettings.defaults(TargetPlatform.linux));
      expect(restored.toJson().containsKey('density'), isFalse);
    });

    test('survive a JSON round trip', () {
      final custom = AppSettings.defaults(TargetPlatform.linux).copyWith(
        theme: ThemePreference.light,
        fontSize: 16,
        reduceMotion: true,
        closeToTray: false,
        startMinimized: true,
        launchAtLogin: true,
        mentionsOnly: true,
        ciscoOpenH264: false,
      );

      final restored = AppSettings.fromJson(
        custom.toJson(),
        TargetPlatform.linux,
      );

      expect(restored, custom);
    });

    test('unknown or broken values fall back to the defaults', () {
      final defaults = AppSettings.defaults(TargetPlatform.linux);

      final restored = AppSettings.fromJson({
        'theme': 'sepia',
        'fontSize': 'huge',
        'reduceMotion': 3,
      }, TargetPlatform.linux);

      expect(restored, defaults);
    });

    test('font size stays within 12–18', () {
      final defaults = AppSettings.defaults(TargetPlatform.linux);

      expect(defaults.copyWith(fontSize: 40).fontSize, 18);
      expect(defaults.copyWith(fontSize: 2).fontSize, 12);
      expect(
        AppSettings.fromJson({'fontSize': 99}, TargetPlatform.linux).fontSize,
        18,
      );
    });
  });

  group('appSettingsProvider', () {
    ProviderContainer containerWith(KeyValueStore store) {
      final container = ProviderContainer(
        overrides: [
          keyValueStoreProvider.overrideWithValue(store),
          platformProvider.overrideWithValue(TargetPlatform.linux),
        ],
      );
      addTearDown(container.dispose);
      return container;
    }

    test('changes are saved and read back by a new app', () {
      final store = MemoryKeyValueStore();
      final first = containerWith(store);

      first
          .read(appSettingsProvider.notifier)
          .update((settings) => settings.copyWith(theme: ThemePreference.dark));
      final second = containerWith(store);

      expect(second.read(appSettingsProvider).theme, ThemePreference.dark);
    });

    test('a corrupt saved value starts from the defaults', () {
      final store = MemoryKeyValueStore()..write(appSettingsKey, '{not json');

      final settings = containerWith(store).read(appSettingsProvider);

      expect(settings, AppSettings.defaults(TargetPlatform.linux));
    });
  });

  group('plugin pages inside Opencord', () {
    TestWidgetsFlutterBinding.ensureInitialized();

    ChannelWebAreaPlatform platform() => ChannelWebAreaPlatform(
      storageRoot: '/nowhere',
      channel: const MethodChannel('test/plugin_pages'),
    );
    final wanted = AppSettings.defaults(
      TargetPlatform.linux,
    ).copyWith(pluginPagesInside: true);

    // Fails if the switch is on until someone turns it on (`pluginPagesInside:
    // false` in `AppSettings.defaults`), or if `toJson` or `fromJson` drops
    // its `pluginPagesInside` key.
    test('plugin_pages_inside_is_off_by_default_and_round_trips', () {
      for (final on in TargetPlatform.values) {
        expect(AppSettings.defaults(on).pluginPagesInside, isFalse);
      }
      expect(
        AppSettings.fromJson({}, TargetPlatform.linux).pluginPagesInside,
        isFalse,
      );
      expect(wanted.toJson()['pluginPagesInside'], isTrue);
      final restored = AppSettings.fromJson(
        wanted.toJson(),
        TargetPlatform.linux,
      );
      expect(restored.pluginPagesInside, isTrue);
      expect(restored, wanted);
    });

    // Fails if `startPluginPages` asks for pages inside Flutter anywhere but
    // Linux (`on == TargetPlatform.linux` dropped), or never takes the asking
    // back.
    test('only_linux_asks_for_it', () {
      final native = platform();
      for (final on in [TargetPlatform.windows, TargetPlatform.macOS]) {
        expect(startPluginPages(native, wanted, on), isFalse);
        expect(native.drawInsideFlutter, isFalse, reason: on.name);
      }
      expect(startPluginPages(native, wanted, TargetPlatform.linux), isTrue);
      expect(native.drawInsideFlutter, isTrue);
      expect(
        startPluginPages(
          native,
          AppSettings.defaults(TargetPlatform.linux),
          TargetPlatform.linux,
        ),
        isFalse,
      );
      expect(native.drawInsideFlutter, isFalse);
    });

    // Fails if `followPluginPages` doesn't listen on (a saved change waits for
    // a restart) or doesn't fire at once (`fireImmediately: true`), so a
    // saved switch is ignored at start.
    test('a_saved_change_reaches_plugins_opened_from_now_on', () {
      final store = MemoryKeyValueStore()
        ..write(appSettingsKey, '{"pluginPagesInside": true}');
      final container = ProviderContainer(
        overrides: [
          keyValueStoreProvider.overrideWithValue(store),
          platformProvider.overrideWithValue(TargetPlatform.linux),
        ],
      );
      addTearDown(container.dispose);
      final native = platform();

      followPluginPages(container, native, TargetPlatform.linux);
      expect(native.drawInsideFlutter, isTrue);

      final settings = container.read(appSettingsProvider.notifier);
      settings.update((s) => s.copyWith(pluginPagesInside: false));
      expect(native.drawInsideFlutter, isFalse);
      settings.update((s) => s.copyWith(pluginPagesInside: true));
      expect(native.drawInsideFlutter, isTrue);
    });
  });
}
