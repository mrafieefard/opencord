import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/features/settings/user_settings.dart';
import 'package:opencord/features/voice/camera_background.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/widgets/hoverable.dart';
import 'package:opencord/ui/widgets/oc_menu.dart';
import 'package:opencord/ui/widgets/toast.dart';

/// The camera chosen in this run, as (device id, name); `null` for the
/// system's.
final chosenCameraProvider =
    NotifierProvider<ChosenCameraNotifier, (String, String)?>(
      ChosenCameraNotifier.new,
    );

class ChosenCameraNotifier extends Notifier<(String, String)?> {
  @override
  (String, String)? build() => null;

  /// Turning the camera on starts from [camera] from now on; with the
  /// camera on, it switches at once.
  Future<void> choose((String, String)? camera) async {
    state = camera;
    await ref.read(repositoryProvider).chooseCamera(camera?.$1);
  }
}

/// Why the camera could not start, for a toast.
String cameraErrorText(RepoException error) => switch (error.kind) {
  RepoErrorKind.cameraLimit => 'Camera limit reached in this channel',
  RepoErrorKind.cameraDenied =>
    "Camera access is off. Allow it in your system's privacy settings.",
  RepoErrorKind.cameraMissing => 'No camera was found.',
  RepoErrorKind.cameraUnsupported => "Cameras don't work on this system yet.",
  RepoErrorKind.forbidden =>
    "You don't have permission to use your camera here.",
  _ => error.message,
};

/// The cameras to choose from, opened at [position] (global): from the
/// voice panel's right-click and the Voice & Video page. With [settings], a
/// context menu: they are a submenu, and it leads to that page too.
Future<void> showCameraMenu(
  BuildContext context,
  WidgetRef ref,
  Offset position, {
  bool settings = false,
}) async {
  // Taken before the wait: the button stays lit while the menu is open.
  final release = Hoverable.holdOpener();
  final pressed = Hoverable.pressed;
  final entries = await cameraEntries(context, ref, live: settings);
  if (!context.mounted) return release();
  await showOcMenu(
    context: context,
    position: position,
    openers: [?pressed],
    entries: settings
        ? [
            cameraDeviceItem(entries),
            cameraBackgroundItem(context, ref),
            const OcMenuDivider(),
            voiceSettingsItem(context),
          ]
        : entries,
  );
  release();
}

/// The cameras as a submenu, the chosen one's name under it.
OcMenuItem cameraDeviceItem(List<OcMenuEntry> cameras) => OcMenuItem(
  label: 'Camera',
  watchDetail: (ref) => ref.watch(chosenCameraProvider)?.$2 ?? 'Default',
  icon: OcIcons.videocam,
  submenu: cameras,
);

/// Opens the user's settings on their devices.
OcMenuItem voiceSettingsItem(BuildContext context) => OcMenuItem(
  label: 'Voice & Video settings',
  icon: OcIcons.settings,
  onSelected: () {
    if (context.mounted) showUserSettings(context, page: 'voice');
  },
);

/// The system's camera and each one there is, the chosen one checked. In a
/// context menu they are [live]: choosing one leaves it open. A page's
/// drop-down closes on the choice.
Future<List<OcMenuEntry>> cameraEntries(
  BuildContext context,
  WidgetRef ref, {
  bool live = true,
}) async {
  List<(String, String)> cameras;
  try {
    cameras = await ref.read(repositoryProvider).cameras();
  } on Object {
    cameras = const [];
  }
  if (!context.mounted) return const [];
  final chosen = ref.read(chosenCameraProvider);
  Future<void> choose((String, String)? camera) async {
    try {
      await ref.read(chosenCameraProvider.notifier).choose(camera);
    } on RepoException catch (error) {
      if (context.mounted) showOcToast(context, cameraErrorText(error));
    }
  }

  return [
    OcMenuItem(
      label: 'Default',
      checked: chosen == null,
      watchChecked: live
          ? (ref) => ref.watch(chosenCameraProvider) == null
          : null,
      onSelected: () => choose(null),
    ),
    for (final camera in cameras)
      OcMenuItem(
        label: camera.$2,
        checked: camera.$1 == chosen?.$1,
        watchChecked: live
            ? (ref) => ref.watch(chosenCameraProvider)?.$1 == camera.$1
            : null,
        onSelected: () => choose(camera),
      ),
  ];
}
