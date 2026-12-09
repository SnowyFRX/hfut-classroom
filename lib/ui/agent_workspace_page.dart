import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:intl/intl.dart';

import '../agent/agent_config.dart';
import '../agent/agent_scheduler.dart';
import '../agent/classroom_agent.dart';
import '../app_controller.dart';
import '../cli/store.dart';
import '../course_helper/push/notification.dart';
import 'common.dart';
import '../services/campus_time.dart';

enum _AgentView { chat, templates, schedules, policy }

/// 实时工具调用步骤状态（用于 Codex 风格过程可视化）
class _LiveToolStep {
  final String toolName;
  final Map<String, dynamic> arguments;
  final DateTime startedAt;
  bool running;
  bool ok;
  String output;
  int durationMs;

  _LiveToolStep({
    required this.toolName,
    this.arguments = const {},
    required this.startedAt,
    this.running = true,
    this.ok = false,
    this.output = '',
    this.durationMs = 0,
  });
}

/// 正在流式执行中的当前对话轮次
class _ActiveTurn {
  final String prompt;
  final List<AgentAttachment> attachments;
  String statusText = '正在连接智能体…';
  String thinkingText = '';
  String replyText = '';
  String? error;
  final List<_LiveToolStep> steps = [];

  _ActiveTurn({
    required this.prompt,
    this.attachments = const [],
  });
}

/// 独立一级页面：Codex 风格智能体工作台
class AgentWorkspacePage extends StatefulWidget {
  final AppController app;

  /// 可选注入本机智能体实例（主要用于测试或自定义工具链）
  final ClassroomAgent? localAgent;

  /// 可选注入中继 HTTP 客户端（主要用于测试）
  final Dio? relayDio;

  /// 可选注入附件选择器（主要用于测试）
  final Future<List<AgentAttachment>> Function()? pickAttachments;

  const AgentWorkspacePage({
    super.key,
    required this.app,
    this.localAgent,
    this.relayDio,
    this.pickAttachments,
  });

  @override
  State<AgentWorkspacePage> createState() => _AgentWorkspacePageState();
}

class _AgentWorkspacePageState extends State<AgentWorkspacePage> {
  static const List<String> _quickPrompts = [
    '分析最近课堂并提炼作业',
    '巡检课程活动与随堂练习',
    '检查账号与任务异常',
  ];

  final TextEditingController _promptController = TextEditingController();
  final TextEditingController _baseUrlController = TextEditingController();
  final TextEditingController _modelController = TextEditingController();
  final TextEditingController _apiKeyController = TextEditingController();
  final ScrollController _chatScrollController = ScrollController();

  late final Dio _dio;
  late final bool _ownsDio;

  _AgentView _view = _AgentView.chat;
  AgentConfig _config = const AgentConfig();
  List<AgentSession> _sessions = const [];
  String? _currentSessionId;
  List<PromptTemplate> _templates = PromptTemplate.builtins;
  List<AgentScheduledTask> _schedules = const [];
  final List<AgentAttachment> _pendingAttachments = [];
  _ActiveTurn? _activeTurn;
  StreamSubscription<AgentStreamEvent>? _streamSub;
  CancelToken? _relayCancelToken;

  bool _running = false;
  bool _savingPolicy = false;
  bool _obscureApiKey = true;
  bool _hasCustomApiKey = false;
  bool _hasFallbackDashscopeKey = false;
  bool? _lastRelayMode;
  String? _loadError;
  String? _runningScheduleId;

  bool get _isRelayMode =>
      widget.app.settings.usingRelay && widget.app.connected;

  AgentSession? get _currentSession {
    if (_currentSessionId == null) return null;
    return _sessions.where((s) => s.id == _currentSessionId).firstOrNull;
  }

  Future<AgentConfigStore> _ensureLocalConfigStore() async {
    final store = AgentStore(widget.app.storage.root.path);
    await store.initialize();
    return AgentConfigStore(
      store,
      readSecret: widget.app.storage.secret,
    );
  }

  @override
  void initState() {
    super.initState();
    _ownsDio = widget.relayDio == null;
    _dio =
        widget.relayDio ??
        Dio(
          BaseOptions(
            connectTimeout: const Duration(seconds: 10),
            receiveTimeout: const Duration(seconds: 180),
          ),
        );
    _lastRelayMode = _isRelayMode;
    _syncPolicyControllers(_config);
    widget.app.addListener(_onAppChanged);
    _loadAll();
  }

  @override
  void dispose() {
    _streamSub?.cancel();
    _relayCancelToken?.cancel();
    widget.app.removeListener(_onAppChanged);
    _promptController.dispose();
    _baseUrlController.dispose();
    _modelController.dispose();
    _apiKeyController.dispose();
    _chatScrollController.dispose();
    if (_ownsDio) {
      _dio.close();
    }
    super.dispose();
  }

  void _onAppChanged() {
    if (!mounted) return;
    final currentRelayMode = _isRelayMode;
    if (_lastRelayMode != currentRelayMode) {
      _lastRelayMode = currentRelayMode;
      _loadAll();
    } else {
      setState(() {});
    }
  }

  Future<Options> _relayOptions({ResponseType? responseType}) async {
    final token = (await widget.app.storage.secret('relay_token')).trim();
    final accessKey =
        (await widget.app.storage.secret('relay_access_key')).trim();
    return Options(
      responseType: responseType,
      headers: {
        if (token.isNotEmpty) 'Authorization': 'Bearer $token',
        if (accessKey.isNotEmpty) 'X-Relay-Access-Key': accessKey,
      },
    );
  }

  String _relayUrl(String path) {
    final base = widget.app.settings.effectiveRelayBase.replaceAll(
      RegExp(r'/+$'),
      '',
    );
    return '$base$path';
  }

  ClassroomAgent _buildLocalAgent(AgentConfigStore configStore) {
    if (widget.localAgent != null) return widget.localAgent!;
    return ClassroomAgent(
      configStore: configStore,
      onPushAlert: (category, title, body, meta) async {
        await NotificationService().show(
          title: title,
          body: body,
          androidDetails: const AndroidNotificationDetails(
            'agent_alert_channel',
            '智能体通知',
            channelDescription: '内置智能体自动作答、课堂分析与异常告警推送',
            importance: Importance.high,
            priority: Priority.high,
          ),
        );
        if (mounted) {
          toast(context, '$title：$body', error: category == 'anomaly');
        }
      },
    );
  }

