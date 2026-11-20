import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as image;
import 'package:path/path.dart' as p;
import 'package:zxing2/qrcode.dart';
import '../models/settings.dart';
import 'playback.dart';
import 'storage.dart';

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

/// Read the decoded PPT frame from the current player, including RTMP, without
/// opening a second network connection or saving a classroom frame to disk.
Future<Uint8List?> captureLivePpt(PlaybackController playback) async {
  final course = playback.course;
  for (final tile in List.of(playback.tiles)) {
    if (!tile.source.isPpt || !tile.source.live || !tile.liveFrameReady) {
      continue;
    }
    final player = tile.player;
    final generation = tile.generation;
    try {
      final bytes = await player
          .screenshot(format: 'image/png')
          .timeout(const Duration(seconds: 2));
      if (playback.course != course) return null;
      if (bytes != null &&
          playback.tiles.contains(tile) &&
          tile.player == player &&
          generation == tile.generation &&
          tile.liveFrameReady) {
        return bytes;
      }
    } catch (_) {
      // The stream may have closed or reconnected during frame capture.
    }
  }
  return null;
}

class PptScanner extends ChangeNotifier {
  final PlaybackController playback;
  Timer? _timer;
  bool _background = false;
  bool _visible = false;
  bool _busy = false;
  bool _closed = false;
  PptCode? code;
  String status = '等待 PPT 直播画面…';

  PptScanner(this.playback);

  bool get background => _background;

  void setBackground(bool value) {
    if (_background == value || _closed) return;
    _background = value;
    _update();
  }

  void setVisible(bool value) {
    if (_closed) return;
    _visible = value;
    _update();
  }

  void _update() {
    _timer?.cancel();
    if (_background || _visible) {
      _timer = Timer.periodic(
        Duration(seconds: _visible ? 1 : 2),
        (_) => unawaited(_scan()),
      );
      unawaited(_scan());
    } else {
      code = null;
    }
    notifyListeners();
  }

  Future<void> _scan() async {
    if (_busy || _closed) return;
    _busy = true;
    final course = playback.course;
    try {
      final bytes = await captureLivePpt(playback);
      final found = bytes == null ? null : await compute(decodePptCode, bytes);
      if (playback.course != course) return;
      _publish(found, bytes == null ? '等待 PPT 直播画面…' : '正在扫描当前 PPT 画面…');
    } catch (_) {
      _publish(null, '这一帧无法识别，正在继续扫描…');
    } finally {
      _busy = false;
    }
  }

  void _publish(PptCode? found, String message) {
    if (_closed || (!_visible && !_background)) return;
    if (code?.text == found?.text && status == message) return;
    code = found;
    status = message;
    notifyListeners();
  }

  void close() {
    _closed = true;
    _timer?.cancel();
    super.dispose();
  }
}

class QrNotifier {
  final AppStorage storage;
  final PlaybackController playback;
  AppSettings settings;
  final void Function(String) onMessage;
  Timer? _timer;
  bool _busy = false;
  bool _closed = false;
  final Map<String, DateTime> _lastHit = {};
  QrNotifier(this.storage, this.playback, this.settings, this.onMessage);
  void restart() {
    _timer?.cancel();
    if (settings.qrAuto) {
      _timer = Timer.periodic(
        Duration(seconds: settings.qrInterval.clamp(10, 600)),
        (_) => unawaited(detect()),
      );
    }
  }

  Future<void> detect({bool force = false}) async {
    if (_busy || _closed) return;
    _busy = true;
    try {
      final tiles = playback.tiles.where((t) => t.source.isPpt).toList();
      if (tiles.isEmpty) {
        if (force) onMessage('请先在工作台播放 PPT 通道。');
        return;
      }
      for (final tile in tiles) {
        final bytes = await tile.player.screenshot(format: 'image/png');
        if (bytes == null || _closed) continue;
        final text = await compute(decodeQr, bytes);
        if (text == null || text.isEmpty || _closed) continue;
        final key = '${playback.course?.id}:$text';
        final last = _lastHit[key];
        if (!force &&
            last != null &&
            DateTime.now().difference(last).inSeconds < settings.qrCooldown) {
          continue;
        }
        final folder = Directory(p.join(storage.root.path, 'qr_snapshots'));
        await folder.create(recursive: true);
        final file = File(
          p.join(folder.path, '${DateTime.now().millisecondsSinceEpoch}.png'),
        );
        await file.writeAsBytes(bytes);
        onMessage('检测到课堂二维码，截图已保存。');
        final secret = await storage.secret('feishu_secret');
        if (settings.feishuAppId.isNotEmpty &&
            settings.feishuOpenId.isNotEmpty &&
            secret.isNotEmpty) {
          await _send(bytes, text, secret);
          onMessage('课堂二维码已推送飞书。');
        }
        _lastHit[key] = DateTime.now();
      }
    } catch (_) {
      if (!_closed) onMessage('二维码检测或飞书推送失败，请检查当前画面和设置。');
    } finally {
      _busy = false;
    }
  }

  Future<void> _send(Uint8List bytes, String text, String secret) async {
    final dio = Dio(
      BaseOptions(
        baseUrl: 'https://open.feishu.cn/open-apis',
        connectTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(seconds: 20),
      ),
    );
    try {
      final token = await dio.post(
        '/auth/v3/tenant_access_token/internal',
        data: {'app_id': settings.feishuAppId, 'app_secret': secret},
      );
      if (token.data['code'] != 0) throw StateError('飞书应用认证失败');
      final options = Options(
        headers: {
          'Authorization': 'Bearer ${token.data['tenant_access_token']}',
        },
      );
      final upload = await dio.post(
        '/im/v1/images',
        options: options,
        data: FormData.fromMap({
          'image_type': 'message',
          'image': MultipartFile.fromBytes(bytes, filename: 'classroom.png'),
        }),
      );
      if (upload.data['code'] != 0) throw StateError('截图上传失败');
      final imageKey = upload.data['data']['image_key'];
      for (final payload in [
        {'msg_type': 'image', 'content': '{"image_key":"$imageKey"}'},
        {
          'msg_type': 'text',
          'content': jsonEncode({'text': '${playback.title}\n课堂二维码：$text'}),
        },
      ]) {
        final response = await dio.post(
          '/im/v1/messages',
          queryParameters: {'receive_id_type': 'open_id'},
          options: options,
          data: {'receive_id': settings.feishuOpenId, ...payload},
        );
        if (response.data['code'] != 0) throw StateError('消息推送失败');
      }
    } finally {
      dio.close();
    }
  }

  void close() {
    _closed = true;
    _timer?.cancel();
  }
}
