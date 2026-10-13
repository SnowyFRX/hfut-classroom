import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../app_controller.dart';
import '../models/course.dart';
import '../models/job.dart';
import 'common.dart';

Future<void> startMediaJob(
  BuildContext context,
  AppController app,
  Course? course,
  MediaSource source,
  JobKind kind,
) async {
  if (course != null && !course.allowDownload) {
    throw StateError('学校未开放这门课程的媒体下载。');
  }
  if (kind == JobKind.transcript) {
    final key = await app.storage.secret('dashscope_key');
    if (!context.mounted) return;
    if (key.isEmpty) {
      toast(context, '请先在设置中填写 DashScope API Key。');
      app.navigate(4);
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('生成课堂文字'),
        content: const SizedBox(
          width: 400,
          child: Text(
            '将提取所选录像的音频，通过临时传输链接交给阿里云识别。完成后自动保存全文、时间戳和 SRT 字幕。识别服务按你的账号计费。',
            style: TextStyle(height: 1.7),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('开始转写'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
  }
  app.jobs.enqueue(
    title: course == null
        ? source.name
        : '${course.subject}${course.start == null ? '' : ' · ${DateFormat('MM-dd HH:mm').format(course.start!)}'}',
    course: course?.subject ?? '本地媒体',
    source: source,
    kind: kind,
  );
  if (context.mounted) {
    toast(
      context,
      '${switch (kind) {
        JobKind.video => '视频',
        JobKind.audio => '音频',
        JobKind.transcript => '转写',
      }}任务已加入队列',
    );
  }
}

Future<void> showCourse(
  BuildContext context,
  AppController app,
  Course course,
) => showDialog<void>(
  context: context,
  builder: (context) => CourseDialog(app: app, course: course),
);

class CourseDialog extends StatefulWidget {
  final AppController app;
  final Course course;
  const CourseDialog({super.key, required this.app, required this.course});
  @override
  State<CourseDialog> createState() => _CourseDialogState();
}

class _CourseDialogState extends State<CourseDialog> {
  CourseDetail? detail;
  String error = '';
  bool loading = true;
  final Set<String> selected = {};
  final accessCode = TextEditingController();
  bool get replay => widget.course.status == 3;
  List<MediaSource> get sources => detail == null
      ? []
      : replay
      ? detail!.recordings
      : detail!.streams;
  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    accessCode.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      loading = true;
      error = '';
    });
    try {
      final result = await widget.app.detail(
        widget.course,
        accessCode: accessCode.text.isEmpty ? null : accessCode.text,
        refresh: true,
      );
      if (!mounted) return;
      setState(() {
        detail = result;
        loading = false;
        selected.clear();
        final available = replay ? result.recordings : result.streams;
        final ppt = available.where((s) => s.isPpt).firstOrNull;
        final teacher = available
            .where(
              (s) => RegExp(
                r'老师|教师|TEACHER|PGM',
                caseSensitive: false,
              ).hasMatch(s.name),
            )
            .firstOrNull;
        if (ppt != null) selected.add(ppt.id);
        if (teacher != null) selected.add(teacher.id);
        if (selected.isEmpty && available.isNotEmpty) {
          selected.add(available.first.id);
        }
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          error = e.toString();
          loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final course = widget.course;
    return Dialog(
      child: SizedBox(
        width: 850,
        height: 570,
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      course.subject,
                      style: const TextStyle(
                        fontSize: 25,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  StatusBadge(course),
                  const SizedBox(width: 12),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              Text(
                '${course.teacher} · ${course.classroom} · ${course.start == null ? '时间待确认' : DateFormat('yyyy/MM/dd').format(course.start!)}  ${timeLabel(course)}',
                style: const TextStyle(color: mutedText),
              ),
              const SizedBox(height: 22),
              Row(
                children: [
                  Text(
                    replay ? '课堂录像' : '可用画面',
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Spacer(),
                  TextButton.icon(
                    onPressed: loading ? null : _load,
                    icon: const Icon(Icons.refresh, size: 16),
                    label: const Text('刷新'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Expanded(
                child: loading
                    ? const Center(child: CircularProgressIndicator())
                    : error.isNotEmpty
                    ? EmptyState(
                        icon: Icons.cloud_off,
                        title: '暂时无法读取课堂',
                        detail: error,
                        action: SizedBox(
                          width: 280,
                          child: Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: accessCode,
                                  decoration: const InputDecoration(
                                    labelText: '直播访问码（如有）',
                                    isDense: true,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              FilledButton(
                                onPressed: _load,
                                child: const Text('重试'),
                              ),
                            ],
                          ),
                        ),
                      )
                    : sources.isEmpty
                    ? EmptyState(
                        icon: replay
                            ? Icons.video_library_outlined
                            : Icons.videocam_off_outlined,
                        title: replay ? '尚未发布课堂录像' : '没有可用的直播通道',
                        detail: replay
                            ? '课程结束并不代表录像已生成。可以稍后刷新，或从下载与转写页导入本地文件。'
                            : widget.app.demo
                            ? '演示模式展示日历与界面；连接学校账号后读取实际画面。'
                            : '设备可能尚未开启推流，稍后刷新再试。',
                      )
                    : ListView.separated(
                        itemCount: sources.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 10),
                        itemBuilder: (context, i) {
                          final source = sources[i];
                          return Panel(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                            child: Row(
                              children: [
                                Checkbox(
                                  value: selected.contains(source.id),
                                  onChanged: (value) => setState(() {
                                    value == true
                                        ? selected.add(source.id)
                                        : selected.remove(source.id);
                                  }),
                                ),
                                Icon(
                                  source.isPpt
                                      ? Icons.slideshow_outlined
                                      : source.audio
                                      ? Icons.headphones
                                      : Icons.videocam_outlined,
                                  color: accent,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        source.name,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      const SizedBox(height: 3),
                                      Text(
                                        source.live
                                            ? '${source.quality == 'HD' ? '高清' : '标清'} · 内置播放器'
                                            : '课堂回放 · 可播放和导出',
                                        style: const TextStyle(
                                          fontSize: 11,
                                          color: mutedText,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                if (!source.live) ...[
                                  IconButton(
                                    tooltip: '下载视频',
                                    onPressed: () => guarded(
                                      context,
                                      () => startMediaJob(
                                        context,
                                        widget.app,
                                        course,
                                        source,
                                        JobKind.video,
                                      ),
                                    ),
                                    icon: const Icon(
                                      Icons.file_download_outlined,
                                      size: 20,
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: '下载音频',
                                    onPressed: () => guarded(
                                      context,
                                      () => startMediaJob(
                                        context,
                                        widget.app,
                                        course,
                                        source,
                                        JobKind.audio,
                                      ),
                                    ),
                                    icon: const Icon(
                                      Icons.audio_file_outlined,
                                      size: 20,
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: '生成文字和字幕',
                                    onPressed: () => guarded(
                                      context,
                                      () => startMediaJob(
                                        context,
                                        widget.app,
                                        course,
                                        source,
                                        JobKind.transcript,
                                      ),
                                    ),
                                    icon: const Icon(
                                      Icons.subtitles_outlined,
                                      size: 20,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          );
                        },
                      ),
              ),
              const Divider(height: 28, color: lineColor),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      replay
                          ? '可同时播放多个录像通道，使用工作台同步定位。'
                          : '默认只启用一路音频，避免多个画面产生回声。',
                      style: const TextStyle(color: mutedText, fontSize: 11),
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: selected.isEmpty
                        ? null
                        : () => guarded(context, () async {
                            for (final source in sources.where(
                              (s) => selected.contains(s.id),
                            )) {
                              await widget.app.playback.openWindow(source);
                            }
                          }),
                    icon: const Icon(Icons.open_in_new, size: 17),
                    label: const Text('独立窗口'),
                  ),
                  const SizedBox(width: 10),
                  FilledButton.icon(
                    onPressed: selected.isEmpty
                        ? null
                        : () => guarded(context, () async {
                            await widget.app.play(
                              course,
                              sources
                                  .where((s) => selected.contains(s.id))
                                  .toList(),
                            );
                            if (context.mounted) Navigator.pop(context);
                          }),
                    icon: const Icon(Icons.play_arrow, size: 19),
                    label: const Text('工作台播放'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
