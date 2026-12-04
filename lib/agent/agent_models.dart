import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// 单次工具调用轨迹
class AgentToolTrace {
  final String tool;
  final Map<String, dynamic> arguments;
  final bool ok;
  final String outputSummary;
  final int durationMs;

  const AgentToolTrace({
    required this.tool,
    this.arguments = const {},
    required this.ok,
    required this.outputSummary,
    required this.durationMs,
  });

  Map<String, dynamic> toJson() => {
        'tool': tool,
        'arguments': arguments,
        'ok': ok,
        'outputSummary': outputSummary,
        'durationMs': durationMs,
      };

  factory AgentToolTrace.fromJson(Map<String, dynamic> json) {
    return AgentToolTrace(
      tool: (json['tool'] ?? '').toString(),
      arguments: json['arguments'] is Map
          ? Map<String, dynamic>.from(json['arguments'] as Map)
          : const {},
      ok: json['ok'] == true,
      outputSummary: (json['outputSummary'] ?? '').toString(),
      durationMs: json['durationMs'] is int
          ? json['durationMs'] as int
          : int.tryParse('${json['durationMs'] ?? 0}') ?? 0,
    );
  }
}

/// 单次 Agent 运行记录
class AgentRunRecord {
  final String id;
  final String trigger;
  final String prompt;
  final String reply;
  final bool ok;
  final String? error;
  final List<AgentToolTrace> traces;
  final DateTime createdAt;
  final int durationMs;

  const AgentRunRecord({
    required this.id,
    required this.trigger,
    required this.prompt,
    required this.reply,
    required this.ok,
    this.error,
    this.traces = const [],
    required this.createdAt,
    required this.durationMs,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'trigger': trigger,
        'prompt': prompt,
        'reply': reply,
        'ok': ok,
        if (error != null && error!.isNotEmpty) 'error': error,
        'traces': traces.map((t) => t.toJson()).toList(),
        'createdAt': createdAt.toIso8601String(),
        'durationMs': durationMs,
      };

  factory AgentRunRecord.fromJson(Map<String, dynamic> json) {
    final rawTraces = json['traces'];
    return AgentRunRecord(
      id: (json['id'] ?? '').toString(),
      trigger: (json['trigger'] ?? 'chat').toString(),
      prompt: (json['prompt'] ?? '').toString(),
      reply: (json['reply'] ?? '').toString(),
      ok: json['ok'] == true,
      error: json['error']?.toString(),
      traces: rawTraces is List
          ? rawTraces
              .whereType<Map>()
              .map((e) => AgentToolTrace.fromJson(Map<String, dynamic>.from(e)))
              .toList()
          : const [],
      createdAt:
          DateTime.tryParse((json['createdAt'] ?? '').toString()) ??
          DateTime.fromMillisecondsSinceEpoch(0),
      durationMs: json['durationMs'] is int
          ? json['durationMs'] as int
          : int.tryParse('${json['durationMs'] ?? 0}') ?? 0,
    );
  }
}

/// Agent 多模态/文本/音视频附件
class AgentAttachment {
  static const int maxImageBytes = 4 * 1024 * 1024;
  static const int maxTextBytes = 128 * 1024;

  static const String kindImage = 'image';
  static const String kindText = 'text';
  static const String kindAudio = 'audio';
  static const String kindVideo = 'video';
  static const String kindFile = 'file';

  final String id;
  final String name;
  final String mimeType;
  final String kind;
  final int size;
  final String? textContent;
  final String? base64Data;
  final String? localPath;

