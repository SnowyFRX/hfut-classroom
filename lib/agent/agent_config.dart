import 'dart:io';
import 'dart:math';

import '../cli/store.dart';
import 'agent_models.dart';

export 'agent_models.dart';

/// Agent 核心运行配置（100% 纯 Dart，供客户端、CLI、中继共用）
class AgentConfig {
  static const String defaultBaseUrl =
      'https://dashscope.aliyuncs.com/compatible-mode/v1';
  static const String defaultModel = 'qwen-plus';
  static const int defaultMaxSteps = 8;

  final bool enabled;
  final String baseUrl;
  final String model;
  final bool autoAnswerSubmit;
  final bool autoSignSubmit;
  final bool autoAnalyzeOnEnd;
  final bool pushAnomalies;
  final int maxSteps;

  const AgentConfig({
    this.enabled = true,
    this.baseUrl = defaultBaseUrl,
    this.model = defaultModel,
    this.autoAnswerSubmit = false,
    this.autoSignSubmit = true,
    this.autoAnalyzeOnEnd = true,
    this.pushAnomalies = true,
    int maxSteps = defaultMaxSteps,
  }) : maxSteps = maxSteps < 1 ? 1 : (maxSteps > 16 ? 16 : maxSteps);

  AgentConfig copyWith({
    bool? enabled,
    String? baseUrl,
    String? model,
    bool? autoAnswerSubmit,
    bool? autoSignSubmit,
    bool? autoAnalyzeOnEnd,
    bool? pushAnomalies,
    int? maxSteps,
  }) {
    return AgentConfig(
      enabled: enabled ?? this.enabled,
      baseUrl: baseUrl ?? this.baseUrl,
      model: model ?? this.model,
      autoAnswerSubmit: autoAnswerSubmit ?? this.autoAnswerSubmit,
      autoSignSubmit: autoSignSubmit ?? this.autoSignSubmit,
      autoAnalyzeOnEnd: autoAnalyzeOnEnd ?? this.autoAnalyzeOnEnd,
      pushAnomalies: pushAnomalies ?? this.pushAnomalies,
      maxSteps: maxSteps ?? this.maxSteps,
    );
  }

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'baseUrl': baseUrl,
        'model': model,
        'autoAnswerSubmit': autoAnswerSubmit,
        'autoSignSubmit': autoSignSubmit,
        'autoAnalyzeOnEnd': autoAnalyzeOnEnd,
        'pushAnomalies': pushAnomalies,
        'maxSteps': maxSteps,
      };

  factory AgentConfig.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const AgentConfig();
    final rawBaseUrl = (json['baseUrl'] ?? '').toString().trim();
    final rawModel = (json['model'] ?? '').toString().trim();
    final rawSteps = json['maxSteps'];
    final parsedSteps = rawSteps is int
        ? rawSteps
        : int.tryParse(rawSteps?.toString() ?? '') ?? defaultMaxSteps;
    return AgentConfig(
      enabled: json['enabled'] is bool ? json['enabled'] as bool : true,
      baseUrl: rawBaseUrl.isEmpty ? defaultBaseUrl : rawBaseUrl,
      model: rawModel.isEmpty ? defaultModel : rawModel,
      autoAnswerSubmit: json['autoAnswerSubmit'] is bool
          ? json['autoAnswerSubmit'] as bool
          : false,
      autoSignSubmit: json['autoSignSubmit'] is bool
          ? json['autoSignSubmit'] as bool
          : true,
      autoAnalyzeOnEnd: json['autoAnalyzeOnEnd'] is bool
          ? json['autoAnalyzeOnEnd'] as bool
          : true,
      pushAnomalies: json['pushAnomalies'] is bool
          ? json['pushAnomalies'] as bool
          : true,
      maxSteps: parsedSteps.clamp(1, 16),
    );
  }
}

/// Agent 配置与运行记录存储（复用 AgentStore 并兼容 systemd-creds）
class AgentConfigStore {
  static const String configFile = 'agent-config.json';
  static const String runsFile = 'agent-runs.json';
  static const String templatesFile = 'agent-templates.json';
  static const String sessionsFile = 'agent-sessions.json';
  static const String schedulesFile = 'agent-schedules.json';
  static const String apiKeySecretName = 'agent_api_key';
  static const String fallbackDashscopeKeyName = 'dashscope_key';
  static const int maxRunHistory = 50;
  static const int maxSessions = 30;

