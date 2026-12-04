import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:image/image.dart' as img;

import '../course_helper/utils/encrypt.dart';

/// 学习通滑块验证码白化模型识别结果
class SlideGapResult {
  final bool ok;
  final int x;
  final int y;
  final int x0;
  final int width;
  final int height;
  final int bgWidth;
  final int bgHeight;
  final double alpha;
  final double resid;
  final double ratio;
  final String reason;

  const SlideGapResult({
    required this.ok,
    this.x = -1,
    this.y = -1,
    this.x0 = 0,
    this.width = 0,
    this.height = 0,
    this.bgWidth = 0,
    this.bgHeight = 0,
    this.alpha = 0,
    this.resid = 0,
    this.ratio = 0,
    this.reason = '',
  });

  /// 还原拼图块移动到缺口所需提交给服务端的 X 坐标位移
  double submitX({double? originalWidth}) {
    final disp = (x - x0).toDouble();
    if (disp < 0) return 0;
    if (originalWidth != null && originalWidth > 0 && bgWidth > 0) {
      return disp * (originalWidth / bgWidth);
    }
    return disp;
  }
}

/// 白化模型门控常数（对齐 HFUTone web/cxgap.js 实测参数）
const double kCaptchaAlphaMin = 0.18;
const double kCaptchaAlphaMax = 0.42;
const double kCaptchaRatioMin = 1.05;
const int kCaptchaAlphaMask = 128;

/// 对已解码的 RGBA 四通道像素执行一维白化模型缺口匹配：
/// 真缺口满足 `B = α·255 + (1 - α)·S`（α 稳定在 0.26~0.30 左右），
/// 并通过 α 区间与最优/次优（排除 ±6px 邻域）残差比双重门控拦截误匹配。
SlideGapResult solveSlideCaptchaRgba({
  required Uint8List bgRgba,
  required int bgWidth,
  required int bgHeight,
  required Uint8List sliceRgba,
  required int sliceWidth,
  required int sliceHeight,
}) {
  if (bgRgba.isEmpty ||
      sliceRgba.isEmpty ||
      bgWidth <= 0 ||
      bgHeight <= 0 ||
      sliceWidth <= 0 ||
      sliceHeight <= 0) {
    return const SlideGapResult(ok: false, reason: '缺少验证码图片');
  }

  // 1) 定位拼图竖条中的不透明形状包围盒
  var minX = 1 << 30;
  var maxX = -1;
  var minY = 1 << 30;
  var maxY = -1;
  for (var y = 0; y < sliceHeight; y++) {
    for (var x = 0; x < sliceWidth; x++) {
      final a = sliceRgba[(y * sliceWidth + x) * 4 + 3];
      if (a > kCaptchaAlphaMask) {
        if (x < minX) minX = x;
        if (x > maxX) maxX = x;
        if (y < minY) minY = y;
        if (y > maxY) maxY = y;
      }
    }
  }
  if (maxX < 0) {
    return const SlideGapResult(ok: false, reason: '拼图没有可见区域');
  }

  final w = maxX - minX + 1;
  final h = maxY - minY + 1;
  if (w >= bgWidth || minY + h > bgHeight) {
    return SlideGapResult(
      ok: false,
      bgWidth: bgWidth,
      bgHeight: bgHeight,
      reason: '拼图和背景尺寸不匹配',
    );
  }

  // 2) 压平形状像素的 RGB 索引、原像素 S 与 T = (255 - S)
  final offs = <int>[];
  final sr = <int>[];
  final tt = <int>[];
  var sumTT = 0.0;
  for (var dy = 0; dy < h; dy++) {
    for (var dx = 0; dx < w; dx++) {
      final si = ((minY + dy) * sliceWidth + (minX + dx)) * 4;
      if (sliceRgba[si + 3] <= kCaptchaAlphaMask) continue;
      // 背景索引不带 minX：x 为搜索起点，避免重复计入一次左留白 x0
      final bi = ((minY + dy) * bgWidth + dx) * 4;
      for (var c = 0; c < 3; c++) {
        final s = sliceRgba[si + c];
        final t = 255 - s;
        offs.add(bi + c);
        sr.add(s);
        tt.add(t);
        sumTT += t * t;
      }
    }
  }
  final n = sr.length;
  if (n == 0 || sumTT <= 0) {
    return SlideGapResult(
      ok: false,
      bgWidth: bgWidth,
      bgHeight: bgHeight,
      reason: '拼图块太小',
    );
  }

  // 3) 逐个 x 搜索最优白化拟合：残差平方 = ΣD² - (ΣD·T)² / ΣT²
  final maxStart = bgWidth - w;
  final scores = Float64List(maxStart + 1);
  var best = double.infinity;
  var bestX = -1;
  var bestA = 0.0;

  for (var x0 = 0; x0 <= maxStart; x0++) {
    final shift = x0 * 4;
    var sumD2 = 0.0;
    var sumDT = 0.0;
    for (var k = 0; k < n; k++) {
      final d = bgRgba[offs[k] + shift] - sr[k];
      sumD2 += d * d;
      sumDT += d * tt[k];
    }
    final a = sumDT / sumTT;
    var r = double.infinity;
    if (a > 0.05 && a < 0.95) {
      final v = (sumD2 - (sumDT * sumDT) / sumTT) / n;
      r = v > 0 ? math.sqrt(v) : 0.0;
    }
    scores[x0] = r;
    if (r < best) {
      best = r;
      bestX = x0;
      bestA = a;
    }
  }
  if (bestX < 0 || !best.isFinite) {
    return SlideGapResult(
      ok: false,
      bgWidth: bgWidth,
      bgHeight: bgHeight,
      reason: '没有候选位置',
    );
  }

  // 4) 邻域外次优比，验证峰谷分离度
  var second = double.infinity;
  for (var x1 = 0; x1 <= maxStart; x1++) {
    if ((x1 - bestX).abs() > 6 && scores[x1] < second) {
      second = scores[x1];
    }
  }
  if (!second.isFinite) second = best;
  final ratio = best > 0 ? second / best : 0.0;

  final alphaRounded = (bestA * 1000).roundToDouble() / 1000;
  final residRounded = (best * 10).roundToDouble() / 10;
  final ratioRounded = (ratio * 100).roundToDouble() / 100;

  final ok =
      alphaRounded > kCaptchaAlphaMin &&
      alphaRounded < kCaptchaAlphaMax &&
      ratio >= kCaptchaRatioMin;
  var reason = '';
  if (!ok) {
    if (alphaRounded <= kCaptchaAlphaMin || alphaRounded >= kCaptchaAlphaMax) {
      reason = '白化比例异常 ($alphaRounded)，退回人工';
    } else {
      reason = '候选分离度不足 (${ratio.toStringAsFixed(2)})，退回人工';
    }
  }

  return SlideGapResult(
    ok: ok,
    x: bestX,
    y: minY,
    x0: minX,
    width: w,
    height: h,
    bgWidth: bgWidth,
    bgHeight: bgHeight,
    alpha: alphaRounded,
    resid: residRounded,
    ratio: ratioRounded,
    reason: reason,
  );
}

