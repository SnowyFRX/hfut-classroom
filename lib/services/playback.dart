import 'dart:async';
import 'dart:convert';
import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import '../models/course.dart';
import '../models/live_playback.dart';
import 'hfut_api.dart';

class PlaybackTile {
  final MediaSource source;
  final Player player;
  final VideoController video;
  final StreamSubscription<String> errors;
  String error = '';
  bool muted = true;
  String activeUrl = '';
  String connectionNote = '';
  bool connecting = false;
  LivePlaybackStrategy strategy = LivePlaybackStrategy.lowLatency;
  LiveTransport transport = LiveTransport.auto;
  final Map<String, String> Function(String) headers;
  final void Function() notify;
  Future<void> _operation = Future.value();
  Completer<void>? _firstData;
  bool _disposed = false;
  PlaybackTile._(
    this.source,
    this.player,
    this.video,
    this.errors,
    this.headers,
    this.notify,
  );
  static PlaybackTile create(
    MediaSource source,
    void Function() notify, {
    Map<String, String> Function(String)? headers,
  }) {
    final player = Player(
      configuration: PlayerConfiguration(
        title: source.name,
        protocolWhitelist: mediaProtocols,
      ),
    );
    final video = VideoController(player);
    late PlaybackTile tile;
    final errors = player.stream.error.listen((message) {
      if (tile._disposed) return;
      tile.error = message.replaceAll(
        RegExp(r'(https?|rtmps?|rtsp)://\S+'),
        '[媒体地址]',
      );
      final firstData = tile._firstData;
      if (firstData != null && !firstData.isCompleted) firstData.complete();
      notify();
    });
    tile = PlaybackTile._(
      source,
      player,
      video,
      errors,
      headers ?? (_) => {},
      notify,
    );
    return tile;
  }

  Future<void> open({
    LivePlaybackStrategy? strategy,
    LiveTransport? transport,
  }) {
    final selectedStrategy = strategy ?? this.strategy;
    final selectedTransport = transport ?? this.transport;
    final next = _operation.then(
      (_) => _open(selectedStrategy, selectedTransport),
    );
    _operation = next.catchError((Object _) {});
    return next;
  }

  Future<void> _open(
    LivePlaybackStrategy selectedStrategy,
    LiveTransport selectedTransport,
  ) async {
    if (_disposed) return;
    strategy = selectedStrategy;
    transport = selectedTransport;
    final urls = liveCandidates(source, strategy, transport);
    if (urls.isEmpty) {
      await player.stop();
      activeUrl = '';
      error =
          '这路画面没有 ${transport == LiveTransport.rtmp ? 'RTMP' : 'HLS'} 地址，请选择自动回退。';
      notify();
      throw StateError(error);
    }
    connecting = true;
    connectionNote = '';
    notify();
    try {
      for (final (index, url) in urls.indexed) {
        if (_disposed) return;
        await player.stop();
        if (_disposed) return;
        activeUrl = url;
        error = '';
        final native = player.platform;
        if (source.live && native is NativePlayer) {
          for (final option in strategy.nativeOptions(url).entries) {
            await native.setProperty(option.key, option.value);
          }
        }
        if (_disposed) return;
        await player.setVolume(muted ? 0 : 100);
        final firstData = Completer<void>();
        _firstData = firstData;
        final dataSubscription = player.stream.position.listen((position) {
          if (position > Duration.zero && !firstData.isCompleted) {
            firstData.complete();
          }
        });
        try {
          await player.open(Media(url, httpHeaders: headers(url)));
          if (source.live) {
            await firstData.future.timeout(const Duration(seconds: 12));
            if (error.isNotEmpty) throw StateError(error);
          }
          if (index > 0) connectionNote = '已回退到 ${mediaProtocol(url)}';
          return;
        } catch (_) {
          if (_disposed) return;
          if (index == urls.length - 1) {
            error = source.live ? '无法连接直播，请检查网络或切换播放策略。' : '无法打开媒体，请检查文件或网络。';
            throw StateError(error);
          }
          connectionNote = '${mediaProtocol(url)} 连接失败，正在尝试备用地址';
          notify();
        } finally {
          _firstData = null;
          await dataSubscription.cancel();
        }
      }
    } finally {
      connecting = false;
      if (!_disposed) notify();
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    if (_firstData != null && !_firstData!.isCompleted) _firstData!.complete();
    await _operation;
    await errors.cancel();
    await player.dispose();
  }
}

class PlaybackController extends ChangeNotifier {
  final HfutApi api;
  String title = '';
  Course? course;
  final List<PlaybackTile> tiles = [];
  int columns = 2;
  bool syncSeek = true;
  final List<WindowController> _windows = [];
  bool _closed = false;
  LivePlaybackStrategy liveStrategy;
  LiveTransport liveTransport;
  PlaybackController(
    this.api, {
    this.liveStrategy = LivePlaybackStrategy.lowLatency,
    this.liveTransport = LiveTransport.auto,
  });
  void _notify() {
    if (!_closed) notifyListeners();
  }

