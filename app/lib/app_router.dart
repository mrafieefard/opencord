import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/features/onboarding/keyring_unavailable_view.dart';
import 'package:opencord/features/onboarding/onboarding_view.dart';
import 'package:opencord/features/shell/desktop_shell.dart';
import 'package:opencord/ui/gallery/widget_gallery.dart';
import 'package:opencord/ui/widgets/oc_button.dart';
import 'package:opencord/ui/web_area_cover.dart';

final routerProvider = Provider<GoRouter>((ref) {
  final router = GoRouter(
    // Dialogs and menus hide plugin pages while they're open.
    observers: [WebAreaCoverObserver(ref.watch(webAreaCoversProvider))],
    routes: [
      GoRoute(path: '/', builder: (context, state) => const _Home()),
      GoRoute(
        path: '/gallery',
        builder: (context, state) => const _GalleryPage(),
      ),
    ],
  );
  ref.onDispose(router.dispose);
  return router;
});

/// The widget gallery with a way back: Esc, or the button at the bottom.
class _GalleryPage extends StatelessWidget {
  const _GalleryPage();

  @override
  Widget build(BuildContext context) {
    void back() => context.go('/');
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): back},
      child: Focus(
        autofocus: true,
        child: Stack(
          children: [
            const Positioned.fill(child: WidgetGallery()),
            Positioned(
              left: 0,
              right: 0,
              bottom: 16,
              child: Center(
                child: OcButton(
                  label: 'Back to the app (Esc)',
                  onPressed: back,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Onboarding until there is an identity, then the app (Phase 1 §9.1);
/// first the keyring it lives in, when that cannot be reached.
class _Home extends ConsumerWidget {
  const _Home();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(identityUnavailableProvider) case final problem?) {
      return KeyringUnavailableView(problem: problem);
    }
    return ref.watch(localIdentityProvider) == null
        ? const OnboardingView()
        : const DesktopShell();
  }
}
