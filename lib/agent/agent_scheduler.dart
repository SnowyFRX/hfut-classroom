import 'dart:async';

import 'package:cron/cron.dart';

import 'agent_config.dart';
import 'classroom_agent.dart';
import 'cli_tools.dart';

/// 定时转文字任务执行回调（对接不同宿主：Relay / Client / CLI）
typedef AgentScheduledTranscribeCallback = Future<AgentTranscribeResult> Function(
  AgentScheduledTask task,
);

/// 基于 package:cron 的纯 Dart Agent 定时任务调度引擎
class AgentTaskScheduler {
  final AgentConfigStore configStore;
  final ClassroomAgent agent;
  final AgentScheduledTranscribeCallback? onTranscribeTask;
  final AgentPushAlertCallback? onPushAlert;

  Cron? _cron;
  final List<Timer> _oneShotTimers = [];
  final Set<String> _runningTaskIds = {};
  bool _running = false;

  AgentTaskScheduler({
    required this.configStore,
    required this.agent,
    this.onTranscribeTask,
    this.onPushAlert,
  });

  bool get isRunning => _running;

  /// 校验 5 字段标准 Cron 表达式（例如 `0 21 * * 1-5`）
  bool validateCron(String expr) {
    final trimmed = expr.trim();
    if (trimmed.isEmpty) return false;
    final parts = trimmed.split(RegExp(r'\s+'));
    if (parts.length != 5) return false;
    try {
      Schedule.parse(trimmed);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 启动调度器：加载所有 enabled 的周期与单次预约任务
  Future<void> start() async {
    await stop();
    _running = true;
    final cron = Cron();
    _cron = cron;

    final tasks = await configStore.loadSchedules();
    final now = DateTime.now();

    for (final task in tasks) {
      if (!task.enabled) continue;

      final expr = task.cronExpr.trim();
      if (expr.isNotEmpty && validateCron(expr)) {
        cron.schedule(Schedule.parse(expr), () async {
          await runNow(task.id);
        });
      }

      if (task.runAt != null) {
        final delay = task.runAt!.difference(now);
        if (!delay.isNegative) {
          final timer = Timer(delay, () async {
            await runNow(task.id);
          });
          _oneShotTimers.add(timer);
        }
      }
    }
  }

  /// 停止调度器并释放所有 Cron 与 Timer 资源
  Future<void> stop() async {
    _running = false;
    for (final timer in _oneShotTimers) {
      timer.cancel();
    }
    _oneShotTimers.clear();
    final cron = _cron;
    _cron = null;
    if (cron != null) {
      await cron.close();
    }
  }

  /// 重新加载任务配置并重启调度
  Future<void> reload() async {
    await stop();
    await start();
  }

  /// 立即执行指定定时任务，并在结束后持久化执行状态与摘要
  Future<AgentScheduledTask> runNow(String taskId) async {
    final tasks = await configStore.loadSchedules();
    final task = tasks.where((t) => t.id == taskId).firstOrNull;
    if (task == null) {
      throw ArgumentError('未找到定时任务: $taskId');
    }
    if (_runningTaskIds.contains(taskId)) {
      return task;
    }

    _runningTaskIds.add(taskId);
    final executedAt = DateTime.now();
    var status = 'ok';
    var summary = '';

    try {
      switch (task.kind) {
        case AgentScheduledTask.kindTranscribe:
          final result = await _executeTranscribeTask(task);
          status = result.ok ? 'ok' : 'error';
          summary = result.summary;
          break;
        case AgentScheduledTask.kindAgentPrompt:
          final prompt = await _resolvePrompt(
            task,
            fallback: task.prompt.trim(),
            vars: _buildTemplateVars(task),
          );
          if (prompt.isEmpty) {
            status = 'error';
            summary = '定时提示词为空，跳过执行。';
          } else {
            final record = await agent.runPrompt(
              prompt,
              trigger: 'schedule_prompt',
            );
            status = record.ok ? 'ok' : 'error';
            summary = record.ok
                ? _truncate(record.reply)
                : (record.error ?? 'Agent 执行失败');
            if (task.notifyOnComplete) {
              await _notify(
                record.ok ? 'job_status' : 'system',
                '【定时任务】${task.name}',
                summary,
                {'taskId': task.id, 'kind': task.kind, 'ok': record.ok},
              );
            }
          }
          break;
        case AgentScheduledTask.kindAutoScan:
          final scanPrompt = task.prompt.trim().isNotEmpty
              ? task.prompt.trim()
              : await _resolvePrompt(
                  task,
                  fallback: '请巡检今日课程表与未完成活动，如有异常或待办请推送提醒。',
                  vars: _buildTemplateVars(task),
                  defaultTemplateId: 'builtin_daily_patrol',
                );
          final record = await agent.runPrompt(
            scanPrompt,
            trigger: 'schedule_scan',
          );
          status = record.ok ? 'ok' : 'error';
          summary = record.ok
              ? _truncate(record.reply)
              : (record.error ?? '巡检失败');
          if (task.notifyOnComplete) {
            await _notify(
              record.ok ? 'job_status' : 'system',
              '【定时巡检】${task.name}',
              summary,
              {'taskId': task.id, 'kind': task.kind, 'ok': record.ok},
            );
          }
          break;
        default:
          status = 'error';
          summary = '不支持的任务类型: ${task.kind}';
      }
    } catch (e) {
      status = 'error';
      summary = '执行异常: $e';
      if (task.notifyOnComplete) {
        await _notify(
          'system',
          '【定时任务异常】${task.name}',
          summary,
          {'taskId': task.id, 'kind': task.kind, 'ok': false},
        );
      }
    } finally {
      _runningTaskIds.remove(taskId);
    }

    // 单次预约任务（无周期 cronExpr）执行后自动停用
    final disableOneShot =
        task.runAt != null && task.cronExpr.trim().isEmpty ? false : task.enabled;

    final updated = task.copyWith(
      enabled: disableOneShot,
      lastRunAt: executedAt,
      lastStatus: status,
      lastSummary: summary,
    );
    await configStore.saveSchedule(updated);
    return updated;
  }

  Future<({bool ok, String summary})> _executeTranscribeTask(
    AgentScheduledTask task,
  ) async {
    if (onTranscribeTask == null) {
      const err = '未注入转写回调（onTranscribeTask），无法执行定时转文字。';
      if (task.notifyOnComplete) {
        await _notify('system', '【定时转写失败】${task.name}', err, {
          'taskId': task.id,
          'ok': false,
        });
      }
      return (ok: false, summary: err);
    }

    final asrResult = await onTranscribeTask!(task);
    if (!asrResult.ok) {
      final err = asrResult.error ?? '转写任务执行失败';
      if (task.notifyOnComplete) {
        await _notify('system', '【定时转写失败】${task.name}', err, {
          'taskId': task.id,
          'sessionId': asrResult.sessionId,
          'ok': false,
        });
      }
      return (ok: false, summary: err);
    }

    final courseLabel = (asrResult.courseName ?? '').trim().isNotEmpty
        ? asrResult.courseName!.trim()
        : (task.courseFilter.trim().isNotEmpty
            ? task.courseFilter.trim()
            : asrResult.sessionId);

    if (!task.autoSummarizeAfterTranscribe) {
      final msg = '已完成「$courseLabel」转文字（sessionId: ${asrResult.sessionId}）。';
      if (task.notifyOnComplete) {
        await _notify('job_status', '【定时转写完成】${task.name}', msg, {
          'taskId': task.id,
          'sessionId': asrResult.sessionId,
          'ok': true,
        });
      }
      return (ok: true, summary: msg);
    }

    final vars = <String, String>{
      'course': courseLabel,
      'date': _todayDate(),
      'sessionId': asrResult.sessionId,
    };
    final basePrompt = await _resolvePrompt(
      task,
      fallback: '请对课程《$courseLabel》（sessionId: ${asrResult.sessionId}）的转写内容提炼课堂重点与作业清单，并调用 analyze_and_save_summary 保存总结。',
      vars: vars,
      defaultTemplateId: 'builtin_lesson_notes',
    );
    final excerpt = (asrResult.transcriptText ?? '').trim();
    final fullPrompt = excerpt.isEmpty
        ? basePrompt
        : '$basePrompt\n\n以下是本次转写内容：\n$excerpt';

    final record = await agent.runPrompt(
      fullPrompt,
      trigger: 'schedule_transcribe',
    );
    final summaryText = record.ok
        ? (record.reply.trim().isNotEmpty
            ? _truncate(record.reply)
            : '已完成「$courseLabel」转写与总结。')
        : '转写成功，但自动总结失败：${record.error ?? '未知错误'}';

    if (task.notifyOnComplete) {
      await _notify(
        record.ok ? 'job_status' : 'system',
        '【定时转写与总结】${task.name}',
        summaryText,
        {
          'taskId': task.id,
          'sessionId': asrResult.sessionId,
          'summarized': record.ok,
          'ok': record.ok,
        },
      );
    }

    return (ok: record.ok, summary: summaryText);
  }

  Future<String> _resolvePrompt(
    AgentScheduledTask task, {
    required String fallback,
    required Map<String, String> vars,
    String? defaultTemplateId,
  }) async {
    final targetTemplateId = (task.templateId ?? '').trim().isNotEmpty
        ? task.templateId!.trim()
        : (defaultTemplateId ?? '');
    var rendered = '';
    if (targetTemplateId.isNotEmpty) {
      final templates = await configStore.loadTemplates();
      final matched =
          templates.where((t) => t.id == targetTemplateId).firstOrNull;
      if (matched != null) {
        rendered = matched.render(vars);
      }
    }
    final customPrompt = task.prompt.trim();
    if (rendered.isNotEmpty && customPrompt.isNotEmpty) {
      return '$rendered\n\n补充要求：$customPrompt';
    }
    if (rendered.isNotEmpty) return rendered;
    if (customPrompt.isNotEmpty) return customPrompt;
    return fallback;
  }

  Map<String, String> _buildTemplateVars(AgentScheduledTask task) => {
        'course': task.courseFilter.trim().isNotEmpty
            ? task.courseFilter.trim()
            : '当前课程',
        'date': _todayDate(),
        'sessionId': task.sessionId?.trim() ?? '',
      };

  String _todayDate() {
    final now = DateTime.now();
    final m = now.month.toString().padLeft(2, '0');
    final d = now.day.toString().padLeft(2, '0');
    return '${now.year}-$m-$d';
  }

  String _truncate(String text, {int maxLen = 500}) {
    final trimmed = text.trim();
    if (trimmed.length <= maxLen) return trimmed;
    return '${trimmed.substring(0, maxLen)}...';
  }

  Future<void> _notify(
    String category,
    String title,
    String body,
    Map<String, dynamic> meta,
  ) async {
    if (onPushAlert != null) {
      await onPushAlert!(category, title, body, meta);
    }
  }
}
