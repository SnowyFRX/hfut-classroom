import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;

import '../app_controller.dart';
import '../models/course.dart';
import '../models/job.dart';
import 'common.dart';
import 'relay_dialogs.dart';
import '../services/campus_time.dart';

/// 从课次录像列表中按通道偏好挑出最适合提取语音的媒体源
MediaSource? pickTranscriptSource(
  List<MediaSource> recordings, {
  String channelPreference = 'auto',
}) {
  final available = recordings.where((s) => !s.live).toList();
  if (available.isEmpty) return null;
  if (channelPreference == 'ppt') {
    return available.where((s) => s.isPpt).firstOrNull ?? available.first;
  }
  final audio = available.where((s) => s.audio).firstOrNull;
  if (audio != null) return audio;
  final teacher = available
      .where(
        (s) =>
            !s.isPpt &&
            RegExp(
              r'教师|老师|主讲|teacher|pgm|合成',
              caseSensitive: false,
            ).hasMatch(s.name),
      )
      .firstOrNull;
  if (teacher != null) return teacher;
  return available.where((s) => !s.isPpt).firstOrNull ?? available.first;
}

/// 批量 / 定时转写弹窗的返回配置
class BatchTranscriptOptions {
  final DateTime? scheduledAt;
  final String channelPreference;

  const BatchTranscriptOptions({
    this.scheduledAt,
    this.channelPreference = 'auto',
  });
}

/// 批量提交课程转写任务后的统计摘要
class BatchTranscriptResult {
  final int queued;
  final int skippedNoRecording;
  final int skippedDisabled;
  final int failed;

  const BatchTranscriptResult({
    required this.queued,
    required this.skippedNoRecording,
    required this.skippedDisabled,
    required this.failed,
  });
}

