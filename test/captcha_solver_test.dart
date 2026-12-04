import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/classroom_core/captcha_solver.dart';
import 'package:image/image.dart' as img;

Uint8List _solidRgba(int w, int h, int r, int g, int b, int a) {
  final out = Uint8List(w * h * 4);
  for (var i = 0; i < w * h; i++) {
    out[i * 4] = r;
    out[i * 4 + 1] = g;
    out[i * 4 + 2] = b;
    out[i * 4 + 3] = a;
  }
  return out;
}

void main() {
  group('学习通滑块白化模型求解器', () {
    test('带纹理背景 + alpha=0.28 白化缺口 + 干扰块可准确求解位移', () {
      const bgW = 320;
      const bgH = 160;
      const sliceW = 56;
      const sliceH = 160;
      const x0 = 8;
      const trueX = 172;
      const shapeTop = 50;
      const shapeSize = 44;
      const alpha = 0.28;

      final bg = img.Image(width: bgW, height: bgH, numChannels: 4);
      final slice = img.Image(width: sliceW, height: sliceH, numChannels: 4);

      // 填充具有丰富纹理的非平坦背景，确保邻域分离度达标
      for (var y = 0; y < bgH; y++) {
        for (var x = 0; x < bgW; x++) {
          final r = ((x * 7 + y * 5) % 140) + 40;
          final g = ((x * 3 + y * 11) % 140) + 40;
          final b = ((x * 13 + y * 3) % 140) + 40;
          bg.setPixelRgba(x, y, r, g, b, 255);
        }
      }

      // 构造透明底上的拼图块（x0=8 起宽 44、高 44），并提取真缺口原像素 S
      for (var y = 0; y < sliceH; y++) {
        for (var x = 0; x < sliceW; x++) {
          final inShape =
              x >= x0 &&
              x < x0 + shapeSize &&
              y >= shapeTop &&
              y < shapeTop + shapeSize;
          if (!inShape) {
            slice.setPixelRgba(x, y, 0, 0, 0, 0);
            continue;
          }
          final dx = x - x0;
          final orig = bg.getPixel(trueX + dx, y);
          final sr = orig.r.toInt();
          final sg = orig.g.toInt();
          final sb = orig.b.toInt();
          slice.setPixelRgba(x, y, sr, sg, sb, 255);

          // 真缺口满足白化混合模型 B = alpha * 255 + (1 - alpha) * S
          final br = (alpha * 255 + (1 - alpha) * sr).round().clamp(0, 255);
          final bgc = (alpha * 255 + (1 - alpha) * sg).round().clamp(0, 255);
          final bb = (alpha * 255 + (1 - alpha) * sb).round().clamp(0, 255);
          bg.setPixelRgba(trueX + dx, y, br, bgc, bb, 255);

          // 在 x=80 处叠加一个过白且形状纹理被破坏的干扰块 (alpha=0.70, 额外噪点)
          final fakeR = ((0.70 * 255 + 0.30 * sr) + ((dx + y) % 35 - 17))
              .round()
              .clamp(0, 255);
          final fakeG = ((0.70 * 255 + 0.30 * sg) + ((dx * 2 + y) % 35 - 17))
              .round()
              .clamp(0, 255);
          final fakeB = ((0.70 * 255 + 0.30 * sb) + ((dx + y * 2) % 35 - 17))
              .round()
              .clamp(0, 255);
          bg.setPixelRgba(80 + dx, y, fakeR, fakeG, fakeB, 255);
        }
      }

      final bgPng = Uint8List.fromList(img.encodePng(bg));
      final slicePng = Uint8List.fromList(img.encodePng(slice));

      final res = solveSlideCaptcha(bgPng, slicePng);
      expect(res.ok, isTrue, reason: res.reason);
      expect(res.x, trueX);
      expect(res.x0, x0);
      expect(res.alpha, inExclusiveRange(kCaptchaAlphaMin, kCaptchaAlphaMax));
      expect(res.ratio, greaterThanOrEqualTo(kCaptchaRatioMin));
      expect(res.submitX(originalWidth: 640), closeTo((trueX - x0) * 2, 0.001));
    });

    test('alpha 超出安全区间时拒识并退回人工', () {
      const bgW = 120;
      const bgH = 60;
      const sliceW = 30;
      const sliceH = 60;

      final bg = _solidRgba(bgW, bgH, 100, 100, 100, 255);
      final slice = Uint8List(sliceW * sliceH * 4);

      for (var y = 0; y < bgH; y++) {
        for (var x = 0; x < bgW; x++) {
          final i = (y * bgW + x) * 4;
          bg[i] = (x * 9 + y * 3) % 120 + 20;
          bg[i + 1] = (x * 5 + y * 7) % 120 + 20;
          bg[i + 2] = (x * 11 + y * 2) % 120 + 20;
        }
      }

      // 用 alpha=0.60 (> kCaptchaAlphaMax=0.42) 构造缺口
      for (var y = 10; y < 34; y++) {
        for (var x = 4; x < 24; x++) {
          final dx = x - 4;
          final bi = (y * bgW + (60 + dx)) * 4;
          final si = (y * sliceW + x) * 4;
          slice[si] = bg[bi];
          slice[si + 1] = bg[bi + 1];
          slice[si + 2] = bg[bi + 2];
          slice[si + 3] = 255;

          bg[bi] = (0.60 * 255 + 0.40 * slice[si]).round();
          bg[bi + 1] = (0.60 * 255 + 0.40 * slice[si + 1]).round();
          bg[bi + 2] = (0.60 * 255 + 0.40 * slice[si + 2]).round();
        }
      }

      final res = solveSlideCaptchaRgba(
        bgRgba: bg,
        bgWidth: bgW,
        bgHeight: bgH,
        sliceRgba: slice,
        sliceWidth: sliceW,
        sliceHeight: sliceH,
      );
      expect(res.ok, isFalse);
      expect(res.reason, contains('白化比例异常'));
    });

    test('全平坦背景导致候选分离度不足时拒识', () {
      final bg = _solidRgba(100, 50, 120, 120, 120, 255);
      final slice = Uint8List(24 * 50 * 4);
      // 块本身同样也是 (80,80,80)，导致每个位置都具有相同 alpha=(120-80)/(255-80)≈0.228 且 ratio=1.0
      for (var y = 10; y < 30; y++) {
        for (var x = 2; x < 20; x++) {
          final si = (y * 24 + x) * 4;
          slice[si] = 80;
          slice[si + 1] = 80;
          slice[si + 2] = 80;
          slice[si + 3] = 255;
        }
      }
      final res = solveSlideCaptchaRgba(
        bgRgba: bg,
        bgWidth: 100,
        bgHeight: 50,
        sliceRgba: slice,
        sliceWidth: 24,
        sliceHeight: 50,
      );
      expect(res.ok, isFalse);
      expect(res.reason, contains('分离度不足'));
    });
  });
}
