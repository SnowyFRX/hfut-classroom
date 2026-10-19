import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'platform_support.dart';
import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import '../models/course.dart';
import '../models/live_playback.dart';
import 'hfut_api.dart';
import 'replay_sync.dart';
import 'replay_peers.dart';
import 'live_clock.dart';

/// Android's video surface callback seeks to the current position after a
/// resize. That is useful for paused recordings, but can strand a nonseekable
/// RTMP feed at PTS zero (particularly one with no audio clock).
class ClassroomMediaPlayer extends Player {
  final bool live;
  ClassroomMediaPlayer({required this.live, required super.configuration});
  @override
  Future<void> seek(Duration duration) =>
      live ? Future.value() : super.seek(duration);
}

class PlaybackTile {
  final MediaSource source;
  final Player player;
  final VideoController video;
  final StreamSubscription<String> errors;
  String error = '';
  bool muted = true;
  bool? hasAudio;
  int generation = 0;
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  String activeUrl = '';
  String connectionNote = '';
  bool connecting = false;
  bool waitingForLive = false;
  Timer? _retryTimer;
  int _retryCount = 0;
  LivePlaybackStrategy strategy = LivePlaybackStrategy.lowLatency;
  LiveTransport transport = LiveTransport.auto;
  final Map<String, String> Function(String) headers;
  final void Function() notify;
  Future<void> _operation = Future.value();
  Completer<void>? _firstData;
  bool _disposed = false;
  bool _androidSurfacePrepared = false;
  bool _sparseVideo = false;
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
    bool independentWindow = false,
  }) {
    final player = ClassroomMediaPlayer(
      live: source.live,
      configuration: PlayerConfiguration(
        title: source.name,
        protocolWhitelist: mediaProtocols,
      ),
    );
    final video = VideoController(
      player,
      configuration: VideoControllerConfiguration(
        // Multiple Windows engine threads can crash the bundled ANGLE renderer.
        // Keep GPU rendering in the workspace and use pixel buffers in children.
        enableHardwareAcceleration: !(Platform.isWindows && independentWindow),
      ),
    );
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
    tile._subscriptions.add(
      player.stream.tracks.listen((tracks) {
        if (tile._disposed) return;
        bool actual(String id) => id != 'auto' && id != 'no';
        if (!tracks.video.any((t) => actual(t.id)) &&
            !tracks.audio.any((t) => actual(t.id))) {
          return;
        }
        final hasAudio = tracks.audio.any((t) => actual(t.id));
        tile._sparseVideo = tracks.video.any(
          (t) => actual(t.id) && t.fps != null && t.fps! > 0 && t.fps! <= 5,
        );
        if (tile.hasAudio == hasAudio) return;
        tile.hasAudio = hasAudio;
        // mpv's robust audio timing mode automatically uses the system clock
        // when no audio is present. Do not reinitialize timing during loading.
        if (!tile._disposed) notify();
      }),
    );
    return tile;
  }

  Future<void> open({
    LivePlaybackStrategy? strategy,
    LiveTransport? transport,
  }) {
    _retryTimer?.cancel();
    final selectedStrategy = strategy ?? this.strategy;
    final selectedTransport = transport ?? this.transport;
    if (connecting &&
        selectedStrategy == this.strategy &&
        selectedTransport == this.transport) {
      return _operation;
    }
    final next = _operation.then((_) async {
      try {
        await _open(selectedStrategy, selectedTransport);
        if (!_disposed) {
          waitingForLive = false;
          _retryCount = 0;
        }
      } catch (_) {
        if (!source.live ||
            liveCandidates(
              source,
              selectedStrategy,
              selectedTransport,
            ).isEmpty) {
          rethrow;
        }
        if (_disposed) return;
        waitingForLive = true;
        error = '直播尚未开始或暂时无法连接，将自动重试。';
        final seconds = (10 + _retryCount++ * 5).clamp(10, 30);
        connectionNote = '$seconds 秒后自动重试';
        _retryTimer = Timer(Duration(seconds: seconds), () {
          if (!_disposed) unawaited(open().catchError((Object _) {}));
        });
        notify();
      }
    });
    _operation = next.catchError((Object _) {});
    return next;
  }

  Future<void> _open(
    LivePlaybackStrategy selectedStrategy,
    LiveTransport selectedTransport,
  ) async {
    if (_disposed) return;
    generation++;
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
    waitingForLive = false;
    connectionNote = '';
    notify();
    try {
      for (final (index, url) in urls.indexed) {
        if (_disposed) return;
        await player.stop().timeout(const Duration(seconds: 3));
        if (_disposed) return;
        activeUrl = url;
        error = '';
        hasAudio = null;
        final native = player.platform;
        if (source.live && native is NativePlayer) {
          for (final option in strategy.nativeOptions(url).entries) {
            await native.setProperty(
              option.key,
              option.key == 'vd-lavc-threads' && _sparseVideo
                  ? '1'
                  : option.value,
            );
          }
        }
        if (_disposed) return;
        await player.setVolume(muted ? 0 : 100);
        await player.setRate(1);
        var firstData = Completer<void>();
        _firstData = firstData;
        final dataSubscription = player.stream.position.listen((position) {
          if (position > Duration.zero && !firstData.isCompleted) {
            firstData.complete();
          }
        });
        // A first video frame can have PTS zero, especially on low-FPS PPT
        // feeds. Requiring positive position wrongly rejects valid silent feeds.
        final videoSubscription = player.stream.width.listen((width) {
          if (width != null && width > 0 && !firstData.isCompleted) {
            firstData.complete();
          }
        });
        final audioSubscription = player.stream.tracks.listen((tracks) {
          if (tracks.audio.any((t) => t.id != 'auto' && t.id != 'no') &&
              !tracks.video.any((t) => t.id != 'auto' && t.id != 'no') &&
              !firstData.isCompleted) {
            firstData.complete();
          }
        });
        try {
          final deadline = Stopwatch()..start();
          await player
              .open(Media(url, httpHeaders: headers(url)), play: source.live)
              .timeout(const Duration(seconds: 8));
          if (_disposed) return;
          if (source.live) {
            await firstData.future.timeout(
              Duration(
                milliseconds: (12000 - deadline.elapsedMilliseconds).clamp(
                  1,
                  12000,
                ),
              ),
            );
            if (error.isNotEmpty) throw StateError(error);
            if (Platform.isAndroid &&
                isRtmp(url) &&
                !_androidSurfacePrepared &&
                player.state.width != null) {
              // The first Android surface is allocated only after media size
              // discovery. Reinitializing vo refresh-seeks RTMP and can stall
              // libavformat. Reopen once with the existing correctly sized
              // surface; later connections do not recreate it.
              final surface = Completer<void>();
              void ready() {
                if (video.id.value != null && !surface.isCompleted) {
                  surface.complete();
                }
              }

              video.id.addListener(ready);
              ready();
              try {
                await surface.future.timeout(const Duration(seconds: 2));
              } finally {
                video.id.removeListener(ready);
              }
              await Future<void>.delayed(const Duration(milliseconds: 120));
              if (_disposed) return;
              _androidSurfacePrepared = true;
              if (_sparseVideo && native is NativePlayer) {
                await native.setProperty('vd-lavc-threads', '1');
              }
              firstData = Completer<void>();
              _firstData = firstData;
              await player
                  .open(Media(url, httpHeaders: headers(url)), play: true)
                  .timeout(const Duration(seconds: 8));
              if (_disposed) return;
              await firstData.future.timeout(const Duration(seconds: 8));
              if (error.isNotEmpty) throw StateError(error);
            }
          }
          if (index > 0) connectionNote = '已回退到 ${mediaProtocol(url)}';
          return;
        } catch (_) {
          if (_disposed) return;
          // Abort native demuxing without waiting behind the open() lock.
          await _interrupt();
          if (index == urls.length - 1) {
            error = source.live ? '无法连接直播，请检查网络或切换播放策略。' : '无法打开媒体，请检查文件或网络。';
            throw StateError(error);
          }
          connectionNote = '${mediaProtocol(url)} 连接失败，正在尝试备用地址';
          notify();
        } finally {
          _firstData = null;
          await dataSubscription.cancel();
          await videoSubscription.cancel();
          await audioSubscription.cancel();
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
    _retryTimer?.cancel();
    if (_firstData != null && !_firstData!.isCompleted) _firstData!.complete();
    await _interrupt();
    // Keep the close button responsive even if a platform initialization stalls.
    await _release().timeout(const Duration(seconds: 3), onTimeout: () {});
  }

  Future<void> _interrupt() async {
    final native = player.platform;
    try {
      await (native is NativePlayer
              ? native.stop(synchronized: false)
              : player.stop())
          .timeout(const Duration(seconds: 2));
    } catch (_) {
      /* An offline input or native startup may not respond. */
    }
  }

  Future<void> _release() async {
    await _operation;
    await errors.cancel();
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    await player.dispose();
  }
}

class PlaybackController extends ChangeNotifier {
  final HfutApi api;
  String title = '';
  Course? course;
  final List<PlaybackTile> tiles = [];
  int columns = 2;
  late final ReplaySync replay = ReplaySync(onChanged: _notify);
  final List<WindowController> _windows = [];
  bool _closed = false;
  int _session = 0;
  final _liveClock = LiveClock();
  final _liveGenerations = <String, int>{};
  String? _liveMaster;
  Timer? _liveTimer;
  Future<void>? _liveWork;

  void _startLiveClock() {
    _liveTimer?.cancel();
    _liveClock.reset();
    _liveGenerations.clear();
    for (final t in tiles.where((t) => t.source.live)) {
      _liveClock.anchor(t.source.id, t.player.state.position);
      _liveGenerations[t.source.id] = t.generation;
    }
    if (_closed || _liveGenerations.length < 2) return;
    _liveTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_closed || _liveWork != null) return;
      _liveWork = _adjustLiveClock().whenComplete(() => _liveWork = null);
    });
  }

  Future<void> _adjustLiveClock() async {
    final master = tiles
        .where((t) => t.source.live && !t.muted && t.hasAudio == true)
        .firstOrNull;
    if (master == null ||
        master.connecting ||
        !master.player.state.playing ||
        master.player.state.buffering) {
      return;
    }
    if (_liveMaster != master.source.id ||
        tiles.any(
          (t) => t.source.live && _liveGenerations[t.source.id] != t.generation,
        )) {
      _liveMaster = master.source.id;
      _startLiveClock();
      for (final tile in tiles.where((t) => t.source.live && !t.connecting)) {
        try {
          await tile.player.setRate(1);
        } catch (_) {}
      }
      return;
    }
    for (final tile in List.of(tiles)) {
      if (_closed ||
          tile == master ||
          !tile.source.live ||
          tile.hasAudio != false ||
          tile.connecting ||
          tile.error.isNotEmpty ||
          !tile.player.state.playing ||
          tile.player.state.buffering) {
        continue;
      }
      final rate = _liveClock.rate(
        tile.source.id,
        tile.player.state.position,
        master.source.id,
        master.player.state.position,
        ahead:
            isRtmp(tile.activeUrl) &&
                isRtmp(master.activeUrl) &&
                tile.player.state.buffer > Duration.zero &&
                master.player.state.buffer > Duration.zero
            ? _liveAhead(tile)
            : null,
        masterAhead:
            isRtmp(tile.activeUrl) &&
                isRtmp(master.activeUrl) &&
                tile.player.state.buffer > Duration.zero &&
                master.player.state.buffer > Duration.zero
            ? _liveAhead(master)
            : null,
      );
      if ((tile.player.state.rate - rate).abs() > .001) {
        try {
          await tile.player.setRate(rate);
        } catch (_) {
          /* Closing/reconnecting. */
        }
      }
    }
  }

  Duration _liveAhead(PlaybackTile tile) {
    final value = tile.player.state.buffer - tile.player.state.position;
    return value.isNegative ? Duration.zero : value;
  }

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
    final resume = !add || replay.desiredPlaying;
    if (!add) await clear();
    final session = _session;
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
      opening.add(() async {
        await tile.open(strategy: liveStrategy, transport: liveTransport);
        if (!source.live && !_closed && tiles.contains(tile)) {
          replay.add(
            LocalReplayPeer(
              source.id,
              source.name,
              tile.player,
              () => !tile.connecting && tile.error.isEmpty,
            ),
          );
        }
      }());
    }
    // RTMP must run while its Android surface is initialized. Pre-pausing it
    // can trigger the renderer's redraw seek and strand a nonseekable input.
    await Future.wait(opening);
    if (_closed || session != _session) return;
    final selectedAudio = tiles.where((t) => !t.muted).firstOrNull;
    if (selectedAudio?.hasAudio == false) {
      final fallback =
          tiles
              .where((t) => t.hasAudio == true && !t.source.isPpt)
              .firstOrNull ??
          tiles.where((t) => t.hasAudio == true).firstOrNull;
      if (fallback != null) await setAudio(fallback);
    }
    final teacher = tiles.where((t) => !t.source.live && !t.muted).firstOrNull;
    _startLiveClock();
    if (!add && teacher != null) await replay.selectMaster(teacher.source.id);
    if (replay.peers.isNotEmpty) {
      await replay.align();
      await replay.setPlaying(resume);
    }
    _notify();
  }

  Future<void> updateLivePolicy(
    LivePlaybackStrategy strategy,
    LiveTransport transport,
  ) async {
    if (liveStrategy == strategy && liveTransport == transport) return;
    liveStrategy = strategy;
    liveTransport = transport;
    await _reopenLive();
    _notify();
  }

  Future<void> catchUpLive() => _reopenLive();

  Future<void> _reopenLive() async {
    final session = _session;
    _liveTimer?.cancel();
    await _liveWork;
    final live = tiles.where((t) => t.source.live).toList();
    try {
      await Future.wait(
        live.map(
          (t) => t.open(strategy: liveStrategy, transport: liveTransport),
        ),
      );
    } finally {
      if (!_closed && session == _session) {
        _startLiveClock();
      }
    }
  }

  Future<void> clear() async {
    _session++;
    _liveTimer?.cancel();
    await _liveWork;
    _liveClock.reset();
    replay.clear();
    final old = List.of(tiles);
    tiles.clear();
    final windows = List.of(_windows);
    _windows.clear();
    _notify();
    await Future.wait([
      ...old.map((t) => t.dispose()),
      ...windows.map((window) async {
        try {
          await window
              .invokeMethod('close')
              .timeout(const Duration(seconds: 2));
        } catch (_) {}
      }),
    ]);
    _notify();
  }

  Future<void> remove(PlaybackTile tile) async {
    replay.remove(tile.source.id);
    tiles.remove(tile);
    _notify();
    await tile.dispose();
    _notify();
  }

  Future<void> setAudio(PlaybackTile chosen) async {
    if (chosen.hasAudio == false) return;
    final enabled = chosen.muted;
    for (final tile in tiles) {
      tile.muted = tile != chosen || !enabled;
      await tile.player.setVolume(tile.muted ? 0 : 100);
    }
    _notify();
  }

  Future<void> seek(Duration position) async {
    await replay.seek(position);
  }

  Future<void> pauseAll() async {
    await Future.wait([
      replay.setPlaying(false),
      ...tiles.where((t) => t.source.live).map((t) => t.player.pause()),
    ]);
  }

  Future<void> playAll() async {
    await Future.wait([
      replay.setPlaying(true),
      ...tiles.where((t) => t.source.live).map((t) => t.player.play()),
    ]);
  }

  Future<void> openWindow(MediaSource source, {bool transfer = false}) async {
    if (!AppPlatform.desktop) throw UnsupportedError('手机端请使用内部分屏播放。');
    final parent = await WindowController.fromCurrentEngine();
    final tile = tiles.where((t) => t.source.id == source.id).firstOrNull;
    final window = await WindowController.create(
      WindowConfiguration(
        hiddenAtLaunch: true,
        arguments: jsonEncode({
          'type': 'player',
          'parentWindowId': parent.windowId,
          'startPositionMs': tile?.player.state.position.inMilliseconds ?? 0,
          'startPlaying': tile?.player.state.playing ?? true,
          'startRate': tile?.player.state.rate ?? 1.0,
          'muted': transfer ? tile?.muted ?? source.isPpt : true,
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
    if (!source.live) {
      final peer = WindowReplayPeer(window, '${source.name} · 独立窗口');
      final deadline = DateTime.now().add(const Duration(seconds: 15));
      while (DateTime.now().isBefore(deadline)) {
        try {
          await peer.refresh().timeout(const Duration(seconds: 1));
          if (peer.ready) break;
        } catch (_) {}
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      if (!peer.ready) throw StateError('独立窗口尚未载入回放，请保留当前画面重试。');
      final wasMaster = replay.masterId == source.id;
      final offset = replay.offset(source.id);
      replay.add(peer);
      if (transfer && tile != null) await remove(tile);
      if (offset != Duration.zero) await replay.setOffset(peer.id, offset);
      if (wasMaster && transfer) await replay.selectMaster(peer.id);
      if (replay.enabled) await replay.align();
      _notify();
      return;
    }
    if (transfer) {
      final tile = tiles.where((t) => t.source.id == source.id).firstOrNull;
      if (tile != null) await remove(tile);
    }
  }

  Future<void> shutdown() async {
    _closed = true;
    replay.close();
    final windows = List.of(_windows);
    _windows.clear();
    await Future.wait([
      clear().timeout(const Duration(seconds: 3), onTimeout: () {}),
      ...windows.map((window) async {
        try {
          await window
              .invokeMethod('close')
              .timeout(const Duration(seconds: 2));
        } catch (_) {
          /* Window may already be closed. */
        }
      }),
    ]);
  }

  Future<void> replayCommand(Map<String, dynamic> command) async {
    final id = '${command['sourceId'] ?? ''}';
    if (!replay.peers.any((p) => p.id == id)) throw StateError('回放窗口尚未加入同步组。');
    switch (command['action']) {
      case 'seek':
        await replay.seek(
          Duration(milliseconds: number(command['positionMs'])),
          sourceId: id,
        );
      case 'playing':
        await replay.setPlaying(command['playing'] == true, sourceId: id);
      case 'rate':
        await replay.setRate((command['rate'] as num).toDouble(), sourceId: id);
      default:
        throw ArgumentError('未知回放操作。');
    }
  }
}
