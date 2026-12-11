import 'package:flutter_test/flutter_test.dart';

import '../../../integration_test/support/xvfb_only.dart';

/// Files as /proc and /tmp would show them: an X server's lock file holds
/// its pid, and `/proc/<pid>/comm` its program's name.
String? Function(String) _files(Map<String, String> files) =>
    (path) => files[path];

const _inside = {'PP_INSIDE': '1', 'DISPLAY': ':99'};

void main() {
  // Fails if the guard lets input or screenshots through on a display that
  // isn't an Xvfb the live script started: the owner's desktop is never
  // driven (no input injection outside Xvfb).
  test('only_the_live_scripts_xvfb_may_be_driven', () {
    final xvfb = _files({
      '/tmp/.X99-lock': '     4242\n',
      '/proc/4242/comm': 'Xvfb\n',
    });
    expect(whyNotInsideXvfb(_inside, xvfb), isNull);
    expect(whyNotInsideXvfb({..._inside, 'DISPLAY': ':99.0'}, xvfb), isNull);

    final refused = {
      'no script': whyNotInsideXvfb({'DISPLAY': ':99'}, xvfb),
      'script flag not 1': whyNotInsideXvfb({
        ..._inside,
        'PP_INSIDE': 'yes',
      }, xvfb),
      'no display': whyNotInsideXvfb({'PP_INSIDE': '1'}, xvfb),
      'a remote display': whyNotInsideXvfb({
        ..._inside,
        'DISPLAY': 'host:99',
      }, xvfb),
      'no lock file': whyNotInsideXvfb(_inside, _files({})),
      'a lock without a pid': whyNotInsideXvfb(
        _inside,
        _files({'/tmp/.X99-lock': 'x'}),
      ),
      'a desktop X server': whyNotInsideXvfb(
        _inside,
        _files({'/tmp/.X99-lock': '4242', '/proc/4242/comm': 'Xwayland\n'}),
      ),
      'Xorg': whyNotInsideXvfb(
        _inside,
        _files({'/tmp/.X99-lock': '4242', '/proc/4242/comm': 'Xorg'}),
      ),
      'no such process': whyNotInsideXvfb(
        _inside,
        _files({'/tmp/.X99-lock': '4242'}),
      ),
    };
    for (final MapEntry(key: what, value: why) in refused.entries) {
      expect(why, isNotNull, reason: what);
    }
  });
}
