import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import '../app_controller.dart';
import '../models/course.dart';
import '../models/job.dart';
import '../services/file_actions.dart';
import 'batch_transcript_dialog.dart';
import 'common.dart';
import 'course_dialog.dart';
import 'course_search.dart';
import 'phone_ui.dart';
import '../services/campus_time.dart';

class JobsPage extends StatefulWidget {
  final AppController app;
  const JobsPage({super.key, required this.app});
  @override
  State<JobsPage> createState() => _JobsPageState();
}

class _JobsPageState extends State<JobsPage> {
  AppController get app => widget.app;
  String query = '';
  int filter = 0;
  Future<void> _import(BuildContext context, JobKind kind) async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowMultiple: true,
      allowedExtensions: [
        'mp4',
        'mkv',
        'mov',
        'avi',
        'flv',
        'ts',
        'webm',
        'mp3',
        'wav',
        'm4a',
        'aac',
      ],
    );
    final paths = (result?.files ?? const <PlatformFile>[])
        .map((f) => f.path)
        .whereType<String>()
        .toList();
    if (paths.isEmpty || !context.mounted) return;
    await runBatchLocalMediaTranscript(context, app, paths, kind: kind);
  }

  Future<void> _openFile(MediaJob job) async {
    if (job.output.isEmpty || !await File(job.output).exists()) {
      throw StateError('输出文件已移动或删除。');
    }
    if (job.kind == JobKind.transcript) {
      await FileActions.open(job.output);
    } else {
      await app.playback.play(null, [
        MediaSource(
          id: job.id,
          name: job.title,
          url: job.output,
          audio: job.kind == JobKind.audio,
        ),
      ]);
      app.navigate(1);
    }
  }

  @override
  Widget build(BuildContext context) {
    final all = app.jobs.jobs;
    final jobs = all
        .where(
          (j) =>
              (query.trim().isEmpty ||
                  '${j.title} ${j.course} ${j.source.name}'
                      .toLowerCase()
                      .contains(query.trim().toLowerCase())) &&
              switch (filter) {
                1 => j.active,
                2 => j.status == JobStatus.completed,
                3 =>
                  j.status == JobStatus.failed ||
                      j.status == JobStatus.cancelled,
                _ => true,
              },
        )
        .toList();
    final active = all.where((j) => j.active).length;
    final done = all.where((j) => j.status == JobStatus.completed).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Panel(
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '任务记录',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    SizedBox(height: 7),
                    Text(
                      '$active 个进行中 · $done 个已完成',
                      style: TextStyle(
                        color: context.palette.mutedText,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              PopupMenuButton<String>(
                onSelected: (value) {
                  if (value == 'schedule') {
                    app.navigate(6);
                  } else if (value == 'transcript') {
                    guarded(context, () => _import(context, JobKind.transcript));
                  } else if (value == 'audio') {
                    guarded(context, () => _import(context, JobKind.audio));
                  }
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(
                    value: 'transcript',
                    child: Text('导入媒体并转写（支持批量/定时）'),
                  ),
                  PopupMenuItem(
                    value: 'audio',
                    child: Text('导入媒体并提取音频（支持批量）'),
                  ),
                  PopupMenuItem(
                    value: 'schedule',
                    child: Text('周期定时转写（智能体）'),
                  ),
                ],
                child: Container(
                  padding: EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  decoration: BoxDecoration(
                    color: context.palette.accent.withValues(alpha: .16),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.add, size: 18),
                      SizedBox(width: 6),
                      Text(phoneLayout(context) ? '导入' : '导入本地媒体'),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        SizedBox(height: 20),
        LayoutBuilder(
          builder: (context, bounds) => Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: bounds.maxWidth < 600
                    ? bounds.maxWidth
                    : bounds.maxWidth - 360,
                child: CourseSearchField(
                  value: query,
                  hint: '搜索课程或文件名',
                  onChanged: (v) => setState(() => query = v),
                ),
              ),
              if (phoneLayout(context))
                SizedBox(
                  height: 44,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: 4,
                    separatorBuilder: (_, _) => const SizedBox(width: 8),
                    itemBuilder: (context, i) => ChoiceChip(
                      label: Text(['全部', '进行中', '已完成', '失败 / 取消'][i]),
                      selected: filter == i,
                      onSelected: (_) => setState(() => filter = i),
                    ),
                  ),
                )
              else if (bounds.maxWidth < 600)
                SizedBox(
                  width: bounds.maxWidth,
                  child: DropdownButtonFormField<int>(
                    initialValue: filter,
                    decoration: const InputDecoration(
                      labelText: '任务状态',
                      isDense: true,
                    ),
                    items: const [
                      DropdownMenuItem(value: 0, child: Text('全部')),
                      DropdownMenuItem(value: 1, child: Text('进行中')),
                      DropdownMenuItem(value: 2, child: Text('已完成')),
                      DropdownMenuItem(value: 3, child: Text('失败 / 取消')),
                    ],
                    onChanged: (value) => setState(() => filter = value ?? 0),
                  ),
                )
              else
                SegmentedButton<int>(
                  segments: [
                    ButtonSegment(value: 0, label: Text('全部')),
                    ButtonSegment(value: 1, label: Text('进行中')),
                    ButtonSegment(value: 2, label: Text('已完成')),
                    ButtonSegment(value: 3, label: Text('失败 / 取消')),
                  ],
                  selected: {filter},
                  showSelectedIcon: false,
                  onSelectionChanged: (v) => setState(() => filter = v.first),
                ),
            ],
          ),
        ),
        SizedBox(height: 14),
        Expanded(
          child: jobs.isEmpty
              ? EmptyState(
                  icon: Icons.download_outlined,
                  title: '暂无任务记录',
                  detail: '在回放详情中下载或转写，也可导入本地媒体。已有记录可调整搜索或状态筛选后查看。',
                )
              : ListView.separated(
                  itemCount: jobs.length,
                  separatorBuilder: (_, _) => SizedBox(height: 12),
                  itemBuilder: (context, i) {
                    final job = jobs[i];
                    final color = switch (job.status) {
                      JobStatus.completed => context.palette.successColor,
                      JobStatus.failed => context.palette.errorColor,
                      _ => context.palette.accent,
                    };
                    if (phoneLayout(context) ||
                        MediaQuery.sizeOf(context).width < 680) {
                      return _compactJob(context, job, color);
                    }
                    return Panel(
                      padding: EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                padding: EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: color.withValues(alpha: .1),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Icon(
                                  switch (job.kind) {
                                    JobKind.video => Icons.video_file_outlined,
                                    JobKind.audio => Icons.audio_file_outlined,
                                    JobKind.transcript =>
                                      Icons.subtitles_outlined,
                                  },
                                  color: color,
                                  size: 23,
                                ),
                              ),
                              SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      job.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    SizedBox(height: 5),
                                    Text(
                                      '${job.kindLabel} · ${job.source.name} · ${DateFormat('MM/dd HH:mm').format(toCampus(job.created))}',
                                      style: TextStyle(
                                        color: context.palette.mutedText,
                                        fontSize: 11,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Text(
                                job.stage,
                                style: TextStyle(color: color, fontSize: 12),
                              ),
                              SizedBox(width: 12),
                              if (job.active) ...[
                                if (job.isScheduledPending)
                                  IconButton(
                                    tooltip: '立即开始',
                                    onPressed: () =>
                                        app.jobs.runScheduledNow(job),
                                    icon: const Icon(Icons.play_arrow_outlined),
                                  ),
                                IconButton(
                                  tooltip: '取消任务',
                                  onPressed: () => app.jobs.cancel(job),
                                  icon: Icon(Icons.stop_circle_outlined),
                                ),
                              ] else ...[
                                if (job.status == JobStatus.completed) ...[
                                  if (job.transcript != null)
                                    IconButton(
                                      tooltip: '查看转写',
                                      onPressed: () =>
                                          _showTranscript(context, job),
                                      icon: Icon(Icons.description_outlined),
                                    ),
                                  IconButton(
                                    tooltip: '打开输出文件',
                                    onPressed: () =>
                                        guarded(context, () => _openFile(job)),
                                    icon: Icon(Icons.open_in_new, size: 20),
                                  ),
                                  IconButton(
                                    tooltip: Platform.isAndroid
                                        ? '导出文件到手机'
                                        : '打开所在文件夹',
                                    onPressed: () => guarded(context, () async {
                                      if (Platform.isAndroid) {
                                        final saved = await FileActions.export(
                                          job.output,
                                        );
                                        if (saved && context.mounted) {
                                          toast(context, '文件已导出');
                                        }
                                      } else {
                                        await FileActions.open(
                                          job.output,
                                          folder: true,
                                        );
                                      }
                                    }),
                                    icon: Icon(
                                      Icons.folder_open_outlined,
                                      size: 20,
                                    ),
                                  ),
                                ],
                                if (job.status == JobStatus.failed ||
                                    job.status == JobStatus.cancelled)
                                  IconButton(
                                    tooltip: '重试任务',
                                    onPressed: () => guarded(context, () async {
                                      if (job.kind == JobKind.transcript) {
                                        await startMediaJob(
                                          context,
                                          app,
                                          null,
                                          job.source,
                                          job.kind,
                                        );
                                      } else {
                                        app.jobs.retry(job);
                                      }
                                    }),
                                    icon: Icon(Icons.refresh),
                                  ),
                                PopupMenuButton<String>(
                                  tooltip: '记录操作',
                                  itemBuilder: (_) => [
                                    PopupMenuItem(
                                      value: 'remove',
                                      child: Text('移除记录（保留文件）'),
                                    ),
                                  ],
                                  onSelected: (_) => app.jobs.remove(job),
                                ),
                              ],
                            ],
                          ),
                          if (job.active && !job.isScheduledPending) ...[
                            SizedBox(height: 16),
                            LinearProgressIndicator(
                              value:
                                  job.kind == JobKind.transcript &&
                                      job.progress >= .5
                                  ? null
                                  : job.progress,
                              minHeight: 3,
                              borderRadius: BorderRadius.circular(3),
                            ),
                            SizedBox(height: 7),
                            Text(
                              '${(job.progress * 100).round()}%',
                              style: TextStyle(
                                color: context.palette.mutedText,
                                fontSize: 10,
                              ),
                            ),
                          ],
                          if (job.error.isNotEmpty)
                            Padding(
                              padding: EdgeInsets.only(top: 12),
                              child: SelectableText(
                                job.error,
                                style: TextStyle(
                                  color: context.palette.errorColor,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                          if (job.output.isNotEmpty)
                            Padding(
                              padding: EdgeInsets.only(top: 12),
                              child: Text(
                                job.output,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: context.palette.mutedText,
                                  fontSize: 11,
                                ),
                              ),
                            ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _compactJob(BuildContext context, MediaJob job, Color color) => Panel(
    padding: const EdgeInsets.fromLTRB(14, 8, 8, 14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                job.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            PopupMenuButton<String>(
              tooltip: '记录操作',
              itemBuilder: (_) => [
                if (job.isScheduledPending)
                  const PopupMenuItem(value: 'run_now', child: Text('立即开始')),
                if (job.active)
                  const PopupMenuItem(value: 'cancel', child: Text('取消任务')),
                if (job.status == JobStatus.completed) ...[
                  const PopupMenuItem(value: 'open', child: Text('打开输出文件')),
                  PopupMenuItem(
                    value: 'export',
                    child: Text(Platform.isAndroid ? '导出文件到手机' : '打开所在文件夹'),
                  ),
                ],
                if (job.status == JobStatus.failed ||
                    job.status == JobStatus.cancelled)
                  const PopupMenuItem(value: 'retry', child: Text('重试任务')),
                if (!job.active)
                  const PopupMenuItem(
                    value: 'remove',
                    child: Text('移除记录（保留文件）'),
                  ),
              ],
              onSelected: (action) => guarded(context, () async {
                switch (action) {
                  case 'run_now':
                    app.jobs.runScheduledNow(job);
                  case 'cancel':
                    app.jobs.cancel(job);
                  case 'remove':
                    app.jobs.remove(job);
                  case 'open':
                    await _openFile(job);
                  case 'export':
                    if (Platform.isAndroid) {
                      final saved = await FileActions.export(job.output);
                      if (saved && context.mounted) toast(context, '文件已导出');
                    } else {
                      await FileActions.open(job.output, folder: true);
                    }
                  case 'retry':
                    if (job.kind == JobKind.transcript) {
                      await startMediaJob(
                        context,
                        app,
                        null,
                        job.source,
                        job.kind,
                      );
                    } else {
                      app.jobs.retry(job);
                    }
                }
              }),
            ),
          ],
        ),
        Text(
          '${job.kindLabel} · ${job.source.name} · ${DateFormat('MM/dd HH:mm').format(toCampus(job.created))}',
          style: TextStyle(color: context.palette.mutedText, fontSize: 11),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: Text(
                job.stage,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: color, fontSize: 12),
              ),
            ),
            if (job.isScheduledPending)
              TextButton.icon(
                onPressed: () => app.jobs.runScheduledNow(job),
                icon: const Icon(Icons.play_arrow_outlined, size: 17),
                label: const Text('立即开始'),
              ),
            if (job.transcript != null)
              TextButton.icon(
                onPressed: () => _showTranscript(context, job),
                icon: const Icon(Icons.description_outlined, size: 17),
                label: const Text('查看转写'),
              ),
          ],
        ),
        if (job.active && !job.isScheduledPending)
          LinearProgressIndicator(
            value: job.progress > 0 ? job.progress : null,
          ),
        if (job.error.isNotEmpty)
          Text(
            job.error,
            style: TextStyle(color: context.palette.errorColor, fontSize: 12),
          ),
        if (job.output.isNotEmpty)
          Text(
            p.basename(job.output),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: context.palette.mutedText, fontSize: 10),
          ),
      ],
    ),
  );

  void _showTranscript(BuildContext context, MediaJob job) {
    final transcript = job.transcript!;
    showDialog<void>(
      context: context,
      builder: (context) => DefaultTabController(
        length: 3,
        child: Dialog(
          child: SizedBox(
            width: 900,
            height: 650,
            child: Padding(
              padding: EdgeInsets.all(
                MediaQuery.sizeOf(context).width < 600 ? 14 : 24,
              ),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${job.title} · 课堂文字',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: MediaQuery.sizeOf(context).width < 600
                                ? 17
                                : 22,
                          ),
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.pop(context),
                        icon: Icon(Icons.close),
                      ),
                    ],
                  ),
                  TabBar(
                    tabs: [
                      Tab(text: '全文'),
                      Tab(text: '时间戳'),
                      Tab(text: 'SRT 字幕'),
                    ],
                  ),
                  Expanded(
                    child: TabBarView(
                      children:
                          [
                                transcript.text,
                                transcript.timestamped,
                                transcript.srt,
                              ]
                              .map(
                                (text) => SingleChildScrollView(
                                  padding: EdgeInsets.symmetric(vertical: 20),
                                  child: Align(
                                    alignment: Alignment.topLeft,
                                    child: SelectableText(
                                      text,
                                      style: TextStyle(height: 1.9),
                                    ),
                                  ),
                                ),
                              )
                              .toList(),
                    ),
                  ),
                  Divider(color: context.palette.lineColor),
                  Wrap(
                    alignment: WrapAlignment.end,
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      if (MediaQuery.sizeOf(context).width >= 600)
                        SizedBox(
                          width: 280,
                          child: Text(
                            '转写结果已与音频一起保存。',
                            style: TextStyle(
                              color: context.palette.mutedText,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      Builder(
                        builder: (context) => TextButton.icon(
                          onPressed: () async {
                            final index = DefaultTabController.of(
                              context,
                            ).index;
                            await Clipboard.setData(
                              ClipboardData(
                                text: [
                                  transcript.text,
                                  transcript.timestamped,
                                  transcript.srt,
                                ][index],
                              ),
                            );
                            if (context.mounted) toast(context, '已复制');
                          },
                          icon: Icon(Icons.copy_outlined, size: 16),
                          label: Text('复制当前页'),
                        ),
                      ),
                      SizedBox(width: 10),
                      FilledButton.icon(
                        onPressed: () => guarded(context, () async {
                          if (Platform.isAndroid) {
                            final tab = DefaultTabController.of(context).index;
                            final content = [
                              transcript.text,
                              transcript.timestamped,
                              transcript.srt,
                            ][tab];
                            final file = File(
                              p.join(
                                app.storage.root.path,
                                'exports',
                                '${p.basenameWithoutExtension(job.output)}${tab == 2
                                    ? '.srt'
                                    : tab == 1
                                    ? '.timestamped.txt'
                                    : '.txt'}',
                              ),
                            );
                            await file.parent.create(recursive: true);
                            await file.writeAsString(content);
                            final saved = await FileActions.export(file.path);
                            if (saved && context.mounted) {
                              toast(context, '文件已导出');
                            }
                            return;
                          }
                          final directory = await FilePicker.platform
                              .getDirectoryPath(dialogTitle: '导出文字与字幕');
                          if (directory == null) return;
                          final base = p.join(
                            directory,
                            '${p.basenameWithoutExtension(job.output)}_导出',
                          );
                          await File(
                            '$base.txt',
                          ).writeAsString(transcript.text);
                          await File(
                            '$base.timestamped.txt',
                          ).writeAsString(transcript.timestamped);
                          await File('$base.srt').writeAsString(transcript.srt);
                          if (context.mounted) toast(context, '已导出全文、时间戳和字幕');
                        }),
                        icon: Icon(Icons.save_alt, size: 18),
                        label: Text('导出副本'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