/// 弹窗配置转写时机（立即 / 定时预约）及可选通道偏好
Future<BatchTranscriptOptions?> showBatchTranscriptDialog(
  BuildContext context, {
  required int itemCount,
  required String itemLabel,
  required bool showChannelPicker,
  required bool usingRelay,
  bool isLocalFiles = false,
}) async {
  var scheduled = false;
  var channel = 'auto';
  var chosenTime = campusNow().add(const Duration(minutes: 10));

  final nowForLabel = campusNow();
  final tonight23 = DateTime(
    nowForLabel.year,
    nowForLabel.month,
    nowForLabel.day,
    23,
  );
  final next23 = tonight23.isAfter(nowForLabel.add(const Duration(minutes: 1)))
      ? tonight23
      : tonight23.add(const Duration(days: 1));
  final next23Label = next23.day == nowForLabel.day ? '今晚 23:00' : '明晚 23:00';

  return showDialog<BatchTranscriptOptions>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setState) {
        final palette = dialogContext.palette;
        Future<void> pickCustomDateTime() async {
          final now = campusNow();
          final pickedDate = await showDatePicker(
            context: dialogContext,
            initialDate: chosenTime.isAfter(now) ? chosenTime : now,
            firstDate: DateTime(now.year, now.month, now.day),
            lastDate: now.add(const Duration(days: 30)),
          );
          if (pickedDate == null || !dialogContext.mounted) return;
          final pickedTime = await showTimePicker(
            context: dialogContext,
            initialTime: TimeOfDay.fromDateTime(chosenTime),
          );
          if (pickedTime == null || !dialogContext.mounted) return;
          final combined = DateTime(
            pickedDate.year,
            pickedDate.month,
            pickedDate.day,
            pickedTime.hour,
            pickedTime.minute,
          );
          if (!combined.isAfter(campusNow())) {
            toast(dialogContext, '请选择晚于当前时刻的未来时间', error: true);
            return;
          }
          setState(() => chosenTime = combined);
        }

        return AlertDialog(
          title: Text(itemCount > 1 ? '批量生成课堂文字（$itemCount 个）' : '生成课堂文字'),
          scrollable: true,
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '将提取所选$itemLabel的音频，通过临时传输链接交给阿里云识别。完成后自动保存全文、时间戳和 SRT 字幕。识别服务按你的账号计费。',
                  style: const TextStyle(height: 1.6, fontSize: 13),
                ),
                const SizedBox(height: 8),
                Text(
                  usingRelay && !isLocalFiles
                      ? '将提交至中继主机后台队列执行，支持到点自动运行。'
                      : '将加入本机转写队列，支持到点自动开始（需保持应用运行）。',
                  style: TextStyle(fontSize: 12, color: palette.mutedText),
                ),
                const SizedBox(height: 14),
                const Text(
                  '执行时机',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    ChoiceChip(
                      label: const Text('立即开始'),
                      selected: !scheduled,
                      onSelected: (_) => setState(() => scheduled = false),
                    ),
                    ChoiceChip(
                      label: const Text('定时预约'),
                      selected: scheduled,
                      onSelected: (_) => setState(() {
                        scheduled = true;
                        if (!chosenTime.isAfter(campusNow())) {
                          chosenTime = campusNow().add(
                            const Duration(minutes: 10),
                          );
                        }
                      }),
                    ),
                  ],
                ),
                if (scheduled) ...[
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ActionChip(
                        label: const Text('10 分钟后'),
                        onPressed: () => setState(
                          () => chosenTime = campusNow().add(
                            const Duration(minutes: 10),
                          ),
                        ),
                      ),
                      ActionChip(
                        label: const Text('30 分钟后'),
                        onPressed: () => setState(
                          () => chosenTime = campusNow().add(
                            const Duration(minutes: 30),
                          ),
                        ),
                      ),
                      ActionChip(
                        label: const Text('1 小时后'),
                        onPressed: () => setState(
                          () => chosenTime = campusNow().add(
                            const Duration(hours: 1),
                          ),
                        ),
                      ),
                      ActionChip(
                        label: Text(next23Label),
                        onPressed: () => setState(() => chosenTime = next23),
                      ),
                      ActionChip(
                        avatar: const Icon(Icons.edit_calendar_outlined, size: 16),
                        label: const Text('自定义时间'),
                        onPressed: pickCustomDateTime,
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: palette.accent.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: palette.accent.withValues(alpha: 0.25),
                      ),
                    ),
                    child: Text(
                      '预约开始时间：${DateFormat('yyyy-MM-dd HH:mm').format(chosenTime)}',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: palette.ink,
                      ),
                    ),
                  ),
                ],
                if (showChannelPicker) ...[
                  const SizedBox(height: 14),
                  const Text(
                    '优先转写通道',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ChoiceChip(
                        label: const Text('自动（优先有声/教师）'),
                        selected: channel == 'auto',
                        onSelected: (_) => setState(() => channel = 'auto'),
                      ),
                      ChoiceChip(
                        label: const Text('教师画面'),
                        selected: channel == 'teacher',
                        onSelected: (_) => setState(() => channel = 'teacher'),
                      ),
                      ChoiceChip(
                        label: const Text('PPT 画面'),
                        selected: channel == 'ppt',
                        onSelected: (_) => setState(() => channel = 'ppt'),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(
                dialogContext,
                BatchTranscriptOptions(
                  scheduledAt: scheduled ? campusToUtc(chosenTime) : null,
                  channelPreference: channel,
                ),
              ),
              child: Text(!scheduled ? '开始转写' : '加入定时队列'),
            ),
          ],
        );
      },
    ),
  );
}