  Future<void> play(
    Course? course,
    List<MediaSource> sources, {
    bool add = false,
  }) async {
    if (!add) await clear();
    this.course = course;
    title = course?.subject ?? sources.firstOrNull?.name ?? '本地播放';
    final audioIndex = sources.indexWhere(
      (s) =>
          !s.isPpt &&
          (RegExp(
                r'老师|教师|TEACHER|PGM',
                caseSensitive: false,
              ).hasMatch(s.name) ||
              s.audio),
    );
    final opening = <Future<void>>[];
    for (final (index, source) in sources.indexed) {
      if (tiles.any((t) => t.source.id == source.id)) continue;
      final tile = PlaybackTile.create(
        source,
        _notify,
        headers: api.mediaHeaders,
      );
      tiles.add(tile);
      _notify();
      // media_kit initializes video textures after the next Flutter frame.
      WidgetsBinding.instance.scheduleFrame();
      tile.muted =
          add && tiles.length > 1 || index != (audioIndex < 0 ? 0 : audioIndex);
      opening.add(tile.open(strategy: liveStrategy, transport: liveTransport));
    }
    await Future.wait(opening);
    _notify();
  }

  Future<void> updateLivePolicy(
    LivePlaybackStrategy strategy,
    LiveTransport transport,
  ) async {
    if (liveStrategy == strategy && liveTransport == transport) return;
    liveStrategy = strategy;
    liveTransport = transport;
    await Future.wait(
      tiles
          .where((t) => t.source.live)
          .map((t) => t.open(strategy: strategy, transport: transport)),
    );
    _notify();
  }

  Future<void> catchUpLive() async {
    await Future.wait(tiles.where((t) => t.source.live).map((t) => t.open()));
  }

  Future<void> clear() async {
    final old = List.of(tiles);
    tiles.clear();
    await Future.wait(old.map((t) => t.dispose()));
    _notify();
  }

  Future<void> remove(PlaybackTile tile) async {
    tiles.remove(tile);
    await tile.dispose();
    _notify();
  }

  Future<void> setAudio(PlaybackTile chosen) async {
    final enabled = chosen.muted;
    for (final tile in tiles) {
      tile.muted = tile != chosen || !enabled;
      await tile.player.setVolume(tile.muted ? 0 : 100);
    }
    _notify();
  }

  Future<void> seek(Duration position) async {
    await Future.wait(
      tiles.where((t) => !t.source.live).map((t) => t.player.seek(position)),
    );
  }

  Future<void> pauseAll() async {
    await Future.wait(tiles.map((t) => t.player.pause()));
  }

  Future<void> playAll() async {
    await Future.wait(tiles.map((t) => t.player.play()));
  }

  Future<void> openWindow(MediaSource source, {bool transfer = false}) async {
    final window = await WindowController.create(
      WindowConfiguration(
        hiddenAtLaunch: true,
        arguments: jsonEncode({
          'type': 'player',
          'title': title,
          'source': source.toJson(),
          'headers': api.mediaHeaders(source.url),
          'mediaHeaders': {
            for (final url in {source.url, ...source.alternativeUrls})
              url: api.mediaHeaders(url),
          },
          'liveStrategy': liveStrategy.name,
          'liveTransport': liveTransport.name,
        }),
      ),
    );
    _windows.add(window);
    await window.show();
    if (transfer) {
      final tile = tiles.where((t) => t.source.id == source.id).firstOrNull;
      if (tile != null) await remove(tile);
    }
  }

  Future<void> shutdown() async {
    _closed = true;
    await clear();
    for (final window in _windows) {
      try {
        await window.invokeMethod('close');
      } catch (_) {
        /* Window may already be closed. */
      }
    }
    _windows.clear();
  }
}
