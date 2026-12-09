import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../app_controller.dart';
import '../models/course.dart';
import '../models/job.dart';
import '../services/platform_support.dart';
import 'batch_transcript_dialog.dart';
import 'classroom_assistant.dart';
import 'common.dart';
import 'course_visibility.dart';
import 'live_schedule_dialog.dart';
import 'relay_dialogs.dart';
import 'phone_ui.dart';
import '../services/campus_time.dart';

Future<void> startMediaJob(
  BuildContext context,
  AppController app,
  Course? course,
  MediaSource source,
  JobKind kind, {
  DateTime? notBefore,
}) async {
  if (course != null && !course.allowDownload) {
    throw StateError('学校未开放这门课程的媒体下载。');
  }
  var scheduledAt = notBefore;
  if (kind == JobKind.transcript) {
    if (!(app.settings.usingRelay && course != null)) {
      final key = await app.storage.secret('dashscope_key');
      if (!context.mounted) return;
      if (key.isEmpty) {
        toast(context, '请先在设置中填写 DashScope API Key。');
        app.navigate(4);
        return;
      }
    }
    if (scheduledAt == null) {
      final opts = await showBatchTranscriptDialog(
        context,
        itemCount: 1,
        itemLabel: course == null ? '媒体' : '录像',
        showChannelPicker: false,
        usingRelay: app.settings.usingRelay && course != null,
        isLocalFiles: course == null,
      );
      if (opts == null || !context.mounted) return;
      scheduledAt = opts.scheduledAt;
    }
  }
  if (app.settings.usingRelay && course != null) {
    await submitRelayJob(app, course, source, kind.name, at: scheduledAt);
    if (context.mounted) {
      toast(
        context,
        scheduledAt == null
            ? '任务已加入 Linux 中继队列'
            : '已加入中继定时队列（${DateFormat('MM-dd HH:mm').format(toCampus(scheduledAt))}）',
      );
    }
    return;
  }
  app.jobs.enqueue(
    title: course == null
        ? source.name
        : '${course.subject}${course.start == null ? '' : ' · ${DateFormat('MM-dd HH:mm').format(course.start!)}'}',
    course: course?.subject ?? '本地媒体',
    source: source,
    kind: kind,
    notBefore: scheduledAt,
  );
  if (context.mounted) {
    if (scheduledAt != null) {
      toast(
        context,
        '已加入定时转写队列（${DateFormat('MM-dd HH:mm').format(toCampus(scheduledAt))}）',
      );
    } else {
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
  bool starting = false;
  final Set<String> selected = {};
  final accessCode = TextEditingController();
  bool get replay => widget.course.status == 3;
  List<MediaSource> get sources => detail == null
      ? []
      : replay
      ? detail!.recordings
      : detail!.streams;
  Future<void> _play({bool detached = false, MediaSource? scanPpt}) async {
    if (starting) return;
    final chosen = sources
        .where((source) => source == scanPpt || selected.contains(source.id))
        .toList();
    if (chosen.isEmpty) return;
    setState(() => starting = true);
    if (!detached) {
      final app = widget.app;
      final course = widget.course;
      final feedback = Navigator.of(context).context;
      Navigator.pop(context);
      final opening = guarded(feedback, () => app.play(course, chosen));
      if (scanPpt != null) unawaited(showLivePptScanner(feedback, app));
      await opening;
      return;
    }
    await guarded(context, () async {
      for (final source in chosen) {
        await widget.app.playback.openWindow(source);
      }
      if (mounted) Navigator.pop(context);
    });
    if (mounted) setState(() => starting = false);
  }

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
    final livePpt = sources
        .where((source) => source.live && source.isPpt)
        .firstOrNull;
    final content = SizedBox(
      width: 850,
      height: 570,
      child: Padding(
        padding: EdgeInsets.all(
          MediaQuery.sizeOf(context).width < 600 ? 14 : 24,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    course.subject,
                    style: TextStyle(
                      fontSize: MediaQuery.sizeOf(context).width < 600
                          ? 18
                          : 25,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                StatusBadge(course),
                CourseVisibilityMenu(app: widget.app, course: course),
                SizedBox(width: 12),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: Icon(Icons.close),
                ),
              ],
            ),
            Text(
              '${course.teacher} · ${course.classroom} · ${course.start == null ? '时间待确认' : DateFormat('yyyy/MM/dd').format(course.start!)}  ${timeLabel(course)}',
              style: TextStyle(color: context.palette.mutedText),
            ),
            SizedBox(height: 22),
            Row(
              children: [
                Text(
                  replay ? '课堂录像' : '可用画面',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                ),
                Spacer(),
                TextButton.icon(
                  onPressed: loading ? null : _load,
                  icon: Icon(Icons.refresh, size: 16),
                  label: Text('刷新'),
                ),
              ],
            ),
            SizedBox(height: 8),
            Expanded(
              child: loading
                  ? Center(child: CircularProgressIndicator())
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
                                decoration: InputDecoration(
                                  labelText: '直播访问码（如有）',
                                  isDense: true,
                                ),
                              ),
                            ),
                            SizedBox(width: 8),
                            FilledButton(onPressed: _load, child: Text('重试')),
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
                      separatorBuilder: (_, _) => SizedBox(height: 10),
                      itemBuilder: (context, i) {
                        final source = sources[i];
                        return Panel(
                          padding: EdgeInsets.symmetric(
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
                                color: context.palette.accent,
                              ),
                              SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      source.name,
                                      style: TextStyle(
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    SizedBox(height: 3),
                                    Text(
                                      source.live
                                          ? '${source.quality == 'HD' ? '高清' : '标清'} · 内置播放器'
                                          : '课堂回放 · 可播放和导出',
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: context.palette.mutedText,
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
                                  icon: Icon(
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
                                  icon: Icon(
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
                                  icon: Icon(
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
            Divider(height: 28, color: context.palette.lineColor),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.end,
              children: [
                if (livePpt != null && widget.app.settings.usingRelay)
                  OutlinedButton.icon(
                    onPressed: () =>
                        showRelayPptJob(context, widget.app, course, livePpt),
                    icon: const Icon(Icons.dns_outlined, size: 17),
                    label: const Text('中继 PPT 任务'),
                  ),
                SizedBox(
                  width: MediaQuery.sizeOf(context).width < 600
                      ? double.infinity
                      : 310,
                  child: Text(
                    replay ? '可同时播放多个录像通道，使用工作台同步定位。' : '默认只启用一路音频，避免多个画面产生回声。',
                    style: TextStyle(
                      color: context.palette.mutedText,
                      fontSize: 11,
                    ),
                  ),
                ),
                if (!replay &&
                    !widget.app.demo &&
                    course.start != null &&
                    (course.end ?? course.start!.add(const Duration(hours: 2)))
                        .isAfter(campusNow()))
                  OutlinedButton.icon(
                    onPressed: () =>
                        scheduleCourse(context, widget.app, course, selected),
                    icon: const Icon(Icons.schedule, size: 17),
                    label: const Text('定时播放'),
                  ),
                if (livePpt != null)
                  OutlinedButton.icon(
                    onPressed: starting ? null : () => _play(scanPpt: livePpt),
                    icon: const Icon(Icons.qr_code_scanner_outlined, size: 17),
                    label: const Text('播放 PPT 并扫码'),
                  ),
                if (AppPlatform.desktop)
                  OutlinedButton.icon(
                    onPressed: selected.isEmpty || starting
                        ? null
                        : () => _play(detached: true),
                    icon: Icon(Icons.open_in_new, size: 17),
                    label: Text('独立窗口'),
                  ),
                FilledButton.icon(
                  onPressed: selected.isEmpty || starting
                      ? null
                      : () => _play(),
                  icon: starting
                      ? const SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(strokeWidth: 1.5),
                        )
                      : const Icon(Icons.play_arrow, size: 19),
                  label: Text(starting ? '正在打开…' : '播放所选画面'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    return phoneLayout(context)
        ? Dialog.fullscreen(child: SafeArea(child: content))
        : Dialog(child: content);
  }
}
