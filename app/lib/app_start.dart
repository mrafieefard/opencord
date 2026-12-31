import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:irondash_engine_context/irondash_engine_context.dart';
import 'package:path_provider/path_provider.dart';

import 'package:opencord/app.dart';
import 'package:opencord/app_views.dart';
import 'package:opencord/core/app_info.dart';
import 'package:opencord/core/logs/app_log.dart';
import 'package:opencord/core/logs/session_log.dart';
import 'package:opencord/core/mock/mock_repository.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/rust/core_api.dart';
import 'package:opencord/core/rust/core_key_value_store.dart';
import 'package:opencord/core/rust/core_mapping.dart';
import 'package:opencord/core/rust/identity_store.dart';
import 'package:opencord/core/rust/media_cache_key_store.dart';
import 'package:opencord/core/rust/private_key_store.dart';
import 'package:opencord/core/rust/rust_repository.dart';
import 'package:opencord/core/settings/app_settings.dart';
import 'package:opencord/core/settings/key_value_store.dart';
import 'package:opencord/core/settings/local_prefs.dart';
import 'package:opencord/features/desktop/cisco_openh264.dart';
import 'package:opencord/features/desktop/hotkey_binding.dart';
import 'package:opencord/features/desktop/installation.dart';
import 'package:opencord/features/desktop/linux_notifications.dart';
import 'package:opencord/features/desktop/channel_tray.dart';
import 'package:opencord/features/desktop/linux_tray.dart';
import 'package:opencord/features/desktop/login_item.dart';
import 'package:opencord/features/desktop/notification_binding.dart';
import 'package:opencord/features/desktop/notifications.dart';
import 'package:opencord/features/desktop/tray.dart';
import 'package:opencord/features/desktop/tray_binding.dart';
import 'package:opencord/features/links/app_links.dart';
import 'package:opencord/features/media_window/media_window_service.dart';
import 'package:opencord/features/popout/popout_window_service.dart';
import 'package:opencord/features/onboarding/startup_failed_app.dart';
import 'package:opencord/features/updates/restart_handoff.dart';
import 'package:opencord/features/updates/restart_note.dart';
import 'package:opencord/features/updates/update_service.dart';
import 'package:opencord/features/window/native_window.dart';
import 'package:opencord/features/window/window_providers.dart';
import 'package:opencord/features/plugins/plugin_area.dart'
    show pickFilesForPage;
import 'package:opencord/features/window/window_startup.dart';
import 'package:opencord/src/rust/api/attachments.dart' as attachments;
import 'package:opencord/src/rust/api/client.dart' as core;
import 'package:opencord/src/rust/api/logs.dart' show LogFact, LogLevel;
import 'package:opencord/src/rust/api/system.dart';
import 'package:opencord/src/rust/api/types.dart' show CoreError;
import 'package:opencord/src/rust/frb_generated.dart';
import 'package:opencord/ui/theme/font_licenses.dart';
import 'package:opencord_web_area/opencord_web_area.dart'
    show ChannelWebAreaPlatform, WebAreaPlatform, webAreaLogger;

/// The app's data folder; a profile gets its own inside it.
Future<Directory> _dataDir(String profile) async {
  final base = await getApplicationSupportDirectory();
  if (profile.isEmpty) return base;
  return Directory('${base.path}/profiles/$profile')
    ..createSync(recursive: true);
}

/// What plugin pages run on: the native web views, with their storage
/// under `<data>/web-apps`, and `<data>/plugins/uploads` for uploads,
/// emptied of what a run before left.
WebAppsEnvironment _startWebApps(Directory dataDir) {
  final sep = Platform.pathSeparator;
  final plugins = '${dataDir.path}${sep}plugins';
  final uploads = Directory('$plugins${sep}uploads');
  try {
    if (uploads.existsSync()) uploads.deleteSync(recursive: true);
  } on FileSystemException catch (error) {
    appLog(
      'Leftover plugin uploads could not be deleted: $error',
      name: 'views',
      level: LogLevel.warn,
    );
  }
  final platform = ChannelWebAreaPlatform(
    storageRoot: '${dataDir.path}${sep}web-apps',
  );
  WebAreaPlatform.instance = platform;
  webAreaLogger = (message) => appLog(message, name: 'web_area');
  return WebAppsEnvironment(
    platform: platform,
    uploadsDir: uploads.path,
    pickFiles: pickFilesForPage,
  );
}

/// Asks for plugin pages drawn inside Flutter when the switch in [settings]
/// is on and [on] is Linux, the one system with that choice; otherwise takes
/// the asking back. Returns whether it asks.
bool startPluginPages(
  WebAreaPlatform platform,
  AppSettings settings,
  TargetPlatform on,
) {
  if (platform is! ChannelWebAreaPlatform) return false;
  final inside = on == TargetPlatform.linux && settings.pluginPagesInside;
  platform.drawInsideFlutter = inside;
  return inside;
}

/// [startPluginPages] with the saved settings, now and after every change:
/// plugins opened from then on follow the switch, with no restart.
void followPluginPages(
  ProviderContainer container,
  WebAreaPlatform platform,
  TargetPlatform on,
) {
  container.listen(
    appSettingsProvider,
    (_, settings) => startPluginPages(platform, settings, on),
    fireImmediately: true,
  );
}