  final AgentStore store;
  final Future<String> Function(String key) _readSecret;
  final Map<String, String> _environment;

  AgentConfigStore(
    this.store, {
    Future<String> Function(String key)? readSecret,
    Map<String, String>? environment,
  })  : _readSecret = readSecret ?? store.secret,
        _environment = environment ?? Platform.environment;

  Future<AgentConfig> loadConfig() async {
    final raw = await store.read(configFile);
    if (raw is Map) {
      return AgentConfig.fromJson(Map<String, dynamic>.from(raw));
    }
    return const AgentConfig();
  }

  Future<void> saveConfig(AgentConfig config) async {
    await store.locked('agent-config', () async {
      await store.write(configFile, config.toJson());
    });
  }

  /// 读取大模型 API Key：优先 `agent_api_key`，为空或不可用回退 `dashscope_key`，最后回退环境变量
  Future<String> readApiKey() async {
    for (final secretName in [apiKeySecretName, fallbackDashscopeKeyName]) {
      try {
        final value = (await _readSecret(secretName)).trim();
        if (value.isNotEmpty) return value;
      } catch (_) {
        // 本机系统凭据库不可用（如 headless Linux 无 D-Bus/secret-tool）时继续回退
      }
    }
    final envAgentKey =
        (_environment['HFUT_AGENT_API_KEY'] ?? '').trim();
    if (envAgentKey.isNotEmpty) return envAgentKey;
    return (_environment['DASHSCOPE_API_KEY'] ?? '').trim();
  }

  Future<void> saveApiKey(String apiKey) async {
    await store.setSecret(apiKeySecretName, apiKey.trim());
  }

