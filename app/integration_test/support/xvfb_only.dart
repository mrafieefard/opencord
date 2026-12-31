import 'dart:io';

/// Why input and screenshots must not run here, or null when this is the
/// Xvfb that app/tool/check_plugin_pages.sh started: it sets PP_INSIDE=1,
/// and DISPLAY's X server, named by its lock file, is a process called
/// Xvfb. Anything else (the owner's desktop, an Xwayland, a remote display)
/// is refused: no input injection outside Xvfb.
String? whyNotInsideXvfb(
  Map<String, String> env,
  String? Function(String path) read,
) {
  if (env['PP_INSIDE'] != '1') return 'not run by check_plugin_pages.sh';
  final display = env['DISPLAY'] ?? '';
  final number = RegExp(r'^:(\d+)(\.\d+)?$').firstMatch(display)?.group(1);
  if (number == null) return 'DISPLAY "$display" is not a local display';
  final pid = int.tryParse(read('/tmp/.X$number-lock')?.trim() ?? '');
  if (pid == null) return 'display :$number has no X server lock';
  final server = read('/proc/$pid/comm')?.trim();
  if (server != 'Xvfb') return 'display :$number is $server, not Xvfb';
  return null;
}

String? _read(String path) {
  try {
    return File(path).readAsStringSync();
  } on FileSystemException {
    return null;
  }
}

/// Runs [program] (xdotool, ImageMagick's import) only inside the live
/// script's Xvfb; anywhere else it throws, and nothing runs.
Future<ProcessResult> runInsideXvfb(String program, List<String> args) {
  final why = whyNotInsideXvfb(Platform.environment, _read);
  if (why != null) {
    throw StateError('refused to run $program: $why');
  }
  return Process.run(program, args);
}