/// Starts what the app runs on: the Rust core (or the mock), the window,
/// desktop integration and the providers. `main` and the end-to-end tests
/// share it; [desktop] off leaves out the tray, notifications and launch
/// at login.
Future<ProviderContainer> startApp({
  required String profile,
  required bool mock,
  List<String> links = const [],
  bool desktop = true,
  bool atLogin = false,
}) async {
  await RustLib.init();
  final environment = Platform.environment;
  final installation = desktop
      ? Installation.find(
          Platform.resolvedExecutable,
          environment,
          macOS: Platform.isMacOS,
        )
      : null;
  // Before anything else that could fail, so the log has it (D82).
  final sessionLog = desktop
      ? await _startSessionLog(installation, profile: profile, mock: mock)
      : const SessionLog();
  final dataDir = await _dataDir(profile);
  core.init(appDataDir: dataDir.path);
  final webApps = _startWebApps(dataDir);
  Uint8List? privateKey;
  if (!mock) {
    await _startMediaCache(profile);
    try {
      privateKey = await PrivateKeyStore(profile: profile).load();
    } on PlatformException catch (e) {
      appLog(
        'Private key store failed to load: $e',
        name: 'core',
        level: LogLevel.warn,
      );
    }
  }
  registerFontLicenses();

  const store = CoreKeyValueStore();
  final settings = loadAppSettings(store, defaultTargetPlatform);
  // The tray before the window: starting minimized needs one (§15).
  final linux = desktop && defaultTargetPlatform == TargetPlatform.linux;
  final TrayService? tray = switch (defaultTargetPlatform) {
    _ when !desktop => null,
    TargetPlatform.linux => await LinuxTray.start(),
    // The runner draws these; the first show says whether it took.
    TargetPlatform.windows ||
    TargetPlatform.macOS => ChannelTray(platform: defaultTargetPlatform),
    _ => null,
  };
  final notifications = linux ? await LinuxNotifications.start() : null;
  final window = ChannelNativeWindow();
  // Before the window: after an update restart it opens covered.
  final restartNote = takeRestartNote(installation, DateTime.now());
  final windowInfo = await startWindow(
    window: window,
    store: store,
    settings: settings,
    covered: restartNote != null,
    hidden: startsHidden(
      atLogin: atLogin,
      settings: settings,
      tray: tray?.available ?? false,
    ),
  );

  // The Rust core, or the mock for working on the UI without a server.
  final OpencordRepository repository = mock
      ? MockRepository()
      : await RustRepository.open(
          core: const FrbCoreApi(),
          identities: SecureIdentityStore(profile: profile),
          store: store,
          privateKey: privateKey,
        );
  if (!mock) await _startVideo();
  final launcher = installation?.launcher;
  final container = ProviderContainer(
    overrides: [
      installationProvider.overrideWithValue(installation),
      restartNoteProvider.overrideWithValue(restartNote),
      sessionLogProvider.overrideWithValue(sessionLog),
      keyValueStoreProvider.overrideWithValue(store),
      coreVersionProvider.overrideWithValue(coreVersion()),
      repositoryProvider.overrideWithValue(repository),
      webAppsEnvironmentProvider.overrideWithValue(webApps),
      nativeWindowProvider.overrideWithValue(window),
      windowInfoProvider.overrideWithValue(windowInfo),
      if (mock) defaultMutedServersProvider.overrideWithValue(mockMutedServers),
      if (tray != null) trayServiceProvider.overrideWithValue(tray),
      // The media viewer's own window (D86); the runners all have it.
      if (desktop &&
          (defaultTargetPlatform == TargetPlatform.linux ||
              defaultTargetPlatform == TargetPlatform.windows ||
              defaultTargetPlatform == TargetPlatform.macOS))
        mediaWindowServiceProvider.overrideWithValue(ChannelMediaWindow()),
      popoutWindowServiceProvider.overrideWithValue(ChannelPopoutWindow()),
      if (notifications != null)
        notificationServiceProvider.overrideWithValue(notifications),
      if (!mock && desktop)
        ciscoOpenH264Provider.overrideWithValue(const CoreCiscoOpenH264()),
      // Profiles are for testing and leave the login item alone.
      loginItemProvider.overrideWithValue(switch (defaultTargetPlatform) {
        _ when profile.isNotEmpty || !desktop => const NoLoginItem(),
        // The launcher, when there is one, so a start at login updates too.
        TargetPlatform.linux => XdgAutostart(
          configHome: xdgConfigHome(environment),
          executable: launcher ?? Platform.resolvedExecutable,
        ),
        TargetPlatform.windows ||
        TargetPlatform.macOS => RunnerLoginItem(window),
        _ => const NoLoginItem(),
      }),
    ],
  );
  container.read(eventPumpProvider);
  followPluginPages(container, webApps.platform, defaultTargetPlatform);
  // Listened, not read: a provider nobody listens to is paused, and the
  // tray would stop following the app.
  container.listen(trayBindingProvider, (_, _) {});
  container.read(hotkeyBindingProvider);
  container.read(notificationBindingProvider);
  container.read(loginItemBindingProvider);
  container.read(ciscoOpenH264BindingProvider);
  // Links the app was started with (§15); later launches pass theirs on
  // through the window, which the inbox listens to from now.
  final inbox = container.read(appLinkInboxProvider.notifier);
  links.forEach(inbox.add);
  repository.start();
  repository.updatePresence(container.read(selfPresenceProvider));
  return container;
}

