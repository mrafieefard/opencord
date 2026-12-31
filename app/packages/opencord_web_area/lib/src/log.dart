import 'package:flutter/foundation.dart';

/// Where the package's lines go.
typedef WebAreaLogger = void Function(String message);

/// The app routes these into its own log; alone, they go to the console.
WebAreaLogger webAreaLogger = debugPrint;
