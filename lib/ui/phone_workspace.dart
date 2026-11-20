import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:media_kit_video/media_kit_video.dart';
import '../app_controller.dart';
import '../models/course.dart';
import '../services/playback.dart';
import 'common.dart';
import 'classroom_assistant.dart';
import 'phone_ui.dart';
import 'workspace_page.dart'
    show VideoTile, ReplayGroupControls, LivePlaybackControls;

class PhoneWorkspace extends StatefulWidget {
  final AppController app;
  final ValueChanged<Course> onOpen;
  const PhoneWorkspace({super.key, required this.app, required this.onOpen});
  @override
  State<PhoneWorkspace> createState() => _PhoneWorkspaceState();
}

class _PhoneWorkspaceState extends State<PhoneWorkspace> {
  String? selected;
  bool split = false;
  PlaybackController get player => widget.app.playback;

  void options() => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (context) => AnimatedBuilder(
      animation: widget.app,
      builder: (context, _) => SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              '播放设置',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 16),
            if (player.tiles.any((t) => t.source.live))
              LivePlaybackControls(
                strategy: widget.app.settings.liveStrategy,
                transport: widget.app.settings.effectiveLiveTransport,
                onChanged: widget.app.setLivePolicy,
                onCatchUp: player.catchUpLive,
              ),
            if (player.replay.peers.isNotEmpty)
              ReplayGroupControls(controller: player),
            const SizedBox(height: 16),
            const Text('声音来源', style: TextStyle(fontWeight: FontWeight.w600)),
            for (final tile in player.tiles)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tile.source.name),
                subtitle: tile.hasAudio == false
                    ? const Text('这路画面没有音轨')
                    : null,
                trailing: Icon(
                  tile.muted
                      ? Icons.volume_off_outlined
                      : Icons.volume_up_outlined,
                ),
                enabled: tile.hasAudio != false,
                onTap: () => guarded(context, () => player.setAudio(tile)),
              ),
            const Divider(),
            TextButton.icon(
              onPressed: () {
                Navigator.pop(context);
                guarded(this.context, player.clear);
              },
              icon: const Icon(Icons.close),
              label: const Text('结束播放并关闭全部画面'),
            ),
          ],
        ),
      ),
    ),
  );

  Widget tileView(PlaybackTile tile) => VideoTile(
    key: ValueKey(tile.source.id),
    tile: tile,
    onAudio: tile.hasAudio == false ? null : () => player.setAudio(tile),
    onClose: () => player.remove(tile),
    onSyncSeek: (p) =>
        player.replay.seek(p, sourceId: tile.source.id, forceAll: true),
    onSeek: (p) => player.replay.seek(p, sourceId: tile.source.id),
    onPlaying: (v) => player.replay.setPlaying(v, sourceId: tile.source.id),
    onRate: (v) => player.replay.setRate(v, sourceId: tile.source.id),
  );

  @override
  Widget build(BuildContext context) {
    final tiles = player.tiles;
    if (tiles.isEmpty) {
      final live = widget.app.visibleCourses
          .where((c) => c.status == 2)
          .toList();
      return CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Align(
              alignment: Alignment.centerRight,
              child: ClassroomAssistantMenu(app: widget.app),
            ),
          ),
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 24),
              child: Column(
                children: [
                  Icon(Icons.play_circle_outline, size: 44),
                  SizedBox(height: 12),
                  Text(
                    '打开一间课堂',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
                  ),
                  SizedBox(height: 8),
                  Text('课件与教师画面随时切换，也可以上下分屏。', textAlign: TextAlign.center),
                ],
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Text('正在进行 · ${live.length} 节'),
            ),
          ),
          if (live.isEmpty)
            const SliverFillRemaining(
              hasScrollBody: false,
              child: EmptyState(title: '当前没有直播', detail: '在课程或回放中选择课堂开始观看。'),
            )
          else
            SliverList.builder(
              itemCount: live.length,
              itemBuilder: (context, i) => PhoneLessonCard(
                app: widget.app,
                course: live[i],
                onTap: () => widget.onOpen(live[i]),
              ),
            ),
        ],
      );
    }
    final focused =
        tiles.where((t) => t.source.id == selected).firstOrNull ??
        tiles.where((t) => t.source.isPpt).firstOrNull ??
        tiles.first;
    final audio = tiles
        .where((t) => !t.muted && t.hasAudio != false)
        .firstOrNull;
    return LayoutBuilder(
      builder: (context, bounds) => CustomScrollView(
        key: const PageStorageKey('phone-player'),
        slivers: [
          SliverToBoxAdapter(
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    player.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (tiles.length > 1)
                  IconButton(
                    tooltip: split ? '单画面' : '上下分屏',
                    onPressed: () => setState(() => split = !split),
                    icon: Icon(
                      split ? Icons.crop_landscape : Icons.splitscreen_outlined,
                    ),
                  ),
                ClassroomAssistantMenu(app: widget.app),
                IconButton(
                  tooltip: '播放设置',
                  onPressed: options,
                  icon: const Icon(Icons.more_horiz),
                ),
              ],
            ),
          ),
          if (!split && tiles.length > 1)
            SliverToBoxAdapter(
              child: SizedBox(
                height: 76,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: tiles.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 8),
                  itemBuilder: (context, i) => SizedBox(
                    width: 112,
                    child: Material(
                      color: tiles[i] == focused
                          ? context.palette.accent
                          : Colors.black,
                      borderRadius: BorderRadius.circular(10),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () =>
                            setState(() => selected = tiles[i].source.id),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            if (tiles[i] != focused)
                              IgnorePointer(
                                child: Video(
                                  key: ObjectKey(tiles[i].video),
                                  controller: tiles[i].video,
                                  controls: NoVideoControls,
                                  fit: BoxFit.cover,
                                ),
                              ),
                            if (tiles[i] == focused)
                              const Align(
                                alignment: Alignment.topCenter,
                                child: Padding(
                                  padding: EdgeInsets.all(10),
                                  child: Icon(
                                    Icons.check,
                                    color: Colors.white,
                                    size: 19,
                                  ),
                                ),
                              ),
                            Align(
                              alignment: Alignment.bottomCenter,
                              child: Container(
                                width: double.infinity,
                                color: Colors.black54,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 5,
                                ),
                                child: Text(
                                  tiles[i].source.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 11,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          SliverGrid.builder(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: split && bounds.maxWidth > bounds.maxHeight
                  ? 2
                  : 1,
              crossAxisSpacing: 8,
              mainAxisExtent: split
                  ? math.max(
                      160,
                      math.min(
                        bounds.maxWidth * 9 / 16 + 75,
                        (bounds.maxHeight - 120) /
                            (tiles.length /
                                    (bounds.maxWidth > bounds.maxHeight
                                        ? 2
                                        : 1))
                                .ceil(),
                      ),
                    )
                  : math.min(
                      bounds.maxWidth * 9 / 16 +
                          (focused.source.live ? 75 : 43),
                      math.max(220, bounds.maxHeight - 178),
                    ),
            ),
            itemCount: split ? tiles.length : 1,
            itemBuilder: (context, i) => Padding(
              padding: const EdgeInsets.only(top: 6, bottom: 8),
              child: tileView(split ? tiles[i] : focused),
            ),
          ),
          SliverToBoxAdapter(
            child: ToolbarSurface(
              child: Row(
                children: [
                  StreamBuilder<bool>(
                    stream: focused.player.stream.playing,
                    builder: (context, snapshot) {
                      final playing =
                          snapshot.data ?? focused.player.state.playing;
                      return IconButton.filledTonal(
                        tooltip: playing ? '全部暂停' : '全部播放',
                        onPressed: () => guarded(
                          context,
                          playing ? player.pauseAll : player.playAll,
                        ),
                        icon: Icon(playing ? Icons.pause : Icons.play_arrow),
                      );
                    },
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      audio == null ? '当前静音' : '声音 · ${audio.source.name}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: context.palette.mutedText,
                      ),
                    ),
                  ),
                  if (focused.source.live)
                    TextButton.icon(
                      onPressed: () => guarded(context, player.catchUpLive),
                      icon: const Icon(Icons.fast_forward, size: 18),
                      label: const Text('追直播'),
                    )
                  else
                    TextButton(
                      onPressed: options,
                      child: Text(player.replay.enabled ? '同步中' : '同步设置'),
                    ),
                ],
              ),
            ),
          ),
          const SliverToBoxAdapter(child: SizedBox(height: 12)),
        ],
      ),
    );
  }
}
