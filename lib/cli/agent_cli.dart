import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../agent/agent_config.dart';
import '../agent/agent_scheduler.dart';
import '../agent/classroom_agent.dart';
import '../models/course.dart';
import '../models/settings.dart';
import 'cli.dart';
import 'jobs.dart';
import '../services/campus_time.dart';

/// 内置智能体（Agent）CLI 命令分发（100% 纯 Dart）
class AgentCli {
  final CliContext context;

  AgentCli(this.context);

  Future<dynamic> dispatch(String command) async {
    switch (command) {
      case 'agent config':
        return _config();
      case 'agent run':
        return _run();
      case 'agent analyze':
        return _analyze();
      case 'agent event':
        return _event();
      case 'agent runs':
        return _runs();
      case 'agent templates list':
        return _templatesList();
      case 'agent templates save':
        return _templatesSave();
      case 'agent templates delete':
        return _templatesDelete();
      case 'agent schedules list':
        return _schedulesList();
      case 'agent schedules add':
        return _schedulesAdd();
      case 'agent schedules toggle':
        return _schedulesToggle();
      case 'agent schedules run':
        return _schedulesRun();
      case 'agent schedules delete':
        return _schedulesDelete();
      default:
        throw const CliFailure('invalid_command', '未知的 agent 命令。', 2);
    }
  }

  /// 仅在显式传入 --relay-url 时走中继接口，否则走本地 Agent
  Uri? _explicitRelayUri() {
    final raw = (context.args['relay-url'] as String? ?? '').trim();
    if (raw.isEmpty) return null;
    final httpsOrigin = relayOrigin(raw);
    if (httpsOrigin != null) return httpsOrigin;

    final parsed = Uri.tryParse(raw);
    final isLoopback = parsed != null &&
        parsed.scheme == 'http' &&
        (parsed.host == '127.0.0.1' ||
            parsed.host == 'localhost' ||
            parsed.host == '::1') &&
        parsed.userInfo.isEmpty &&
        !parsed.hasQuery &&
        !parsed.hasFragment &&
        (parsed.path.isEmpty || parsed.path == '/');
    if (isLoopback) return parsed;

    throw const CliFailure(
      'invalid_arguments',
      '无效的 --relay-url，请使用 https:// 根域名（或本地回环地址）。',
      2,
    );
  }

  Future<String> _relayToken() async {
    final envToken = (Platform.environment['RELAY_TOKEN'] ?? '').trim();
    final token =
        envToken.isNotEmpty ? envToken : await context.store.secret('relay_token');
    if (token.isEmpty) {
      throw const CliFailure(
        'authentication_required',
        '缺少中继设备 Token，请先运行 relay pair --wait 或 relay mode --relay-token-stdin。',
        3,
      );
    }
    return token;
  }

  bool? _boolOption(String name) {
    final raw = context.args[name] as String?;
    if (raw == null) return null;
    final normalized = raw.trim().toLowerCase();
    if (normalized == 'true') return true;
    if (normalized == 'false') return false;
    throw CliFailure('invalid_arguments', '--$name 必须为 true 或 false。', 2);
  }

