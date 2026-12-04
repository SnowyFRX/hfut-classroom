import 'dart:async';
import 'package:flutter/foundation.dart';
import 'playback.dart';
import 'qr_decode.dart';

export 'qr_decode.dart';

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