  /// 加载配置、密钥状态、会话、模板与定时任务
  Future<void> _loadAll() async {
    if (_loadError != null && mounted) {
      setState(() => _loadError = null);
    }
    try {
      late final AgentConfig config;
      var hasCustomKey = false;
      var hasDashscope = false;
      List<PromptTemplate> templates = PromptTemplate.builtins;
      List<AgentScheduledTask> schedules = const [];
      List<AgentSession> sessions = const [];

      if (_isRelayMode) {
        final opts = await _relayOptions();
        final cfgRes = await _dio.get(
          _relayUrl('/v1/agent/config'),
          options: opts,
        );
        final payload = _unwrapRelayPayload(cfgRes.data);
        final rawRes = payload is Map
            ? Map<String, dynamic>.from(payload)
            : const <String, dynamic>{};
        final cfgData = _extractMap(payload, 'config');
        config = AgentConfig.fromJson(cfgData);
        hasCustomKey =
            rawRes['hasApiKey'] == true || cfgData['hasApiKey'] == true;
        hasDashscope =
            rawRes['hasDashscopeKey'] == true ||
            cfgData['hasDashscopeKey'] == true;

        templates = await _safeRelayGetList(
          '/v1/agent/templates',
          'templates',
          PromptTemplate.fromJson,
          fallback: PromptTemplate.builtins,
        );
        schedules = await _safeRelayGetList(
          '/v1/agent/schedules',
          'schedules',
          AgentScheduledTask.fromJson,
          fallback: const [],
        );
        sessions = await _safeRelayGetList(
          '/v1/agent/sessions',
          'sessions',
          AgentSession.fromJson,
          fallback: const [],
        );
      } else {
        final store = await _ensureLocalConfigStore();
        config = await store.loadConfig();
        templates = await store.loadTemplates();
        schedules = await store.loadSchedules();
        sessions = await store.loadSessions();

        final primary =
            (await widget.app.storage.secret(
              AgentConfigStore.apiKeySecretName,
            )).trim();
        final fallback =
            (await widget.app.storage.secret(
              AgentConfigStore.fallbackDashscopeKeyName,
            )).trim();
        hasCustomKey = primary.isNotEmpty;
        hasDashscope = fallback.isNotEmpty;
      }

      if (!mounted) return;
      _syncPolicyControllers(config);
      setState(() {
        _config = config;
        _templates = templates;
        _schedules = schedules;
        _sessions = sessions;
        if (_currentSessionId == null && sessions.isNotEmpty) {
          _currentSessionId = sessions.first.id;
        } else if (_currentSessionId != null &&
            !sessions.any((s) => s.id == _currentSessionId)) {
          _currentSessionId = sessions.isNotEmpty ? sessions.first.id : null;
        }
        _hasCustomApiKey = hasCustomKey;
        _hasFallbackDashscopeKey = hasDashscope;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loadError = relayErrorText(e));
    }
  }

  dynamic _unwrapRelayPayload(dynamic data) {
    if (data is Map && data['success'] == true && data.containsKey('data')) {
      return data['data'];
    }
    return data;
  }

  Future<List<T>> _safeRelayGetList<T>(
    String path,
    String key,
    T Function(Map<String, dynamic>) fromJson, {
    required List<T> fallback,
  }) async {
    try {
      final opts = await _relayOptions();
      final res = await _dio.get(_relayUrl(path), options: opts);
      final payload = _unwrapRelayPayload(res.data);
      final raw = payload is Map
          ? (payload[key] ?? payload['items'])
          : payload;
      if (raw is! List) return fallback;
      return raw
          .whereType<Map>()
          .map((e) => fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return fallback;
    }
  }

  void _syncPolicyControllers(AgentConfig config) {
    _baseUrlController.text = config.baseUrl;
    _modelController.text = config.model;
  }

  Map<String, dynamic> _extractMap(dynamic data, String nestedKey) {
    final unwrapped = _unwrapRelayPayload(data);
    if (unwrapped is Map) {
      final map = Map<String, dynamic>.from(unwrapped);
      if (map[nestedKey] is Map) {
        return Map<String, dynamic>.from(map[nestedKey] as Map);
      }
      return map;
    }
    return const {};
  }

  void _scrollChatToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_chatScrollController.hasClients) return;
      _chatScrollController.animateTo(
        _chatScrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
      );
    });
  }

  /// 新建空白对话会话
  Future<void> _createNewSession() async {
    final id = 'session_${DateTime.now().microsecondsSinceEpoch}';
    final now = DateTime.now();
    final session = AgentSession(
      id: id,
      title: '新对话',
      createdAt: now,
      updatedAt: now,
      messages: const [],
    );
    if (!_isRelayMode) {
      final store = await _ensureLocalConfigStore();
      await store.saveSession(session);
    }
    if (!mounted) return;
    setState(() {
      _sessions = [session, ..._sessions];
      _currentSessionId = id;
      _view = _AgentView.chat;
    });
  }

  /// 删除对话会话
  Future<void> _deleteSession(String id) async {
    try {
      if (_isRelayMode) {
        final opts = await _relayOptions();
        try {
          await _dio.delete(_relayUrl('/v1/agent/sessions/$id'), options: opts);
        } catch (_) {}
      } else {
        final store = await _ensureLocalConfigStore();
        await store.deleteSession(id);
      }
      if (!mounted) return;
      setState(() {
        _sessions = _sessions.where((s) => s.id != id).toList();
        if (_currentSessionId == id) {
          _currentSessionId = _sessions.isNotEmpty ? _sessions.first.id : null;
        }
      });
    } catch (e) {
      if (mounted) toast(context, '删除会话失败：${relayErrorText(e)}', error: true);
    }
  }

  /// 选择本地附件
  Future<void> _pickAttachments() async {
    try {
      final List<AgentAttachment> picked;
      if (widget.pickAttachments != null) {
        picked = await widget.pickAttachments!();
      } else {
        final result = await FilePicker.platform.pickFiles(allowMultiple: true);
        if (result == null || result.files.isEmpty) return;
        picked = [];
        for (final f in result.files) {
          final path = f.path;
          if (path == null || path.isEmpty) continue;
          picked.add(await AgentAttachment.fromLocalFile(File(path)));
        }
      }
      if (!mounted || picked.isEmpty) return;
      setState(() {
        _pendingAttachments.addAll(picked);
      });
    } catch (e) {
      if (mounted) toast(context, '添加附件失败：${relayErrorText(e)}', error: true);
    }
  }

  /// 停止当前流式执行
  Future<void> _stopRunning() async {
    await _streamSub?.cancel();
    _streamSub = null;
    _relayCancelToken?.cancel('用户手动停止');
    _relayCancelToken = null;
    if (!mounted) return;
    setState(() {
      _running = false;
      if (_activeTurn != null) {
        _activeTurn!.statusText = '已停止';
      }
    });
  }

  /// 发送指令并流式可视化工具调用与 AI 回复
  Future<void> _runPrompt([String? preset]) async {
    final text = (preset ?? _promptController.text).trim();
    if (text.isEmpty || _running) return;

    var sessionId = _currentSessionId;
    if (sessionId == null || sessionId.isEmpty) {
      sessionId = 'session_${DateTime.now().microsecondsSinceEpoch}';
      final now = DateTime.now();
      final created = AgentSession(
        id: sessionId,
        title: text.length > 24 ? '${text.substring(0, 24)}…' : text,
        createdAt: now,
        updatedAt: now,
        messages: const [],
      );
      _sessions = [created, ..._sessions];
      _currentSessionId = sessionId;
    }

    final attachments = List<AgentAttachment>.from(_pendingAttachments);
    if (preset == null) {
      _promptController.clear();
    }
    setState(() {
      _pendingAttachments.clear();
      _running = true;
      _activeTurn = _ActiveTurn(prompt: text, attachments: attachments);
    });
    _scrollChatToBottom();

    try {
      if (_isRelayMode) {
        await _runRelayStream(text, sessionId, attachments);
      } else {
        await _runLocalStream(text, sessionId, attachments);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _activeTurn?.error = relayErrorText(e);
          _activeTurn?.statusText = '执行失败';
        });
        toast(context, '执行指令失败：${relayErrorText(e)}', error: true);
      }
    } finally {
      if (mounted) {
        setState(() => _running = false);
      }
    }
  }

  Future<void> _runLocalStream(
    String prompt,
    String sessionId,
    List<AgentAttachment> attachments,
  ) async {
    final store = await _ensureLocalConfigStore();
    final agent = _buildLocalAgent(store);
    final stream = agent.runPromptStream(
      prompt,
      sessionId: sessionId,
      attachments: attachments,
      trigger: 'chat',
    );
    final completer = Completer<void>();
    _streamSub = stream.listen(
      (event) {
        _applyStreamEvent(event, sessionId, prompt, attachments);
      },
      onError: (Object err) {
        if (mounted) {
          setState(() {
            _activeTurn?.error = '$err';
            _activeTurn?.statusText = '执行失败';
          });
        }
        if (!completer.isCompleted) completer.complete();
      },
      onDone: () {
        if (!completer.isCompleted) completer.complete();
      },
    );
    await completer.future;
    _streamSub = null;
    // 刷新本机会话列表以同步持久化后的最新消息
    final updatedSessions = await store.loadSessions();
    if (mounted && updatedSessions.isNotEmpty) {
      setState(() {
        _sessions = updatedSessions;
        _activeTurn = null;
      });
    }
  }

  Future<void> _runRelayStream(
    String prompt,
    String sessionId,
    List<AgentAttachment> attachments,
  ) async {
    final cancelToken = CancelToken();
    _relayCancelToken = cancelToken;
    final payload = {
      'prompt': prompt,
      'sessionId': sessionId,
      'trigger': 'chat',
      if (attachments.isNotEmpty)
        'attachments': attachments.map((a) => a.toJson()).toList(),
    };

    try {
      final opts = await _relayOptions(responseType: ResponseType.stream);
      final res = await _dio.post<ResponseBody>(
        _relayUrl('/v1/agent/run/stream'),
        data: payload,
        options: opts,
        cancelToken: cancelToken,
      );
      final contentType =
          res.headers.value(Headers.contentTypeHeader)?.toLowerCase() ?? '';
      if (res.statusCode == 200 &&
          contentType.contains('text/event-stream') &&
          res.data != null) {
        await for (final line
            in res.data!.stream
                .cast<List<int>>()
                .transform(utf8.decoder)
                .transform(const LineSplitter())) {
          final trimmed = line.trim();
          if (!trimmed.startsWith('data:')) continue;
          final rawJson = trimmed.substring(5).trim();
          if (rawJson.isEmpty || rawJson == '[DONE]') continue;
          try {
            final map = Map<String, dynamic>.from(jsonDecode(rawJson) as Map);
            _applyStreamEvent(
              _parseRelayStreamEvent(map),
              sessionId,
              prompt,
              attachments,
            );
          } catch (_) {}
        }
        _finalizeRelayTurn(sessionId, prompt, attachments);
        return;
      }
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) return;
      final code = e.response?.statusCode ?? 0;
      if (code != 404 && code != 405 && code != 501 && code != 0) {
        rethrow;
      }
    }

    // 回退非流式 POST /v1/agent/run
    final opts = await _relayOptions();
    final res = await _dio.post(
      _relayUrl('/v1/agent/run'),
      data: payload,
      options: opts,
      cancelToken: cancelToken,
    );
    final record = AgentRunRecord.fromJson(_extractMap(res.data, 'record'));
    for (final trace in record.traces) {
      _applyStreamEvent(
        AgentStreamEvent.toolEnd(
          toolName: trace.tool,
          toolArgs: trace.arguments,
          toolOk: trace.ok,
          toolOutput: trace.outputSummary,
          durationMs: trace.durationMs,
        ),
        sessionId,
        prompt,
        attachments,
      );
    }
    _applyStreamEvent(
      AgentStreamEvent.done(record: record, text: record.reply),
      sessionId,
      prompt,
      attachments,
    );
    _finalizeRelayTurn(sessionId, prompt, attachments);
  }

  AgentStreamEvent _parseRelayStreamEvent(Map<String, dynamic> map) {
    final type = (map['type'] ?? '').toString();
    return AgentStreamEvent(
      type: type,
      text: map['text']?.toString(),
      toolName: map['toolName']?.toString(),
      toolArgs: map['toolArgs'] is Map
          ? Map<String, dynamic>.from(map['toolArgs'] as Map)
          : null,
      toolOk: map['toolOk'] is bool ? map['toolOk'] as bool : null,
      toolOutput: map['toolOutput']?.toString(),
      durationMs: map['durationMs'] is int
          ? map['durationMs'] as int
          : int.tryParse('${map['durationMs'] ?? ''}'),
      record: map['record'] is Map
          ? AgentRunRecord.fromJson(
              Map<String, dynamic>.from(map['record'] as Map),
            )
          : null,
      error: map['error']?.toString(),
    );
  }

  void _applyStreamEvent(
    AgentStreamEvent event,
    String sessionId,
    String prompt,
    List<AgentAttachment> attachments,
  ) {
    if (!mounted || _activeTurn == null) return;
    setState(() {
      final turn = _activeTurn!;
      switch (event.type) {
        case AgentStreamEvent.typeStatus:
          turn.statusText = event.text ?? '处理中…';
          break;
        case AgentStreamEvent.typeThinking:
          turn.thinkingText += event.text ?? '';
          break;
        case AgentStreamEvent.typeToolStart:
          turn.statusText = '正在调用 ${event.toolName ?? ''}…';
          turn.steps.add(
            _LiveToolStep(
              toolName: event.toolName ?? 'tool',
              arguments: event.toolArgs ?? const {},
              startedAt: DateTime.now(),
            ),
          );
          break;
        case AgentStreamEvent.typeToolEnd:
          final name = event.toolName ?? 'tool';
          final idx = turn.steps.lastIndexWhere(
            (s) => s.toolName == name && s.running,
          );
          if (idx >= 0) {
            turn.steps[idx]
              ..running = false
              ..ok = event.toolOk ?? true
              ..output = event.toolOutput ?? ''
              ..durationMs = event.durationMs ?? 0;
          } else {
            turn.steps.add(
              _LiveToolStep(
                toolName: name,
                arguments: event.toolArgs ?? const {},
                startedAt: DateTime.now(),
                running: false,
                ok: event.toolOk ?? true,
                output: event.toolOutput ?? '',
                durationMs: event.durationMs ?? 0,
              ),
            );
          }
          break;
        case AgentStreamEvent.typeTextDelta:
          turn.replyText += event.text ?? '';
          break;
        case AgentStreamEvent.typeError:
          turn.error = event.error ?? '未知错误';
          turn.statusText = '执行失败';
          break;
        case AgentStreamEvent.typeDone:
          final rec = event.record;
          if (rec != null) {
            if (turn.replyText.isEmpty && rec.reply.isNotEmpty) {
              turn.replyText = rec.reply;
            }
            if (!rec.ok && (rec.error ?? '').isNotEmpty) {
              turn.error = rec.error;
            }
          } else if ((event.text ?? '').isNotEmpty && turn.replyText.isEmpty) {
            turn.replyText = event.text!;
          }
          turn.statusText = turn.error == null ? '完成' : '执行失败';
          break;
      }
    });
    _scrollChatToBottom();
  }

  void _finalizeRelayTurn(
    String sessionId,
    String prompt,
    List<AgentAttachment> attachments,
  ) {
    if (!mounted || _activeTurn == null) return;
    final turn = _activeTurn!;
    final now = DateTime.now();
    final traces = turn.steps
        .map(
          (s) => AgentToolTrace(
            tool: s.toolName,
            arguments: s.arguments,
            ok: s.ok,
            outputSummary: s.output,
            durationMs: s.durationMs,
          ),
        )
        .toList();
    final assistantText = turn.error != null && turn.replyText.isEmpty
        ? '执行失败：${turn.error}'
        : turn.replyText;
    setState(() {
      final idx = _sessions.indexWhere((s) => s.id == sessionId);
      final userMsg = AgentSessionMessage(
        role: 'user',
        text: prompt,
        attachments: attachments,
        createdAt: now,
      );
      final assistantMsg = AgentSessionMessage(
        role: 'assistant',
        text: assistantText,
        traces: traces,
        createdAt: now,
      );
      if (idx >= 0) {
        final existing = _sessions[idx];
        final updated = existing.copyWith(
          title: existing.messages.isEmpty && existing.title == '新对话'
              ? (prompt.length > 24 ? '${prompt.substring(0, 24)}…' : prompt)
              : existing.title,
          updatedAt: now,
          messages: [...existing.messages, userMsg, assistantMsg],
        );
        final next = List<AgentSession>.from(_sessions);
        next[idx] = updated;
        _sessions = next;
      }
      _activeTurn = null;
    });
  }

  /// 保存提示词模板
  Future<void> _saveTemplate(PromptTemplate template) async {
    try {
      if (_isRelayMode) {
        final opts = await _relayOptions();
        await _dio.post(
          _relayUrl('/v1/agent/templates'),
          data: template.toJson(),
          options: opts,
        );
      } else {
        final store = await _ensureLocalConfigStore();
        await store.saveTemplate(template);
      }
      await _loadAll();
      if (mounted) toast(context, '已保存模板「${template.name}」');
    } catch (e) {
      if (mounted) toast(context, '保存模板失败：${relayErrorText(e)}', error: true);
    }
  }

  /// 删除自定义模板
  Future<void> _deleteTemplate(PromptTemplate template) async {
    try {
      if (_isRelayMode) {
        final opts = await _relayOptions();
        await _dio.delete(
          _relayUrl('/v1/agent/templates/${template.id}'),
          options: opts,
        );
      } else {
        final store = await _ensureLocalConfigStore();
        await store.deleteTemplate(template.id);
      }
      await _loadAll();
      if (mounted) toast(context, '已删除模板「${template.name}」');
    } catch (e) {
      if (mounted) toast(context, '删除模板失败：${relayErrorText(e)}', error: true);
    }
  }

  /// 一键填入模板到对话输入框
  void _applyTemplateToChat(PromptTemplate template) {
    final now = DateFormat('yyyy-MM-dd').format(campusNow());
    final rendered = template.render({
      'course': widget.app.courses.isNotEmpty
          ? widget.app.courses.first.subject
          : '当前课程',
      'date': now,
      'sessionId': widget.app.courses.isNotEmpty
          ? widget.app.courses.first.id
          : '',
    });
    setState(() {
      _promptController.text = rendered;
      _view = _AgentView.chat;
    });
  }

  /// 保存或更新定时任务
  Future<void> _saveSchedule(AgentScheduledTask task) async {
    setState(() {
      final idx = _schedules.indexWhere((s) => s.id == task.id);
      if (idx >= 0) {
        final next = List<AgentScheduledTask>.from(_schedules);
        next[idx] = task;
        _schedules = next;
      } else {
        _schedules = [task, ..._schedules];
      }
    });
    try {
      if (_isRelayMode) {
        final opts = await _relayOptions();
        await _dio.post(
          _relayUrl('/v1/agent/schedules'),
          data: task.toJson(),
          options: opts,
        );
      } else {
        final store = await _ensureLocalConfigStore();
        await store.saveSchedule(task);
        await widget.app.agentScheduler?.reload();
      }
      await _loadAll();
      if (mounted) toast(context, '已保存定时任务「${task.name}」');
    } catch (e) {
      if (mounted) toast(context, '保存定时任务失败：${relayErrorText(e)}', error: true);
    }
  }

  /// 删除定时任务
  Future<void> _deleteSchedule(AgentScheduledTask task) async {
    try {
      if (_isRelayMode) {
        final opts = await _relayOptions();
        await _dio.delete(
          _relayUrl('/v1/agent/schedules/${task.id}'),
          options: opts,
        );
      } else {
        final store = await _ensureLocalConfigStore();
        await store.deleteSchedule(task.id);
        await widget.app.agentScheduler?.reload();
      }
      await _loadAll();
      if (mounted) toast(context, '已删除定时任务「${task.name}」');
    } catch (e) {
      if (mounted) toast(context, '删除定时任务失败：${relayErrorText(e)}', error: true);
    }
  }

  /// 立即运行指定定时任务
  Future<void> _runScheduleNow(AgentScheduledTask task) async {
    if (_runningScheduleId != null) return;
    setState(() => _runningScheduleId = task.id);
    try {
      if (_isRelayMode) {
        final opts = await _relayOptions();
        await _dio.post(
          _relayUrl('/v1/agent/schedules/${task.id}/run'),
          options: opts,
        );
      } else {
        await widget.app.agentScheduler?.runNow(task.id);
      }
      await _loadAll();
      if (mounted) toast(context, '已执行定时任务「${task.name}」');
    } catch (e) {
      if (mounted) toast(context, '执行定时任务失败：${relayErrorText(e)}', error: true);
    } finally {
      if (mounted) setState(() => _runningScheduleId = null);
    }
  }

  /// 保存模型与权限策略
  Future<void> _savePolicy({
    AgentConfig? overrideConfig,
    bool showSuccessToast = true,
  }) async {
    if (_savingPolicy) return;
    final baseUrl = _baseUrlController.text.trim();
    final model = _modelController.text.trim();
    final apiKey = _apiKeyController.text.trim();
    final nextConfig = (overrideConfig ?? _config).copyWith(
      baseUrl: baseUrl.isEmpty ? AgentConfig.defaultBaseUrl : baseUrl,
      model: model.isEmpty ? AgentConfig.defaultModel : model,
    );

    setState(() => _savingPolicy = true);
    try {
      if (_isRelayMode) {
        final opts = await _relayOptions();
        final payload = <String, dynamic>{
          ...nextConfig.toJson(),
          if (apiKey.isNotEmpty) 'apiKey': apiKey,
        };
        await _dio.put(
          _relayUrl('/v1/agent/config'),
          data: payload,
          options: opts,
        );
      } else {
        final store = await _ensureLocalConfigStore();
        await store.saveConfig(nextConfig);
        if (apiKey.isNotEmpty) {
          await widget.app.storage.setSecret(
            AgentConfigStore.apiKeySecretName,
            apiKey,
          );
          await store.saveApiKey(apiKey);
        }
      }

      if (!mounted) return;
      _apiKeyController.clear();
      setState(() {
        _config = nextConfig;
        if (apiKey.isNotEmpty) {
          _hasCustomApiKey = true;
        }
      });
      if (showSuccessToast) {
        toast(context, '智能体策略已保存');
      }
    } catch (e) {
      if (mounted) toast(context, '保存策略失败：${relayErrorText(e)}', error: true);
    } finally {
      if (mounted) setState(() => _savingPolicy = false);
    }
  }

  Future<void> _togglePolicySwitch(AgentConfig updated) async {
    setState(() => _config = updated);
    await _savePolicy(overrideConfig: updated, showSuccessToast: false);
  }

  Future<void> _showMobileSessionSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      '对话会话',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  FilledButton.icon(
                    onPressed: () {
                      Navigator.of(ctx).pop();
                      _createNewSession();
                    },
                    icon: const Icon(Icons.add, size: 16),
                    label: const Text('新建对话'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (_sessions.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: Text('暂无历史会话'),
                )
              else
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 280),
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: _sessions.length,
                    itemBuilder: (_, i) {
                      final s = _sessions[i];
                      final selected = s.id == _currentSessionId;
                      return ListTile(
                        dense: true,
                        selected: selected,
                        leading: const Icon(
                          Icons.chat_bubble_outline,
                          size: 18,
                        ),
                        title: Text(
                          s.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text('${s.messages.length} 条消息'),
                        trailing: IconButton(
                          tooltip: '删除会话',
                          icon: const Icon(Icons.delete_outline, size: 18),
                          onPressed: () {
                            Navigator.of(ctx).pop();
                            _deleteSession(s.id);
                          },
                        ),
                        onTap: () {
                          Navigator.of(ctx).pop();
                          setState(() {
                            _currentSessionId = s.id;
                            _view = _AgentView.chat;
                          });
                        },
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 820;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (wide) ...[
          SizedBox(
            width: 220,
            child: _SessionSidebar(
              isRelayMode: _isRelayMode,
              sessions: _sessions,
              currentSessionId: _currentSessionId,
              onNewSession: _createNewSession,
              onSelectSession: (id) => setState(() {
                _currentSessionId = id;
                _view = _AgentView.chat;
              }),
              onDeleteSession: _deleteSession,
            ),
          ),
          const SizedBox(width: 12),
        ],
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildTopToolbar(wide),
              if (_loadError != null) ...[
                const SizedBox(height: 8),
                _buildErrorBanner(),
              ],
              const SizedBox(height: 10),
              Expanded(child: _buildCurrentView()),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildTopToolbar(bool wide) {
    final p = context.palette;
    return ToolbarSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!wide)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: [
                  _RuntimeNodeBadge(isRelayMode: _isRelayMode),
                  const Spacer(),
                  OutlinedButton.icon(
                    onPressed: _showMobileSessionSheet,
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                    ),
                    icon: const Icon(Icons.forum_outlined, size: 15),
                    label: Text(
                      _currentSession?.title ?? '会话列表',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SegmentedButton<_AgentView>(
              showSelectedIcon: false,
              style: SegmentedButton.styleFrom(
                visualDensity: VisualDensity.compact,
                selectedBackgroundColor: p.accent.withValues(alpha: .16),
              ),
              segments: [
                ButtonSegment<_AgentView>(
                  value: _AgentView.chat,
                  icon: const Icon(Icons.terminal_outlined, size: 15),
                  label: Text(wide ? '对话工作台' : '对话'),
                ),
                ButtonSegment<_AgentView>(
                  value: _AgentView.templates,
                  icon: const Icon(Icons.description_outlined, size: 15),
                  label: Text(wide ? '提示词模板' : '模板'),
                ),
                ButtonSegment<_AgentView>(
                  value: _AgentView.schedules,
                  icon: const Icon(Icons.schedule_outlined, size: 15),
                  label: Text(wide ? '定时任务' : '定时'),
                ),
                ButtonSegment<_AgentView>(
                  value: _AgentView.policy,
                  icon: const Icon(Icons.tune_outlined, size: 15),
                  label: Text(wide ? '策略与模型' : '策略'),
                ),
              ],
              selected: {_view},
              onSelectionChanged: (sel) {
                if (sel.isNotEmpty) {
                  setState(() => _view = sel.first);
                }
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildErrorBanner() {
    final p = context.palette;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: p.errorColor.withValues(alpha: .08),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: p.errorColor.withValues(alpha: .35)),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline, size: 16, color: p.errorColor),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _loadError!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: p.errorColor),
            ),
          ),
          TextButton(onPressed: _loadAll, child: const Text('重试')),
        ],
      ),
    );
  }

  Widget _buildCurrentView() {
    return switch (_view) {
      _AgentView.chat => _buildChatView(),
      _AgentView.templates => _TemplatesView(
        templates: _templates,
        onApply: _applyTemplateToChat,
        onSave: _saveTemplate,
        onDelete: _deleteTemplate,
      ),
      _AgentView.schedules => _SchedulesView(
        schedules: _schedules,
        templates: _templates,
        runningTaskId: _runningScheduleId,
        onSave: _saveSchedule,
        onDelete: _deleteSchedule,
        onRunNow: _runScheduleNow,
      ),
      _AgentView.policy => _PolicyView(
        config: _config,
        baseUrlController: _baseUrlController,
        modelController: _modelController,
        apiKeyController: _apiKeyController,
        obscureApiKey: _obscureApiKey,
        hasCustomApiKey: _hasCustomApiKey,
        hasFallbackDashscopeKey: _hasFallbackDashscopeKey,
        saving: _savingPolicy,
        onToggleObscure: () =>
            setState(() => _obscureApiKey = !_obscureApiKey),
        onSave: () => _savePolicy(),
        onToggleSwitch: _togglePolicySwitch,
      ),
    };
  }

  Widget _buildChatView() {
    final p = context.palette;
    final messages = _currentSession?.messages ?? const <AgentSessionMessage>[];
    final hasTimeline = messages.isNotEmpty || _activeTurn != null;

    return Panel(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: hasTimeline
                ? ListView.separated(
                    controller: _chatScrollController,
                    itemCount: messages.length + (_activeTurn != null ? 1 : 0),
                    separatorBuilder: (_, __) => const SizedBox(height: 12),
                    itemBuilder: (_, index) {
                      if (index < messages.length) {
                        final msg = messages[index];
                        if (msg.role == 'user') {
                          return _UserMessageTile(
                            text: msg.text,
                            attachments: msg.attachments,
                          );
                        }
                        return _AssistantMessageTile(
                          text: msg.text,
                          traces: msg.traces,
                        );
                      }
                      return _ActiveTurnTile(turn: _activeTurn!);
                    },
                  )
                : Center(
                    child: SingleChildScrollView(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.smart_toy_outlined,
                              size: 36,
                              color: p.accent,
                            ),
                            const SizedBox(height: 10),
                            const Text(
                              '课堂智能体工作台',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              '支持多轮工具调用可视化、图片/文档附件分析、模板填充与定时转写',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12,
                                color: p.mutedText,
                              ),
                            ),
                            const SizedBox(height: 16),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              alignment: WrapAlignment.center,
                              children: _quickPrompts
                                  .map(
                                    (prompt) => ActionChip(
                                      label: Text(
                                        prompt,
                                        style: const TextStyle(fontSize: 12),
                                      ),
                                      onPressed: _running
                                          ? null
                                          : () => _runPrompt(prompt),
                                    ),
                                  )
                                  .toList(),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
          ),
          const SizedBox(height: 10),
          _buildComposer(),
        ],
      ),
    );
  }

  Widget _buildComposer() {
    final p = context.palette;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: p.canvas.withValues(alpha: .65),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: p.lineColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_pendingAttachments.isNotEmpty) ...[
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: _pendingAttachments
                  .map(
                    (att) => _AttachmentChip(
                      attachment: att,
                      onRemove: () => setState(() {
                        _pendingAttachments.removeWhere((a) => a.id == att.id);
                      }),
                    ),
                  )
                  .toList(),
            ),
            const SizedBox(height: 8),
          ],
          CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.enter, control: true):
                  () {
                    if (!_running) _runPrompt();
                  },
            },
            child: TextField(
              controller: _promptController,
              minLines: 1,
              maxLines: 5,
              enabled: !_running,
              textInputAction: TextInputAction.newline,
              decoration: const InputDecoration(
                hintText: '输入指令，支持 Ctrl+Enter 发送…',
                border: InputBorder.none,
                isDense: true,
                contentPadding: EdgeInsets.symmetric(vertical: 4),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _running ? null : _pickAttachments,
                      style: OutlinedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                      ),
                      icon: const Icon(Icons.attach_file, size: 15),
                      label: const Text('+ 附件', style: TextStyle(fontSize: 12)),
                    ),
                    PopupMenuButton<PromptTemplate>(
                      tooltip: '选择提示词模板',
                      enabled: !_running && _templates.isNotEmpty,
                      onSelected: _applyTemplateToChat,
                      itemBuilder: (_) => _templates
                          .map(
                            (tpl) => PopupMenuItem<PromptTemplate>(
                              value: tpl,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    tpl.name,
                                    style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  Text(
                                    tpl.category,
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: p.mutedText,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          )
                          .toList(),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: p.lineColor),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.auto_awesome_outlined, size: 15),
                            SizedBox(width: 4),
                            Text('模板', style: TextStyle(fontSize: 12)),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              if (_running)
                FilledButton.icon(
                  onPressed: _stopRunning,
                  style: FilledButton.styleFrom(
                    backgroundColor: p.errorColor,
                    visualDensity: VisualDensity.compact,
                  ),
                  icon: const Icon(Icons.stop, size: 15),
                  label: const Text('停止'),
                )
              else
                FilledButton.icon(
                  onPressed: () => _runPrompt(),
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                  ),
                  icon: const Icon(Icons.send, size: 15),
                  label: const Text('发送'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _RuntimeNodeBadge extends StatelessWidget {
  final bool isRelayMode;
  const _RuntimeNodeBadge({required this.isRelayMode});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final color = isRelayMode ? p.successColor : p.accent;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .12),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.circle, size: 7, color: color),
          const SizedBox(width: 5),
          Text(
            isRelayMode ? '运行于 Linux 中继' : '运行于本机',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

class _SessionSidebar extends StatelessWidget {
  final bool isRelayMode;
  final List<AgentSession> sessions;
  final String? currentSessionId;
  final VoidCallback onNewSession;
  final ValueChanged<String> onSelectSession;
  final ValueChanged<String> onDeleteSession;

  const _SessionSidebar({
    required this.isRelayMode,
    required this.sessions,
    required this.currentSessionId,
    required this.onNewSession,
    required this.onSelectSession,
    required this.onDeleteSession,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Panel(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _RuntimeNodeBadge(isRelayMode: isRelayMode),
          const SizedBox(height: 10),
          FilledButton.icon(
            onPressed: onNewSession,
            icon: const Icon(Icons.add, size: 16),
            label: const Text('新建对话'),
          ),
          const SizedBox(height: 12),
          Text(
            '历史会话 (${sessions.length})',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: p.mutedText,
            ),
          ),
          const SizedBox(height: 6),
          Expanded(
            child: sessions.isEmpty
                ? Center(
                    child: Text(
                      '暂无对话',
                      style: TextStyle(fontSize: 12, color: p.mutedText),
                    ),
                  )
                : ListView.separated(
                    itemCount: sessions.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 4),
                    itemBuilder: (_, i) {
                      final s = sessions[i];
                      final selected = s.id == currentSessionId;
                      return Material(
                        color: selected
                            ? p.accent.withValues(alpha: .14)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(6),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(6),
                          onTap: () => onSelectSession(s.id),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 7,
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        s.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: selected
                                              ? FontWeight.w600
                                              : FontWeight.normal,
                                        ),
                                      ),
                                      Text(
                                        '${s.messages.length} 条消息',
                                        style: TextStyle(
                                          fontSize: 10,
                                          color: p.mutedText,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                IconButton(
                                  tooltip: '删除会话',
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(
                                    minWidth: 24,
                                    minHeight: 24,
                                  ),
                                  icon: Icon(
                                    Icons.close,
                                    size: 14,
                                    color: p.mutedText,
                                  ),
                                  onPressed: () => onDeleteSession(s.id),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class _AttachmentChip extends StatelessWidget {
  final AgentAttachment attachment;
  final VoidCallback? onRemove;

  const _AttachmentChip({required this.attachment, this.onRemove});

  Uint8List? _decodeImage() {
    if (attachment.kind != AgentAttachment.kindImage ||
        (attachment.base64Data ?? '').isEmpty) {
      return null;
    }
    try {
      return base64Decode(attachment.base64Data!);
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final imgBytes = _decodeImage();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: p.panel,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: p.lineColor),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (imgBytes != null)
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: Image.memory(
                imgBytes,
                width: 24,
                height: 24,
                fit: BoxFit.cover,
              ),
            )
          else
            Icon(
              attachment.kind == AgentAttachment.kindAudio
                  ? Icons.audiotrack_outlined
                  : attachment.kind == AgentAttachment.kindVideo
                  ? Icons.videocam_outlined
                  : Icons.description_outlined,
              size: 16,
              color: p.accent,
            ),
          const SizedBox(width: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 140),
            child: Text(
              attachment.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12),
            ),
          ),
          if (onRemove != null) ...[
            const SizedBox(width: 4),
            InkWell(
              onTap: onRemove,
              child: Icon(Icons.close, size: 14, color: p.mutedText),
            ),
          ],
        ],
      ),
    );
  }
}

class _UserMessageTile extends StatelessWidget {
  final String text;
  final List<AgentAttachment> attachments;

  const _UserMessageTile({required this.text, this.attachments = const []});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Align(
      alignment: Alignment.centerRight,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 680),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: p.accent.withValues(alpha: .1),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: p.accent.withValues(alpha: .25)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (attachments.isNotEmpty) ...[
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: attachments
                      .map((a) => _AttachmentChip(attachment: a))
                      .toList(),
                ),
                if (text.isNotEmpty) const SizedBox(height: 8),
              ],
              if (text.isNotEmpty)
                SelectableText(text, style: const TextStyle(fontSize: 13)),
            ],
          ),
        ),
      ),
    );
  }
}