  String? _optionalString(String name) {
    final raw = context.args[name] as String?;
    if (raw == null) return null;
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  Future<String?> _readApiKeyFromStdinIfRequested() async {
    if (context.args['api-key-stdin'] != true) return null;
    final key = (await stdin.transform(utf8.decoder).join()).trim();
    if (key.isEmpty) {
      throw const CliFailure('secret_required', '标准输入中未读取到 API Key。', 3);
    }
    return key;
  }

  ClassroomAgent _localAgent(
    AgentConfigStore configStore,
    List<Map<String, dynamic>> alerts,
  ) {
    return ClassroomAgent(
      configStore: configStore,
      onPushAlert: (category, title, body, meta) {
        alerts.add({
          'category': category,
          'title': title,
          'body': body,
          'meta': meta,
        });
      },
    );
  }

  Map<String, dynamic> _formatRecord(
    AgentRunRecord record,
    List<Map<String, dynamic>> alerts,
  ) {
    final json = record.toJson();
    if (alerts.isNotEmpty) {
      json['alerts'] = alerts;
    }
    return json;
  }

  Future<Map<String, dynamic>> _config() async {
    final relayUri = _explicitRelayUri();
    final baseUrl = _optionalString('base-url');
    final model = _optionalString('model');
    final enabled = _boolOption('enabled');
    final autoAnswerSubmit = _boolOption('auto-answer-submit');
    final autoSignSubmit = _boolOption('auto-sign-submit');
    final autoAnalyze = _boolOption('auto-analyze');
    final pushAnomalies = _boolOption('push-anomalies');
    final hasMaxSteps = context.args['max-steps'] != null;
    final maxSteps = hasMaxSteps
        ? positiveOption(context.args, 'max-steps', AgentConfig.defaultMaxSteps, maximum: 16)
        : null;
    final apiKey = await _readApiKeyFromStdinIfRequested();

    final hasUpdates = baseUrl != null ||
        model != null ||
        enabled != null ||
        autoAnswerSubmit != null ||
        autoSignSubmit != null ||
        autoAnalyze != null ||
        pushAnomalies != null ||
        maxSteps != null ||
        apiKey != null;

    if (relayUri != null) {
      final token = await _relayToken();
      if (!hasUpdates) {
        return _requestJson(
          'GET',
          relayUri.resolve('/v1/agent/config'),
          token: token,
        );
      }
      final configPatch = <String, dynamic>{
        if (enabled != null) 'enabled': enabled,
        if (baseUrl != null) 'baseUrl': baseUrl,
        if (model != null) 'model': model,
        if (autoAnswerSubmit != null) 'autoAnswerSubmit': autoAnswerSubmit,
        if (autoSignSubmit != null) 'autoSignSubmit': autoSignSubmit,
        if (autoAnalyze != null) 'autoAnalyzeOnEnd': autoAnalyze,
        if (pushAnomalies != null) 'pushAnomalies': pushAnomalies,
        if (maxSteps != null) 'maxSteps': maxSteps,
      };
      return _requestJson(
        'PUT',
        relayUri.resolve('/v1/agent/config'),
        token: token,
        body: {
          if (configPatch.isNotEmpty) 'config': configPatch,
          if (apiKey != null) 'apiKey': apiKey,
        },
      );
    }

    final configStore = AgentConfigStore(context.store);
    var config = await configStore.loadConfig();
    if (baseUrl != null ||
        model != null ||
        enabled != null ||
        autoAnswerSubmit != null ||
        autoSignSubmit != null ||
        autoAnalyze != null ||
        pushAnomalies != null ||
        maxSteps != null) {
      config = config.copyWith(
        enabled: enabled,
        baseUrl: baseUrl,
        model: model,
        autoAnswerSubmit: autoAnswerSubmit,
        autoSignSubmit: autoSignSubmit,
        autoAnalyzeOnEnd: autoAnalyze,
        pushAnomalies: pushAnomalies,
        maxSteps: maxSteps,
      );
      await configStore.saveConfig(config);
    }
    if (apiKey != null) {
      await configStore.saveApiKey(apiKey);
    }
    final hasApiKey = (await configStore.readApiKey()).trim().isNotEmpty;
    return {
      'config': config.toJson(),
      'hasApiKey': hasApiKey,
    };
  }

  Future<Map<String, dynamic>> _run() async {
    final rawPrompt = _optionalString('prompt') ?? '';
    final templateId = _optionalString('template-id');
    final sessionId = _optionalString('session-id');
    final courseName = _optionalString('course');
    final filePath = _optionalString('file');

    if (rawPrompt.isEmpty && templateId == null) {
      throw const CliFailure(
        'invalid_arguments',
        '请提供 --prompt 或 --template-id。',
        2,
      );
    }

    final attachments = <AgentAttachment>[];
    if (filePath != null) {
      try {
        attachments.add(await AgentAttachment.fromLocalFile(File(filePath)));
      } on FileSystemException catch (e) {
        throw CliFailure('not_found', '附件文件不存在或无法读取: ${e.path ?? filePath}', 4);
      } on ArgumentError catch (e) {
        throw CliFailure('invalid_arguments', '${e.message}', 2);
      }
    }

    final relayUri = _explicitRelayUri();
    final configStore = AgentConfigStore(context.store);
    var finalPrompt = rawPrompt;

    if (templateId != null) {
      final vars = <String, String>{
        'course': courseName ?? '当前课程',
        'date': _todayDate(),
        'sessionId': sessionId ?? '',
      };
      var rendered = await _renderLocalOrRelayTemplate(
        configStore: configStore,
        templateId: templateId,
        vars: vars,
        relayUri: relayUri,
      );
      if (rendered == null) {
        throw CliFailure('not_found', '未找到模板: $templateId', 4);
      }
      finalPrompt =
          rawPrompt.isEmpty ? rendered : '$rendered\n\n$rawPrompt';
    }

    if (relayUri != null) {
      final token = await _relayToken();
      return _requestJson(
        'POST',
        relayUri.resolve('/v1/agent/run'),
        token: token,
        body: {
          'prompt': finalPrompt,
          if (sessionId != null) 'sessionId': sessionId,
          if (templateId != null) 'templateId': templateId,
          if (attachments.isNotEmpty)
            'attachments': attachments.map((a) => a.toJson()).toList(),
        },
      );
    }

    final alerts = <Map<String, dynamic>>[];
    final agent = _localAgent(configStore, alerts);
    final record = await agent.runPrompt(
      finalPrompt,
      sessionId: sessionId,
      attachments: attachments,
    );
    return _formatRecord(record, alerts);
  }

  Future<String?> _renderLocalOrRelayTemplate({
    required AgentConfigStore configStore,
    required String templateId,
    required Map<String, String> vars,
    required Uri? relayUri,
  }) async {
    final localTemplates = await configStore.loadTemplates();
    final localMatch =
        localTemplates.where((t) => t.id == templateId).firstOrNull;
    if (localMatch != null) {
      return localMatch.render(vars);
    }
    if (relayUri != null) {
      final token = await _relayToken();
      final res = await _requestJson(
        'GET',
        relayUri.resolve('/v1/agent/templates'),
        token: token,
      );
      final items = res['items'];
      if (items is List) {
        for (final item in items.whereType<Map>()) {
          final tpl = PromptTemplate.fromJson(jsonMap(item));
          if (tpl.id == templateId) {
            return tpl.render(vars);
          }
        }
      }
    }
    return null;
  }

  String _todayDate() {
    final now = campusNow();
    final m = now.month.toString().padLeft(2, '0');
    final d = now.day.toString().padLeft(2, '0');
    return '${now.year}-$m-$d';
  }

  Future<Map<String, dynamic>> _analyze() async {
    final sessionId = requiredOption(context.args, 'session-id').trim();
    final courseName = _optionalString('course');
    final relayUri = _explicitRelayUri();
    if (relayUri != null) {
      final token = await _relayToken();
      return _requestJson(
        'POST',
        relayUri.resolve('/v1/agent/events'),
        token: token,
        body: {
          'type': 'lesson_ended',
          'sessionId': sessionId,
          if (courseName != null) 'courseName': courseName,
        },
      );
    }

    final configStore = AgentConfigStore(context.store);
    final alerts = <Map<String, dynamic>>[];
    final agent = _localAgent(configStore, alerts);
    final record = await agent.handleLessonEndedCallback(
      sessionId: sessionId,
      courseName: courseName,
    );
    return _formatRecord(record, alerts);
  }

  Future<Map<String, dynamic>> _event() async {
    final kind = requiredOption(context.args, 'kind').trim();
    final relayUri = _explicitRelayUri();

    final payload = <String, dynamic>{'type': kind};
    switch (kind) {
      case 'quiz':
      case 'homework':
        final platform = _optionalString('platform') ?? 'rain_classroom';
        final title =
            _optionalString('title') ?? (kind == 'homework' ? '课堂作业' : '随堂练习');
        final content = (context.args['content'] as String?) ?? '';
        final courseId = _optionalString('course-id');
        final classId = _optionalString('class-id');
        final cpi = _optionalString('cpi');
        final lessonId = _optionalString('lesson-id');
        if (relayUri != null) {
          payload.addAll({
            'platform': platform,
            'title': title,
            'content': content,
            if (courseId != null) 'courseId': courseId,
            if (classId != null) 'classId': classId,
            if (cpi != null) 'cpi': cpi,
            if (lessonId != null) 'lessonId': lessonId,
          });
          break;
        }
        final configStore = AgentConfigStore(context.store);
        final alerts = <Map<String, dynamic>>[];
        final record = await _localAgent(configStore, alerts)
            .handleQuizOrHomeworkCallback(
          platform: platform,
          title: title,
          content: content,
          courseId: courseId,
          classId: classId,
          cpi: cpi,
          lessonId: lessonId,
        );
        return _formatRecord(record, alerts);

      case 'lesson_ended':
        final sessionId = requiredOption(context.args, 'session-id').trim();
        final courseName = _optionalString('course');
        final excerpt = _optionalString('content');
        if (relayUri != null) {
          payload.addAll({
            'sessionId': sessionId,
            if (courseName != null) 'courseName': courseName,
            if (excerpt != null) 'transcriptExcerpt': excerpt,
          });
          break;
        }
        final configStore = AgentConfigStore(context.store);
        final alerts = <Map<String, dynamic>>[];
        final record = await _localAgent(configStore, alerts)
            .handleLessonEndedCallback(
          sessionId: sessionId,
          courseName: courseName,
          transcriptExcerpt: excerpt,
        );
        return _formatRecord(record, alerts);

      case 'anomaly':
        final error = requiredOption(context.args, 'error').trim();
        final source = _optionalString('source') ?? 'cli';
        if (relayUri != null) {
          payload.addAll({
            'source': source,
            'error': error,
          });
          break;
        }
        final configStore = AgentConfigStore(context.store);
        final alerts = <Map<String, dynamic>>[];
        final record = await _localAgent(configStore, alerts)
            .handleAnomalyCallback(
          source: source,
          error: error,
        );
        return _formatRecord(record, alerts);

      case 'sign':
        final qrText = requiredOption(context.args, 'content').trim();
        final courseName = _optionalString('course');
        final allAccounts = context.args['all-accounts'] == true;
        if (relayUri != null) {
          payload.addAll({
            'qrText': qrText,
            if (courseName != null) 'courseName': courseName,
            'allAccounts': allAccounts,
          });
          break;
        }
        final configStore = AgentConfigStore(context.store);
        final alerts = <Map<String, dynamic>>[];
        final record = await _localAgent(configStore, alerts).handleSignCallback(
          qrText: qrText,
          courseName: courseName,
          allAccounts: allAccounts,
        );
        return _formatRecord(record, alerts);

      default:
        throw const CliFailure(
          'invalid_arguments',
          '--kind 必须为 quiz|homework|lesson_ended|anomaly|sign。',
          2,
        );
    }

    final token = await _relayToken();
    return _requestJson(
      'POST',
      relayUri.resolve('/v1/agent/events'),
      token: token,
      body: payload,
    );
  }

  Future<Map<String, dynamic>> _runs() async {
    final limit = positiveOption(
      context.args,
      'limit',
      20,
      maximum: AgentConfigStore.maxRunHistory,
    );
    final relayUri = _explicitRelayUri();
    if (relayUri != null) {
      final token = await _relayToken();
      return _requestJson(
        'GET',
        relayUri.resolve('/v1/agent/runs?limit=$limit'),
        token: token,
      );
    }

    final configStore = AgentConfigStore(context.store);
    final runs = await configStore.loadRuns(limit: limit);
    return {
      'items': runs.map((r) => r.toJson()).toList(),
    };
  }

  Future<Map<String, dynamic>> _templatesList() async {
    final relayUri = _explicitRelayUri();
    if (relayUri != null) {
      final token = await _relayToken();
      return _requestJson(
        'GET',
        relayUri.resolve('/v1/agent/templates'),
        token: token,
      );
    }

    final configStore = AgentConfigStore(context.store);
    final templates = await configStore.loadTemplates();
    return {
      'items': templates.map((t) => t.toJson()).toList(),
    };
  }

  Future<Map<String, dynamic>> _templatesSave() async {
    final title = requiredOption(context.args, 'title').trim();
    final content = requiredOption(context.args, 'content');
    final category = _optionalString('category') ?? '自定义';
    final description = _optionalString('description') ?? '';
    final id = _optionalString('id') ??
        'tpl_${DateTime.now().microsecondsSinceEpoch}';

    final relayUri = _explicitRelayUri();
    if (relayUri != null) {
      final token = await _relayToken();
      return _requestJson(
        'POST',
        relayUri.resolve('/v1/agent/templates'),
        token: token,
        body: {
          'id': id,
          'name': title,
          'category': category,
          'description': description,
          'content': content,
        },
      );
    }

    final template = PromptTemplate(
      id: id,
      name: title,
      category: category,
      description: description,
      content: content,
      updatedAt: DateTime.now(),
    );
    final configStore = AgentConfigStore(context.store);
    await configStore.saveTemplate(template);
    return {
      'template': template.toJson(),
    };
  }

  Future<Map<String, dynamic>> _templatesDelete() async {
    final id = requiredOption(context.args, 'id').trim();
    final relayUri = _explicitRelayUri();
    if (relayUri != null) {
      final token = await _relayToken();
      return _requestJson(
        'DELETE',
        relayUri.resolve('/v1/agent/templates/${Uri.encodeComponent(id)}'),
        token: token,
      );
    }

    final configStore = AgentConfigStore(context.store);
    await configStore.deleteTemplate(id);
    return {
      'deleted': true,
      'id': id,
    };
  }

  Future<Map<String, dynamic>> _schedulesList() async {
    final relayUri = _explicitRelayUri();
    if (relayUri != null) {
      final token = await _relayToken();
      return _requestJson(
        'GET',
        relayUri.resolve('/v1/agent/schedules'),
        token: token,
      );
    }

    final configStore = AgentConfigStore(context.store);
    final tasks = await configStore.loadSchedules();
    return {
      'items': tasks.map((t) => t.toJson()).toList(),
    };
  }

  Future<Map<String, dynamic>> _schedulesAdd() async {
    final title = requiredOption(context.args, 'title').trim();
    final kind = requiredOption(context.args, 'kind').trim();
    if (kind != AgentScheduledTask.kindTranscribe &&
        kind != AgentScheduledTask.kindAgentPrompt &&
        kind != AgentScheduledTask.kindAutoScan) {
      throw const CliFailure(
        'invalid_arguments',
        '--kind 必须为 transcribe|agent_prompt|auto_scan。',
        2,
      );
    }

    final cronExpr = _optionalString('cron') ?? '';
    final runAtRaw = _optionalString('run-at');
    if (cronExpr.isEmpty && runAtRaw == null) {
      throw const CliFailure(
        'invalid_arguments',
        '请至少提供 --cron 或 --run-at。',
        2,
      );
    }

    DateTime? runAt;
    if (runAtRaw != null) {
      runAt = DateTime.tryParse(runAtRaw);
      if (runAt == null) {
        throw const CliFailure(
          'invalid_arguments',
          '无效的 --run-at 时间格式，请使用 ISO-8601 字符串。',
          2,
        );
      }
    }

    final channel = _optionalString('channel') ?? 'auto';
    if (channel != 'auto' && channel != 'ppt' && channel != 'teacher') {
      throw const CliFailure(
        'invalid_arguments',
        '--channel 必须为 auto|ppt|teacher。',
        2,
      );
    }

    final courseFilter = _optionalString('course') ?? '';
    final sessionId = _optionalString('session-id');
    final templateId = _optionalString('template-id');
    final prompt = _optionalString('prompt') ?? '';
    final autoSummarize = _boolOption('auto-summarize') ?? true;
    final id = _optionalString('id') ??
        'sched_${DateTime.now().microsecondsSinceEpoch}';

    final configStore = AgentConfigStore(context.store);
    if (cronExpr.isNotEmpty) {
      final validator = AgentTaskScheduler(
        configStore: configStore,
        agent: _localAgent(configStore, <Map<String, dynamic>>[]),
      );
      if (!validator.validateCron(cronExpr)) {
        throw const CliFailure(
          'invalid_arguments',
          '无效的 --cron 表达式（需为 5 字段标准格式，例如 "0 21 * * 1-5"）。',
          2,
        );
      }
    }

    final task = AgentScheduledTask(
      id: id,
      name: title,
      kind: kind,
      cronExpr: cronExpr,
      runAt: runAt,
      enabled: true,
      courseFilter: courseFilter,
      sessionId: sessionId,
      channel: channel,
      templateId: templateId,
      prompt: prompt,
      autoSummarizeAfterTranscribe: autoSummarize,
    );

    final relayUri = _explicitRelayUri();
    if (relayUri != null) {
      final token = await _relayToken();
      return _requestJson(
        'POST',
        relayUri.resolve('/v1/agent/schedules'),
        token: token,
        body: task.toJson(),
      );
    }

    await configStore.saveSchedule(task);
    return {
      'schedule': task.toJson(),
    };
  }

  Future<Map<String, dynamic>> _schedulesToggle() async {
    final id = requiredOption(context.args, 'id').trim();
    final enabled = _boolOption('enabled');
    if (enabled == null) {
      throw const CliFailure(
        'invalid_arguments',
        '请提供 --enabled true|false。',
        2,
      );
    }

    final relayUri = _explicitRelayUri();
    if (relayUri != null) {
      final token = await _relayToken();
      return _requestJson(
        'POST',
        relayUri.resolve(
            '/v1/agent/schedules/${Uri.encodeComponent(id)}/toggle'),
        token: token,
        body: {'enabled': enabled},
      );
    }

    final configStore = AgentConfigStore(context.store);
    final tasks = await configStore.loadSchedules();
    final matched = tasks.where((t) => t.id == id).firstOrNull;
    if (matched == null) {
      throw CliFailure('not_found', '未找到定时任务: $id', 4);
    }

    final updated = matched.copyWith(enabled: enabled);
    await configStore.saveSchedule(updated);
    return {
      'schedule': updated.toJson(),
    };
  }

  Future<Map<String, dynamic>> _schedulesRun() async {
    final id = requiredOption(context.args, 'id').trim();
    final relayUri = _explicitRelayUri();
    if (relayUri != null) {
      final token = await _relayToken();
      return _requestJson(
        'POST',
        relayUri.resolve('/v1/agent/schedules/${Uri.encodeComponent(id)}/run'),
        token: token,
      );
    }

    final configStore = AgentConfigStore(context.store);
    final tasks = await configStore.loadSchedules();
    if (!tasks.any((t) => t.id == id)) {
      throw CliFailure('not_found', '未找到定时任务: $id', 4);
    }

    final alerts = <Map<String, dynamic>>[];
    final agent = _localAgent(configStore, alerts);
    final scheduler = AgentTaskScheduler(
      configStore: configStore,
      agent: agent,
      onTranscribeTask: _runLocalTranscribeTask,
      onPushAlert: (category, title, body, meta) {
        alerts.add({
          'category': category,
          'title': title,
          'body': body,
          'meta': meta,
        });
      },
    );

    final updated = await scheduler.runNow(id);
    return {
      'schedule': updated.toJson(),
      if (alerts.isNotEmpty) 'alerts': alerts,
    };
  }

  Future<Map<String, dynamic>> _schedulesDelete() async {
    final id = requiredOption(context.args, 'id').trim();
    final relayUri = _explicitRelayUri();
    if (relayUri != null) {
      final token = await _relayToken();
      return _requestJson(
        'DELETE',
        relayUri.resolve('/v1/agent/schedules/${Uri.encodeComponent(id)}'),
        token: token,
      );
    }

    final configStore = AgentConfigStore(context.store);
    final tasks = await configStore.loadSchedules();
    if (!tasks.any((t) => t.id == id)) {
      throw CliFailure('not_found', '未找到定时任务: $id', 4);
    }

    await configStore.deleteSchedule(id);
    return {
      'deleted': true,
      'id': id,
    };
  }

  Future<AgentTranscribeResult> _runLocalTranscribeTask(
    AgentScheduledTask task,
  ) async {
    final sessionId = (task.sessionId ?? '').trim();
    if (sessionId.isEmpty) {
      return AgentTranscribeResult(
        ok: false,
        sessionId: '',
        courseName: task.courseFilter.trim().isEmpty ? null : task.courseFilter,
        error: '本机定时转文字任务缺少 sessionId，请先通过 --session-id 指定课程会话。',
      );
    }

    final cachedTranscript =
        await context.store.read('transcripts/$sessionId.json');
    if (cachedTranscript is Map && cachedTranscript['text'] != null) {
      return AgentTranscribeResult(
        ok: true,
        sessionId: sessionId,
        courseName: task.courseFilter.trim().isEmpty ? null : task.courseFilter,
        transcriptText: cachedTranscript['text'].toString(),
      );
    }

    try {
      final subArgs = cliParser().parse([
        '--data-dir',
        context.store.root.path,
        '--session-id',
        sessionId,
        '--channel',
        task.channel,
        '--wait',
        'transcript',
        'generate',
      ]);
      final subCtx = await CliContext.create(subArgs);
      final result = await AgentJobs(subCtx).submit('transcript');
      final text = result['transcript']?.toString() ??
          result['text']?.toString() ??
          '';
      return AgentTranscribeResult(
        ok: result['status'] == 'succeeded' || text.isNotEmpty,
        sessionId: sessionId,
        courseName: task.courseFilter.trim().isEmpty ? null : task.courseFilter,
        transcriptPath: result['transcriptPath']?.toString(),
        transcriptText: text.isEmpty ? null : text,
        error: result['error']?.toString(),
      );
    } catch (e) {
      return AgentTranscribeResult(
        ok: false,
        sessionId: sessionId,
        courseName: task.courseFilter.trim().isEmpty ? null : task.courseFilter,
        error: '本机转文字执行失败: $e',
      );
    }
  }

  Future<String> _relayAccessKey() async {
    final envKey = (Platform.environment['RELAY_ACCESS_KEY'] ?? '').trim();
    if (envKey.isNotEmpty) return envKey;
    try {
      return (await context.store.secret('relay_access_key')).trim();
    } catch (_) {
      return '';
    }
  }

  Future<Map<String, dynamic>> _requestJson(
    String method,
    Uri uri, {
    String? token,
    Map<String, dynamic>? body,
  }) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final request = await client.openUrl(method, uri);
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final accessKey = await _relayAccessKey();
      if (accessKey.isNotEmpty) {
        request.headers.set('X-Relay-Access-Key', accessKey);
      }
      if (token != null && token.isNotEmpty) {
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      }
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(body));
      }
      final response =
          await request.close().timeout(const Duration(seconds: 15));
      final raw = await response.transform(utf8.decoder).join();
      final decoded = raw.trim().isEmpty ? <String, dynamic>{} : jsonDecode(raw);
      if (response.statusCode >= 400) {
        final msg = decoded is Map
            ? '${decoded['message'] ?? decoded['error'] ?? raw}'
            : '$decoded';
        final code = response.statusCode == 401 || response.statusCode == 403
            ? 'authentication_required'
            : response.statusCode == 404
                ? 'not_found'
                : 'relay_error';
        final exit = response.statusCode == 401 || response.statusCode == 403
            ? 3
            : response.statusCode == 404
                ? 4
                : 5;
        throw CliFailure(code, msg, exit);
      }
      if (decoded is Map) {
        final map = jsonMap(decoded);
        if (map['success'] == true && map['data'] is Map) {
          return jsonMap(map['data']);
        }
        return map;
      }
      return {'data': decoded};
    } on CliFailure {
      rethrow;
    } on SocketException catch (e) {
      throw CliFailure('network_error', '无法连接中继服务: ${e.message}', 5);
    } on TimeoutException {
      throw const CliFailure('network_timeout', '连接中继服务超时。', 5);
    } finally {
      client.close(force: true);
    }
  }
}
