import 'dart:convert';

import 'package:dio/dio.dart';

import '../classroom_core/store.dart';
import '../cli/store.dart';
import 'agent_config.dart';
import 'agent_runtime.dart';
import 'cli_tools.dart';

/// 课堂内置智能体（100% 纯 Dart，供客户端/CLI/Linux 中继共用）
class ClassroomAgent {
  final AgentConfigStore configStore;
  final HelperStore helperStore;
  final AgentCliToolbox? _fixedToolbox;
  final AgentPushAlertCallback? onPushAlert;
  final AgentCliExecutor? cliExecutor;
  final AgentTranscribeExecutor? transcribeExecutor;
  final DartAgentRuntime _runtime;

  ClassroomAgent({
    required this.configStore,
    HelperStore? helperStore,
    AgentCliToolbox? toolbox,
    Dio? dio,
    this.onPushAlert,
    this.cliExecutor,
    this.transcribeExecutor,
  })  : helperStore = helperStore ?? HelperStore(configStore.store),
        _fixedToolbox = toolbox,
        _runtime = DartAgentRuntime(dio: dio);

  AgentCliToolbox buildToolbox(AgentConfig config) {
    return _fixedToolbox ??
        AgentCliToolbox(
          store: configStore.store,
          config: config,
          helperStore: helperStore,
          onPushAlert: onPushAlert,
          cliExecutor: cliExecutor,
          transcribeExecutor: transcribeExecutor,
          readApiKey: configStore.readApiKey,
        );
  }

  /// 执行通用提示词流式多轮 Tool Calling 循环并自动持久化运行记录与多会话
  Stream<AgentStreamEvent> runPromptStream(
    String prompt, {
    String? sessionId,
    List<AgentAttachment> attachments = const [],
    String trigger = 'chat',
    List<Map<String, dynamic>> history = const [],
    bool useStream = true,
  }) async* {
    final startedAt = DateTime.now();
    final id = '${startedAt.microsecondsSinceEpoch}_${nonce().substring(0, 8)}';
    final config = await configStore.loadConfig();

    if (!config.enabled) {
      const errMsg = '内置 Agent 已禁用（enabled=false）。';
      final record = AgentRunRecord(
        id: id,
        trigger: trigger,
        prompt: prompt,
        reply: '',
        ok: false,
        error: errMsg,
        createdAt: startedAt,
        durationMs: DateTime.now().difference(startedAt).inMilliseconds,
      );
      await configStore.appendRun(record);
      yield const AgentStreamEvent.error(errMsg);
      yield AgentStreamEvent.done(record: record, text: '');
      return;
    }

    final apiKey = (await configStore.readApiKey()).trim();
    if (apiKey.isEmpty) {
      const errMsg = '未配置大模型 API Key（agent_api_key / dashscope_key）。';
      final record = AgentRunRecord(
        id: id,
        trigger: trigger,
        prompt: prompt,
        reply: '',
        ok: false,
        error: errMsg,
        createdAt: startedAt,
        durationMs: DateTime.now().difference(startedAt).inMilliseconds,
      );
      await configStore.appendRun(record);
      yield const AgentStreamEvent.error(errMsg);
      yield AgentStreamEvent.done(record: record, text: '');
      return;
    }

    // 若指定了 sessionId 且未显式传入 history，则从本地会话加载历史上下文
    var effectiveHistory = history;
    if (effectiveHistory.isEmpty &&
        sessionId != null &&
        sessionId.trim().isNotEmpty) {
      final session = await configStore.getSession(sessionId.trim());
      if (session != null && session.messages.isNotEmpty) {
        effectiveHistory = session.messages
            .map((m) => {'role': m.role, 'content': m.text})
            .toList();
      }
    }

    final toolbox = buildToolbox(config);
    final traces = <AgentToolTrace>[];
    var finalReply = '';
    String? streamError;

    await for (final event in _runtime.executeStream(
      config: config,
      apiKey: apiKey,
      prompt: prompt,
      tools: toolbox.tools,
      attachments: attachments,
      history: effectiveHistory,
      useStream: useStream,
      outTraces: traces,
    )) {
      if (event.type == AgentStreamEvent.typeDone) {
        finalReply = event.text ?? '';
      } else if (event.type == AgentStreamEvent.typeError) {
        streamError = event.error ?? '未知错误';
        yield event;
      } else {
        yield event;
      }
    }

    final record = AgentRunRecord(
      id: id,
      trigger: trigger,
      prompt: prompt,
      reply: finalReply,
      ok: streamError == null,
      error: streamError,
      traces: traces,
      createdAt: startedAt,
      durationMs: DateTime.now().difference(startedAt).inMilliseconds,
    );
    await configStore.appendRun(record);

    if (streamError == null &&
        (trigger == 'chat' || (sessionId != null && sessionId.trim().isNotEmpty))) {
      final now = DateTime.now();
      await configStore.appendSessionTurn(
        sessionId: sessionId,
        userMessage: AgentSessionMessage(
          role: 'user',
          text: prompt,
          attachments: attachments,
          createdAt: startedAt,
        ),
        assistantMessage: AgentSessionMessage(
          role: 'assistant',
          text: finalReply,
          traces: traces,
          createdAt: now,
        ),
      );
    }

    yield AgentStreamEvent.done(record: record, text: finalReply);
  }

