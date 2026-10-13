import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import '../app_controller.dart';
import '../models/course.dart';
import '../models/job.dart';
import 'common.dart';
import 'course_dialog.dart';

class JobsPage extends StatelessWidget {
  final AppController app;
  const JobsPage({super.key, required this.app});
  Future<void> _import(BuildContext context, JobKind kind) async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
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
    final path = result?.files.single.path;
    if (path == null || !context.mounted) return;
    final source = MediaSource(
      id: path,
      name: p.basenameWithoutExtension(path),
      url: path,
    );
    await startMediaJob(context, app, null, source, kind);
  }

  Future<void> _openFile(MediaJob job) async {
    if (job.output.isEmpty || !await File(job.output).exists()) {
      throw StateError('输出文件已移动或删除。');
    }
    if (job.kind == JobKind.transcript) {
      await Process.start('notepad.exe', [job.output]);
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
    final jobs = app.jobs.jobs;
    final active = jobs.where((j) => j.active).length;
    final done = jobs.where((j) => j.status == JobStatus.completed).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Panel(
          child: Row(
            children: [
              const Icon(Icons.auto_awesome_outlined, color: accent, size: 29),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      '从课堂录像，到可检索的文字',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 7),
                    Text(
                      '$active 个任务处理中 · $done 个任务完成 · 自动保存全文、时间戳和 SRT',
                      style: const TextStyle(color: mutedText, fontSize: 12),
                    ),
                  ],
                ),
              ),
              PopupMenuButton<JobKind>(
                onSelected: (kind) =>
                    guarded(context, () => _import(context, kind)),
                itemBuilder: (_) => const [
                  PopupMenuItem(
                    value: JobKind.transcript,
                    child: Text('导入媒体并转写'),
                  ),
                  PopupMenuItem(value: JobKind.audio, child: Text('导入媒体并提取音频')),
                ],
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: .16),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.add, size: 18),
                      SizedBox(width: 6),
                      Text('导入本地媒体'),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        Expanded(
          child: jobs.isEmpty
              ? const EmptyState(
                  icon: Icons.download_outlined,
                  title: '你的课堂资料，会归档在这里',
                  detail: '从回放详情下载视频、音频或生成文字，也可以导入已有的本地媒体。',
                )
              : ListView.separated(
                  itemCount: jobs.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 12),
                  itemBuilder: (context, i) {
                    final job = jobs[i];
                    final color = switch (job.status) {
                      JobStatus.completed => const Color(0xff6ed3b5),
                      JobStatus.failed => const Color(0xffffa3a3),
                      _ => accent,
                    };
                    return Panel(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.all(12),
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
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      job.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    const SizedBox(height: 5),
                                    Text(
                                      '${job.kindLabel} · ${job.source.name} · ${DateFormat('MM/dd HH:mm').format(job.created)}',
                                      style: const TextStyle(
                                        color: mutedText,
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
                              const SizedBox(width: 12),
                              if (job.active)
                                IconButton(
                                  tooltip: '取消任务',
                                  onPressed: () => app.jobs.cancel(job),
                                  icon: const Icon(Icons.stop_circle_outlined),
                                )
                              else ...[
                                if (job.status == JobStatus.completed) ...[
                                  if (job.transcript != null)
                                    IconButton(
                                      tooltip: '查看转写',
                                      onPressed: () =>
                                          _showTranscript(context, job),
                                      icon: const Icon(
                                        Icons.description_outlined,
                                      ),
                                    ),
                                  IconButton(
                                    tooltip: '打开输出文件',
                                    onPressed: () =>
                                        guarded(context, () => _openFile(job)),
                                    icon: const Icon(
                                      Icons.open_in_new,
                                      size: 20,
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: '打开所在文件夹',
                                    onPressed: () => guarded(context, () async {
                                      await Process.start('explorer.exe', [
                                        '/select,',
                                        job.output,
                                      ]);
                                    }),
                                    icon: const Icon(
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
                                    icon: const Icon(Icons.refresh),
                                  ),
                                IconButton(
                                  tooltip: '移除记录（保留文件）',
                                  onPressed: () => app.jobs.remove(job),
                                  icon: const Icon(Icons.clear, size: 19),
                                ),
                              ],
                            ],
                          ),
                          if (job.active) ...[
                            const SizedBox(height: 16),
                            LinearProgressIndicator(
                              value:
                                  job.kind == JobKind.transcript &&
                                      job.progress >= .5
                                  ? null
                                  : job.progress,
                              minHeight: 3,
                              borderRadius: BorderRadius.circular(3),
                            ),
                            const SizedBox(height: 7),
                            Text(
                              '${(job.progress * 100).round()}%',
                              style: const TextStyle(
                                color: mutedText,
                                fontSize: 10,
                              ),
                            ),
                          ],
                          if (job.error.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 12),
                              child: SelectableText(
                                job.error,
                                style: const TextStyle(
                                  color: Color(0xffffa3a3),
                                  fontSize: 12,
                                ),
                              ),
                            ),
                          if (job.output.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 12),
                              child: Text(
                                job.output,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: mutedText,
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
              padding: const EdgeInsets.all(24),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${job.title} · 课堂文字',
                          style: const TextStyle(fontSize: 22),
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  const TabBar(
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
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 20,
                                  ),
                                  child: Align(
                                    alignment: Alignment.topLeft,
                                    child: SelectableText(
                                      text,
                                      style: const TextStyle(height: 1.9),
                                    ),
                                  ),
                                ),
                              )
                              .toList(),
                    ),
                  ),
                  const Divider(color: lineColor),
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          '转写结果已与音频一起保存。',
                          style: TextStyle(color: mutedText, fontSize: 12),
                        ),
                      ),
                      FilledButton.icon(
                        onPressed: () => guarded(context, () async {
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
                        icon: const Icon(Icons.save_alt, size: 18),
                        label: const Text('导出副本'),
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
