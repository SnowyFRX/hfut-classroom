import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../classroom_core/chaoxing_client.dart';
import '../classroom_core/models.dart';
import '../classroom_core/qr_sign_dispatcher.dart';
import '../classroom_core/rain_client.dart';
import '../classroom_core/store.dart';
import '../cli/cli.dart';
import '../cli/store.dart';
import '../services/classroom_answer.dart';
import 'agent_config.dart';

/// 推送提醒回调（对接中继推送总线或客户端通知栏）
typedef AgentPushAlertCallback = FutureOr<void> Function(
  String category,
  String title,
  String body,
  Map<String, dynamic> meta,
);

/// 内部 CLI 执行器回调（默认对接 lib/cli/ 逻辑，测试可注入 mock）
typedef AgentCliExecutor = Future<dynamic> Function(
  String command,
  List<String> args,
);

/// 语音转文字（ASR）执行器回调（支持本机与 Linux 中继两种实现）
typedef AgentTranscribeExecutor = Future<Map<String, dynamic>> Function(
  Map<String, dynamic> args,
);

/// 标准 Agent 工具定义（100% 纯 Dart）
class AgentToolDefinition {
  final String name;
  final String description;
  final Map<String, dynamic> parametersSchema;
  final Future<Map<String, dynamic>> Function(Map<String, dynamic> args)
      execute;

  const AgentToolDefinition({
    required this.name,
    required this.description,
    required this.parametersSchema,
    required this.execute,
  });
}

/// 接管内部 CLI 接口与课程助手核心能力的安全工具箱
class AgentCliToolbox {
  static const Set<String> cliWhitelist = {
    'capabilities',
    'auth status',
    'sessions list',
    'sessions show',
    'recordings list',
    'transcript read',
    'transcript search',
    'summary list',
    'summary show',
    'summary save',
    'jobs list',
    'jobs status',
    'helper accounts list',
    'helper courses list',
    'helper activities list',
    'helper sign qr',
    'relay status',
    'relay jobs list',
    'relay jobs status',
    'relay notifications list',
  };

  static const Set<String> notificationCategories = {
    'qr_sign',
    'auto_answer',
    'lesson_start',
    'job_status',
    'system',
  };

  final AgentStore store;
  final AgentConfig config;
  final HelperStore helperStore;
  final HeadlessChaoxingClient chaoxing;
  final HeadlessRainClient rain;
  final QrSignDispatcher dispatcher;
  final ClassroomAnswer answerClient;
  final AgentPushAlertCallback? onPushAlert;
  final AgentCliExecutor? _customCliExecutor;
  final AgentTranscribeExecutor? _transcribeExecutor;
  final Future<String> Function()? _readApiKey;

  AgentCliToolbox({
    required this.store,
    required this.config,
    HelperStore? helperStore,
    HeadlessChaoxingClient? chaoxing,
    HeadlessRainClient? rain,
    QrSignDispatcher? dispatcher,
    ClassroomAnswer? answerClient,
    this.onPushAlert,
    AgentCliExecutor? cliExecutor,
    AgentTranscribeExecutor? transcribeExecutor,
    Future<String> Function()? readApiKey,
  })  : helperStore = helperStore ?? HelperStore(store),
        chaoxing = chaoxing ?? HeadlessChaoxingClient(helperStore ?? HelperStore(store)),
        rain = rain ?? HeadlessRainClient(helperStore ?? HelperStore(store)),
        dispatcher = dispatcher ??
            QrSignDispatcher(
              helperStore ?? HelperStore(store),
              chaoxing: chaoxing,
              rain: rain,
            ),
        answerClient = answerClient ?? ClassroomAnswer(),
        _customCliExecutor = cliExecutor,
        _transcribeExecutor = transcribeExecutor,
        _readApiKey = readApiKey;

