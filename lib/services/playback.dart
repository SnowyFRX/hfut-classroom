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
import 'live_health.dart';

/// Android's video surface callback seeks to the current position after a
/// resize. That is useful for paused recordings, but can strand a nonseekable
/// RTMP feed at PTS zero (particularly one with no audio clock).
class ClassroomMediaPlayer extends Player {
  final bool live;
  void Function(bool)? onPlayingRequested;
  ClassroomMediaPlayer({required this.live, required super.configuration});
  @override
  Future<void> seek(Duration duration) =>
      live ? Future.value() : super.seek(duration);

  @override
  Future<void> play() => _setPlaying(true);

  @override
  Future<void> pause() => _setPlaying(false);

  @override
  Future<void> playOrPause() => _setPlaying(!state.playing);

  Future<void> _setPlaying(bool playing) {
    onPlayingRequested?.call(playing);
    final action = playing ? super.play() : super.pause();
    return live
        ? action.timeout(const Duration(seconds: 3), onTimeout: () {})
        : action;
  }
}

class PlaybackTile {
  final MediaSource source;
  late ClassroomMediaPlayer player;
  late VideoController video;
  final bool independentWindow;
  String error = '';
  bool muted = true;
  bool? hasAudio;
  int generation = 0;
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  String activeUrl = '';
  String connectionNote = '';
  bool connecting = false;
  bool waitingForLive = false;
  bool get hasPlayedLive => _hasPlayedLive;
  bool get liveFrameReady =>
      _hasPlayedLive &&
      _wantsPlayback &&
      !connecting &&
      !waitingForLive &&
      !player.state.buffering &&
      error.isEmpty &&
      player.state.playing &&
      _health.hasRecentProgress(_clock.elapsed, const Duration(seconds: 5));
  bool _hasPlayedLive = false;
  bool _wantsPlayback = true;
  bool _liveEnded = false;
  final _health = LiveHealth();
  final _clock = Stopwatch()..start();
  Timer? _healthTimer;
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
  Future<void>? _retiringPlayer;
  bool _resetRequired = false;
  PlaybackTile._(
    this.source,
    this.independentWindow,
    this.headers,
    this.notify,
  );
  static PlaybackTile create(
    MediaSource source,
    void Function() notify, {
    Map<String, String> Function(String)? headers,
    bool independentWindow = false,
  }) {
    final tile = PlaybackTile._(
      source,
      independentWindow,
      headers ?? (_) => {},
      notify,
    );
    tile._createPlayer();
    if (source.live) {
      tile._healthTimer = Timer.periodic(
        const Duration(seconds: 1),
        (_) => tile._checkHealth(),
      );
    }
    return tile;
  }

  void _createPlayer() {
    final current = ClassroomMediaPlayer(
      live: source.live,
      configuration: PlayerConfiguration(
        title: source.name,
        protocolWhitelist: mediaProtocols,
      ),
    );
    player = current;
    current.onPlayingRequested = (playing) {
      _wantsPlayback = playing;
      _health.reset(_clock.elapsed);
    };
    video = VideoController(
      player,
      configuration: VideoControllerConfiguration(
        // Multiple Windows engine threads can crash the bundled ANGLE renderer.
        // Keep GPU rendering in the workspace and use pixel buffers in children.
        enableHardwareAcceleration: !(Platform.isWindows && independentWindow),
      ),
    );
    _subscriptions.add(
      current.stream.error.listen((message) {
        if (_disposed || player != current) return;
        error = message.replaceAll(
          RegExp(r'(https?|rtmps?|rtsp)://\S+'),
          '[媒体地址]',
        );
        final firstData = _firstData;
        if (firstData != null && !firstData.isCompleted) firstData.complete();
        notify();
      }),
    );
    if (source.live) {
      _subscriptions.add(
        current.stream.completed.listen((completed) {
          if (!_disposed && player == current) _liveEnded = completed;
        }),
      );
    }
    _subscriptions.add(
      current.stream.tracks.listen((tracks) {
        if (_disposed || player != current) return;
        bool actual(String id) => id != 'auto' && id != 'no';
        if (!tracks.video.any((t) => actual(t.id)) &&
            !tracks.audio.any((t) => actual(t.id))) {
          return;
        }
        final detectedAudio = tracks.audio.any((t) => actual(t.id));
        _sparseVideo = tracks.video.any(
          (t) => actual(t.id) && t.fps != null && t.fps! > 0 && t.fps! <= 5,
        );
        if (hasAudio == detectedAudio) return;
        hasAudio = detectedAudio;
        // mpv's robust audio timing mode automatically uses the system clock
        // when no audio is present. Do not reinitialize timing during loading.
        notify();
      }),
    );
  }

  void _checkHealth() {
    if (_disposed ||
        connecting ||
        waitingForLive ||
        !_hasPlayedLive ||
        activeUrl.isEmpty) {
      return;
    }
    if (_health.stalled(
      now: _clock.elapsed,
      position: player.state.position,
      requestedPlaying: _wantsPlayback,
      terminal: _liveEnded || player.state.completed || error.isNotEmpty,
      // Sparse PPT feeds and HLS segment boundaries can show the same frame
      // for several seconds during otherwise healthy playback.
      limit: Duration(seconds: isHls(activeUrl) || source.isPpt ? 20 : 12),
    )) {
      unawaited(open(recovering: true).catchError((Object _) {}));
    }
  }

