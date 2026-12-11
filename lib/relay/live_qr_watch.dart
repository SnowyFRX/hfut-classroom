import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import '../classroom_core/models.dart';
import '../services/process_tools.dart';
import '../services/qr_decode.dart';

/// 正在上课的直播通道
typedef LiveQrStream = ({String url, String course});

/// 一次直播扫码签到的结果
class LiveQrOutcome {
  /// signed | not_seen | failed | cancelled
  final String status;
  final String detail;
  final String course;
  final int frames;
  final int hits;
  final QrSignResult? result;

  const LiveQrOutcome(
    this.status,
    this.detail, {
    this.course = '',
    this.frames = 0,
    this.hits = 0,
    this.result,
  });

  bool get signed => status == 'signed';
}

/// 学习通二维码签到：在正在上课的智慧教室 PPT 直播画面里持续识别签到二维码并立即提交。
///
/// 老师投屏的签到二维码通常每 10 秒左右换一次 enc，所以用单个 ffmpeg 长连接连续出帧，
/// 而不是每次重新连接截图；同一活动只跑一个监视，签上或超时即停。
class LiveQrWatcher {
  /// 连续输出直播帧（JPEG/PNG 字节）
  final Stream<Uint8List> Function(String url, Cancellation cancel) frames;

  /// 识别帧中的二维码文本
  final Future<String?> Function(Uint8List frame) decode;

  /// 二维码文本 → 学习通活动 ID；不是学习通签到码时返回 null
  final String? Function(String text) chaoxingActiveId;

  final Duration maxDuration;
  final Duration stallTimeout;
  final Duration restartDelay;

  final _watching = <String, Cancellation>{};

  LiveQrWatcher({
    required this.frames,
    required this.decode,
    required this.chaoxingActiveId,
    this.maxDuration = const Duration(minutes: 10),
    this.stallTimeout = const Duration(seconds: 20),
    this.restartDelay = const Duration(seconds: 3),
  });

  bool isWatching(String activeId) => _watching.containsKey(activeId);

  /// 监视直播画面直到签上该活动、超时或被取消。同一活动重复调用返回 null。
  Future<LiveQrOutcome?> watch({
    required String activeId,
    required LiveQrStream stream,
    required Future<QrSignResult> Function(String text) sign,
  }) async {
    if (_watching.containsKey(activeId)) return null;
    final cancel = Cancellation();
    _watching[activeId] = cancel;
    try {
      return await _run(activeId, stream, sign, cancel);
    } finally {
      _watching.remove(activeId);
    }
  }

  void cancelAll() {
    for (final c in _watching.values) {
      c.cancel();
    }
  }

  Future<LiveQrOutcome> _run(
    String activeId,
    LiveQrStream stream,
    Future<QrSignResult> Function(String text) sign,
    Cancellation cancel,
  ) async {
    final deadline = DateTime.now().add(maxDuration);
    var frameCount = 0, hits = 0;
    var lastError = '';
    var lastText = '';
    QrSignResult? lastResult;

    while (!cancel.cancelled && DateTime.now().isBefore(deadline)) {
      try {
        await for (final frame in frames(
          stream.url,
          cancel,
        ).timeout(stallTimeout)) {
          if (cancel.cancelled || !DateTime.now().isBefore(deadline)) break;
          frameCount++;
          final text = await decode(frame);
          if (text == null || text.trim().isEmpty) continue;
          final id = chaoxingActiveId(text);
          if (id == null) continue;
          if (activeId.isNotEmpty && id.isNotEmpty && id != activeId) continue;
          // 同一张二维码（enc 未刷新）只提交一次
          if (text == lastText) continue;
          lastText = text;
          hits++;
          final res = await sign(text);
          if (res.skippedByCooldown) continue;
          lastResult = res;
          if (res.successCount > 0) {
            return LiveQrOutcome(
              'signed',
              '从「${stream.course}」PPT 直播画面识别二维码签到成功',
              course: stream.course,
              frames: frameCount,
              hits: hits,
              result: res,
            );
          }
          lastError = res.results
              .map((r) => r.message)
              .where((m) => m.isNotEmpty)
              .join('；');
        }
      } on TimeoutException {
        lastError = lastError.isEmpty ? '直播画面长时间无新帧' : lastError;
      } catch (e) {
        if (cancel.cancelled) break;
        lastError = '$e';
      }
      if (cancel.cancelled || !DateTime.now().isBefore(deadline)) break;
      await Future<void>.delayed(restartDelay);
    }

    if (cancel.cancelled) {
      return LiveQrOutcome(
        'cancelled',
        '已停止',
        course: stream.course,
        frames: frameCount,
        hits: hits,
      );
    }
    if (hits == 0) {
      return LiveQrOutcome(
        'not_seen',
        '「${stream.course}」PPT 直播画面中未出现该签到二维码'
            '${frameCount == 0 && lastError.isNotEmpty ? '（$lastError）' : ''}',
        course: stream.course,
        frames: frameCount,
      );
    }
    return LiveQrOutcome(
      'failed',
      '识别到签到二维码 $hits 次但提交未成功${lastError.isEmpty ? '' : '：$lastError'}',
      course: stream.course,
      frames: frameCount,
      hits: hits,
      result: lastResult,
    );
  }
}

/// 在后台 isolate 里识别一帧中的二维码（1080p 约 0.1 秒），不阻塞中继主循环
Future<String?> decodeQrFrame(Uint8List frame) =>
    Isolate.run(() => _decodeFrame(frame));

String? _decodeFrame(Uint8List frame) =>
    decodePptCode(frame)?.text ?? decodeQr(frame);

/// 把 ffmpeg `image2pipe -vcodec mjpeg` 的字节流切成单张 JPEG
class JpegFrameSplitter {
  final _buffer = BytesBuilder(copy: false);
  Uint8List _pending = Uint8List(0);

  List<Uint8List> add(List<int> chunk) {
    _buffer
      ..add(_pending)
      ..add(chunk);
    final data = _buffer.takeBytes();
    final frames = <Uint8List>[];
    var start = -1;
    var consumed = 0;
    for (var i = 0; i + 1 < data.length; i++) {
      if (data[i] != 0xFF) continue;
      final marker = data[i + 1];
      if (marker == 0xD8 && start < 0) {
        start = i;
        i++;
      } else if (marker == 0xD9 && start >= 0) {
        frames.add(Uint8List.sublistView(data, start, i + 2));
        consumed = i + 2;
        start = -1;
        i++;
      }
    }
    final keepFrom = start >= 0 ? start : consumed;
    // 防止异常数据无限增长：单帧超过 16MB 直接丢弃
    _pending = data.length - keepFrom > 16 * 1024 * 1024
        ? Uint8List(0)
        : Uint8List.fromList(data.sublist(keepFrom));
    return frames;
  }
}