/// 批量提交多节回放课次的立即或定时转写任务
Future<BatchTranscriptResult?> runBatchCourseTranscript(
  BuildContext context,
  AppController app,
  List<Course> courses, {
  VoidCallback? onSubmitting,
}) async {
  if (courses.isEmpty) return null;
  if (!app.settings.usingRelay) {
    final key = await app.storage.secret('dashscope_key');
    if (!context.mounted) return null;
    if (key.isEmpty) {
      toast(context, '请先在设置中填写 DashScope API Key。');
      app.navigate(4);
      return null;
    }
  }

  final opts = await showBatchTranscriptDialog(
    context,
    itemCount: courses.length,
    itemLabel: '课堂回放',
    showChannelPicker: true,
    usingRelay: app.settings.usingRelay,
  );
  if (opts == null || !context.mounted) return null;
  onSubmitting?.call();

  var queued = 0;
  var skippedNoRecording = 0;
  var skippedDisabled = 0;
  var failed = 0;

  for (final course in courses) {
    if (!course.allowDownload) {
      skippedDisabled++;
      continue;
    }
    try {
      final info = await app.detail(course);
      final source = pickTranscriptSource(
        info.recordings,
        channelPreference: opts.channelPreference,
      );
      if (source == null) {
        skippedNoRecording++;
        continue;
      }
      if (app.settings.usingRelay) {
        await submitRelayJob(
          app,
          course,
          source,
          'transcript',
          at: opts.scheduledAt,
        );
      } else {
        app.jobs.enqueue(
          title:
              '${course.subject}${course.start == null ? '' : ' · ${DateFormat('MM-dd HH:mm').format(course.start!)}'}',
          course: course.subject,
          source: source,
          kind: JobKind.transcript,
          notBefore: opts.scheduledAt,
        );
      }
      queued++;
    } catch (_) {
      failed++;
    }
  }

  final result = BatchTranscriptResult(
    queued: queued,
    skippedNoRecording: skippedNoRecording,
    skippedDisabled: skippedDisabled,
    failed: failed,
  );
  if (context.mounted) {
    final whenText = opts.scheduledAt == null
        ? ''
        : '（定时 ${DateFormat('MM-dd HH:mm').format(toCampus(opts.scheduledAt!))}）';
    if (queued > 0) {
      final notes = [
        if (skippedNoRecording > 0) '跳过 $skippedNoRecording 节无录像',
        if (skippedDisabled > 0) '跳过 $skippedDisabled 节未开放下载',
        if (failed > 0) '$failed 节获取失败',
      ];
      toast(
        context,
        '已加入 $queued 节转写任务$whenText${notes.isEmpty ? '' : '，${notes.join('，')}'}',
      );
    } else {
      toast(
        context,
        '未加入任何转写任务（无录像 $skippedNoRecording 节，未开放下载 $skippedDisabled 节，失败 $failed 节）',
        error: true,
      );
    }
  }
  return result;
}

/// 批量导入本地媒体文件执行转写（支持立即/定时）或提取音频
Future<int> runBatchLocalMediaTranscript(
  BuildContext context,
  AppController app,
  List<String> paths, {
  JobKind kind = JobKind.transcript,
}) async {
  final valid = paths.map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
  if (valid.isEmpty) return 0;

  DateTime? scheduledAt;
  if (kind == JobKind.transcript) {
    final key = await app.storage.secret('dashscope_key');
    if (!context.mounted) return 0;
    if (key.isEmpty) {
      toast(context, '请先在设置中填写 DashScope API Key。');
      app.navigate(4);
      return 0;
    }
    final opts = await showBatchTranscriptDialog(
      context,
      itemCount: valid.length,
      itemLabel: '本地媒体文件',
      showChannelPicker: false,
      usingRelay: false,
      isLocalFiles: true,
    );
    if (opts == null || !context.mounted) return 0;
    scheduledAt = opts.scheduledAt;
  }

  for (final path in valid) {
    final name = p.basenameWithoutExtension(path);
    app.jobs.enqueue(
      title: name,
      course: '本地媒体',
      source: MediaSource(id: path, name: name, url: path),
      kind: kind,
      notBefore: scheduledAt,
    );
  }

  if (context.mounted) {
    final whenText = scheduledAt == null
        ? ''
        : '（定时 ${DateFormat('MM-dd HH:mm').format(toCampus(scheduledAt))}）';
    final label = kind == JobKind.transcript ? '转写' : '音频提取';
    toast(context, '已将 ${valid.length} 个本地媒体加入$label队列$whenText');
  }
  return valid.length;
}