  Future<void> open({
    LivePlaybackStrategy? strategy,
    LiveTransport? transport,
    bool recovering = false,
  }) {
    final selectedStrategy = strategy ?? this.strategy;
    final selectedTransport = transport ?? this.transport;
    if (connecting &&
        selectedStrategy == this.strategy &&
        selectedTransport == this.transport) {
      return _operation;
    }
    _retryTimer?.cancel();
    final next = _operation.then((_) async {
      _retryTimer?.cancel();
      try {
        await _open(selectedStrategy, selectedTransport, recovering);
        if (!_disposed) {
          waitingForLive = false;
          _retryCount = 0;
          if (source.live) _hasPlayedLive = true;
          _health.reset(_clock.elapsed);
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
        error = _hasPlayedLive ? '直播连接中断，将自动重试。' : '尚未收到直播信号，将自动重试。';
        final seconds = _hasPlayedLive
            ? (2 * (1 << _retryCount.clamp(0, 4))).clamp(2, 30)
            : (10 + _retryCount * 5).clamp(10, 30);
        _retryCount++;
        connectionNote = '$seconds 秒后自动重试';
        _retryTimer = Timer(Duration(seconds: seconds), () {
          if (!_disposed) {
            unawaited(open(recovering: recovering).catchError((Object _) {}));
          }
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
    bool recovering,
  ) async {
    if (_disposed) return;
    generation++;
    strategy = selectedStrategy;
    transport = selectedTransport;
    final urls = liveCandidates(source, strategy, transport);
    if (urls.isEmpty) {
      await _interrupt(player);
      activeUrl = '';
      error =
          '这路画面没有 ${transport == LiveTransport.rtmp ? 'RTMP' : 'HLS'} 地址，请选择自动回退。';
      notify();
      throw StateError(error);
    }
    connecting = true;
    waitingForLive = false;
    connectionNote = recovering ? '直播停滞，正在重新连接' : '';
    // After a failed live connection try the other protocol first. The forced
    // RTMP/HLS modes still use only the selected protocol.
    if (recovering &&
        selectedTransport == LiveTransport.auto &&
        urls.length > 1 &&
        urls.remove(activeUrl)) {
      urls.add(activeUrl);
    }
    notify();
    try {
      for (final (index, url) in urls.indexed) {
        if (_disposed) return;
        if (source.live) {
          if (!_resetRequired && !await _interrupt(player)) {
            _resetRequired = true;
          }
          if (_disposed) return;
          if (_resetRequired) await _replacePlayer();
        } else {
          await player.stop().timeout(const Duration(seconds: 3));
        }
        if (_disposed) return;
        activeUrl = url;
        error = '';
        hasAudio = null;
        _liveEnded = false;
        final native = player.platform;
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
          await _configure(url).timeout(const Duration(seconds: 4));
          if (_disposed) return;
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
                await native
                    .setProperty('vd-lavc-threads', '1')
                    .timeout(const Duration(seconds: 2));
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
            if (!_wantsPlayback) {
              await player.pause();
            }
          }
          if (recovering) {
            connectionNote = '已重新连接 ${mediaProtocol(url)}';
          } else if (index > 0) {
            connectionNote = '已回退到 ${mediaProtocol(url)}';
          }
          return;
        } catch (failure) {
          if (_disposed) return;
          // Abort native demuxing without waiting behind the open() lock.
          if (!await _interrupt(player) || failure is TimeoutException) {
            _resetRequired = true;
          }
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

  Future<void> _configure(String url) async {
    // Keep a reference to this engine: a timed-out operation can finish after
    // the tile has already switched to a new engine.
    final current = player;
    final native = current.platform;
    if (source.live && native is NativePlayer) {
      for (final option in strategy.nativeOptions(url).entries) {
        await native.setProperty(
          option.key,
          option.key == 'vd-lavc-threads' && _sparseVideo ? '1' : option.value,
        );
        if (_disposed || player != current) return;
      }
    }
    await current.setVolume(muted ? 0 : 100);
    await current.setRate(1);
  }

  Future<void> _replacePlayer() async {
    if (_retiringPlayer != null) {
      throw StateError('正在释放上一次连接');
    }
    final old = player;
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();
    if (_disposed) return;
    old.onPlayingRequested = null;
    _retiringPlayer = old.dispose().catchError((Object _) {}).whenComplete(() {
      _retiringPlayer = null;
    });
    _androidSurfacePrepared = false;
    _resetRequired = false;
    _createPlayer();
    notify();
    WidgetsBinding.instance.scheduleFrame();
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _retryTimer?.cancel();
    _healthTimer?.cancel();
    if (_firstData != null && !_firstData!.isCompleted) _firstData!.complete();
    await _interrupt(player);
    // Keep the close button responsive even if a platform initialization stalls.
    await _release().timeout(const Duration(seconds: 3), onTimeout: () {});
  }

  Future<bool> _interrupt(Player current) async {
    final native = current.platform;
    try {
      await (native is NativePlayer
              ? native.stop(synchronized: false)
              : current.stop())
          .timeout(const Duration(seconds: 2));
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _release() async {
    await _operation;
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
          await tile.player.setRate(1).timeout(const Duration(seconds: 2));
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
          await tile.player.setRate(rate).timeout(const Duration(seconds: 2));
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
    if (_closed || session != _session) return;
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
      await tile.player
          .setVolume(tile.muted ? 0 : 100)
          .timeout(const Duration(seconds: 2), onTimeout: () {});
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
