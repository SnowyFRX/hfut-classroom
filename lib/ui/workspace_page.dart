import 'dart:async';
import 'package:flutter/material.dart';
import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:window_manager/window_manager.dart';
import '../app_controller.dart';
import '../models/course.dart';
import '../models/live_playback.dart';
import '../services/playback.dart';
import '../services/replay_peers.dart';
import '../services/platform_support.dart';
import 'common.dart';
import 'classroom_assistant.dart';
import 'course_visibility.dart';
import 'phone_ui.dart';
import 'phone_workspace.dart';

class WorkspacePage extends StatelessWidget {
  final AppController app;
  final void Function(Course) onOpen;
  const WorkspacePage({super.key, required this.app, required this.onOpen});
  @override
  Widget build(BuildContext context) {
    if (phoneLayout(context)) return PhoneWorkspace(app: app, onOpen: onOpen);
    final player = app.playback;
    final live = app.visibleCourses.where((c) => c.status == 2).toList();
    final policy = LivePlaybackControls(
      strategy: app.settings.liveStrategy,
      transport: app.settings.effectiveLiveTransport,
      onChanged: app.setLivePolicy,
      onCatchUp: player.tiles.any((t) => t.source.live)
          ? player.catchUpLive
          : null,
    );
    if (player.tiles.isEmpty && player.replay.peers.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: policy),
              ClassroomAssistantMenu(app: app),
            ],
          ),
          SizedBox(height: 16),
          Panel(
            child: Row(
              children: [
                Icon(
                  Icons.grid_view_rounded,
                  color: context.palette.accent,
                  size: 28,
                ),
                SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '选择课堂开始播放',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      SizedBox(height: 7),
                      Text(
                        AppPlatform.desktop
                            ? '从日历或回放列表打开课堂，可并排播放或移到独立窗口。'
                            : '从课程日历或回放列表选择课堂，支持多画面分屏播放。',
                        style: TextStyle(
                          color: context.palette.mutedText,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          SizedBox(height: 24),
          Text('正在进行 · ${live.length} 节', style: TextStyle(fontSize: 17)),
          SizedBox(height: 15),
          Expanded(
            child: live.isEmpty
                ? EmptyState(
                    icon: Icons.videocam_outlined,
                    title: '当前没有正在进行的课堂',
                    detail: '从课程日历选择课堂，或到回放资料库打开录像。',
                  )
                : LayoutBuilder(
                    builder: (context, bounds) => GridView.builder(
                      itemCount: live.length,
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: bounds.maxWidth > 850
                            ? 3
                            : bounds.maxWidth > 520
                            ? 2
                            : 1,
                        mainAxisExtent: 192,
                        mainAxisSpacing: 14,
                        crossAxisSpacing: 14,
                      ),
                      itemBuilder: (context, i) => CourseCard(
                        course: live[i],
                        hidden: app.courseVisibility.isHidden(live[i]),
                        actions: CourseVisibilityMenu(
                          app: app,
                          course: live[i],
                        ),
                        onTap: () => onOpen(live[i]),
                      ),
                    ),
                  ),
          ),
        ],
      );
    }
    return Column(
      children: [
        ToolbarSurface(
          child: Wrap(
            spacing: 4,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: MediaQuery.sizeOf(context).width < 680
                    ? double.infinity
                    : 230,
                child: Text(
                  player.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 19, fontWeight: FontWeight.w600),
                ),
              ),
              SegmentedButton<int>(
                segments: [
                  ButtonSegment(
                    value: 1,
                    tooltip: '单列',
                    icon: Icon(Icons.crop_landscape, size: 16),
                  ),
                  ButtonSegment(
                    value: 2,
                    tooltip: '两列',
                    icon: Icon(Icons.view_column_outlined, size: 16),
                  ),
                  ButtonSegment(
                    value: 3,
                    tooltip: '三列',
                    icon: Icon(Icons.grid_view, size: 16),
                  ),
                ],
                selected: {player.columns},
                showSelectedIcon: false,
                onSelectionChanged: (s) {
                  player.columns = s.first;
                  app.navigate(1);
                },
              ),
              SizedBox(width: 10),
              IconButton(
                onPressed: () => guarded(context, player.pauseAll),
                tooltip: '全部暂停',
                icon: Icon(Icons.pause),
              ),
              IconButton(
                onPressed: () => guarded(context, player.playAll),
                tooltip: '全部播放',
                icon: Icon(Icons.play_arrow),
              ),
              IconButton(
                onPressed: () => guarded(context, player.clear),
                tooltip: '关闭全部画面',
                icon: Icon(Icons.close),
              ),
              ClassroomAssistantMenu(app: app),
            ],
          ),
        ),
        SizedBox(height: 14),
        if (player.tiles.any((t) => t.source.live)) ...[
          policy,
          const SizedBox(height: 12),
        ],
        Expanded(
          child: LayoutBuilder(
            builder: (context, bounds) {
              if (player.tiles.isEmpty) {
                return EmptyState(
                  icon: Icons.open_in_new,
                  title: '回放正在独立窗口播放',
                  detail: '下方的同步控制仍会作用于这些窗口。',
                );
              }
              final cols = (bounds.maxWidth < 520 ? 1 : player.columns).clamp(
                1,
                player.tiles.length,
              );
              final rows = (player.tiles.length / cols).ceil();
              final height = rows == 1
                  ? bounds.maxHeight
                  : (bounds.maxWidth / cols) * 9 / 16 + 48;
              return GridView.builder(
                itemCount: player.tiles.length,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: cols,
                  mainAxisExtent: height,
                  crossAxisSpacing: 12,
                  mainAxisSpacing: 12,
                ),
                itemBuilder: (context, i) {
                  final tile = player.tiles[i];
                  return VideoTile(
                    key: ValueKey(tile.source.id),
                    tile: tile,
                    onAudio: () => player.setAudio(tile),
                    onWindow: AppPlatform.desktop
                        ? () => player.openWindow(tile.source, transfer: true)
                        : null,
                    onClose: () => player.remove(tile),
                    onSyncSeek: (position) => player.replay.seek(
                      position,
                      sourceId: tile.source.id,
                      forceAll: true,
                    ),
                    onSeek: (position) =>
                        player.replay.seek(position, sourceId: tile.source.id),
                    onPlaying: (playing) => player.replay.setPlaying(
                      playing,
                      sourceId: tile.source.id,
                    ),
                    onRate: (rate) =>
                        player.replay.setRate(rate, sourceId: tile.source.id),
                  );
                },
              );
            },
          ),
        ),
        if (player.replay.peers.isNotEmpty)
          Padding(
            padding: EdgeInsets.only(top: 8),
            child: ReplayGroupControls(controller: player),
          ),
      ],
    );
  }
}