  late final List<AgentToolDefinition> tools = [
    AgentToolDefinition(
      name: 'cli_execute',
      description: '安全执行内部 CLI 只读与受控命令（支持 sessions/recordings/transcript/summary/jobs/helper/relay 白名单）。',
      parametersSchema: {
        'type': 'object',
        'properties': {
          'command': {
            'type': 'string',
            'description': 'CLI 子命令名，如 sessions list、transcript read、helper courses list、helper sign qr',
          },
          'args': {
            'type': 'array',
            'items': {'type': 'string'},
            'description': '命令行参数列表，例如 ["--session-id", "abc"]',
          },
        },
        'required': ['command'],
      },
      execute: _execCli,
    ),
    AgentToolDefinition(
      name: 'helper_list_courses',
      description: '拉取已登录学习通与雨课堂混合课程及上课中状态。',
      parametersSchema: {
        'type': 'object',
        'properties': {
          'platform': {
            'type': 'string',
            'enum': ['all', 'chaoxing', 'rainClassroom'],
            'description': '筛选平台，默认 all',
          },
        },
      },
      execute: _execListCourses,
    ),
    AgentToolDefinition(
      name: 'helper_list_activities',
      description: '拉取指定学习通课程的活动/随堂练习/作业状态。',
      parametersSchema: {
        'type': 'object',
        'properties': {
          'courseId': {'type': 'string', 'description': '学习通课程 ID'},
          'classId': {'type': 'string', 'description': '学习通班级 ID'},
          'cpi': {'type': 'string', 'description': '学习通 cpi 参数'},
        },
        'required': ['courseId', 'classId'],
      },
      execute: _execListActivities,
    ),
    AgentToolDefinition(
      name: 'solve_classroom_task',
      description: '针对随堂练习/雨课堂题目/作业内容，按权限策略执行作答提交或生成建议草稿。',
      parametersSchema: {
        'type': 'object',
        'properties': {
          'platform': {'type': 'string', 'description': '平台：chaoxing 或 rainClassroom'},
          'title': {'type': 'string', 'description': '题目或作业标题'},
          'content': {'type': 'string', 'description': '题干、选项或作业要求'},
          'draftAnswer': {'type': 'string', 'description': 'Agent 预先推导的建议答案草稿'},
          'submit': {'type': 'boolean', 'description': '是否请求自动提交'},
          'courseId': {'type': 'string'},
          'classId': {'type': 'string'},
          'cpi': {'type': 'string'},
          'lessonId': {'type': 'string'},
        },
        'required': ['content'],
      },
      execute: _execSolveClassroomTask,
    ),
    AgentToolDefinition(
      name: 'analyze_and_save_summary',
      description: '读取指定课次的转写内容或传入文本，保存结构化课堂分析/作业清单到 summary 存储。',
      parametersSchema: {
        'type': 'object',
        'properties': {
          'sessionId': {'type': 'string', 'description': '课次 ID'},
          'title': {'type': 'string', 'description': '总结标题，默认 课堂总结'},
          'markdown': {'type': 'string', 'description': '结构化 Markdown 总结正文'},
        },
        'required': ['sessionId'],
      },
      execute: _execAnalyzeAndSaveSummary,
    ),
    AgentToolDefinition(
      name: 'push_notification',
      description: '向中继推送总线或客户端通知栏发送分类提醒。',
      parametersSchema: {
        'type': 'object',
        'properties': {
          'category': {
            'type': 'string',
            'enum': ['qr_sign', 'auto_answer', 'lesson_start', 'job_status', 'system'],
            'description': '通知分类',
          },
          'title': {'type': 'string', 'description': '通知标题'},
          'body': {'type': 'string', 'description': '通知正文'},
          'meta': {'type': 'object', 'description': '附加元数据'},
        },
        'required': ['category', 'title', 'body'],
      },
      execute: _execPushNotification,
    ),
    AgentToolDefinition(
      name: 'transcribe_session',
      description: '对指定课次或本地音视频文件执行语音转文字（ASR），支持按课次 ID、课程名或本地路径转写。',
      parametersSchema: {
        'type': 'object',
        'properties': {
          'sessionId': {'type': 'string', 'description': '课次 ID'},
          'courseFilter': {'type': 'string', 'description': '课程名关键词'},
          'channel': {
            'type': 'string',
            'enum': ['auto', 'ppt', 'teacher'],
            'description': '音视频通道，默认 auto',
          },
          'localPath': {'type': 'string', 'description': '本地音视频文件路径'},
        },
      },
      execute: _execTranscribeSession,
    ),
  ];

