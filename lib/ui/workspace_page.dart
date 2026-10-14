import 'dart:async';
import 'package:flutter/material.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:window_manager/window_manager.dart';
import '../app_controller.dart';
import '../models/course.dart';
import '../models/live_playback.dart';
import '../services/playback.dart';
import 'common.dart';

class WorkspacePage extends StatelessWidget {
  final AppController app;
  final void Function(Course) onOpen;
  const WorkspacePage({super.key, required this.app, required this.onOpen});
  @override
  Widget build(BuildContext context) {
    final player = app.playback;
    final live = app.courses.where((c) => c.status == 2).toList();
    final policy = LivePlaybackControls(
      strategy: app.settings.liveStrategy,
      transport: app.settings.liveTransport,
      onChanged: app.setLivePolicy,
      onCatchUp: player.tiles.any((t) => t.source.live)
          ? player.catchUpLive
          : null,
    );
    if (player.tiles.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          policy,
          const SizedBox(height: 16),
          Panel(
            child: Row(
              children: [
                const Icon(Icons.grid_view_rounded, color: accent, size: 28),
                const SizedBox(width: 16),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '一个工作台，容纳整间课堂',
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      SizedBox(height: 7),
                      Text(
                        'PPT 和老师画面并排播放。可调整分屏，也可把单个画面移到独立窗口。',
                        style: TextStyle(color: mutedText, fontSize: 12),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),
          Text('正在进行 · ${live.length} 节', style: const TextStyle(fontSize: 17)),
          const SizedBox(height: 15),
          Expanded(
            child: live.isEmpty
                ? const EmptyState(
                    icon: Icons.videocam_outlined,
                    title: '当前没有正在进行的课堂',
                    detail: '从课程日历选择课堂，或到回放资料库打开录像。',
                  )
                : LayoutBuilder(
                    builder: (context, bounds) => GridView.builder(
                      itemCount: live.length,
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: bounds.maxWidth > 850 ? 3 : 2,
                        mainAxisExtent: 192,
                        mainAxisSpacing: 14,
                        crossAxisSpacing: 14,
                      ),
                      itemBuilder: (context, i) => CourseCard(
                        course: live[i],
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
        Row(
          children: [
            Expanded(
              child: Text(
                player.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            SegmentedButton<int>(
              segments: const [
                ButtonSegment(
                  value: 1,
                  icon: Icon(Icons.crop_landscape, size: 16),
                ),
                ButtonSegment(
                  value: 2,
                  icon: Icon(Icons.view_column_outlined, size: 16),
                ),
                ButtonSegment(value: 3, icon: Icon(Icons.grid_view, size: 16)),
              ],
              selected: {player.columns},
              showSelectedIcon: false,
              onSelectionChanged: (s) {
                player.columns = s.first;
                app.navigate(1);
              },
            ),
            const SizedBox(width: 10),
            IconButton(
              onPressed: () => guarded(context, player.pauseAll),
              tooltip: '全部暂停',
              icon: const Icon(Icons.pause),
            ),
            IconButton(
              onPressed: () => guarded(context, player.playAll),
              tooltip: '全部播放',
              icon: const Icon(Icons.play_arrow),
            ),
            IconButton(
              onPressed: () => guarded(context, player.clear),
              tooltip: '关闭全部画面',
              icon: const Icon(Icons.close),
            ),
          ],
        ),
        const SizedBox(height: 14),
        policy,
        const SizedBox(height: 12),
        Expanded(
          child: LayoutBuilder(
            builder: (context, bounds) {
              final cols = player.columns.clamp(1, player.tiles.length);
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
                itemBuilder: (context, i) => VideoTile(
                  key: ValueKey(player.tiles[i].source.id),
                  tile: player.tiles[i],
                  onAudio: () => player.setAudio(player.tiles[i]),
                  onWindow: () =>
                      player.openWindow(player.tiles[i].source, transfer: true),
                  onClose: () => player.remove(player.tiles[i]),
                  onSyncSeek: player.seek,
                ),
              );
            },
          ),
        ),
        if (player.tiles.any((t) => !t.source.live))
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Row(
              children: [
                const Icon(Icons.sync, size: 16, color: mutedText),
                const SizedBox(width: 6),
                const Text(
                  '回放同步定位',
                  style: TextStyle(color: mutedText, fontSize: 12),
                ),
                const SizedBox(width: 12),
                TextButton(
                  onPressed: () => player.seek(Duration.zero),
                  child: const Text('从头同步'),
                ),
                const Spacer(),
                const Text(
                  '画面底部时间轴控制单路；“同步到此处”对齐所有回放。',
                  style: TextStyle(color: mutedText, fontSize: 11),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class VideoTile extends StatelessWidget {
  final PlaybackTile tile;
  final Future<void> Function()? onAudio;
  final Future<void> Function()? onWindow;
  final Future<void> Function()? onClose;
  final Future<void> Function(Duration)? onSyncSeek;
  const VideoTile({
    super.key,
    required this.tile,
    this.onAudio,
    this.onWindow,
    this.onClose,
    this.onSyncSeek,
  });
  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(13),
    child: Container(
      decoration: BoxDecoration(
        color: Colors.black,
        border: Border.all(color: lineColor),
      ),
      child: Column(
        children: [
          Container(
            height: 43,
            color: surface,
            padding: const EdgeInsets.only(left: 14, right: 4),
            child: Row(
              children: [
                Icon(
                  tile.source.isPpt
                      ? Icons.slideshow_outlined
                      : Icons.videocam_outlined,
                  size: 16,
                  color: accent,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    tile.source.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
                if (!tile.source.live && onSyncSeek != null)
                  IconButton(
                    tooltip: '同步到此处',
                    onPressed: () => guarded(
                      context,
                      () => onSyncSeek!(tile.player.state.position),
                    ),
                    icon: const Icon(Icons.sync, size: 17),
                  ),
                if (tile.source.live)
                  IconButton(
                    tooltip: '追到最新：重新连接，丢弃累计缓冲',
                    onPressed: tile.connecting
                        ? null
                        : () => guarded(context, () => tile.open()),
                    icon: const Icon(Icons.fast_forward, size: 17),
                  ),
                if (onAudio != null)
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
                    icon: const Icon(Icons.open_in_new, size: 16),
                  ),
                if (onClose != null)
                  IconButton(
                    tooltip: '关闭画面',
                    onPressed: () => guarded(context, onClose!),
                    icon: const Icon(Icons.close, size: 17),
                  ),
              ],
            ),
          ),
          if (tile.source.live)
            Container(
              height: 32,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              color: surface,
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '${tile.connecting ? '连接中' : mediaProtocol(tile.activeUrl)} · ${tile.strategy.label}'
                      '${tile.connectionNote.isEmpty ? '' : ' · ${tile.connectionNote}'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 10, color: mutedText),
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
                          style: const TextStyle(
                            fontSize: 10,
                            color: mutedText,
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
                Positioned.fill(child: Video(controller: tile.video)),
                if (tile.error.isNotEmpty)
                  Positioned(
                    left: 12,
                    right: 12,
                    bottom: 55,
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      color: Colors.black.withValues(alpha: .8),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '画面连接失败：${tile.error}',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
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
                            child: const Text('重试'),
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
  const DetachedPlayer({
    super.key,
    required this.source,
    required this.title,
    required this.headers,
    this.mediaHeaders = const {},
    this.strategy = LivePlaybackStrategy.lowLatency,
    this.transport = LiveTransport.auto,
  });
  @override
  State<DetachedPlayer> createState() => _DetachedPlayerState();
}

class _DetachedPlayerState extends State<DetachedPlayer> with WindowListener {
  late final PlaybackTile tile;
  bool _released = false;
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
    );
    tile.strategy = widget.strategy;
    tile.transport = widget.transport;
    tile.muted = widget.source.isPpt;
    windowManager.addListener(this);
    unawaited(windowManager.setPreventClose(true));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(tile.open().catchError((Object _) {}));
    });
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
    await tile.dispose();
    await windowManager.destroy();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Column(
      children: [
        if (widget.source.live)
          Padding(
            padding: const EdgeInsets.all(8),
            child: LivePlaybackControls(
              strategy: tile.strategy,
              transport: tile.transport,
              onChanged: (s, t) => tile.open(strategy: s, transport: t),
            ),
          ),
        Expanded(
          child: VideoTile(
            tile: tile,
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
          avatar: const Icon(Icons.speed, size: 17),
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
          icon: const Icon(Icons.fast_forward, size: 18),
          label: const Text('全部追到最新'),
        ),
      const Text(
        '切换策略会重新连接直播',
        style: TextStyle(fontSize: 11, color: mutedText),
      ),
    ],
  );
}
