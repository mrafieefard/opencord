import 'dart:ui';

/// A [Path] from the flat path data the icon build script writes: 0 move,
/// 1 line, 2 cubic, 3 close, each followed by its points.
Path pathFromData(List<double> data) {
  final path = Path();
  var i = 0;
  while (i < data.length) {
    switch (data[i++].toInt()) {
      case 0:
        path.moveTo(data[i], data[i + 1]);
        i += 2;
      case 1:
        path.lineTo(data[i], data[i + 1]);
        i += 2;
      case 2:
        path.cubicTo(
          data[i],
          data[i + 1],
          data[i + 2],
          data[i + 3],
          data[i + 4],
          data[i + 5],
        );
        i += 6;
      default:
        path.close();
    }
  }
  return path;
}