  Future<Map<String, dynamic>> executeTool(
    String name,
    Map<String, dynamic> args,
  ) async {
    final tool = tools.where((t) => t.name == name).firstOrNull;
    if (tool == null) {
      return {'ok': false, 'error': '未知工具: $name'};
    }
    try {
      return await tool.execute(args);
    } catch (e) {
      return {'ok': false, 'error': '$e'};
    }
  }

  Future<Map<String, dynamic>> _execCli(Map<String, dynamic> args) async {
    final command = (args['command'] ?? '').toString().trim();
    if (!cliWhitelist.contains(command)) {
      return {
        'ok': false,
        'policyBlocked': true,
        'error': '命令 "$command" 不在安全白名单内。',
      };
    }

    final rawArgs = args['args'];
    final cliArgs = rawArgs is List
        ? rawArgs.map((e) => e.toString()).toList()
        : <String>[];

    // 禁止通过额外参数注入敏感操作
    if (command == 'helper sign qr' && !config.autoSignSubmit) {
      return {
        'ok': false,
        'policyBlocked': true,
        'mode': 'read_only',
        'message': '当前策略禁止自动提交签到（autoSignSubmit=false），已降级为草稿/只读。',
      };
    }
    if (cliArgs.contains('--auto-submit') && !config.autoAnswerSubmit) {
      return {
        'ok': false,
        'policyBlocked': true,
        'mode': 'draft',
        'message': '当前策略禁止自动提交作答（autoAnswerSubmit=false），已降级为草稿/只读。',
      };
    }

    final data = await _invokeCli(command, cliArgs);
    return {
      'ok': true,
      'command': command,
      'data': data,
    };
  }

  Future<dynamic> _invokeCli(String command, List<String> args) async {
    if (_customCliExecutor != null) {
      return _customCliExecutor(command, args);
    }
    if (command == 'capabilities') {
      return {'commands': commandHelp};
    }
    final tokens = <String>[
      ...command.split(' '),
      ...args,
      if (!args.contains('--data-dir')) ...['--data-dir', store.root.path],
    ];
    final parsed = cliParser().parse(tokens);
    final context = await CliContext.create(parsed);
    try {
      return await context.dispatch(command);
    } finally {
      context.api.close();
    }
  }

  Future<Map<String, dynamic>> _execListCourses(
    Map<String, dynamic> args,
  ) async {
    final platformArg =
        (args['platform'] ?? 'all').toString().trim().toLowerCase();
    final includeCx = platformArg == 'all' || platformArg == 'chaoxing';
    final includeRc = platformArg == 'all' ||
        platformArg == 'rainclassroom' ||
        platformArg == 'rain';

    final courses = <Map<String, dynamic>>[];

    if (includeCx) {
      final cxAccount =
          await helperStore.activeAccount(HelperPlatform.chaoxing);
      if (cxAccount != null) {
        final list = await chaoxing.courses(cxAccount);
        courses.addAll(list.map((c) => c.toJson()));
      }
    }

    if (includeRc) {
      final rcAccounts =
          await helperStore.accountsFor(HelperPlatform.rainClassroom);
      for (final account in rcAccounts) {
        final list = await rain.courses(account);
        final lessons = await rain.onLesson(account);
        final activeByClassroom = <String, Map<String, dynamic>>{};
        for (final item in lessons) {
          if (item is Map) {
            final classroomId =
                '${item['classroomId'] ?? item['classroom_id'] ?? ''}';
            if (classroomId.isNotEmpty) {
              activeByClassroom[classroomId] = Map<String, dynamic>.from(item);
            }
          }
        }
        for (final course in list) {
          final json = course.toJson();
          final active = activeByClassroom[course.classId];
          json['onLesson'] = active != null;
          if (active != null) {
            json['lessonId'] =
                '${active['lessonId'] ?? active['lesson_id'] ?? ''}';
          }
          courses.add(json);
        }
      }
    }

    return {
      'ok': true,
      'platform': platformArg,
      'courses': courses,
      'total': courses.length,
    };
  }