  /// 执行通用提示词多轮 Tool Calling 循环并持久化运行记录
  Future<AgentRunRecord> runPrompt(
    String prompt, {
    String? sessionId,
    List<AgentAttachment> attachments = const [],
    String trigger = 'chat',
    List<Map<String, dynamic>> history = const [],
  }) async {
    AgentRunRecord? finalRecord;
    await for (final event in runPromptStream(
      prompt,
      sessionId: sessionId,
      attachments: attachments,
      trigger: trigger,
      history: history,
      useStream: false,
    )) {
      if (event.type == AgentStreamEvent.typeDone && event.record != null) {
        finalRecord = event.record;
      }
    }
    if (finalRecord != null) return finalRecord;
    return AgentRunRecord(
      id: '${DateTime.now().microsecondsSinceEpoch}',
      trigger: trigger,
      prompt: prompt,
      reply: '',
      ok: false,
      error: '未收到运行完成事件',
      createdAt: DateTime.now(),
      durationMs: 0,
    );
  }

  Future<List<PromptTemplate>> loadTemplates() => configStore.loadTemplates();

  Future<void> saveTemplate(PromptTemplate template) =>
      configStore.saveTemplate(template);

  Future<void> deleteTemplate(String id) => configStore.deleteTemplate(id);

  /// 渲染指定模板（若找不到模板则抛出 ArgumentError）
  Future<String> renderTemplate(
    String templateId,
    Map<String, String> vars,
  ) async {
    final templates = await configStore.loadTemplates();
    final template = templates.where((t) => t.id == templateId).firstOrNull;
    if (template == null) {
      throw ArgumentError('未找到模板: $templateId');
    }
    return template.render(vars);
  }

  Future<List<AgentSession>> loadSessions() => configStore.loadSessions();

  Future<AgentSession?> getSession(String id) => configStore.getSession(id);

  Future<void> deleteSession(String id) => configStore.deleteSession(id);

  /// 回调 1：随堂练习 / 课堂答题 / 作业触发
  Future<AgentRunRecord> handleQuizOrHomeworkCallback({
    required String platform,
    required String title,
    required String content,
    String? courseId,
    String? classId,
    String? cpi,
    String? lessonId,
  }) async {
    final config = await configStore.loadConfig();
    final modeText = config.autoAnswerSubmit
        ? '当前允许自动提交（autoAnswerSubmit=true），可在确认题目完整后调用 solve_classroom_task 提交作答。'
        : '当前禁止自动提交（autoAnswerSubmit=false），必须仅生成答案草稿并调用 push_notification 提醒用户。';
    final contextJson = jsonEncode({
      'platform': platform,
      'title': title,
      if (courseId != null) 'courseId': courseId,
      if (classId != null) 'classId': classId,
      if (cpi != null) 'cpi': cpi,
      if (lessonId != null) 'lessonId': lessonId,
    });
    final prompt =
        '收到课堂题目/作业事件：$contextJson\n$modeText\n题目内容如下：\n$content\n'
        '请调用 solve_classroom_task 处理，并确保通过 push_notification 通知用户结果或草稿。';
    return runPrompt(prompt, trigger: 'quiz_callback');
  }

