import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/classroom_core/models.dart';
import 'package:hfut_live/relay/live_qr_watch.dart';
import 'package:hfut_live/services/qr_decode.dart';
import 'package:image/image.dart' as image;

String _qrUrl(String id, String enc) =>
    'https://mobilelearn.chaoxing.com/widget/sign/e?id=$id&c=1234&enc=$enc&DB_STRATEGY=PRIMARY_KEY&STRATEGY_PARA=id';

/// 模拟 PPT 画面：把二维码放在一张更大的白底图中央
Uint8List _frameWithQr(String text) {
  final qr = image.decodeImage(encodeQrPreview(text))!;
  final canvas = image.Image(width: qr.width + 400, height: qr.height + 200)
    ..clear(image.ColorRgb8(255, 255, 255));
  image.compositeImage(canvas, qr, dstX: 200, dstY: 100);
  return image.encodeJpg(canvas, quality: 90);
}

Uint8List _blankFrame() {
  final canvas = image.Image(width: 320, height: 180)
    ..clear(image.ColorRgb8(20, 60, 160));
  return image.encodeJpg(canvas);
}

String? _activeIdOf(String text) {
  final uri = Uri.tryParse(text);
  if (uri == null || !uri.host.contains('chaoxing.com')) return null;
  return uri.queryParameters['id'] ?? '';
}

QrSignResult _result(bool ok, String message) => QrSignResult(
  platform: HelperPlatform.chaoxing,
  url: '',
  results: [
    AccountSignResult(uid: 'u1', name: '张三', success: ok, message: message),
  ],
);

void main() {
  test('JpegFrameSplitter 处理跨块切分的多帧 MJPEG 流', () {
    final a = _blankFrame(), b = _frameWithQr('hello');
    final stream = Uint8List.fromList([...a, ...b, ...a]);
    final splitter = JpegFrameSplitter();
    final frames = <Uint8List>[];
    // 用不规则块大小喂数据，确保 SOI/EOI 标记跨块时也能切对
    for (var i = 0; i < stream.length; i += 997) {
      frames.addAll(
        splitter.add(stream.sublist(i, (i + 997).clamp(0, stream.length))),
      );
    }
    expect(frames.length, 3);
    expect(frames[0], a);
    expect(frames[1], b);
    expect(frames[2], a);
  });

  test('直播画面扫码：跳过其他二维码和未刷新的同一张，enc 刷新后签上', () async {
    final frames = [
      _blankFrame(),
      _frameWithQr(_qrUrl('999', 'OTHER')), // 别的活动
      _frameWithQr(_qrUrl('5000189887339', 'AAA111')), // 第一次提交：过期
      _frameWithQr(_qrUrl('5000189887339', 'AAA111')), // 同一张：不重复提交
      _frameWithQr(_qrUrl('5000189887339', 'BBB222')), // 刷新后：成功
      _blankFrame(),
    ];
    final submitted = <String>[];
    final watcher = LiveQrWatcher(
      frames: (url, cancel) => Stream.fromIterable(frames),
      decode: decodeQrFrame,
      chaoxingActiveId: _activeIdOf,
    );
    final outcome = await watcher.watch(
      activeId: '5000189887339',
      stream: (url: 'rtmp://example/ppt', course: '概率论与数理统计'),
      sign: (text) async {
        submitted.add(Uri.parse(text).queryParameters['enc']!);
        return submitted.length == 1
            ? _result(false, '二维码已过期')
            : _result(true, '签到成功');
      },
    );
    expect(outcome!.signed, isTrue);
    expect(submitted, ['AAA111', 'BBB222']);
    expect(outcome.hits, 2);
    expect(outcome.detail, contains('概率论与数理统计'));
    expect(watcher.isWatching('5000189887339'), isFalse);
  });

  test('画面里一直没有二维码：超时后报告未出现，并会在断流后重连', () async {
    var connects = 0;
    final watcher = LiveQrWatcher(
      frames: (url, cancel) {
        connects++;
        return Stream.fromIterable([_blankFrame()]);
      },
      decode: decodeQrFrame,
      chaoxingActiveId: _activeIdOf,
      maxDuration: const Duration(milliseconds: 300),
      restartDelay: const Duration(milliseconds: 20),
    );
    final outcome = await watcher.watch(
      activeId: 'a1',
      stream: (url: 'rtmp://example/ppt', course: '信号与系统'),
      sign: (_) async => _result(true, 'x'),
    );
    expect(outcome!.status, 'not_seen');
    expect(connects, greaterThan(1));
  });

  test('同一活动不会同时开两个监视；取消后返回 cancelled', () async {
    final controller = StreamController<Uint8List>();
    late LiveQrWatcher watcher;
    watcher = LiveQrWatcher(
      frames: (url, cancel) {
        cancel.onCancel(() => controller.close());
        return controller.stream;
      },
      decode: decodeQrFrame,
      chaoxingActiveId: _activeIdOf,
    );
    Future<QrSignResult> sign(String _) async => _result(true, 'x');
    const stream = (url: 'rtmp://example/ppt', course: '线性代数');
    final first = watcher.watch(activeId: 'a2', stream: stream, sign: sign);
    await Future<void>.delayed(Duration.zero);
    expect(watcher.isWatching('a2'), isTrue);
    expect(
      await watcher.watch(activeId: 'a2', stream: stream, sign: sign),
      isNull,
    );
    watcher.cancelAll();
    expect((await first)!.status, 'cancelled');
  });
}