class ReplayGroupControls extends StatelessWidget {
  final PlaybackController controller;
  const ReplayGroupControls({super.key, required this.controller});
  @override
  Widget build(BuildContext context) {
    final sync = controller.replay;
    return Wrap(
      spacing: 8,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        FilterChip(
          label: Text('回放同步'),
          selected: sync.enabled,
          onSelected: (enabled) =>
              guarded(context, () => sync.setEnabled(enabled)),
        ),
        PopupMenuButton<String>(
          tooltip: '以这路画面的时间为同步基准',
          onSelected: (id) => guarded(context, () => sync.selectMaster(id)),
          itemBuilder: (_) => sync.peers
              .map(
                (peer) => PopupMenuItem(value: peer.id, child: Text(peer.name)),
              )
              .toList(),
          child: Chip(
            label: Text(
              '基准：${sync.master?.name ?? '未选择'}',
              style: TextStyle(fontSize: 11),
            ),
          ),
        ),
        TextButton(
          onPressed: () => guarded(context, sync.align),
          child: Text('立即对齐'),
        ),
        TextButton(
          onPressed: () => guarded(context, () => sync.seek(Duration.zero)),
          child: Text('从头同步'),
        ),
        PopupMenuButton<String>(
          tooltip: '校准不同画面的录制起点',
          onSelected: (id) => _calibrate(context, id),
          itemBuilder: (_) => sync.peers
              .map(
                (peer) => PopupMenuItem(
                  value: peer.id,
                  child: Text(
                    '${peer.name} · ${(sync.offset(peer.id).inMilliseconds / 1000).toStringAsFixed(1)}s',
                  ),
                ),
              )
              .toList(),
          child: Chip(label: Text('时间校准', style: TextStyle(fontSize: 11))),
        ),
        Text(
          sync.error.isNotEmpty
              ? sync.error
              : sync.waitingForBuffer
              ? '等待画面缓冲…'
              : sync.enabled
              ? '已联动 ${sync.peers.length} 路 · 偏差 ${(sync.drift.inMilliseconds / 1000).toStringAsFixed(2)}s'
              : '各路独立控制',
          style: TextStyle(color: context.palette.mutedText, fontSize: 11),
        ),
      ],
    );
  }

  Future<void> _calibrate(BuildContext context, String id) async {
    final input = TextEditingController(
      text: (controller.replay.offset(id).inMilliseconds / 1000)
          .toStringAsFixed(2),
    );
    final value = await showDialog<double>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('校准画面时间'),
        content: SizedBox(
          width: 340,
          child: TextField(
            controller: input,
            keyboardType: TextInputType.numberWithOptions(
              decimal: true,
              signed: true,
            ),
            decoration: InputDecoration(
              labelText: '相对共同时间多播放的秒数',
              helperText: '例如 2.5 或 -1；范围为前后 600 秒。',
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              final value = double.tryParse(input.text);
              if (value != null && value.isFinite && value.abs() <= 600) {
                Navigator.pop(context, value);
              }
            },
            child: Text('应用'),
          ),
        ],
      ),
    );
    // The route can still be animating while its text field is disposed.
    Future<void>.delayed(Duration(milliseconds: 400), input.dispose);
    if (value != null && context.mounted) {
      await guarded(
        context,
        () => controller.replay.setOffset(
          id,
          Duration(milliseconds: (value * 1000).round()),
        ),
      );
    }
  }
}