  Future<Map<String, dynamic>> _execListActivities(
    Map<String, dynamic> args,
  ) async {
    final courseId = (args['courseId'] ?? '').toString().trim();
    final classId = (args['classId'] ?? '').toString().trim();
    final cpi = (args['cpi'] ?? '').toString().trim();
    if (courseId.isEmpty || classId.isEmpty) {
      return {'ok': false, 'error': '缺少 courseId 或 classId。'};
    }
    final account = await helperStore.activeAccount(HelperPlatform.chaoxing);
    if (account == null) {
      return {'ok': false, 'error': '未登录学习通账号。'};
    }
    final list = await chaoxing.activities(
      account,
      courseId: courseId,
      classId: classId,
      cpi: cpi,
    );
    return {
      'ok': true,
      'courseId': courseId,
      'classId': classId,
      'activities': list.map((a) => a.toJson()).toList(),
      'total': list.length,
    };
  }

  Future<Map<String, dynamic>> _execSolveClassroomTask(
    Map<String, dynamic> args,
  ) async {
    final platform = (args['platform'] ?? 'chaoxing').toString().trim();
    final title = (args['title'] ?? '课堂题目').toString().trim();
    final content = (args['content'] ?? '').toString().trim();
    final draftHint = (args['draftAnswer'] ?? '').toString().trim();
    final requestSubmit = args['submit'] == true;

    if (content.isEmpty && draftHint.isEmpty) {
      return {'ok': false, 'error': '题目内容不能为空。'};
    }

    // 生成建议草稿（优先使用传入草稿，否则若配置了 API Key 可调用 ClassroomAnswer）
    var draft = draftHint;
    if (draft.isEmpty && _readApiKey != null) {
      final apiKey = (await _readApiKey()).trim();
      if (apiKey.isNotEmpty) {
        draft = await answerClient.generate(apiKey: apiKey, input: content);
      }
    }
    if (draft.isEmpty) {
      draft = '已提取题目「$title」，请结合题干进一步核对答案。';
    }

    // 权限边界：autoAnswerSubmit == false 时严禁自动提交
    if (!config.autoAnswerSubmit) {
      await _notify(
        'auto_answer',
        '【答案草稿】$title',
        draft,
        {'platform': platform, 'mode': 'draft', 'submitted': false},
      );
      return {
        'ok': true,
        'submitted': false,
        'mode': 'draft',
        'policyBlocked': requestSubmit,
        'message': '当前策略禁止自动提交，已降级为草稿/只读并推送提醒。',
        'title': title,
        'draftAnswer': draft,
      };
    }

    // autoAnswerSubmit == true 且请求提交学习通随堂练习
    final courseId = (args['courseId'] ?? '').toString().trim();
    final classId = (args['classId'] ?? '').toString().trim();
    final cpi = (args['cpi'] ?? '').toString().trim();
    if (requestSubmit &&
        platform == 'chaoxing' &&
        courseId.isNotEmpty &&
        classId.isNotEmpty) {
      final account = await helperStore.activeAccount(HelperPlatform.chaoxing);
      if (account == null) {
        return {'ok': false, 'error': '未登录学习通账号，无法提交作答。'};
      }
      final apiKey = _readApiKey == null ? '' : await _readApiKey();
      final events = await chaoxing.autoAnswerCourseQuizzes(
        account,
        courseId: courseId,
        classId: classId,
        cpi: cpi,
        apiKey: apiKey,
        autoSubmit: true,
        answerClient: answerClient,
      );
      await _notify(
        'auto_answer',
        '【自动作答】$title',
        '已处理 ${events.length} 道题目',
        {'platform': platform, 'submitted': true, 'count': events.length},
      );
      return {
        'ok': true,
        'submitted': true,
        'mode': 'auto_submit',
        'events': events.map((e) => e.toJson()).toList(),
        'draftAnswer': draft,
      };
    }

    await _notify(
      'auto_answer',
      '【作答建议】$title',
      draft,
      {'platform': platform, 'mode': 'draft', 'submitted': false},
    );
    return {
      'ok': true,
      'submitted': false,
      'mode': 'draft',
      'message': '已生成建议答案，未指定可直连提交的随堂练习上下文。',
      'title': title,
      'draftAnswer': draft,
    };
  }

