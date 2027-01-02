import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/model/video.dart';
import 'package:opencord/core/repository/repository.dart';
import 'package:opencord/core/settings/camera_background.dart';
import 'package:opencord/features/settings/picture_chooser.dart';
import 'package:opencord/ui/theme/oc_colors.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/theme/oc_metrics.dart';
import 'package:opencord/ui/theme/oc_text.dart';
import 'package:opencord/ui/widgets/oc_button.dart';
import 'package:opencord/ui/widgets/oc_menu.dart';
import 'package:opencord/ui/widgets/settings.dart';
import 'package:opencord/ui/widgets/toast.dart';

/// Asks for a picture file and puts it behind the person in the camera.
Future<void> pickCameraBackground(BuildContext context, WidgetRef ref) async {
  // Taken before the wait: the call may end while the file dialog is open.
  final repository = ref.read(repositoryProvider);
  final chosen = ref.read(cameraBackgroundProvider.notifier);
  final file = await openFile(acceptedTypeGroups: const [pictureTypes]);
  if (file == null) return;
  try {
    chosen.usePicture(await repository.keepCameraBackground(file.path));
  } on RepoException {
    if (context.mounted) {
      showOcToast(context, "That picture couldn't be opened. Try another one.");
    }
  }
}

/// What stands behind the person, as a submenu with the choice under it.
OcMenuItem cameraBackgroundItem(BuildContext context, WidgetRef ref) {
  final hasPicture = ref.read(cameraBackgroundProvider).picture != null;
  OcMenuItem choice(CameraBackground background) => OcMenuItem(
    label: background.label,
    checked: ref.read(cameraBackgroundProvider).background == background,
    watchChecked: (ref) =>
        ref.watch(cameraBackgroundProvider).background == background,
    onSelected: () =>
        ref.read(cameraBackgroundProvider.notifier).choose(background),
  );
  return OcMenuItem(
    label: 'Background',
    icon: OcIcons.image,
    watchDetail: (ref) => ref.watch(cameraBackgroundProvider).background.label,
    submenu: [
      choice(CameraBackground.none),
      choice(CameraBackground.blur),
      if (hasPicture) choice(CameraBackground.picture),
      const OcMenuDivider(),
      OcMenuItem(
        label: hasPicture ? 'Choose another picture…' : 'Choose a picture…',
        onSelected: () => pickCameraBackground(context, ref),
      ),
    ],
  );
}

/// The background in the settings: the three choices, and the picture.
class CameraBackgroundField extends ConsumerWidget {
  const CameraBackgroundField({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.oc;
    final prefs = ref.watch(cameraBackgroundProvider);
    return SettingsField(
      title: 'Background',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingsChoiceCards<CameraBackground>(
            value: prefs.background,
            onChanged: (background) {
              if (background == CameraBackground.picture &&
                  prefs.picture == null) {
                pickCameraBackground(context, ref);
              } else {
                ref.read(cameraBackgroundProvider.notifier).choose(background);
              }
            },
            options: [
              for (final background in CameraBackground.values)
                ChoiceCardOption(
                  value: background,
                  label: background.label,
                  description: background.description,
                ),
            ],
          ),
          if (prefs.picture case final picture?
              when prefs.background == CameraBackground.picture) ...[
            const SizedBox(height: OcSpace.s12),
            Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(OcRadius.row),
                  child: Image.file(
                    File(picture),
                    width: 96,
                    height: 54,
                    fit: BoxFit.cover,
                    cacheWidth: 288,
                    excludeFromSemantics: true,
                    errorBuilder: (_, _, _) => ColoredBox(
                      color: colors.hover,
                      child: const SizedBox(width: 96, height: 54),
                    ),
                  ),
                ),
                const SizedBox(width: OcSpace.s12),
                Expanded(
                  child: Text(
                    'Your own preview is a mirror. Others see the picture '
                    'the right way round.',
                    style: OcText.small.copyWith(color: colors.textMuted),
                  ),
                ),
                const SizedBox(width: OcSpace.s12),
                OcButton(
                  label: 'Change',
                  dense: true,
                  onPressed: () => pickCameraBackground(context, ref),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
