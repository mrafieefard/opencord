import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Adds the licenses of the bundled fonts and the emoji list to the app's
/// license page, and Cisco's terms for the OpenH264 it downloads (D100).
void registerFontLicenses() {
  LicenseRegistry.addLicense(() async* {
    for (final (package, file) in const [
      ('Inter', 'Inter-OFL.txt'),
      ('JetBrains Mono', 'JetBrainsMono-OFL.txt'),
      ('Solar Icons', 'Solar-CC-BY-4.0.txt'),
      ('emoji-data', 'emoji-data-MIT.txt'),
      ('Twemoji', 'Twemoji-CC-BY-4.0.txt'),
      // Finds the person for the camera's background.
      ('MediaPipe Selfie Segmentation', 'MediaPipe-Apache-2.0.txt'),
      (
        'OpenH264 Video Codec provided by Cisco Systems, Inc.',
        'OpenH264-BINARY_LICENSE.txt',
      ),
    ]) {
      final text = await rootBundle.loadString('assets/licenses/$file');
      yield LicenseEntryWithLineBreaks([package], text);
    }
  });
}
