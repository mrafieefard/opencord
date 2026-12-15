/// A plugin's web app shown by the system's web view, inside a Flutter
/// widget (web apps design §9.1, plan Task 3).
///
/// The controller owns the native view; [WebArea] only places it. The
/// native parts speak the channel protocol of [ChannelWebAreaPlatform].
library;

export 'src/channel_platform.dart';
export 'src/controller.dart';
export 'src/fake_platform.dart';
export 'src/log.dart';
export 'src/platform.dart';
export 'src/ranges.dart';
export 'src/web_area.dart';