class _AssistantMessageTile extends StatelessWidget {
  final String text;
  final List<AgentToolTrace> traces;

  const _AssistantMessageTile({required this.text, this.traces = const []});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (traces.isNotEmpty) ...[
          for (final trace in traces) ...[
            _ToolStepTile(
              toolName: trace.tool,
              arguments: trace.arguments,
              running: false,
              ok: trace.ok,
              output: trace.outputSummary,
              durationMs: trace.durationMs,
            ),
            const SizedBox(height: 6),
          ],
        ],
        if (text.isNotEmpty)
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: p.canvas.withValues(alpha: .45),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: p.lineColor),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(Icons.smart_toy_outlined, size: 15, color: p.accent),
                    const SizedBox(width: 6),
                    Text(
                      '智能体',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: p.mutedText,
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      tooltip: '复制回复',
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.copy_outlined, size: 15),
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: text));
                        toast(context, '已复制回复');
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                GptMarkdown(text),
              ],
            ),
          ),
      ],
    );
  }
}

class _ActiveTurnTile extends StatelessWidget {
  final _ActiveTurn turn;
  const _ActiveTurnTile({required this.turn});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _UserMessageTile(text: turn.prompt, attachments: turn.attachments),
        const SizedBox(height: 10),
        Row(
          children: [
            const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                turn.statusText,
                style: TextStyle(fontSize: 12, color: p.mutedText),
              ),
            ),
          ],
        ),
        if (turn.thinkingText.isNotEmpty) ...[
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: p.canvas.withValues(alpha: .4),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              turn.thinkingText,
              style: TextStyle(fontSize: 12, color: p.mutedText),
            ),
          ),
        ],
        if (turn.steps.isNotEmpty) ...[
          const SizedBox(height: 8),
          for (final step in turn.steps) ...[
            _ToolStepTile(
              toolName: step.toolName,
              arguments: step.arguments,
              running: step.running,
              ok: step.ok,
              output: step.output,
              durationMs: step.durationMs,
            ),
            const SizedBox(height: 6),
          ],
        ],
        if (turn.replyText.isNotEmpty) ...[
          const SizedBox(height: 8),
          _AssistantMessageTile(text: turn.replyText),
        ],
        if (turn.error != null) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: p.errorColor.withValues(alpha: .08),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: p.errorColor.withValues(alpha: .35)),
            ),
            child: SelectableText(
              turn.error!,
              style: TextStyle(fontSize: 12, color: p.errorColor),
            ),
          ),
        ],
      ],
    );
  }
}

