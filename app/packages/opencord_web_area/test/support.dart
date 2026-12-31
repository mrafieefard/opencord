import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:opencord_web_area/opencord_web_area.dart';

/// Answers every url with its own text.
class EchoFiles implements WebAreaFiles {
  final fetched = <String>[];

  @override
  Future<WebAreaResponse> fetch(String url) async {
    fetched.add(url);
    return WebAreaResponse.bytes(
      status: 200,
      headers: const {'content-type': 'text/html'},
      bytes: Uint8List.fromList(utf8.encode(url)),
    );
  }
}

WebAreaConfig config({WebAreaFiles? files, bool devTools = false}) =>
    WebAreaConfig(
      storageId: 'p-abc',
      origin: 'opencord-plugin://p-abc',
      entryUrl: 'opencord-plugin://p-abc/web/index.html',
      initScript: 'window.opencord = {};',
      devTools: devTools,
      files: files ?? EchoFiles(),
    );

/// A 1×1 red PNG.
final onePixelPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg==',
);