/// 解码图像字节并运行学习通滑块缺口白化模型求解（纯 Dart，全平台/Isolate 可用）
SlideGapResult solveSlideCaptcha(Uint8List bgBytes, Uint8List sliceBytes) {
  final bgDecoded = img.decodeImage(bgBytes);
  final sliceDecoded = img.decodeImage(sliceBytes);
  if (bgDecoded == null || sliceDecoded == null) {
    return const SlideGapResult(ok: false, reason: '无法解码验证码图片');
  }

  final bgRgbaImg = bgDecoded.convert(format: img.Format.uint8, numChannels: 4);
  final sliceRgbaImg = sliceDecoded.convert(
    format: img.Format.uint8,
    numChannels: 4,
  );

  return solveSlideCaptchaRgba(
    bgRgba: bgRgbaImg.toUint8List(),
    bgWidth: bgRgbaImg.width,
    bgHeight: bgRgbaImg.height,
    sliceRgba: sliceRgbaImg.toUint8List(),
    sliceWidth: sliceRgbaImg.width,
    sliceHeight: sliceRgbaImg.height,
  );
}

/// 纯 Dart 无头滑块验证码自动求解器（供中继后台及无头客户端静默拿 validate）
class HeadlessCaptchaSolver {
  static final RegExp _jsonpRe = RegExp(
    r'cx_captcha_function\((.+)\)',
    dotAll: true,
  );

  final Dio dio;

  HeadlessCaptchaSolver(this.dio);

