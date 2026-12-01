import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:opencord/core/settings/app_settings.dart';
import 'package:opencord/src/rust/api/client.dart' as frb;

/// The words Cisco's licence asks for where its OpenH264 is switched on and
/// off (D100).
const ciscoOpenH264Credit =
    'OpenH264 Video Codec provided by Cisco Systems, Inc.';

/// Cisco's OpenH264, the video encoder used when the graphics card has none
/// that opens (D100).
abstract interface class CiscoOpenH264 {
  /// Whether this computer can use it; the switch is hidden where not.
  bool get supported;

  /// On downloads it from Cisco if this computer lacks it.
  void setEnabled(bool enabled);
}

/// The mock, the phones and macOS (which has VideoToolbox).
class NoCiscoOpenH264 implements CiscoOpenH264 {
  const NoCiscoOpenH264();

  @override
  bool get supported => false;

  @override
  void setEnabled(bool enabled) {}
}

class CoreCiscoOpenH264 implements CiscoOpenH264 {
  const CoreCiscoOpenH264();

  @override
  bool get supported => frb.ciscoOpenH264Supported();

  @override
  void setEnabled(bool enabled) => frb.setCiscoOpenH264(enabled: enabled);
}

/// Overridden in `main` once the core runs.
final ciscoOpenH264Provider = Provider<CiscoOpenH264>(
  (ref) => const NoCiscoOpenH264(),
);

/// Keeps the core's switch matching the setting, from the start.
final ciscoOpenH264BindingProvider = Provider<void>((ref) {
  final codec = ref.watch(ciscoOpenH264Provider);
  if (!codec.supported) return;
  ref.listen(
    appSettingsProvider.select((settings) => settings.ciscoOpenH264),
    (_, enabled) => codec.setEnabled(enabled),
    fireImmediately: true,
  );
});
