import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/features/settings/user/settings_draft.dart';
import 'package:opencord/core/providers/voice_cues.dart';
import 'package:opencord/ui/widgets/settings.dart';

/// The soundboard's and the voice sounds' rows in Voice & Video's Sounds
/// (Phase 2 plan §11.7, §12): how loud soundboards are on this device, or
/// not at all, and which voice sounds play.
List<Widget> soundboardRows(WidgetRef ref) {
  final prefs = ref.watch(shownSoundboardProvider);
  final draft = ref.read(clientSettingsDraftProvider.notifier);
  return [
    SettingsSliderRow(
      title: 'Soundboard volume',
      value: prefs.volume,
      min: 0,
      max: 100,
      shown: '${prefs.volume} %',
      onChanged: (value) =>
          draft.updateSoundboard((prefs) => prefs.copyWith(volume: value)),
    ),
    SettingsSwitchRow(
      title: 'Mute all soundboards',
      value: prefs.muted,
      onChanged: (value) =>
          draft.updateSoundboard((prefs) => prefs.copyWith(muted: value)),
    ),
  ];
}

/// Short sounds in voice channels, heard only by you.
List<Widget> voiceSoundRows(WidgetRef ref) {
  final cuesOff = ref.watch(shownCuesOffProvider);
  final draft = ref.read(clientSettingsDraftProvider.notifier);
  return [
    for (final group in CueGroup.values)
      SettingsSwitchRow(
        title: group.label,
        value: !cuesOff.contains(group),
        onChanged: (on) => draft.setCue(group, on: on),
      ),
  ];
}
