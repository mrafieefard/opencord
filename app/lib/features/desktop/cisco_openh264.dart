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

  /// The status now and whenever it changes.
  Stream<frb.CiscoOpenH264Status> get status;

  /// Tries the download again now.
  void retry();

  /// Where Cisco serves this computer's build.
  String? get url;

  /// Keeps a copy the user downloaded; false if it isn't Cisco's.
  Future<bool> installFile(String path);
}

/// The mock, the phones and macOS (which has VideoToolbox).
class NoCiscoOpenH264 implements CiscoOpenH264 {
  const NoCiscoOpenH264();

  @override
  bool get supported => false;

  @override
  void setEnabled(bool enabled) {}

  @override
  Stream<frb.CiscoOpenH264Status> get status => const Stream.empty();

  @override
  void retry() {}

  @override
  String? get url => null;

  @override
  Future<bool> installFile(String path) async => false;
}

class CoreCiscoOpenH264 implements CiscoOpenH264 {
  const CoreCiscoOpenH264();

  @override
  bool get supported => frb.ciscoOpenH264Supported();

  @override
  void setEnabled(bool enabled) => frb.setCiscoOpenH264(enabled: enabled);

  @override
  Stream<frb.CiscoOpenH264Status> get status => frb.ciscoOpenH264Status();

  @override
  void retry() => frb.retryCiscoOpenH264();

  @override
  String? get url => frb.ciscoOpenH264Url();

  @override
  Future<bool> installFile(String path) => frb.installCiscoOpenH264(path: path);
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

final ciscoOpenH264StatusProvider = StreamProvider<frb.CiscoOpenH264Status>(
  (ref) => ref.watch(ciscoOpenH264Provider).status,
);

/// Video can't be sent, and the codec that would fix it is missing.
final ciscoOpenH264BlocksVideoProvider = Provider<bool>((ref) {
  final status = ref.watch(ciscoOpenH264StatusProvider).value;
  return status != null &&
      status.noEncoder &&
      status.download == frb.CiscoOpenH264Download.failed;
});