class ReplayVideoControls extends StatefulWidget {
  final PlaybackTile tile;
  final Future<void> Function(Duration) onSeek;
  final Future<void> Function(bool) onPlaying;
  final Future<void> Function(double) onRate;
  const ReplayVideoControls({
    super.key,
    required this.tile,
    required this.onSeek,
    required this.onPlaying,
    required this.onRate,
  });
  @override
  State<ReplayVideoControls> createState() => _ReplayVideoControlsState();
}

class _ReplayVideoControlsState extends State<ReplayVideoControls> {
  double? _dragging;
  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.bottomCenter,
    child: Container(
      height: 44,
      color: Colors.black.withValues(alpha: .75),
      padding: EdgeInsets.symmetric(horizontal: 4),
      child: StreamBuilder<Duration>(
        stream: widget.tile.player.stream.position,
        builder: (context, position) {
          final player = widget.tile.player;
          final duration = player.state.duration.inMilliseconds;
          final current =
              (position.data ?? player.state.position).inMilliseconds;
          return Row(
            children: [
              StreamBuilder<bool>(
                stream: player.stream.playing,
                builder: (context, playing) => IconButton(
                  tooltip: (playing.data ?? player.state.playing)
                      ? '暂停回放'
                      : '播放回放',
                  onPressed: () => guarded(
                    context,
                    () => widget.onPlaying(
                      !(playing.data ?? player.state.playing),
                    ),
                  ),
                  icon: Icon(
                    (playing.data ?? player.state.playing)
                        ? Icons.pause
                        : Icons.play_arrow,
                    color: Colors.white,
                    size: 21,
                  ),
                ),
              ),
              Expanded(
                child: Slider(
                  activeColor: Colors.white,
                  inactiveColor: Colors.white30,
                  min: 0,
                  max: duration > 0 ? duration.toDouble() : 1,
                  value: (_dragging ?? current.toDouble()).clamp(
                    0,
                    duration > 0 ? duration.toDouble() : 1,
                  ),
                  onChanged: duration <= 0
                      ? null
                      : (value) => setState(() => _dragging = value),
                  onChangeEnd: (value) async {
                    await guarded(
                      context,
                      () =>
                          widget.onSeek(Duration(milliseconds: value.round())),
                    );
                    if (mounted) setState(() => _dragging = null);
                  },
                ),
              ),
              Text(
                '${Transcript.timestamp((_dragging ?? current).round())} / ${Transcript.timestamp(duration)}',
                style: TextStyle(fontSize: 10, color: Colors.white70),
              ),
              StreamBuilder<double>(
                stream: player.stream.rate,
                builder: (context, rate) => PopupMenuButton<double>(
                  tooltip: '回放倍速',
                  onSelected: (value) =>
                      guarded(context, () => widget.onRate(value)),
                  itemBuilder: (_) => [.5, .75, 1.0, 1.25, 1.5, 2.0, 3.0]
                      .map(
                        (value) => PopupMenuItem(
                          value: value,
                          child: Text('${value}x'),
                        ),
                      )
                      .toList(),
                  child: Padding(
                    padding: EdgeInsets.all(8),
                    child: Text(
                      '${(rate.data ?? player.state.rate).toStringAsFixed(2)}x',
                      style: const TextStyle(fontSize: 11, color: Colors.white),
                    ),
                  ),
                ),
              ),
              IconButton(
                tooltip: '切换全屏',
                onPressed: () =>
                    guarded(context, () => toggleFullscreen(context)),
                icon: const Icon(
                  Icons.fullscreen,
                  size: 20,
                  color: Colors.white,
                ),
              ),
            ],
          );
        },
      ),
    ),
  );
}

