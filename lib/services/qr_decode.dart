import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as image;
import 'package:zxing2/qrcode.dart';

Result? _readQr(image.Image frame) {
  final pixels = Int32List(frame.width * frame.height);
  var index = 0;
  for (final pixel in frame) {
    pixels[index++] =
        (pixel.r.toInt() << 16) | (pixel.g.toInt() << 8) | pixel.b.toInt();
  }
  try {
    return QRCodeReader().decode(
      BinaryBitmap(
        HybridBinarizer(RGBLuminanceSource(frame.width, frame.height, pixels)),
      ),
    );
  } catch (_) {
    return null;
  }
}

String? decodeQr(Uint8List bytes) {
  final frame = image.decodeImage(bytes);
  return frame == null ? null : _readQr(frame)?.text;
}

Uint8List encodeQrPreview(
  String text, {
  ErrorCorrectionLevel? level,
}) {
  final matrix = Encoder.encode(text, level ?? ErrorCorrectionLevel.m).matrix!;
  const unit = 5, margin = 4;
  final frame = image.Image(
    width: (matrix.width + margin * 2) * unit,
    height: (matrix.height + margin * 2) * unit,
  );
  image.fill(frame, color: image.ColorRgb8(255, 255, 255));
  for (var y = 0; y < matrix.height; y++) {
    for (var x = 0; x < matrix.width; x++) {
      if (matrix.get(x, y) != 1) continue;
      final left = (x + margin) * unit, top = (y + margin) * unit;
      image.fillRect(
        frame,
        x1: left,
        y1: top,
        x2: left + unit - 1,
        y2: top + unit - 1,
        color: image.ColorRgb8(0, 0, 0),
      );
    }
  }
  return image.encodePng(frame);
}

class PptCode {
  final String text;
  final Uint8List preview;
  const PptCode(this.text, this.preview);
}

PptCode? decodePptCode(Uint8List bytes) {
  final frame = image.decodeImage(bytes);
  if (frame == null) return null;
  final result = _readQr(frame);
  if (result == null || result.text.isEmpty) return null;
  final points = result.resultPoints;
  if (points.length < 3) return PptCode(result.text, bytes);
  final xs = points.map((p) => p.x);
  final ys = points.map((p) => p.y);
  final minX = xs.reduce(math.min), maxX = xs.reduce(math.max);
  final minY = ys.reduce(math.min), maxY = ys.reduce(math.max);
  // Finder pattern centers are inset from the edge of the QR code.
  final margin = math.max(maxX - minX, maxY - minY) * .4;
  final x = (minX - margin).floor().clamp(0, frame.width - 1);
  final y = (minY - margin).floor().clamp(0, frame.height - 1);
  final right = (maxX + margin).ceil().clamp(x + 1, frame.width);
  final bottom = (maxY + margin).ceil().clamp(y + 1, frame.height);
  final crop = image.copyCrop(
    frame,
    x: x,
    y: y,
    width: right - x,
    height: bottom - y,
  );
  return PptCode(result.text, image.encodePng(crop));
}
