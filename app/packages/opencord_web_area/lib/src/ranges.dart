import 'dart:io';
import 'dart:typed_data';

import 'platform.dart';

/// The biggest file a page gets whole, without `Range`.
const webAreaWholeFileBytes = 64 << 20;

/// The most of a file one answer to a `Range` request carries.
const webAreaPieceBytes = 8 << 20;

/// A file answer as the page may have it (owner, 2026-12-07).
///
/// No system web view tells the app how far the page has read: each reads
/// a file answer as fast as the disk gives it and keeps what the page
/// hasn't taken. So a file comes whole only up to [wholeMax] bytes; above
/// that, a request without `Range` gets `416` with
/// `Content-Range: bytes */<size>`, and the page reads it in pieces. A
/// `Range` request, for any file, gets `206` with at most [pieceMax] bytes
/// of its first range, a slice the native part reads from disk; an
/// open-ended `bytes=N-` is cut to one piece. A range starting past the
/// end gets `416`. A `Range` that isn't valid bytes is ignored. Every file
/// answer says `Accept-Ranges: bytes`. Anything but a whole file (`200`
/// with a path) is left as it is, as is a file that can't be read here.
///
/// [media] marks a media element's request, which only the Linux part tells
/// apart: its player takes the end of an answer for the end of the file, so
/// it gets all the rest of a file up to [wholeMax] in one answer, and a
/// bigger file not at all (`416`).
Future<WebAreaResponse> answerRange(
  WebAreaResponse response,
  String? range, {
  bool media = false,
  int wholeMax = webAreaWholeFileBytes,
  int pieceMax = webAreaPieceBytes,
}) async {
  final path = response.filePath;
  if (path == null || response.status != 200) return response;
  final int size;
  try {
    size = await File(path).length();
  } on FileSystemException {
    return response;
  }
  final headers = {...response.headers, 'Accept-Ranges': 'bytes'};
  Map<String, String> without(String name) => {
    for (final entry in headers.entries)
      if (entry.key.toLowerCase() != name) entry.key: entry.value,
  };
  WebAreaResponse unsatisfiable() => WebAreaResponse.bytes(
    status: 416,
    headers: {...without('content-type'), 'Content-Range': 'bytes */$size'},
    bytes: Uint8List(0),
  );

  if (media && size > wholeMax) return unsatisfiable();
  final asked = range == null ? null : _firstRange(range);
  if (asked == null) {
    if (size > wholeMax) return unsatisfiable();
    return WebAreaResponse.file(status: 200, headers: headers, path: path);
  }
  final (int start, int end) span;
  switch (asked) {
    case (final int first, final int? last) when first >= 0:
      if (first >= size) return unsatisfiable();
      span = (first, last == null || last >= size ? size - 1 : last);
    case (_, final int? suffix):
      if (suffix == null || suffix == 0 || size == 0) return unsatisfiable();
      span = (suffix >= size ? 0 : size - suffix, size - 1);
  }
  final start = span.$1;
  // All the rest of the file is streamed from disk; anything short of the
  // end is held in memory, so it stays one piece for a media element too.
  final rest = media && span.$2 == size - 1;
  final cut = !rest && span.$2 - start + 1 > pieceMax;
  final end = cut ? start + pieceMax - 1 : span.$2;
  return WebAreaResponse.file(
    status: 206,
    headers: {...headers, 'Content-Range': 'bytes $start-$end/$size'},
    path: path,
    offset: start,
    length: end - start + 1,
  );
}

/// The first range of a `bytes=` header: `(first, last)` with `last` null
/// for `first-`, or `(-1, suffix)` for `-suffix`. Null when the header
/// isn't valid bytes ranges (then it's ignored, RFC 9110 §14.2).
(int, int?)? _firstRange(String header) {
  final equals = header.indexOf('=');
  if (equals < 0) return null;
  if (header.substring(0, equals).trim().toLowerCase() != 'bytes') {
    return null;
  }
  final spec = header.substring(equals + 1).split(',').first.trim();
  final match = RegExp(r'^(\d*)-(\d*)$').firstMatch(spec);
  if (match == null) return null;
  final first = match.group(1)!;
  final last = match.group(2)!;
  if (first.isEmpty) {
    if (last.isEmpty) return null;
    return (-1, int.parse(last));
  }
  final from = int.parse(first);
  if (last.isEmpty) return (from, null);
  final to = int.parse(last);
  if (to < from) return null;
  return (from, to);
}
