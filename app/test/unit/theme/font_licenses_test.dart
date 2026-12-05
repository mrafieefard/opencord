import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opencord/features/desktop/cisco_openh264.dart';
import 'package:opencord/ui/theme/font_licenses.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test("the licenses page carries Cisco's terms for its OpenH264", () async {
    registerFontLicenses();

    final cisco = await LicenseRegistry.licenses
        .where((entry) => entry.packages.contains(ciscoOpenH264Credit))
        .toList();

    expect(cisco, hasLength(1));
    final text = cisco.single.paragraphs.map((p) => p.text).join('\n');
    expect(text, contains('AVC/H.264 Patent Portfolio'));
    expect(text, contains('OpenH264 Video Codec provided by Cisco Systems'));
  });
}