/// The app once started, or a screen saying why it could not start, in
/// the [window] shown even if it was to start hidden. [multiView] gives the
/// root `runWidget` needs: the main window's view, and the media viewer's
/// own while it is open (D86).
Future<Widget> startupWidget(
  Future<ProviderContainer> Function() start, {
  required NativeWindow Function() window,
  bool multiView = false,
}) async {
  try {
    final container = await start();
    return UncontrolledProviderScope(
      container: container,
      child: _Started(
        child: multiView
            ? const AppViews(app: OpencordApp())
            : const OpencordApp(),
      ),
    );
  } on Exception catch (error, stack) {
    appLog(
      'Opencord could not start',
      name: 'start',
      error: error,
      stackTrace: stack,
      level: LogLevel.error,
    );
    final shown = window();
    unawaited(shown.show());
    final failed = StartupFailedApp(
      reason: switch (error) {
        RepoException(:final message) => message,
        CoreError() => errorFrom(error).message,
        _ => '$error',
      },
      onQuit: shown.quit,
    );
    if (!multiView) return failed;
    return View(
      view: WidgetsBinding.instance.platformDispatcher.implicitView!,
      child: failed,
    );
  }
}

/// Tells the update service once the app has started: `app_start` has
/// finished and the first frame after `runWidget` is drawn (design:
/// "Started"). Above the shell and onboarding, and drawn whether the window
/// shows or starts hidden in the tray, so every start counts.
class _Started extends ConsumerStatefulWidget {
  const _Started({required this.child});

  final Widget child;

  @override
  ConsumerState<_Started> createState() => _StartedState();
}

class _StartedState extends ConsumerState<_Started> {
  @override
  void initState() {
    super.initState();
    // Opened covered after an update restart: take the cover from the
    // launcher and play it back.
    if (ref.read(restartNoteProvider) case final note?) {
      unawaited(ref.read(restartHandoffProvider).finishCovered(note));
    }
    unawaited(_afterFirstFrame());
  }

  Future<void> _afterFirstFrame() async {
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    await ref.read(updateServiceProvider)?.started();
  }

  @override
  Widget build(BuildContext context) {
    // Watched, so the service lives as long as the app.
    ref.watch(updateServiceProvider);
    return widget.child;
  }
}

/// Seals the attachment cache with a key from the system keychain (media
/// uploads plan, Task 19). Without the keychain nothing is cached on disk.
Future<void> _startMediaCache(String profile) async {
  try {
    final key = await MediaCacheKeyStore(profile: profile).load();
    attachments.mediaCacheInit(key: key);
  } on PlatformException catch (error) {
    appLog(
      'no media cache: ${error.message}',
      name: 'opencord',
      level: LogLevel.warn,
    );
  } on CoreError catch (error) {
    appLog('no media cache: $error', name: 'opencord', level: LogLevel.warn);
  }
}

/// Lets the core draw video into this engine's textures (Phase 2 plan
/// §7.11). Without it, video still flows but nothing is drawn.
Future<void> _startVideo() async {
  if (!core.videoSupport().receive) return;
  try {
    final engine = await EngineContext.instance.getEngineHandle();
    core.videoInit(engineHandle: engine);
  } on PlatformException catch (error) {
    appLog(
      'no video textures: ${error.message}',
      name: 'opencord',
      level: LogLevel.warn,
    );
  } on MissingPluginException catch (error) {
    appLog(
      'no video textures: ${error.message}',
      name: 'opencord',
      level: LogLevel.warn,
    );
  }
}

/// Starts this launch's session log in the support folder's `logs`, one
/// for every profile, with what the app knows about itself at the top.
Future<SessionLog> _startSessionLog(
  Installation? installation, {
  required String profile,
  required bool mock,
}) => startSessionLog(
  dir: () async =>
      '${(await getApplicationSupportDirectory()).path}'
      '${Platform.pathSeparator}logs',
  facts: () async {
    final launcherLog = installation == null
        ? null
        : launcherLogTail(
            '${installation.root.path}${Platform.pathSeparator}launcher.log',
          );
    return [
      LogFact(key: 'app version', value: installation?.version ?? appVersion),
      if (installation != null)
        LogFact(key: 'track', value: (await installation.readTrack()).name),
      LogFact(
        key: 'started by',
        value: installation?.launcher != null ? 'the launcher' : 'itself',
      ),
      LogFact(
        key: 'profile',
        value: profile.isEmpty ? 'default' : 'a test one',
      ),
      if (mock) const LogFact(key: 'core', value: 'the mock'),
      ...displayFacts(),
      if (launcherLog != null) LogFact(key: 'launcher log', value: launcherLog),
    ];
  },
);
