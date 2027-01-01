import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/model/voice.dart';
import 'package:opencord/core/providers/providers.dart';
import 'package:opencord/core/settings/local_prefs.dart';
import 'package:opencord/features/voice/camera_menu.dart';
import 'package:opencord/features/voice/input_level_meter.dart';
import 'package:opencord/features/voice/volume_slider.dart';
import 'package:opencord/ui/theme/oc_icons.dart';
import 'package:opencord/ui/widgets/key_hint.dart';
import 'package:opencord/ui/widgets/oc_menu.dart';
import 'package:opencord/ui/widgets/section_label.dart';

/// The dock's microphone menu: the devices and noise suppression, the
/// volumes and what the microphone hears, then Deafen.
List<OcMenuEntry> voiceOptionEntries(BuildContext context, WidgetRef ref) {
  // Devices plugged in since voice last looked.
  ref.read(audioDeviceListProvider.notifier).refresh();
  return [
    _inputDevice(ref),
    _noiseSuppression(ref),
    _outputDevice(ref),
    const OcMenuDivider(),
    _volume(output: false),
    _inputLevel(),
    _volume(output: true),
    const OcMenuDivider(),
    OcMenuItem(
      label: 'Deafen',
      icon: OcIcons.headphones,
      toggle: true,
      shortcut: appShortcut(
        LogicalKeyboardKey.keyD,
        Theme.of(context).platform,
        shift: true,
      ),
      watchChecked: (ref) =>
          ref.watch(voiceSessionProvider.select((voice) => voice.deafened)),
      onSelected: ref.read(voiceSessionProvider.notifier).toggleDeafen,
    ),
  ];
}

/// The microphone's own menu, by Mute in the user panel.
List<OcMenuEntry> microphoneEntries(BuildContext context, WidgetRef ref) {
  ref.read(audioDeviceListProvider.notifier).refresh();
  return [
    _inputDevice(ref),
    _noiseSuppression(ref),
    const OcMenuDivider(),
    _volume(output: false),
    _inputLevel(),
    const OcMenuDivider(),
    voiceSettingsItem(context),
  ];
}

/// The speakers' own menu, by Deafen in the user panel.
List<OcMenuEntry> speakerEntries(BuildContext context, WidgetRef ref) {
  ref.read(audioDeviceListProvider.notifier).refresh();
  return [
    _outputDevice(ref),
    const OcMenuDivider(),
    _volume(output: true),
    const OcMenuDivider(),
    voiceSettingsItem(context),
  ];
}

OcMenuItem _inputDevice(WidgetRef ref) => _device(
  ref,
  label: 'Input device',
  icon: OcIcons.mic,
  devices: ref.read(audioDeviceListProvider).inputs,
  chosen: (audio) => audio.inputDevice,
  choose: (audio, device) => audio.withInput(device),
);

OcMenuItem _outputDevice(WidgetRef ref) => _device(
  ref,
  label: 'Output device',
  icon: OcIcons.volumeUp,
  devices: ref.read(audioDeviceListProvider).outputs,
  chosen: (audio) => audio.outputDevice,
  choose: (audio, device) => audio.withOutput(device),
);

/// One side's devices as a submenu, the chosen one's name under [label].
OcMenuItem _device(
  WidgetRef ref, {
  required String label,
  required IconData icon,
  required List<AudioDevice> devices,
  required String? Function(AudioSettings audio) chosen,
  required AudioSettings Function(AudioSettings audio, AudioDevice? device)
  choose,
}) {
  final update = ref.read(audioSettingsProvider.notifier).update;
  final choices = deviceChoices(devices);
  String? current(WidgetRef ref) =>
      ref.watch(audioSettingsProvider.select(chosen));
  return OcMenuItem(
    label: label,
    watchDetail: (ref) {
      final id = current(ref);
      return choices
          .firstWhere(
            (choice) => choice.$1?.id == id,
            orElse: () => choices.first,
          )
          .$2;
    },
    icon: icon,
    submenu: [
      for (final (device, name) in choices)
        OcMenuItem(
          label: name,
          watchChecked: (ref) => current(ref) == device?.id,
          onSelected: () => update((audio) => choose(audio, device)),
        ),
    ],
  );
}

OcMenuItem _noiseSuppression(WidgetRef ref) {
  final update = ref.read(audioSettingsProvider.notifier).update;
  NoiseSuppression current(WidgetRef ref) => ref.watch(
    audioSettingsProvider.select(
      (audio) => audio.noiseSuppression ?? NoiseSuppression.standard,
    ),
  );
  return OcMenuItem(
    label: 'Noise suppression',
    watchDetail: (ref) => _noiseLabel(current(ref)),
    icon: OcIcons.graphicEq,
    submenu: [
      for (final mode in NoiseSuppression.values)
        OcMenuItem(
          label: _noiseLabel(mode),
          watchChecked: (ref) => current(ref) == mode,
          onSelected: () => update((a) => a.copyWith(noiseSuppression: mode)),
        ),
    ],
  );
}

/// What the microphone hears, while the menu is open.
OcMenuCustom _inputLevel() => OcMenuCustom(
  (context) => const _Block(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionLabel('Input level'),
        SizedBox(height: 4),
        InputLevelMeter(),
      ],
    ),
  ),
);

String _noiseLabel(NoiseSuppression mode) => switch (mode) {
  NoiseSuppression.off => 'Off',
  NoiseSuppression.standard => 'Standard',
  NoiseSuppression.high => 'High',
};

/// A volume slider that follows the setting while the menu is open.
OcMenuCustom _volume({required bool output}) => OcMenuCustom(
  (context) => _Block(
    child: Consumer(
      builder: (context, ref, _) {
        final value = ref.watch(
          audioSettingsProvider.select(
            (audio) => output ? audio.outputVolume : audio.inputVolume,
          ),
        );
        return VolumeSlider(
          label: output ? 'Output volume' : 'Input volume',
          value: value,
          onChanged: (value) => ref
              .read(audioSettingsProvider.notifier)
              .update(
                (a) => output
                    ? a.copyWith(outputVolume: value)
                    : a.copyWith(inputVolume: value),
              ),
        );
      },
    ),
  ),
);

/// A menu's own control, inset like its rows.
class _Block extends StatelessWidget {
  const _Block({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Material(
    type: MaterialType.transparency,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 2),
      child: child,
    ),
  );
}