  /// 回调 2：课后 / 转写完成触发自动分析与总结
  Future<AgentRunRecord> handleLessonEndedCallback({
    required String sessionId,
    String? courseName,
    String? transcriptExcerpt,
  }) async {
    final startedAt = DateTime.now();
    final config = await configStore.loadConfig();
    if (!config.autoAnalyzeOnEnd) {
      final record = AgentRunRecord(
        id: '${startedAt.microsecondsSinceEpoch}_${nonce().substring(0, 8)}',
        trigger: 'lesson_ended',
        prompt: 'lesson_ended:$sessionId',
        reply: '已跳过课后自动分析（autoAnalyzeOnEnd=false）。',
        ok: true,
        createdAt: startedAt,
        durationMs: 0,
      );
      await configStore.appendRun(record);
      return record;
    }

    final courseLabel =
        (courseName == null || courseName.trim().isEmpty) ? sessionId : courseName.trim();
    final excerptSection = (transcriptExcerpt == null || transcriptExcerpt.trim().isEmpty)
        ? '请通过 cli_execute("transcript read", ["--session-id", "$sessionId"]) 读取转写内容。'
        : '转写片段：\n$transcriptExcerpt';
    final prompt =
        '课程「$courseLabel」（sessionId: $sessionId）已结束或转写完成。\n$excerptSection\n'
        '请提炼课堂重点、作业与待办事项，调用 analyze_and_save_summary 保存结构化 Markdown 总结，'
        '并调用 push_notification(category="job_status", ...) 推送完成提醒。';
    return runPrompt(prompt, trigger: 'lesson_ended');
  }

  /// 回调 3：异常触发归因与告警推送（无 API Key 时确定性兜底直推告警）
  Future<AgentRunRecord> handleAnomalyCallback({
    required String source,
    required String error,
    Map<String, dynamic> details = const {},
  }) async {
    final startedAt = DateTime.now();
    final id = '${startedAt.microsecondsSinceEpoch}_${nonce().substring(0, 8)}';
    final config = await configStore.loadConfig();
    if (!config.pushAnomalies) {
      final record = AgentRunRecord(
        id: id,
        trigger: 'anomaly',
        prompt: 'anomaly:$source:$error',
        reply: '已忽略异常推送（pushAnomalies=false）。',
        ok: true,
        createdAt: startedAt,
        durationMs: 0,
      );
      await configStore.appendRun(record);
      return record;
    }

    final apiKey = (await configStore.readApiKey()).trim();
    if (config.enabled && apiKey.isNotEmpty) {
      final prompt =
          '系统异常告警：\n来源：$source\n错误：$error\n详情：${jsonEncode(details)}\n'
          '请简要归因并给出可执行的排查建议，并务必调用 push_notification(category="system", ...) 推送告警。';
      final record = await runPrompt(prompt, trigger: 'anomaly');
      final notifiedByAgent = record.ok &&
          record.traces.any((t) => t.tool == 'push_notification' && t.ok);
      if (notifiedByAgent) {
        return record;
      }
      // 模型未触发 push_notification 或调用失败时，兜底推送原始异常
      await _fallbackPushAnomaly(source, error, details);
      return record;
    }

    // 无 API Key 或 Agent 禁用时确定性兜底推送原始异常
    await _fallbackPushAnomaly(source, error, details);
    final record = AgentRunRecord(
      id: id,
      trigger: 'anomaly',
      prompt: 'anomaly:$source:$error',
      reply: '已通过确定性兜底推送异常告警：$source - $error',
      ok: true,
      traces: const [
        AgentToolTrace(
          tool: 'fallback_push_notification',
          ok: true,
          outputSummary: '无可用大模型或 Agent 已禁用，已直接推送原始异常告警。',
          durationMs: 0,
        ),
      ],
      createdAt: startedAt,
      durationMs: DateTime.now().difference(startedAt).inMilliseconds,
    );
    await configStore.appendRun(record);
    return record;
  }