  Future<String?> solve({
    required String referer,
    int maxAttempts = 2,
  }) async {
    final safeReferer = referer.isEmpty
        ? 'https://mobilelearn.chaoxing.com/'
        : referer;

    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      final ts = DateTime.now().millisecondsSinceEpoch;
      final confResp = await dio.get<dynamic>(
        'https://captcha.chaoxing.com/captcha/get/conf',
        queryParameters: {
          'callback': 'cx_captcha_function',
          'captchaId': Constant.cxCaptchaId,
          '_': '$ts',
        },
        options: Options(responseType: ResponseType.plain),
      );
      final conf = _parseJsonp(confResp.data?.toString() ?? '');
      final serviceTime = conf?['t'];
      if (serviceTime == null) continue;

      final captchaKey = EncryptionUtil.md5Hash(
        '$serviceTime${EncryptionUtil.getUuid()}',
      );
      final token =
          '${EncryptionUtil.md5Hash('$serviceTime${Constant.cxCaptchaId}slide$captchaKey')}:${(serviceTime is int ? serviceTime : int.tryParse('$serviceTime') ?? ts) + 300000}';
      final iv = EncryptionUtil.md5Hash(
        '${Constant.cxCaptchaId}slide$ts${EncryptionUtil.getUuid()}',
      );

      final imgMetaResp = await dio.get<dynamic>(
        'https://captcha.chaoxing.com/captcha/get/verification/image',
        queryParameters: {
          'callback': 'cx_captcha_function',
          'captchaId': Constant.cxCaptchaId,
          'type': 'slide',
          'version': '1.1.20',
          'captchaKey': captchaKey,
          'token': token,
          'referer': safeReferer,
          'iv': iv,
          '_': '${ts + 1}',
        },
        options: Options(responseType: ResponseType.plain),
      );
      final imgMeta = _parseJsonp(imgMetaResp.data?.toString() ?? '');
      if (imgMeta == null) continue;

      final vo = imgMeta['imageVerificationVo'];
      if (vo is! Map) continue;
      final shadeUrl = (vo['shadeImage'] ?? '').toString();
      final cutoutUrl = (vo['cutoutImage'] ?? '').toString();
      final challengeToken = (imgMeta['token'] ?? token).toString();
      final originalWidth = (vo['originalWidth'] as num?)?.toDouble();
      if (shadeUrl.isEmpty || cutoutUrl.isEmpty || challengeToken.isEmpty) {
        continue;
      }

      final images = await Future.wait([
        dio.get<List<int>>(
          shadeUrl,
          options: Options(
            responseType: ResponseType.bytes,
            headers: {'Referer': safeReferer},
          ),
        ),
        dio.get<List<int>>(
          cutoutUrl,
          options: Options(
            responseType: ResponseType.bytes,
            headers: {'Referer': safeReferer},
          ),
        ),
      ]);
      final bgBytes = Uint8List.fromList(images[0].data ?? const []);
      final sliceBytes = Uint8List.fromList(images[1].data ?? const []);
      if (bgBytes.isEmpty || sliceBytes.isEmpty) continue;

      final gap = solveSlideCaptcha(bgBytes, sliceBytes);
      if (!gap.ok) continue;

      final submitX = gap.submitX(originalWidth: originalWidth).round();
      final checkResp = await dio.get<dynamic>(
        'https://captcha.chaoxing.com/captcha/check/verification/result',
        queryParameters: {
          'callback': 'cx_captcha_function',
          'captchaId': Constant.cxCaptchaId,
          'type': 'slide',
          'token': challengeToken,
          'textClickArr': '[{"x":$submitX}]',
          'coordinate': '[]',
          'runEnv': '10',
          'version': '1.1.20',
          't': 'a',
          'iv': iv,
          '_': '${ts + 2}',
        },
        options: Options(
          headers: {'Referer': safeReferer},
          responseType: ResponseType.plain,
        ),
      );
      final checkData = _parseJsonp(checkResp.data?.toString() ?? '');
      if (checkData?['error'] == 0 && checkData?['result'] == true) {
        final extraRaw = checkData?['extraData']?.toString() ?? '';
        if (extraRaw.isNotEmpty) {
          final extra = jsonDecode(extraRaw);
          if (extra is Map && extra['validate'] != null) {
            final validate = extra['validate'].toString();
            if (validate.isNotEmpty) return validate;
          }
        }
      }
    }
    return null;
  }

  static Map<String, dynamic>? _parseJsonp(String raw) {
    final m = _jsonpRe.firstMatch(raw);
    if (m == null) return null;
    try {
      final decoded = jsonDecode(m.group(1)!.trim());
      return decoded is Map ? Map<String, dynamic>.from(decoded) : null;
    } catch (_) {
      return null;
    }
  }
}