  Future<List<AgentRunRecord>> loadRuns({int limit = maxRunHistory}) async {
    final raw = await store.read(runsFile);
    final list = raw is Map ? raw['runs'] : raw;
    if (list is! List) return const [];
    final records = list
        .whereType<Map>()
        .map((e) => AgentRunRecord.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    final safeLimit = max(1, min(limit, maxRunHistory));
    return records.take(safeLimit).toList();
  }

  Future<void> appendRun(AgentRunRecord record) async {
    await store.locked('agent-runs', () async {
      final existing = await loadRuns(limit: maxRunHistory);
      final updated = [record, ...existing].take(maxRunHistory).toList();
      await store.write(runsFile, {
        'runs': updated.map((r) => r.toJson()).toList(),
      });
    });
  }

  /// 读取提示词模板（合并内置模板与自定义/覆盖模板）
  Future<List<PromptTemplate>> loadTemplates() async {
    final raw = await store.read(templatesFile);
    final list = raw is Map ? raw['templates'] : raw;
    final customMap = <String, PromptTemplate>{};
    if (list is List) {
      for (final item in list.whereType<Map>()) {
        final tpl = PromptTemplate.fromJson(Map<String, dynamic>.from(item));
        if (tpl.id.isNotEmpty) {
          customMap[tpl.id] = tpl;
        }
      }
    }

    final result = <PromptTemplate>[];
    for (final builtin in PromptTemplate.builtins) {
      result.add(customMap.remove(builtin.id) ?? builtin);
    }
    result.addAll(customMap.values);
    return result;
  }

  /// 保存或更新提示词模板
  Future<void> saveTemplate(PromptTemplate template) async {
    await store.locked('agent-templates', () async {
      final raw = await store.read(templatesFile);
      final list = raw is Map ? raw['templates'] : raw;
      final stored = <PromptTemplate>[];
      if (list is List) {
        for (final item in list.whereType<Map>()) {
          final tpl = PromptTemplate.fromJson(Map<String, dynamic>.from(item));
          if (tpl.id.isNotEmpty && tpl.id != template.id) {
            stored.add(tpl);
          }
        }
      }
      stored.add(template);
      await store.write(templatesFile, {
        'templates': stored.map((t) => t.toJson()).toList(),
      });
    });
  }

  /// 删除自定义模板（若为内置模板被覆盖，则恢复为默认内置模板）
  Future<void> deleteTemplate(String id) async {
    await store.locked('agent-templates', () async {
      final raw = await store.read(templatesFile);
      final list = raw is Map ? raw['templates'] : raw;
      if (list is! List) return;
      final kept = list
          .whereType<Map>()
          .map((e) => PromptTemplate.fromJson(Map<String, dynamic>.from(e)))
          .where((t) => t.id.isNotEmpty && t.id != id)
          .toList();
      await store.write(templatesFile, {
        'templates': kept.map((t) => t.toJson()).toList(),
      });
    });
  }

  /// 读取多会话列表（按更新时间倒序，最多保留最近 30 个）
  Future<List<AgentSession>> loadSessions({int limit = maxSessions}) async {
    final raw = await store.read(sessionsFile);
    final list = raw is Map ? raw['sessions'] : raw;
    if (list is! List) return const [];
    final sessions = list
        .whereType<Map>()
        .map((e) => AgentSession.fromJson(Map<String, dynamic>.from(e)))
        .where((s) => s.id.isNotEmpty)
        .toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    final safeLimit = max(1, min(limit, maxSessions));
    return sessions.take(safeLimit).toList();
  }

  Future<AgentSession?> getSession(String id) async {
    final sessions = await loadSessions(limit: maxSessions);
    for (final s in sessions) {
      if (s.id == id) return s;
    }
    return null;
  }

  Future<void> saveSession(AgentSession session) async {
    await store.locked('agent-sessions', () async {
      final existing = await loadSessions(limit: maxSessions);
      final updated = [
        session,
        ...existing.where((s) => s.id != session.id),
      ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      await store.write(sessionsFile, {
        'sessions': updated.take(maxSessions).map((s) => s.toJson()).toList(),
      });
    });
  }

  Future<void> deleteSession(String id) async {
    await store.locked('agent-sessions', () async {
      final existing = await loadSessions(limit: maxSessions);
      final kept = existing.where((s) => s.id != id).toList();
      await store.write(sessionsFile, {
        'sessions': kept.map((s) => s.toJson()).toList(),
      });
    });
  }

  /// 追加一轮对话到指定会话（不存在则自动创建并以首条消息前 20 字命名）
  Future<AgentSession> appendSessionTurn({
    String? sessionId,
    required AgentSessionMessage userMessage,
    required AgentSessionMessage assistantMessage,
  }) async {
    late AgentSession saved;
    await store.locked('agent-sessions', () async {
      final existing = await loadSessions(limit: maxSessions);
      final targetId = (sessionId == null || sessionId.trim().isEmpty)
          ? 'sess_${DateTime.now().microsecondsSinceEpoch}'
          : sessionId.trim();
      final current = existing.where((s) => s.id == targetId).firstOrNull;
      final now = DateTime.now();

      if (current == null) {
        final rawTitle = userMessage.text.trim().replaceAll(RegExp(r'\s+'), ' ');
        final title = rawTitle.isEmpty
            ? '新对话'
            : (rawTitle.length > 20 ? '${rawTitle.substring(0, 20)}...' : rawTitle);
        saved = AgentSession(
          id: targetId,
          title: title,
          createdAt: now,
          updatedAt: now,
          messages: [userMessage, assistantMessage],
        );
      } else {
        saved = current.copyWith(
          updatedAt: now,
          messages: [...current.messages, userMessage, assistantMessage],
        );
      }

      final updated = [
        saved,
        ...existing.where((s) => s.id != saved.id),
      ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      await store.write(sessionsFile, {
        'sessions': updated.take(maxSessions).map((s) => s.toJson()).toList(),
      });
    });
    return saved;
  }

  /// 读取定时任务列表
  Future<List<AgentScheduledTask>> loadSchedules() async {
    final raw = await store.read(schedulesFile);
    final list = raw is Map ? raw['schedules'] : raw;
    if (list is! List) return const [];
    return list
        .whereType<Map>()
        .map((e) => AgentScheduledTask.fromJson(Map<String, dynamic>.from(e)))
        .where((t) => t.id.isNotEmpty)
        .toList();
  }

  /// 保存或更新定时任务
  Future<void> saveSchedule(AgentScheduledTask task) async {
    await store.locked('agent-schedules', () async {
      final existing = await loadSchedules();
      final index = existing.indexWhere((t) => t.id == task.id);
      final updated = [...existing];
      if (index >= 0) {
        updated[index] = task;
      } else {
        updated.add(task);
      }
      await store.write(schedulesFile, {
        'schedules': updated.map((t) => t.toJson()).toList(),
      });
    });
  }

  /// 删除定时任务
  Future<void> deleteSchedule(String id) async {
    await store.locked('agent-schedules', () async {
      final existing = await loadSchedules();
      final kept = existing.where((t) => t.id != id).toList();
      await store.write(schedulesFile, {
        'schedules': kept.map((t) => t.toJson()).toList(),
      });
    });
  }
}