/// Codex 风格单条工具调用卡片（可点击展开 Arguments JSON 与 Output）
class _ToolStepTile extends StatefulWidget {
  final String toolName;
  final Map<String, dynamic> arguments;
  final bool running;
  final bool ok;
  final String output;
  final int durationMs;

  const _ToolStepTile({
    required this.toolName,
    required this.arguments,
    required this.running,
    required this.ok,
    required this.output,
    required this.durationMs,
  });

  @override
  State<_ToolStepTile> createState() => _ToolStepTileState();
}

class _ToolStepTileState extends State<_ToolStepTile> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final formattedArgs = const JsonEncoder.withIndent(
      '  ',
    ).convert(widget.arguments);
    return Container(
      decoration: BoxDecoration(
        color: p.panel,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: p.lineColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(6),
            onTap: () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(
                children: [
                  if (widget.running)
                    const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  else
                    Icon(
                      widget.ok
                          ? Icons.check_circle_outline
                          : Icons.error_outline,
                      size: 16,
                      color: widget.ok ? p.successColor : p.errorColor,
                    ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      widget.toolName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        fontFamily: 'monospace',
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Text(
                    widget.running ? '运行中…' : '${widget.durationMs}ms',
                    style: TextStyle(fontSize: 11, color: p.mutedText),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    _expanded ? Icons.expand_less : Icons.expand_more,
                    size: 16,
                    color: p.mutedText,
                  ),
                ],
              ),
            ),
          ),
          if (_expanded)
            Container(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(color: p.lineColor.withValues(alpha: .5)),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 8),
                  Text(
                    'Arguments',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: p.mutedText,
                    ),
                  ),
                  const SizedBox(height: 4),
                  SelectableText(
                    formattedArgs,
                    style: const TextStyle(
                      fontSize: 11,
                      fontFamily: 'monospace',
                    ),
                  ),
                  if (widget.output.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      'Output',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: p.mutedText,
                      ),
                    ),
                    const SizedBox(height: 4),
                    SelectableText(
                      widget.output,
                      style: const TextStyle(
                        fontSize: 11,
                        fontFamily: 'monospace',
                      ),
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// 提示词模板管理视图
class _TemplatesView extends StatelessWidget {
  final List<PromptTemplate> templates;
  final ValueChanged<PromptTemplate> onApply;
  final ValueChanged<PromptTemplate> onSave;
  final ValueChanged<PromptTemplate> onDelete;

  const _TemplatesView({
    required this.templates,
    required this.onApply,
    required this.onSave,
    required this.onDelete,
  });

  Future<void> _openEditor(
    BuildContext context, {
    PromptTemplate? existing,
  }) async {
    final result = await showDialog<PromptTemplate>(
      context: context,
      builder: (_) => _TemplateEditorDialog(existing: existing),
    );
    if (result != null) {
      onSave(result);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final ordered = [
      ...templates.where((t) => !t.isBuiltin),
      ...templates.where((t) => t.isBuiltin),
    ];
    return Panel(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '提示词模板（${ordered.length}）',
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              FilledButton.icon(
                onPressed: () => _openEditor(context),
                icon: const Icon(Icons.add, size: 16),
                label: const Text('新建模板'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Expanded(
            child: ListView.separated(
              itemCount: ordered.length,
              separatorBuilder: (_, __) => const SizedBox(height: 8),
              itemBuilder: (_, i) {
                final tpl = ordered[i];
                return Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: p.canvas.withValues(alpha: .45),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: p.lineColor),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            tpl.name,
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          _TagPill(label: tpl.category, color: p.accent),
                          if (tpl.isBuiltin)
                            _TagPill(label: '内置', color: p.mutedText),
                        ],
                      ),
                      if (tpl.description.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          tpl.description,
                          style: TextStyle(fontSize: 12, color: p.mutedText),
                        ),
                      ],
                      const SizedBox(height: 6),
                      Text(
                        tpl.content,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          FilledButton.tonalIcon(
                            onPressed: () => onApply(tpl),
                            icon: const Icon(Icons.send_outlined, size: 15),
                            label: const Text('填入对话'),
                          ),
                          OutlinedButton.icon(
                            onPressed: () =>
                                _openEditor(context, existing: tpl),
                            icon: const Icon(Icons.edit_outlined, size: 15),
                            label: Text(tpl.isBuiltin ? '另存修改' : '编辑'),
                          ),
                          if (!tpl.isBuiltin)
                            OutlinedButton.icon(
                              onPressed: () => onDelete(tpl),
                              icon: Icon(
                                Icons.delete_outline,
                                size: 15,
                                color: p.errorColor,
                              ),
                              label: Text(
                                '删除',
                                style: TextStyle(color: p.errorColor),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _TemplateEditorDialog extends StatefulWidget {
  final PromptTemplate? existing;
  const _TemplateEditorDialog({this.existing});

  @override
  State<_TemplateEditorDialog> createState() => _TemplateEditorDialogState();
}

class _TemplateEditorDialogState extends State<_TemplateEditorDialog> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _categoryCtrl;
  late final TextEditingController _descCtrl;
  late final TextEditingController _contentCtrl;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _nameCtrl = TextEditingController(
      text: e == null ? '' : (e.isBuiltin ? '${e.name}（自定义）' : e.name),
    );
    _categoryCtrl = TextEditingController(text: e?.category ?? '自定义');
    _descCtrl = TextEditingController(text: e?.description ?? '');
    _contentCtrl = TextEditingController(text: e?.content ?? '');
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _categoryCtrl.dispose();
    _descCtrl.dispose();
    _contentCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(
        widget.existing == null || widget.existing!.isBuiltin
            ? '新建提示词模板'
            : '编辑提示词模板',
      ),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _nameCtrl,
                decoration: const InputDecoration(
                  labelText: '模板名称',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _categoryCtrl,
                decoration: const InputDecoration(
                  labelText: '分类',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _descCtrl,
                decoration: const InputDecoration(
                  labelText: '简介',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _contentCtrl,
                minLines: 4,
                maxLines: 8,
                decoration: const InputDecoration(
                  labelText: '提示词内容（支持 {{course}} / {{date}} / {{sessionId}}）',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () {
            final name = _nameCtrl.text.trim();
            final content = _contentCtrl.text.trim();
            if (name.isEmpty || content.isEmpty) return;
            final e = widget.existing;
            final id = (e != null && !e.isBuiltin)
                ? e.id
                : 'tpl_${DateTime.now().microsecondsSinceEpoch}';
            Navigator.of(context).pop(
              PromptTemplate(
                id: id,
                name: name,
                category: _categoryCtrl.text.trim().isEmpty
                    ? '自定义'
                    : _categoryCtrl.text.trim(),
                description: _descCtrl.text.trim(),
                content: content,
                isBuiltin: false,
                updatedAt: DateTime.now(),
              ),
            );
          },
          child: const Text('保存模板'),
        ),
      ],
    );
  }
}

/// 定时任务管理视图（完整支持转文字 ASR 定时任务）
class _SchedulesView extends StatelessWidget {
  final List<AgentScheduledTask> schedules;
  final List<PromptTemplate> templates;
  final String? runningTaskId;
  final ValueChanged<AgentScheduledTask> onSave;
  final ValueChanged<AgentScheduledTask> onDelete;
  final ValueChanged<AgentScheduledTask> onRunNow;

  const _SchedulesView({
    required this.schedules,
    required this.templates,
    required this.runningTaskId,
    required this.onSave,
    required this.onDelete,
    required this.onRunNow,
  });

  Future<void> _openEditor(
    BuildContext context, {
    AgentScheduledTask? existing,
  }) async {
    final result = await showDialog<AgentScheduledTask>(
      context: context,
      builder: (_) => _ScheduleEditorDialog(
        existing: existing,
        templates: templates,
      ),
    );
    if (result != null) {
      onSave(result);
    }
  }

  String _kindLabel(String kind) {
    return switch (kind) {
      AgentScheduledTask.kindTranscribe => '转文字 (ASR)',
      AgentScheduledTask.kindAutoScan => '扫签到',
      _ => '智能体分析',
    };
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Panel(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '定时任务（${schedules.length}）',
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              FilledButton.icon(
                onPressed: () => _openEditor(context),
                icon: const Icon(Icons.add_alarm, size: 16),
                label: const Text('新建定时任务'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Expanded(
            child: schedules.isEmpty
                ? Center(
                    child: Text(
                      '暂无定时任务，点击右上角「新建定时任务」可配置定时转文字或巡检任务',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12, color: p.mutedText),
                    ),
                  )
                : ListView.separated(
                    itemCount: schedules.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (_, i) {
                      final task = schedules[i];
                      final isRunning = runningTaskId == task.id;
                      final kindColor =
                          task.kind == AgentScheduledTask.kindTranscribe
                          ? p.successColor
                          : p.accent;
                      return Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: p.canvas.withValues(alpha: .45),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: p.lineColor),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Wrap(
                                    spacing: 8,
                                    runSpacing: 4,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      Text(
                                        task.name,
                                        style: const TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      _TagPill(
                                        label: _kindLabel(task.kind),
                                        color: kindColor,
                                      ),
                                    ],
                                  ),
                                ),
                                Switch(
                                  value: task.enabled,
                                  onChanged: (v) =>
                                      onSave(task.copyWith(enabled: v)),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Wrap(
                              spacing: 12,
                              runSpacing: 4,
                              children: [
                                if (task.cronExpr.isNotEmpty)
                                  Text(
                                    'Cron: ${task.cronExpr}',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontFamily: 'monospace',
                                      color: p.mutedText,
                                    ),
                                  ),
                                if (task.runAt != null)
                                  Text(
                                    '预约: ${DateFormat('yyyy-MM-dd HH:mm').format(asCampusWall(task.runAt!))}',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: p.mutedText,
                                    ),
                                  ),
                                if (task.courseFilter.isNotEmpty)
                                  Text(
                                    '课程: ${task.courseFilter}',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: p.mutedText,
                                    ),
                                  ),
                                if (task.kind ==
                                    AgentScheduledTask.kindTranscribe)
                                  Text(
                                    '通道: ${task.channel}${task.autoSummarizeAfterTranscribe ? ' · 自动总结' : ''}',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: p.mutedText,
                                    ),
                                  ),
                              ],
                            ),
                            if ((task.lastSummary ?? '').isNotEmpty) ...[
                              const SizedBox(height: 6),
                              Text(
                                '上次执行 (${task.lastStatus ?? '-'}): ${task.lastSummary}',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: task.lastStatus == 'error'
                                      ? p.errorColor
                                      : p.mutedText,
                                ),
                              ),
                            ],
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              children: [
                                FilledButton.tonalIcon(
                                  onPressed: isRunning
                                      ? null
                                      : () => onRunNow(task),
                                  icon: isRunning
                                      ? const SizedBox(
                                          width: 14,
                                          height: 14,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : const Icon(Icons.play_arrow, size: 16),
                                  label: const Text('立即运行'),
                                ),
                                OutlinedButton.icon(
                                  onPressed: () =>
                                      _openEditor(context, existing: task),
                                  icon: const Icon(
                                    Icons.edit_outlined,
                                    size: 15,
                                  ),
                                  label: const Text('编辑'),
                                ),
                                OutlinedButton.icon(
                                  onPressed: () => onDelete(task),
                                  icon: Icon(
                                    Icons.delete_outline,
                                    size: 15,
                                    color: p.errorColor,
                                  ),
                                  label: Text(
                                    '删除',
                                    style: TextStyle(color: p.errorColor),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

enum _ScheduleTimingMode { daily, weekly, oneShot, customCron }

class _ScheduleEditorDialog extends StatefulWidget {
  final AgentScheduledTask? existing;
  final List<PromptTemplate> templates;

  const _ScheduleEditorDialog({this.existing, required this.templates});

  @override
  State<_ScheduleEditorDialog> createState() => _ScheduleEditorDialogState();
}

class _ScheduleEditorDialogState extends State<_ScheduleEditorDialog> {
  static final _validator = AgentTaskScheduler(
    configStore: AgentConfigStore(AgentStore('')),
    agent: ClassroomAgent(configStore: AgentConfigStore(AgentStore(''))),
  );

  late final TextEditingController _nameCtrl;
  late final TextEditingController _courseFilterCtrl;
  late final TextEditingController _sessionIdCtrl;
  late final TextEditingController _cronCtrl;
  late final TextEditingController _promptCtrl;

  String _kind = AgentScheduledTask.kindTranscribe;
  _ScheduleTimingMode _timingMode = _ScheduleTimingMode.daily;
  TimeOfDay _time = const TimeOfDay(hour: 21, minute: 0);
  final Set<int> _weekdays = {1, 3, 5};
  DateTime _oneShotAt = campusNow().add(const Duration(hours: 1));
  String _channel = 'auto';
  bool _autoSummarize = true;
  String? _templateId;
  bool _notifyOnComplete = true;
  String? _cronError;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _nameCtrl = TextEditingController(text: e?.name ?? '');
    _courseFilterCtrl = TextEditingController(text: e?.courseFilter ?? '');
    _sessionIdCtrl = TextEditingController(text: e?.sessionId ?? '');
    _cronCtrl = TextEditingController(
      text: e?.cronExpr.isNotEmpty == true ? e!.cronExpr : '0 21 * * *',
    );
    _promptCtrl = TextEditingController(text: e?.prompt ?? '');

    if (e != null) {
      _kind = e.kind;
      _channel = e.channel;
      _autoSummarize = e.autoSummarizeAfterTranscribe;
      _templateId = e.templateId;
      _notifyOnComplete = e.notifyOnComplete;
      if (e.runAt != null) {
        _timingMode = _ScheduleTimingMode.oneShot;
        _oneShotAt = asCampusWall(e.runAt!);
      } else if (e.cronExpr.isNotEmpty) {
        _timingMode = _ScheduleTimingMode.customCron;
      }
    } else if (widget.templates.isNotEmpty) {
      _templateId = widget.templates.first.id;
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _courseFilterCtrl.dispose();
    _sessionIdCtrl.dispose();
    _cronCtrl.dispose();
    _promptCtrl.dispose();
    super.dispose();
  }

  String _buildCronExpr() {
    return switch (_timingMode) {
      _ScheduleTimingMode.daily => '${_time.minute} ${_time.hour} * * *',
      _ScheduleTimingMode.weekly =>
        '${_time.minute} ${_time.hour} * * ${(_weekdays.toList()..sort()).join(',')}',
      _ScheduleTimingMode.oneShot => '',
      _ScheduleTimingMode.customCron => _cronCtrl.text.trim(),
    };
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(context: context, initialTime: _time);
    if (picked != null) {
      setState(() => _time = picked);
    }
  }

  Future<void> _pickOneShotDateTime() async {
    final date = await showDatePicker(
      context: context,
      initialDate: _oneShotAt,
      firstDate: campusToday(),
      lastDate: campusNow().add(const Duration(days: 365)),
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_oneShotAt),
    );
    if (time == null || !mounted) return;
    setState(() {
      _oneShotAt = DateTime(
        date.year,
        date.month,
        date.day,
        time.hour,
        time.minute,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final cronPreview = _buildCronExpr();
    return AlertDialog(
      title: Text(widget.existing == null ? '新建定时任务' : '编辑定时任务'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _nameCtrl,
                decoration: const InputDecoration(
                  labelText: '任务名称',
                  hintText: '例如：信号与系统晚间自动转写',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                initialValue: _kind,
                decoration: const InputDecoration(
                  labelText: '任务类型',
                  border: OutlineInputBorder(),
                ),
                items: const [
                  DropdownMenuItem(
                    value: AgentScheduledTask.kindTranscribe,
                    child: Text('定时转文字 (ASR)'),
                  ),
                  DropdownMenuItem(
                    value: AgentScheduledTask.kindAgentPrompt,
                    child: Text('定时 Agent 任务'),
                  ),
                  DropdownMenuItem(
                    value: AgentScheduledTask.kindAutoScan,
                    child: Text('定时扫签到'),
                  ),
                ],
                onChanged: (v) {
                  if (v != null) setState(() => _kind = v);
                },
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<_ScheduleTimingMode>(
                initialValue: _timingMode,
                decoration: const InputDecoration(
                  labelText: '调度方式',
                  border: OutlineInputBorder(),
                ),
                items: const [
                  DropdownMenuItem(
                    value: _ScheduleTimingMode.daily,
                    child: Text('每天定时'),
                  ),
                  DropdownMenuItem(
                    value: _ScheduleTimingMode.weekly,
                    child: Text('每周上课日'),
                  ),
                  DropdownMenuItem(
                    value: _ScheduleTimingMode.oneShot,
                    child: Text('单次预约'),
                  ),
                  DropdownMenuItem(
                    value: _ScheduleTimingMode.customCron,
                    child: Text('自定义 Cron 表达式'),
                  ),
                ],
                onChanged: (v) {
                  if (v != null) setState(() => _timingMode = v);
                },
              ),
              const SizedBox(height: 10),
              if (_timingMode == _ScheduleTimingMode.daily ||
                  _timingMode == _ScheduleTimingMode.weekly)
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '触发时间：${_time.format(context)}（Cron: $cronPreview）',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                    TextButton(
                      onPressed: _pickTime,
                      child: const Text('选择时间'),
                    ),
                  ],
                ),
              if (_timingMode == _ScheduleTimingMode.weekly)
                Wrap(
                  spacing: 4,
                  children: [
                    for (final entry in const [
                      (1, '周一'),
                      (2, '周二'),
                      (3, '周三'),
                      (4, '周四'),
                      (5, '周五'),
                      (6, '周六'),
                      (7, '周日'),
                    ])
                      FilterChip(
                        label: Text(
                          entry.$2,
                          style: const TextStyle(fontSize: 11),
                        ),
                        selected: _weekdays.contains(entry.$1),
                        onSelected: (sel) {
                          setState(() {
                            if (sel) {
                              _weekdays.add(entry.$1);
                            } else if (_weekdays.length > 1) {
                              _weekdays.remove(entry.$1);
                            }
                          });
                        },
                      ),
                  ],
                ),
              if (_timingMode == _ScheduleTimingMode.oneShot)
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '预约时间：${DateFormat('yyyy-MM-dd HH:mm').format(_oneShotAt)}',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                    TextButton(
                      onPressed: _pickOneShotDateTime,
                      child: const Text('选择日期时间'),
                    ),
                  ],
                ),
              if (_timingMode == _ScheduleTimingMode.customCron) ...[
                TextField(
                  controller: _cronCtrl,
                  onChanged: (v) {
                    setState(() {
                      _cronError = _validator.validateCron(v)
                          ? null
                          : '请输入合法的 5 字段 Cron（如 0 21 * * 1-5）';
                    });
                  },
                  decoration: InputDecoration(
                    labelText: 'Cron 表达式（分 时 日 月 周）',
                    errorText: _cronError,
                    border: const OutlineInputBorder(),
                  ),
                ),
              ],
              if (_kind == AgentScheduledTask.kindTranscribe) ...[
                const SizedBox(height: 10),
                TextField(
                  controller: _courseFilterCtrl,
                  decoration: const InputDecoration(
                    labelText: '课程名关键词（可选）',
                    hintText: '如：信号与系统',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _sessionIdCtrl,
                  decoration: const InputDecoration(
                    labelText: '指定课次 ID（可选，优先于关键词）',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  initialValue: _channel,
                  decoration: const InputDecoration(
                    labelText: '转写音频通道',
                    border: OutlineInputBorder(),
                  ),
                  items: const [
                    DropdownMenuItem(value: 'auto', child: Text('auto（自动选择）')),
                    DropdownMenuItem(value: 'ppt', child: Text('ppt（PPT/屏幕）')),
                    DropdownMenuItem(
                      value: 'teacher',
                      child: Text('teacher（教师画面）'),
                    ),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => _channel = v);
                  },
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    '转文字完成后自动按模板生成课堂总结',
                    style: TextStyle(fontSize: 13),
                  ),
                  value: _autoSummarize,
                  onChanged: (v) => setState(() => _autoSummarize = v),
                ),
                if (_autoSummarize && widget.templates.isNotEmpty)
                  DropdownButtonFormField<String>(
                    initialValue: widget.templates.any((t) => t.id == _templateId)
                        ? _templateId
                        : widget.templates.first.id,
                    decoration: const InputDecoration(
                      labelText: '总结提示词模板',
                      border: OutlineInputBorder(),
                    ),
                    items: widget.templates
                        .map(
                          (t) => DropdownMenuItem(
                            value: t.id,
                            child: Text(t.name),
                          ),
                        )
                        .toList(),
                    onChanged: (v) => setState(() => _templateId = v),
                  ),
              ],
              if (_kind == AgentScheduledTask.kindAgentPrompt) ...[
                const SizedBox(height: 10),
                TextField(
                  controller: _promptCtrl,
                  minLines: 2,
                  maxLines: 5,
                  decoration: const InputDecoration(
                    labelText: '定时执行提示词',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  '完成后推送通知',
                  style: TextStyle(fontSize: 13),
                ),
                value: _notifyOnComplete,
                onChanged: (v) => setState(() => _notifyOnComplete = v),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () {
            final name = _nameCtrl.text.trim();
            if (name.isEmpty) return;
            final cronExpr = _buildCronExpr();
            if (_timingMode == _ScheduleTimingMode.customCron &&
                !_validator.validateCron(cronExpr)) {
              setState(() => _cronError = '请输入合法的 5 字段 Cron');
              return;
            }
            final task = AgentScheduledTask(
              id: widget.existing?.id ??
                  'sched_${DateTime.now().microsecondsSinceEpoch}',
              name: name,
              kind: _kind,
              cronExpr: cronExpr,
              runAt: _timingMode == _ScheduleTimingMode.oneShot
                  ? _oneShotAt
                  : null,
              enabled: widget.existing?.enabled ?? true,
              courseFilter: _courseFilterCtrl.text.trim(),
              sessionId: _sessionIdCtrl.text.trim().isEmpty
                  ? null
                  : _sessionIdCtrl.text.trim(),
              channel: _channel,
              templateId: _autoSummarize ? _templateId : null,
              prompt: _promptCtrl.text.trim(),
              autoSummarizeAfterTranscribe: _autoSummarize,
              notifyOnComplete: _notifyOnComplete,
              lastRunAt: widget.existing?.lastRunAt,
              lastStatus: widget.existing?.lastStatus,
              lastSummary: widget.existing?.lastSummary,
            );
            Navigator.of(context).pop(task);
          },
          child: const Text('保存任务'),
        ),
      ],
    );
  }
}

/// 策略与模型配置视图
class _PolicyView extends StatelessWidget {
  final AgentConfig config;
  final TextEditingController baseUrlController;
  final TextEditingController modelController;
  final TextEditingController apiKeyController;
  final bool obscureApiKey;
  final bool hasCustomApiKey;
  final bool hasFallbackDashscopeKey;
  final bool saving;
  final VoidCallback onToggleObscure;
  final VoidCallback onSave;
  final ValueChanged<AgentConfig> onToggleSwitch;

  const _PolicyView({
    required this.config,
    required this.baseUrlController,
    required this.modelController,
    required this.apiKeyController,
    required this.obscureApiKey,
    required this.hasCustomApiKey,
    required this.hasFallbackDashscopeKey,
    required this.saving,
    required this.onToggleObscure,
    required this.onSave,
    required this.onToggleSwitch,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final keyHint = hasCustomApiKey
        ? '已配置独立 Agent API Key（留空保持不变）'
        : hasFallbackDashscopeKey
        ? '未配置独立 Key，当前复用 DashScope API Key'
        : '留空将自动复用「设置」中的 DashScope API Key';

    return Panel(
      padding: const EdgeInsets.all(14),
      child: ListView(
        children: [
          const Text(
            '模型与自动化权限策略',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: baseUrlController,
            decoration: const InputDecoration(
              labelText: 'Base URL',
              hintText: AgentConfig.defaultBaseUrl,
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: modelController,
            decoration: const InputDecoration(
              labelText: 'Model',
              hintText: AgentConfig.defaultModel,
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: apiKeyController,
            obscureText: obscureApiKey,
            decoration: InputDecoration(
              labelText: 'API Key',
              hintText: keyHint,
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                tooltip: obscureApiKey ? '显示密钥' : '隐藏密钥',
                onPressed: onToggleObscure,
                icon: Icon(
                  obscureApiKey
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('启用内置智能体总开关'),
            subtitle: Text(
              '关闭后将停止响应对话指令及自动化回调',
              style: TextStyle(fontSize: 12, color: p.mutedText),
            ),
            value: config.enabled,
            onChanged: (v) => onToggleSwitch(config.copyWith(enabled: v)),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('允许自动提交随堂练习/课堂答题'),
            value: config.autoAnswerSubmit,
            onChanged: (v) =>
                onToggleSwitch(config.copyWith(autoAnswerSubmit: v)),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('允许自动执行课堂签到（含二维码/定位/口令）'),
            value: config.autoSignSubmit,
            onChanged: (v) => onToggleSwitch(config.copyWith(autoSignSubmit: v)),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('允许课后自动生成并保存课堂总结'),
            value: config.autoAnalyzeOnEnd,
            onChanged: (v) =>
                onToggleSwitch(config.copyWith(autoAnalyzeOnEnd: v)),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('允许发生异常时自动推送提醒'),
            value: config.pushAnomalies,
            onChanged: (v) => onToggleSwitch(config.copyWith(pushAnomalies: v)),
          ),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton.icon(
              onPressed: saving ? null : onSave,
              icon: saving
                  ? const SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.save_outlined, size: 16),
              label: Text(saving ? '保存中...' : '保存策略'),
            ),
          ),
        ],
      ),
    );
  }
}

class _TagPill extends StatelessWidget {
  final String label;
  final Color color;

  const _TagPill({required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .12),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}

/// 中继请求失败时取出中继返回的中文原因，而不是 Dio 的英文异常原文
String relayErrorText(Object e) {
  if (e is! DioException) return '$e';
  var data = e.response?.data;
  if (data is String) {
    try {
      data = jsonDecode(data);
    } catch (_) {}
  }
  if (data is Map && '${data['message'] ?? ''}'.isNotEmpty) {
    return '${data['message']}';
  }
  final code = e.response?.statusCode;
  return switch (e.type) {
    DioExceptionType.connectionTimeout ||
    DioExceptionType.receiveTimeout ||
    DioExceptionType.sendTimeout => '连接中继超时',
    DioExceptionType.connectionError => '无法连接中继',
    _ => code == null ? '中继请求失败' : '中继返回 HTTP $code',
  };
}
