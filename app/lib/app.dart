import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/app_router.dart';
import 'package:opencord/core/settings/app_settings.dart';
import 'package:opencord/core/smooth_scroll.dart';
import 'package:opencord/features/updates/restart_handoff.dart';
import 'package:opencord/features/window/window_frame.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_theme.dart';

export 'package:opencord/app_router.dart' show routerProvider;

/// Root widget of the Opencord client.
class OpencordApp extends ConsumerWidget {
  const OpencordApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = ref.watch(appSettingsProvider.select((s) => s.theme));
    return MaterialApp.router(
      title: 'Opencord',
      debugShowCheckedModeBanner: false,
      routerConfig: ref.watch(routerProvider),
      theme: buildTheme(OcColors.light),
      darkTheme: buildTheme(OcColors.dark),
      themeMode: switch (theme) {
        ThemePreference.system => ThemeMode.system,
        ThemePreference.dark => ThemeMode.dark,
        ThemePreference.light => ThemeMode.light,
      },
      themeAnimationDuration: Duration.zero,
      // The update cover over everything the window shows, inside its frame.
      builder: (context, child) => AppMedia(
        child: WindowFrame(child: UpdateCoverLayer(child: child!)),
      ),
    );
  }
}

/// Applies the font size and reduce-motion settings to everything below.
class AppMedia extends ConsumerWidget {
  const AppMedia({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final textScale = ref.watch(appSettingsProvider.select((s) => s.textScale));
    final reduceMotion = ref.watch(
      appSettingsProvider.select((s) => s.reduceMotion),
    );
    final media = MediaQuery.of(context);
    final platformScale = media.textScaler.scale(1);
    final still = media.disableAnimations || reduceMotion;
    OcBinding.smoothWheel = !still;
    return MediaQuery(
      data: media.copyWith(
        textScaler: TextScaler.linear(platformScale * textScale),
        disableAnimations: still,
      ),
      child: child,
    );
  }
}