class VideoTile extends StatelessWidget {
  final PlaybackTile tile;
  final Future<void> Function()? onAudio;
  final Future<void> Function()? onWindow;
  final Future<void> Function()? onClose;
  final Future<void> Function(Duration)? onSyncSeek;
  final Future<void> Function(Duration)? onSeek;
  final Future<void> Function(bool)? onPlaying;
  final Future<void> Function(double)? onRate;
  const VideoTile({
    super.key,
    required this.tile,
    this.onAudio,
    this.onWindow,
    this.onClose,
    this.onSyncSeek,
    this.onSeek,
    this.onPlaying,
    this.onRate,
  });
  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(13),
    child: Container(
      decoration: BoxDecoration(
        color: Colors.black,
        border: Border.all(color: context.palette.lineColor),
      ),
      child: Column(
        children: [
          Container(
            height: 43,
            color: context.palette.surface,
            padding: EdgeInsets.only(left: 14, right: 4),
            child: Row(
              children: [
                Icon(
                  tile.source.isPpt
                      ? Icons.slideshow_outlined
                      : Icons.videocam_outlined,
                  size: 16,
                  color: context.palette.accent,
                ),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    tile.source.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12),
                  ),
                ),
                if (!tile.source.live && onSyncSeek != null)
                  IconButton(
                    tooltip: '同步到此处',
                    onPressed: () => guarded(
                      context,
                      () => onSyncSeek!(tile.player.state.position),
                    ),
                    icon: Icon(Icons.sync, size: 17),
                  ),
                if (tile.source.live)
                  IconButton(
                    tooltip: '追到最新：重新连接，丢弃累计缓冲',
                    onPressed: tile.connecting
                        ? null
                        : () => guarded(context, () => tile.open()),
                    icon: Icon(Icons.fast_forward, size: 17),
                  ),
                if (tile.hasAudio == false)
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 8),
                    child: Text('无音轨', style: TextStyle(fontSize: 10)),
                  ),
                if (onAudio != null && tile.hasAudio != false)
                  IconButton(
                    tooltip: tile.muted ? '开启这路音频' : '静音',
                    onPressed: () => guarded(context, onAudio!),
                    icon: Icon(
                      tile.muted
                          ? Icons.volume_off_outlined
                          : Icons.volume_up_outlined,
                      size: 17,
                    ),
                  ),
                if (onWindow != null)
                  IconButton(
                    tooltip: '移到独立窗口',
                    onPressed: () => guarded(context, onWindow!),
                    icon: Icon(Icons.open_in_new, size: 16),
                  ),
                if (onClose != null)
                  IconButton(
                    tooltip: '关闭画面',
                    onPressed: () => guarded(context, onClose!),
                    icon: Icon(Icons.close, size: 17),
                  ),
              ],
            ),
          ),
          if (tile.source.live)
            Container(
              height: 32,
              padding: EdgeInsets.symmetric(horizontal: 12),
              color: context.palette.surface,
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '${tile.connecting ? '连接中' : mediaProtocol(tile.activeUrl)} · ${tile.strategy.label}'
                      '${tile.connectionNote.isEmpty ? '' : ' · ${tile.connectionNote}'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 10,
                        color: context.palette.mutedText,
                      ),
                    ),
                  ),
                  StreamBuilder<Duration>(
                    stream: tile.player.stream.buffer,
                    builder: (context, snapshot) {
                      final ahead =
                          ((snapshot.data ?? Duration.zero) -
                                  tile.player.state.position)
                              .inMilliseconds /
                          1000;
                      return Tooltip(
                        message: '播放器已读取的前向缓冲，不是教室到屏幕的实际延时。',
                        child: Text(
                          '前缓冲 ${ahead.clamp(0, 999).toStringAsFixed(1)}s',
                          style: TextStyle(
                            fontSize: 10,
                            color: context.palette.mutedText,
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          Expanded(
            child: Stack(
              children: [
                Positioned.fill(
                  child: Video(
                    key: ObjectKey(tile.video),
                    controller: tile.video,
                    controls: tile.source.live
                        ? AdaptiveVideoControls
                        : (_) => ReplayVideoControls(
                            tile: tile,
                            onSeek: onSeek ?? tile.player.seek,
                            onPlaying:
                                onPlaying ??
                                (playing) => playing
                                    ? tile.player.play()
                                    : tile.player.pause(),
                            onRate: onRate ?? tile.player.setRate,
                          ),
                  ),
                ),
                if (tile.source.live &&
                    (tile.connecting || tile.waitingForLive))
                  Positioned.fill(
                    child: ColoredBox(
                      color: Colors.black87,
                      child: Center(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (tile.connecting)
                                const SizedBox(
                                  width: 24,
                                  height: 24,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              else
                                const Icon(
                                  Icons.schedule,
                                  color: Colors.white70,
                                  size: 28,
                                ),
                              const SizedBox(height: 12),
                              Text(
                                tile.connecting
                                    ? tile.hasPlayedLive
                                          ? '正在重新连接…'
                                          : '正在连接课堂…'
                                    : tile.hasPlayedLive
                                    ? '等待直播恢复'
                                    : '等待课堂开播',
                                style: const TextStyle(color: Colors.white),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                tile.connecting
                                    ? tile.connectionNote.isEmpty
                                          ? '可以切换页面或关闭画面'
                                          : tile.connectionNote
                                    : '尚未收到直播信号，${tile.connectionNote}',
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  color: Colors.white60,
                                  fontSize: 11,
                                ),
                              ),
                              if (!tile.connecting)
                                TextButton(
                                  onPressed: () =>
                                      guarded(context, () => tile.open()),
                                  child: const Text('立即重试'),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                if (tile.error.isNotEmpty && !tile.waitingForLive)
                  Positioned(
                    left: 12,
                    right: 12,
                    bottom: 55,
                    child: Container(
                      padding: EdgeInsets.all(12),
                      color: Colors.black.withValues(alpha: .8),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '画面连接失败：${tile.error}',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                color: Color(0xffffbd85),
                              ),
                            ),
                          ),
                          TextButton(
                            onPressed: () => guarded(context, () async {
                              tile.error = '';
                              await tile.open();
                            }),
                            child: Text('重试'),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

class DetachedPlayer extends StatefulWidget {
  final MediaSource source;
  final String title;
  final Map<String, String> headers;
  final Map<String, Map<String, String>> mediaHeaders;
  final LivePlaybackStrategy strategy;
  final LiveTransport transport;
  final String? parentWindowId;
  final Duration startPosition;
  final bool startPlaying;
  final double startRate;
  final bool muted;
  const DetachedPlayer({
    super.key,
    required this.source,
    required this.title,
    required this.headers,
    this.mediaHeaders = const {},
    this.strategy = LivePlaybackStrategy.lowLatency,
    this.transport = LiveTransport.auto,
    this.parentWindowId,
    this.startPosition = Duration.zero,
    this.startPlaying = true,
    this.startRate = 1,
    this.muted = true,
  });
  @override
  State<DetachedPlayer> createState() => _DetachedPlayerState();
}

class _DetachedPlayerState extends State<DetachedPlayer> with WindowListener {
  late final PlaybackTile tile;
  bool _released = false;
  bool _ready = false;
  WindowController? _window;
  @override
  void initState() {
    super.initState();
    tile = PlaybackTile.create(
      widget.source,
      () {
        if (mounted) setState(() {});
      },
      headers: (url) =>
          widget.mediaHeaders[url] ??
          (url == widget.source.url ? widget.headers : {}),
      independentWindow: true,
    );
    tile.strategy = widget.strategy;
    tile.transport = widget.transport;
    tile.muted = widget.muted;
    windowManager.addListener(this);
    unawaited(windowManager.setPreventClose(true));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_open().catchError((Object _) {}));
    });
    unawaited(_register());
  }

  Map<String, dynamic> _snapshot() => {
    'ready': _ready && !_released,
    'positionMs': tile.player.state.position.inMilliseconds,
    'durationMs': tile.player.state.duration.inMilliseconds,
    'playing': tile.player.state.playing,
    'buffering': tile.player.state.buffering,
    'rate': tile.player.state.rate,
  };
  Future<void> _open() async {
    await tile.open();
    if (_released) return;
    if (!widget.source.live) {
      await tile.player.seek(widget.startPosition);
      await tile.player.setRate(widget.startRate);
      if (widget.startPlaying) await tile.player.play();
    }
    _ready = true;
  }

  Future<void> _register() async {
    _window = await WindowController.fromCurrentEngine();
    await _window!.setWindowMethodHandler((call) async {
      switch (call.method) {
        case 'close':
          await windowManager.close();
          return null;
        case 'replay.state':
          return _snapshot();
        case 'replay.apply':
          if (!_ready || _released) return _snapshot();
          final command = jsonMap(call.arguments);
          if (command['positionMs'] != null) {
            await seekReplayPlayer(
              tile.player,
              Duration(milliseconds: number(command['positionMs'])),
            );
          }
          if (command['rate'] != null) {
            await tile.player.setRate((command['rate'] as num).toDouble());
          }
          if (command['playing'] != null) {
            if (command['playing'] == true) {
              await tile.player.play();
            } else {
              await tile.player.pause();
            }
          }
          return _snapshot();
        default:
          throw UnsupportedError(call.method);
      }
    });
  }

  Future<void> _command(Map<String, dynamic> value) async {
    if (widget.parentWindowId != null && _window != null) {
      try {
        await WindowController.fromWindowId(widget.parentWindowId!)
            .invokeMethod('replay.command', {
              'sourceId': 'window:${_window!.windowId}',
              ...value,
            })
            .timeout(Duration(seconds: 4));
        return;
      } catch (_) {
        /* Parent closed or this player is not in its replay group. */
      }
    }
    if (value['positionMs'] != null) {
      await tile.player.seek(
        Duration(milliseconds: number(value['positionMs'])),
      );
    }
    if (value['rate'] != null) {
      await tile.player.setRate((value['rate'] as num).toDouble());
    }
    if (value['playing'] != null) {
      if (value['playing'] == true) {
        await tile.player.play();
      } else {
        await tile.player.pause();
      }
    }
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    if (!_released) {
      _released = true;
      unawaited(tile.dispose());
    }
    super.dispose();
  }

  @override
  void onWindowClose() async {
    if (_released) return;
    _released = true;
    try {
      await windowManager.hide();
      await tile.dispose().timeout(Duration(seconds: 3));
    } catch (_) {
    } finally {
      await windowManager.setPreventClose(false);
      await windowManager.close();
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Column(
      children: [
        if (widget.source.live)
          Padding(
            padding: EdgeInsets.all(8),
            child: LivePlaybackControls(
              strategy: tile.strategy,
              transport: tile.transport,
              onChanged: (s, t) => tile.open(strategy: s, transport: t),
            ),
          ),
        Expanded(
          child: VideoTile(
            tile: tile,
            onSeek: (position) => _command({
              'action': 'seek',
              'positionMs': position.inMilliseconds,
            }),
            onPlaying: (playing) =>
                _command({'action': 'playing', 'playing': playing}),
            onRate: (rate) => _command({'action': 'rate', 'rate': rate}),
            onAudio: () async {
              tile.muted = !tile.muted;
              await tile.player.setVolume(tile.muted ? 0 : 100);
              if (mounted) setState(() {});
            },
          ),
        ),
      ],
    ),
  );
}

class LivePlaybackControls extends StatelessWidget {
  final LivePlaybackStrategy strategy;
  final LiveTransport transport;
  final Future<void> Function(LivePlaybackStrategy, LiveTransport) onChanged;
  final Future<void> Function()? onCatchUp;
  const LivePlaybackControls({
    super.key,
    required this.strategy,
    required this.transport,
    required this.onChanged,
    this.onCatchUp,
  });
  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 10,
    runSpacing: 4,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      PopupMenuButton<LivePlaybackStrategy>(
        tooltip: strategy.description,
        initialValue: strategy,
        onSelected: (s) => guarded(context, () => onChanged(s, transport)),
        itemBuilder: (_) => LivePlaybackStrategy.values
            .map((s) => PopupMenuItem(value: s, child: Text(s.label)))
            .toList(),
        child: Chip(
          avatar: Icon(Icons.speed, size: 17),
          label: Text('直播：${strategy.label}'),
        ),
      ),
      PopupMenuButton<LiveTransport>(
        tooltip: '自动模式在首选地址失败时尝试备用协议；仅协议模式不会回退。',
        initialValue: transport,
        onSelected: (t) => guarded(context, () => onChanged(strategy, t)),
        itemBuilder: (_) => LiveTransport.values
            .map((t) => PopupMenuItem(value: t, child: Text(t.label)))
            .toList(),
        child: Chip(label: Text(transport.label)),
      ),
      if (onCatchUp != null)
        TextButton.icon(
          onPressed: () => guarded(context, onCatchUp!),
          icon: Icon(Icons.fast_forward, size: 18),
          label: Text('全部追到最新'),
        ),
      Text(
        '切换策略会重新连接直播',
        style: TextStyle(fontSize: 11, color: context.palette.mutedText),
      ),
    ],
  );
}