  Future<Map<String, dynamic>> _execAnalyzeAndSaveSummary(
    Map<String, dynamic> args,
  ) async {
    final sessionId = (args['sessionId'] ?? '').toString().trim();
    if (sessionId.isEmpty) {
      return {'ok': false, 'error': '缺少 sessionId。'};
    }
    final title = (args['title'] ?? '课堂总结').toString().trim();
    var markdown = (args['markdown'] ?? '').toString().trim();

    if (markdown.isEmpty) {
      final transcript = await _readSessionTranscript(sessionId);
      if (transcript.isEmpty) {
        return {
          'ok': false,
          'error': '未提供 markdown 内容且未找到课次 $sessionId 的转写文本。',
        };
      }
      markdown = '# $title\n\n## 转写摘要\n\n$transcript';
    }

    final id = digest('$sessionId\n$markdown').substring(0, 32);
    final outputPath = store.path('summaries/$id.md');
    await Directory(p.dirname(outputPath)).create(recursive: true);
    await File(outputPath).writeAsString(markdown, flush: true);

    final record = {
      'id': id,
      'sessionId': sessionId,
      'title': title.isEmpty ? '课堂总结' : title,
      'path': outputPath,
      'text': markdown,
      'createdAt': DateTime.now().toIso8601String(),
    };
    await store.write('summaries/$id.json', record);

    return {
      'ok': true,
      'summary': {
        'id': id,
        'sessionId': sessionId,
        'title': record['title'],
        'path': outputPath,
        'createdAt': record['createdAt'],
      },
    };
  }

  Future<String> _readSessionTranscript(String sessionId) async {
    final jobIndex = await store.read('jobs/index.json');
    if (jobIndex is! Map) return '';
    for (final entry in jobIndex.values) {
      if (entry is! Map) continue;
      if ('${entry['sessionId'] ?? ''}' != sessionId) continue;
      final artifactPath = '${entry['transcriptPath'] ?? ''}';
      if (artifactPath.isEmpty) continue;
      final file = File(artifactPath);
      if (!await file.exists()) continue;
      final raw = jsonDecode(await file.readAsString());
      if (raw is Map && raw['text'] is String) {
        return (raw['text'] as String).trim();
      }
    }
    return '';
  }

  Future<Map<String, dynamic>> _execPushNotification(
    Map<String, dynamic> args,
  ) async {
    final rawCategory = (args['category'] ?? 'system').toString().trim();
    final category = notificationCategories.contains(rawCategory)
        ? rawCategory
        : 'system';
    final title = (args['title'] ?? '').toString().trim();
    final body = (args['body'] ?? '').toString().trim();
    final meta = args['meta'] is Map
        ? Map<String, dynamic>.from(args['meta'] as Map)
        : <String, dynamic>{};
    if (title.isEmpty || body.isEmpty) {
      return {'ok': false, 'error': 'title 和 body 不能为空。'};
    }
    await _notify(category, title, body, meta);
    return {
      'ok': true,
      'category': category,
      'title': title,
      'delivered': onPushAlert != null,
    };
  }

  Future<Map<String, dynamic>> _execTranscribeSession(
    Map<String, dynamic> args,
  ) async {
    if (_transcribeExecutor == null) {
      return {
        'ok': false,
        'error': '当前环境未注入转写执行器（transcribeExecutor）。',
      };
    }
    return await _transcribeExecutor(args);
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
