import 'dart:io';

import 'package:flutter/widgets.dart';

import 'package:opencord/core/logs/app_log.dart';
import 'package:opencord/features/desktop/installation.dart';
import 'package:opencord/src/rust/api/logs.dart' show LogLevel;
import 'package:opencord/ui/widgets/toast.dart';

/// Restarts on the waiting update, from the square or Settings: a launcher
/// that won't start is logged and said in a toast, and Opencord stays open.
Future<void> restartForUpdate(
  BuildContext context,
  Installation installation,
) async {
  try {
    await installation.restart();
  } on ProcessException catch (error) {
    appLog(
      "the update restart didn't start the launcher: ${error.message}",
      name: 'updates',
      level: LogLevel.warn,
    );
    if (context.mounted) {
      showOcToast(context, "Couldn't restart: ${error.message}");
    }
  }
}