  /// 回调 4：签到触发（按 autoSignSubmit 策略执行，失败自动触发异常告警）
  Future<AgentRunRecord> handleSignCallback({
    required String qrText,
    String? courseName,
    bool allAccounts = false,
  }) async {
    final startedAt = DateTime.now();
    final id = '${startedAt.microsecondsSinceEpoch}_${nonce().substring(0, 8)}';
    final config = await configStore.loadConfig();
    final label =
        (courseName == null || courseName.trim().isEmpty) ? '课堂签到' : courseName.trim();

    if (!config.autoSignSubmit) {
      final body = '检测到「$label」签到二维码，但当前策略禁止自动签到（autoSignSubmit=false），请手动确认。';
      if (onPushAlert != null) {
        await onPushAlert!('qr_sign', '【签到提醒】$label', body, {
          'qrText': qrText,
          'autoSubmitted': false,
        });
      }
      final record = AgentRunRecord(
        id: id,
        trigger: 'sign',
        prompt: 'sign:$qrText',
        reply: body,
        ok: true,
        createdAt: startedAt,
        durationMs: DateTime.now().difference(startedAt).inMilliseconds,
      );
      await configStore.appendRun(record);
      return record;
    }

    final toolbox = buildToolbox(config);
    final args = <String>[
      '--content',
      qrText,
      if (allAccounts) '--all-accounts',
    ];
    final sw = Stopwatch()..start();
    final result = await toolbox.executeTool('cli_execute', {
      'command': 'helper sign qr',
      'args': args,
    });
    sw.stop();

    final ok = result['ok'] == true;
    final trace = AgentToolTrace(
      tool: 'cli_execute',
      arguments: {'command': 'helper sign qr', 'args': args},
      ok: ok,
      outputSummary: jsonEncode(result),
      durationMs: sw.elapsedMilliseconds,
    );

    if (ok) {
      if (onPushAlert != null) {
        await onPushAlert!(
          'qr_sign',
          '【自动签到成功】$label',
          '已完成「$label」二维码签到。',
          {'qrText': qrText, 'result': result},
        );
      }
      final record = AgentRunRecord(
        id: id,
        trigger: 'sign',
        prompt: 'sign:$qrText',
        reply: '已完成「$label」自动签到。',
        ok: true,
        traces: [trace],
        createdAt: startedAt,
        durationMs: DateTime.now().difference(startedAt).inMilliseconds,
      );
      await configStore.appendRun(record);
      return record;
    }

    final errMsg = '${result['error'] ?? result['message'] ?? '签到失败'}';
    await handleAnomalyCallback(
      source: 'qr_sign',
      error: errMsg,
      details: {'courseName': label, 'qrText': qrText},
    );
    final record = AgentRunRecord(
      id: id,
      trigger: 'sign',
      prompt: 'sign:$qrText',
      reply: '',
      ok: false,
      error: errMsg,
      traces: [trace],
      createdAt: startedAt,
      durationMs: DateTime.now().difference(startedAt).inMilliseconds,
    );
    await configStore.appendRun(record);
    return record;
  }

  Future<void> _fallbackPushAnomaly(
    String source,
    String error,
    Map<String, dynamic> details,
  ) async {
    if (onPushAlert == null) return;
    await onPushAlert!(
      'system',
      '【异常告警】$source',
      error,
      {
        'source': source,
        'fallback': true,
        ...details,
      },
    );
  }
}
