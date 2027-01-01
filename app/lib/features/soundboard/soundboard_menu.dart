import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/settings/local_prefs.dart';
import 'package:opencord/features/voice/volume_slider.dart';
import 'package:opencord/ui/widgets/oc_menu.dart';

/// What a right-click on a Soundboard button opens: how loud soundboards are
/// on this device, as in User settings → Sounds.
List<OcMenuEntry> soundboardMenuEntries() => [
  OcMenuCustom(
    (_) => Material(
      type: MaterialType.transparency,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
        child: Consumer(
          builder: (context, ref, _) => VolumeSlider(
            label: 'Soundboard volume',
            max: 100,
            value: ref.watch(
              soundboardPrefsProvider.select((prefs) => prefs.volume),
            ),
            onChanged: (value) => ref
                .read(soundboardPrefsProvider.notifier)
                .update((prefs) => prefs.copyWith(volume: value)),
          ),
        ),
      ),
    ),
  ),
];