  const AgentAttachment({
    required this.id,
    required this.name,
    required this.mimeType,
    required this.kind,
    required this.size,
    this.textContent,
    this.base64Data,
    this.localPath,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'mimeType': mimeType,
        'kind': kind,
        'size': size,
        if (textContent != null) 'textContent': textContent,
        if (base64Data != null) 'base64Data': base64Data,
        if (localPath != null) 'localPath': localPath,
      };

  factory AgentAttachment.fromJson(Map<String, dynamic> json) {
    return AgentAttachment(
      id: (json['id'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      mimeType: (json['mimeType'] ?? 'application/octet-stream').toString(),
      kind: (json['kind'] ?? kindFile).toString(),
      size: json['size'] is int
          ? json['size'] as int
          : int.tryParse('${json['size'] ?? 0}') ?? 0,
      textContent: json['textContent']?.toString(),
      base64Data: json['base64Data']?.toString(),
      localPath: json['localPath']?.toString(),
    );
  }

  /// 从本地文件构建附件：图片(<=4MB)转 base64，文本/代码(<=128KB)读文本，音视频保留 localPath
  static Future<AgentAttachment> fromLocalFile(File file) async {
    if (!await file.exists()) {
      throw FileSystemException('附件文件不存在', file.path);
    }
    final stat = await file.stat();
    final size = stat.size;
    final name = p.basename(file.path);
    final ext = p.extension(name).toLowerCase().replaceFirst('.', '');
    final id = '${DateTime.now().microsecondsSinceEpoch}_${name.hashCode.abs()}';

    final imageMimes = <String, String>{
      'png': 'image/png',
      'jpg': 'image/jpeg',
      'jpeg': 'image/jpeg',
      'webp': 'image/webp',
      'gif': 'image/gif',
      'bmp': 'image/bmp',
    };
    if (imageMimes.containsKey(ext)) {
      if (size > maxImageBytes) {
        throw ArgumentError('图片附件 $name 大小超过 4MB 限制（当前 $size 字节）');
      }
      final bytes = await file.readAsBytes();
      return AgentAttachment(
        id: id,
        name: name,
        mimeType: imageMimes[ext]!,
        kind: kindImage,
        size: bytes.length,
        base64Data: base64Encode(bytes),
        localPath: file.path,
      );
    }

    const textMimes = <String, String>{
      'txt': 'text/plain',
      'md': 'text/markdown',
      'markdown': 'text/markdown',
      'json': 'application/json',
      'srt': 'application/x-subrip',
      'vtt': 'text/vtt',
      'csv': 'text/csv',
      'tsv': 'text/tab-separated-values',
      'yaml': 'text/yaml',
      'yml': 'text/yaml',
      'xml': 'application/xml',
      'log': 'text/plain',
      'dart': 'text/x-dart',
      'py': 'text/x-python',
      'js': 'text/javascript',
      'ts': 'text/typescript',
      'java': 'text/x-java',
      'c': 'text/x-c',
      'cpp': 'text/x-c++',
      'h': 'text/x-c',
      'go': 'text/x-go',
      'rs': 'text/x-rust',
      'sh': 'text/x-shellscript',
      'sql': 'application/sql',
      'html': 'text/html',
      'css': 'text/css',
    };
    if (textMimes.containsKey(ext)) {
      if (size > maxTextBytes) {
        throw ArgumentError('文本附件 $name 大小超过 128KB 限制（当前 $size 字节）');
      }
      final bytes = await file.readAsBytes();
      final text = utf8.decode(bytes, allowMalformed: true);
      return AgentAttachment(
        id: id,
        name: name,
        mimeType: textMimes[ext]!,
        kind: kindText,
        size: bytes.length,
        textContent: text,
        localPath: file.path,
      );
    }

    const audioMimes = <String, String>{
      'mp3': 'audio/mpeg',
      'wav': 'audio/wav',
      'm4a': 'audio/mp4',
      'aac': 'audio/aac',
      'ogg': 'audio/ogg',
      'flac': 'audio/flac',
      'opus': 'audio/opus',
      'wma': 'audio/x-ms-wma',
    };
    if (audioMimes.containsKey(ext)) {
      return AgentAttachment(
        id: id,
        name: name,
        mimeType: audioMimes[ext]!,
        kind: kindAudio,
        size: size,
        localPath: file.path,
      );
    }

    const videoMimes = <String, String>{
      'mp4': 'video/mp4',
      'mkv': 'video/x-matroska',
      'mov': 'video/quicktime',
      'avi': 'video/x-msvideo',
      'flv': 'video/x-flv',
      'webm': 'video/webm',
      'ts': 'video/mp2t',
      'm4v': 'video/x-m4v',
    };
    if (videoMimes.containsKey(ext)) {
      return AgentAttachment(
        id: id,
        name: name,
        mimeType: videoMimes[ext]!,
        kind: kindVideo,
        size: size,
        localPath: file.path,
      );
    }

    return AgentAttachment(
      id: id,
      name: name,
      mimeType: 'application/octet-stream',
      kind: kindFile,
      size: size,
      localPath: file.path,
    );
  }
}

/// 提示词模板
class PromptTemplate {
  final String id;
  final String name;
  final String category;
  final String description;
  final String content;
  final bool isBuiltin;
  final DateTime updatedAt;

  const PromptTemplate({
    required this.id,
    required this.name,
    required this.category,
    required this.description,
    required this.content,
    this.isBuiltin = false,
    required this.updatedAt,
  });

  /// 渲染模板变量（支持 {{course}}、{{date}}、{{sessionId}} 及任意自定义变量）
  String render(Map<String, String> vars) {
    var result = content;
    vars.forEach((key, value) {
      result = result.replaceAll('{{$key}}', value);
    });
    return result;
  }

  PromptTemplate copyWith({
    String? id,
    String? name,
    String? category,
    String? description,
    String? content,
    bool? isBuiltin,
    DateTime? updatedAt,
  }) {
    return PromptTemplate(
      id: id ?? this.id,
      name: name ?? this.name,
      category: category ?? this.category,
      description: description ?? this.description,
      content: content ?? this.content,
      isBuiltin: isBuiltin ?? this.isBuiltin,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'category': category,
        'description': description,
        'content': content,
        'isBuiltin': isBuiltin,
        'updatedAt': updatedAt.toIso8601String(),
      };

  factory PromptTemplate.fromJson(Map<String, dynamic> json) {
    return PromptTemplate(
      id: (json['id'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      category: (json['category'] ?? '自定义').toString(),
      description: (json['description'] ?? '').toString(),
      content: (json['content'] ?? '').toString(),
      isBuiltin: json['isBuiltin'] == true,
      updatedAt:
          DateTime.tryParse((json['updatedAt'] ?? '').toString()) ??
          DateTime.fromMillisecondsSinceEpoch(0),
    );
  }

  static final DateTime _builtinTimestamp = DateTime.utc(2026, 1, 1);

  static List<PromptTemplate> get builtins => [
        PromptTemplate(
          id: 'builtin_lesson_notes',
          name: '课后笔记与作业提炼',
          category: '课后总结',
          description: '读取指定课次转写内容，提炼核心知识点、例题与课后作业清单并保存。',
          content:
              '请针对课程《{{course}}》（日期：{{date}}，课次 ID：{{sessionId}}）执行课后复盘：\n'
              '1. 若尚未读取转写，请调用 cli_execute("transcript read", ["--session-id", "{{sessionId}}"]) 获取全文。\n'
              '2. 提炼结构化 Markdown 笔记，包含：核心知识点、公式/概念辨析、课堂重点提问、课后作业与截止时间。\n'
              '3. 调用 analyze_and_save_summary 保存到课次 {{sessionId}}。',
          isBuiltin: true,
          updatedAt: _builtinTimestamp,
        ),
        PromptTemplate(
          id: 'builtin_homework_qa',
          name: '截图/错题解答',
          category: '解题辅导',
          description: '结合上传的题目截图或文本，给出分步推导过程与易错点提示。',
          content:
              '请分析课程《{{course}}》（{{date}}）的题目或错题附件：\n'
              '1. 准确识别题干条件与已知参数；\n'
              '2. 给出清晰的思路分析与分步求解过程；\n'
              '3. 总结本题考察的核心知识点及常见易错点。',
          isBuiltin: true,
          updatedAt: _builtinTimestamp,
        ),
        PromptTemplate(
          id: 'builtin_review_outline',
          name: '多节课复习大纲',
          category: '复习备考',
          description: '汇总课程近期多次课的总结与转写，生成考前复习思维导图与高频考点。',
          content:
              '请为课程《{{course}}》（截止 {{date}}）整理阶段复习大纲：\n'
              '1. 调用 cli_execute("summary list") 和 cli_execute("sessions list") 检索该课程的历史课次与总结；\n'
              '2. 按章节或知识模块梳理高频考点、定理联系与典型例题；\n'
              '3. 输出一份可直接用于考前冲刺的复习清单。',
          isBuiltin: true,
          updatedAt: _builtinTimestamp,
        ),
        PromptTemplate(
          id: 'builtin_daily_patrol',
          name: '今日课程与活动巡检',
          category: '日常巡检',
          description: '巡检今日课表、在线状态与未完成随堂练习/作业，发现异常及时推送提醒。',
          content:
              '请执行 {{date}} 的日常课程巡检：\n'
              '1. 调用 helper_list_courses 查看学习通与雨课堂当前课程及上课状态；\n'
              '2. 对活跃课程检查随堂练习、签到与待办作业；\n'
              '3. 汇总今日待办清单，如有紧急任务或异常请调用 push_notification 推送提醒。',
          isBuiltin: true,
          updatedAt: _builtinTimestamp,
        ),
        PromptTemplate(
          id: 'builtin_asr_summary',
          name: '音频转文字与重点总结',
          category: '转写总结',
          description: '对课次或本地音视频附件执行 ASR 转写，并生成结构化重点总结。',
          content:
              '请对课程《{{course}}》（日期：{{date}}，课次 ID：{{sessionId}}）执行转写与总结：\n'
              '1. 如尚未转写，请调用 transcribe_session 工具完成语音转文字；\n'
              '2. 基于转写文本提炼课堂脉络、关键结论与课后待办；\n'
              '3. 调用 analyze_and_save_summary 保存总结并输出精炼摘要。',
          isBuiltin: true,
          updatedAt: _builtinTimestamp,
        ),
      ];
}

/// 会话消息
class AgentSessionMessage {
  final String role;
  final String text;
  final List<AgentAttachment> attachments;
  final List<AgentToolTrace> traces;
  final DateTime createdAt;

  const AgentSessionMessage({
    required this.role,
    required this.text,
    this.attachments = const [],
    this.traces = const [],
    required this.createdAt,
  });

  Map<String, dynamic> toJson() => {
        'role': role,
        'text': text,
        if (attachments.isNotEmpty)
          'attachments': attachments.map((a) => a.toJson()).toList(),
        if (traces.isNotEmpty) 'traces': traces.map((t) => t.toJson()).toList(),
        'createdAt': createdAt.toIso8601String(),
      };

  factory AgentSessionMessage.fromJson(Map<String, dynamic> json) {
    final rawAttachments = json['attachments'];
    final rawTraces = json['traces'];
    return AgentSessionMessage(
      role: (json['role'] ?? 'user').toString(),
      text: (json['text'] ?? '').toString(),
      attachments: rawAttachments is List
          ? rawAttachments
              .whereType<Map>()
              .map((e) => AgentAttachment.fromJson(Map<String, dynamic>.from(e)))
              .toList()
          : const [],
      traces: rawTraces is List
          ? rawTraces
              .whereType<Map>()
              .map((e) => AgentToolTrace.fromJson(Map<String, dynamic>.from(e)))
              .toList()
          : const [],
      createdAt:
          DateTime.tryParse((json['createdAt'] ?? '').toString()) ??
          DateTime.fromMillisecondsSinceEpoch(0),
    );
  }
}

/// 多轮对话会话
class AgentSession {
  final String id;
  final String title;
  final DateTime createdAt;
  final DateTime updatedAt;
  final List<AgentSessionMessage> messages;

  const AgentSession({
    required this.id,
    required this.title,
    required this.createdAt,
    required this.updatedAt,
    this.messages = const [],
  });

  AgentSession copyWith({
    String? id,
    String? title,
    DateTime? createdAt,
    DateTime? updatedAt,
    List<AgentSessionMessage>? messages,
  }) {
    return AgentSession(
      id: id ?? this.id,
      title: title ?? this.title,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      messages: messages ?? this.messages,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
        'messages': messages.map((m) => m.toJson()).toList(),
      };

  factory AgentSession.fromJson(Map<String, dynamic> json) {
    final rawMessages = json['messages'];
    return AgentSession(
      id: (json['id'] ?? '').toString(),
      title: (json['title'] ?? '新对话').toString(),
      createdAt:
          DateTime.tryParse((json['createdAt'] ?? '').toString()) ??
          DateTime.fromMillisecondsSinceEpoch(0),
      updatedAt:
          DateTime.tryParse((json['updatedAt'] ?? '').toString()) ??
          DateTime.fromMillisecondsSinceEpoch(0),
      messages: rawMessages is List
          ? rawMessages
              .whereType<Map>()
              .map(
                (e) => AgentSessionMessage.fromJson(Map<String, dynamic>.from(e)),
              )
              .toList()
          : const [],
    );
  }
}

/// Agent 实时流式事件（用于 Codex 风格可视化过程）
class AgentStreamEvent {
  static const String typeStatus = 'status';
  static const String typeThinking = 'thinking';
  static const String typeToolStart = 'tool_start';
  static const String typeToolEnd = 'tool_end';
  static const String typeTextDelta = 'text_delta';
  static const String typeDone = 'done';
  static const String typeError = 'error';

  final String type;
  final String? text;
  final String? toolName;
  final Map<String, dynamic>? toolArgs;
  final bool? toolOk;
  final String? toolOutput;
  final int? durationMs;
  final AgentRunRecord? record;
  final String? error;

  const AgentStreamEvent({
    required this.type,
    this.text,
    this.toolName,
    this.toolArgs,
    this.toolOk,
    this.toolOutput,
    this.durationMs,
    this.record,
    this.error,
  });

  const AgentStreamEvent.status(String text)
      : this(type: typeStatus, text: text);

  const AgentStreamEvent.thinking(String text)
      : this(type: typeThinking, text: text);

  const AgentStreamEvent.toolStart({
    required String toolName,
    Map<String, dynamic> toolArgs = const {},
  }) : this(type: typeToolStart, toolName: toolName, toolArgs: toolArgs);

  const AgentStreamEvent.toolEnd({
    required String toolName,
    Map<String, dynamic>? toolArgs,
    required bool toolOk,
    required String toolOutput,
    required int durationMs,
  }) : this(
          type: typeToolEnd,
          toolName: toolName,
          toolArgs: toolArgs,
          toolOk: toolOk,
          toolOutput: toolOutput,
          durationMs: durationMs,
        );

  const AgentStreamEvent.textDelta(String text)
      : this(type: typeTextDelta, text: text);

  const AgentStreamEvent.done({AgentRunRecord? record, String? text})
      : this(type: typeDone, record: record, text: text);

  const AgentStreamEvent.error(String error)
      : this(type: typeError, error: error);

  Map<String, dynamic> toJson() => {
        'type': type,
        if (text != null) 'text': text,
        if (toolName != null) 'toolName': toolName,
        if (toolArgs != null) 'toolArgs': toolArgs,
        if (toolOk != null) 'toolOk': toolOk,
        if (toolOutput != null) 'toolOutput': toolOutput,
        if (durationMs != null) 'durationMs': durationMs,
        if (record != null) 'record': record!.toJson(),
        if (error != null) 'error': error,
      };
}

/// 定时任务配置
class AgentScheduledTask {
  static const String kindTranscribe = 'transcribe';
  static const String kindAgentPrompt = 'agent_prompt';
  static const String kindAutoScan = 'auto_scan';

  final String id;
  final String name;
  final String kind;
  final String cronExpr;
  final DateTime? runAt;
  final bool enabled;
  final String courseFilter;
  final String? sessionId;
  final String channel;
  final String? templateId;
  final String prompt;
  final bool autoSummarizeAfterTranscribe;
  final bool notifyOnComplete;
  final DateTime? lastRunAt;
  final String? lastStatus;
  final String? lastSummary;

  const AgentScheduledTask({
    required this.id,
    required this.name,
    this.kind = kindTranscribe,
    this.cronExpr = '',
    this.runAt,
    this.enabled = true,
    this.courseFilter = '',
    this.sessionId,
    this.channel = 'auto',
    this.templateId,
    this.prompt = '',
    this.autoSummarizeAfterTranscribe = true,
    this.notifyOnComplete = true,
    this.lastRunAt,
    this.lastStatus,
    this.lastSummary,
  });

  AgentScheduledTask copyWith({
    String? id,
    String? name,
    String? kind,
    String? cronExpr,
    DateTime? runAt,
    bool? enabled,
    String? courseFilter,
    String? sessionId,
    String? channel,
    String? templateId,
    String? prompt,
    bool? autoSummarizeAfterTranscribe,
    bool? notifyOnComplete,
    DateTime? lastRunAt,
    String? lastStatus,
    String? lastSummary,
  }) {
    return AgentScheduledTask(
      id: id ?? this.id,
      name: name ?? this.name,
      kind: kind ?? this.kind,
      cronExpr: cronExpr ?? this.cronExpr,
      runAt: runAt ?? this.runAt,
      enabled: enabled ?? this.enabled,
      courseFilter: courseFilter ?? this.courseFilter,
      sessionId: sessionId ?? this.sessionId,
      channel: channel ?? this.channel,
      templateId: templateId ?? this.templateId,
      prompt: prompt ?? this.prompt,
      autoSummarizeAfterTranscribe:
          autoSummarizeAfterTranscribe ?? this.autoSummarizeAfterTranscribe,
      notifyOnComplete: notifyOnComplete ?? this.notifyOnComplete,
      lastRunAt: lastRunAt ?? this.lastRunAt,
      lastStatus: lastStatus ?? this.lastStatus,
      lastSummary: lastSummary ?? this.lastSummary,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'kind': kind,
        'cronExpr': cronExpr,
        if (runAt != null) 'runAt': runAt!.toIso8601String(),
        'enabled': enabled,
        'courseFilter': courseFilter,
        if (sessionId != null && sessionId!.isNotEmpty) 'sessionId': sessionId,
        'channel': channel,
        if (templateId != null && templateId!.isNotEmpty)
          'templateId': templateId,
        'prompt': prompt,
        'autoSummarizeAfterTranscribe': autoSummarizeAfterTranscribe,
        'notifyOnComplete': notifyOnComplete,
        if (lastRunAt != null) 'lastRunAt': lastRunAt!.toIso8601String(),
        if (lastStatus != null) 'lastStatus': lastStatus,
        if (lastSummary != null) 'lastSummary': lastSummary,
      };

  factory AgentScheduledTask.fromJson(Map<String, dynamic> json) {
    return AgentScheduledTask(
      id: (json['id'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      kind: (json['kind'] ?? kindTranscribe).toString(),
      cronExpr: (json['cronExpr'] ?? '').toString(),
      runAt: json['runAt'] != null
          ? DateTime.tryParse(json['runAt'].toString())
          : null,
      enabled: json['enabled'] is bool ? json['enabled'] as bool : true,
      courseFilter: (json['courseFilter'] ?? '').toString(),
      sessionId: json['sessionId']?.toString(),
      channel: (json['channel'] ?? 'auto').toString(),
      templateId: json['templateId']?.toString(),
      prompt: (json['prompt'] ?? '').toString(),
      autoSummarizeAfterTranscribe:
          json['autoSummarizeAfterTranscribe'] is bool
              ? json['autoSummarizeAfterTranscribe'] as bool
              : true,
      notifyOnComplete: json['notifyOnComplete'] is bool
          ? json['notifyOnComplete'] as bool
          : true,
      lastRunAt: json['lastRunAt'] != null
          ? DateTime.tryParse(json['lastRunAt'].toString())
          : null,
      lastStatus: json['lastStatus']?.toString(),
      lastSummary: json['lastSummary']?.toString(),
    );
  }
}

/// 定时转文字回调返回结果
class AgentTranscribeResult {
  final bool ok;
  final String sessionId;
  final String? courseName;
  final String? transcriptPath;
  final String? transcriptText;
  final String? error;

  const AgentTranscribeResult({
    required this.ok,
    required this.sessionId,
    this.courseName,
    this.transcriptPath,
    this.transcriptText,
    this.error,
  });

  Map<String, dynamic> toJson() => {
        'ok': ok,
        'sessionId': sessionId,
        if (courseName != null) 'courseName': courseName,
        if (transcriptPath != null) 'transcriptPath': transcriptPath,
        if (transcriptText != null) 'transcriptText': transcriptText,
        if (error != null) 'error': error,
      };
}
