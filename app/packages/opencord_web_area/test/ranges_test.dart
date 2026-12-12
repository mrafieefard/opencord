import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:opencord_web_area/opencord_web_area.dart';

/// The rule for files a page reads (owner, 2026-12-07): a file above
/// [webAreaWholeFileBytes] comes only in pieces the page asks for with
/// `Range`, each at most [webAreaPieceBytes], so what waits for a slow page
/// is bounded. Small numbers stand in for the real ones here.
void main() {
  late Directory dir;
  late File file;
  const size = 100;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('ranges-');
    file = File('${dir.path}/f.bin')
      ..writeAsBytesSync(List.generate(size, (i) => i));
  });
  tearDown(() => dir.deleteSync(recursive: true));

  WebAreaResponse fileAnswer() => WebAreaResponse.file(
    status: 200,
    headers: const {'Content-Type': 'application/octet-stream'},
    path: file.path,
  );

  Future<WebAreaResponse> answer(String? range, {int whole = 64}) =>
      answerRange(fileAnswer(), range, wholeMax: whole, pieceMax: 10);

  /// The slice a native part streams: (offset, length).
  (int?, int?) slice(WebAreaResponse got) {
    expect(got.filePath, file.path);
    expect(got.body, isNull);
    return (got.fileOffset, got.fileLength);
  }

  test('a small file without Range is streamed whole', () async {
    final got = await answer(null, whole: size);
    expect(got.status, 200);
    expect(got.filePath, file.path);
    expect((got.fileOffset, got.fileLength), (null, null));
    expect(got.headers['Accept-Ranges'], 'bytes');
    expect(got.headers['Content-Type'], 'application/octet-stream');
  });

  test('a big file without Range is refused with its size', () async {
    final got = await answer(null, whole: size - 1);
    expect(got.status, 416);
    expect(got.body, isEmpty);
    expect(got.filePath, isNull);
    expect(got.headers['Content-Range'], 'bytes */$size');
    expect(got.headers['Accept-Ranges'], 'bytes');
  });

  test('a range is answered with at most one piece', () async {
    var got = await answer('bytes=5-8');
    expect(got.status, 206);
    expect(slice(got), (5, 4));
    expect(got.headers['Content-Range'], 'bytes 5-8/$size');
    expect(got.headers['Content-Type'], 'application/octet-stream');

    // Open-ended and too long: one piece only.
    got = await answer('bytes=0-');
    expect(slice(got), (0, 10));
    expect(got.headers['Content-Range'], 'bytes 0-9/$size');
    got = await answer('bytes=20-90');
    expect(slice(got), (20, 10));

    // Past the end: up to the end.
    got = await answer('bytes=95-200');
    expect(slice(got), (95, 5));
    expect(got.headers['Content-Range'], 'bytes 95-99/$size');
  });

  test('a suffix range gives the end of the file', () async {
    var got = await answer('bytes=-4');
    expect(got.status, 206);
    expect(slice(got), (96, 4));
    expect(got.headers['Content-Range'], 'bytes 96-99/$size');
    got = await answer('bytes=-500');
    expect(slice(got), (0, 10));
  });

  test('a big file is read in pieces with Range', () async {
    final got = await answer('bytes=40-', whole: size - 1);
    expect(got.status, 206);
    expect(slice(got), (40, 10));
  });

  // A media element's player takes the end of an answer for the end of the
  // file, so it gets the whole rest of it.
  test('a media element gets the rest of the file in one answer', () async {
    final got = await answerRange(
      fileAnswer(),
      'bytes=20-',
      media: true,
      wholeMax: size,
      pieceMax: 10,
    );
    expect(got.status, 206);
    expect(slice(got), (20, 80));
    expect(got.headers['Content-Range'], 'bytes 20-99/$size');
  });

  // Anything short of the end is a piece the native part reads into memory.
  test('a media range that stops short of the end is cut to a piece', () async {
    final got = await answerRange(
      fileAnswer(),
      'bytes=0-89',
      media: true,
      wholeMax: size,
      pieceMax: 10,
    );
    expect(slice(got), (0, 10));
  });

  test('a media element gets no file too big to send whole', () async {
    for (final asked in [null, 'bytes=20-']) {
      final got = await answerRange(
        fileAnswer(),
        asked,
        media: true,
        wholeMax: size - 1,
        pieceMax: 10,
      );
      expect(got.status, 416, reason: '$asked');
      expect(got.body, isEmpty, reason: '$asked');
    }
  });

  test('only the first of several ranges is answered', () async {
    final got = await answer('bytes=3-4, 10-12');
    expect(got.status, 206);
    expect(slice(got), (3, 2));
    expect(got.headers['Content-Range'], 'bytes 3-4/$size');
  });

  test('a range past the end is not satisfiable', () async {
    for (final asked in ['bytes=100-', 'bytes=150-160', 'bytes=-0']) {
      final got = await answer(asked);
      expect(got.status, 416, reason: asked);
      expect(got.headers['Content-Range'], 'bytes */$size', reason: asked);
      expect(got.body, isEmpty, reason: asked);
    }
  });

  test('a Range that is not bytes or not valid is ignored', () async {
    for (final asked in ['items=0-5', 'bytes=8-3', 'bytes=x-', 'bytes=']) {
      final small = await answer(asked, whole: size);
      expect(small.status, 200, reason: asked);
      expect(small.filePath, file.path, reason: asked);
      final big = await answer(asked, whole: size - 1);
      expect(big.status, 416, reason: asked);
    }
  });

  test('answers that are not a whole file pass unchanged', () async {
    final bytes = WebAreaResponse.bytes(
      status: 200,
      headers: const {'Content-Type': 'image/png'},
      bytes: Uint8List.fromList([1, 2, 3]),
    );
    expect(identical(await answerRange(bytes, 'bytes=0-1'), bytes), isTrue);
    final missing = WebAreaResponse.file(
      status: 404,
      headers: const {},
      path: file.path,
    );
    expect(identical(await answerRange(missing, null), missing), isTrue);
    final gone = WebAreaResponse.file(
      status: 200,
      headers: const {},
      path: '${dir.path}/not-there',
    );
    expect(identical(await answerRange(gone, 'bytes=0-1'), gone), isTrue);
  });

  test('the real limits', () {
    expect(webAreaWholeFileBytes, 64 << 20);
    expect(webAreaPieceBytes, 8 << 20);
  });
}
