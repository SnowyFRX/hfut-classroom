import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/agent/agent_config.dart';
import 'package:hfut_live/agent/classroom_agent.dart';
import 'package:hfut_live/agent/cli_tools.dart';
import 'package:hfut_live/classroom_core/store.dart';
import 'package:hfut_live/cli/store.dart';

class _MockOpenAiAdapter implements HttpClientAdapter {
  final List<Map<String, dynamic>> requests = [];
  final List<Map<String, dynamic>> Function(int callIndex, Map<String, dynamic> body)?
      onChatCompletions;
  int _callCount = 0;

  _MockOpenAiAdapter({this.onChatCompletions});

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final chunks = <int>[];
    if (requestStream != null) {
      await for (final chunk in requestStream) {
        chunks.addAll(chunk);
      }
    }
    final rawBody = utf8.decode(chunks);
    final body = rawBody.isEmpty
        ? <String, dynamic>{}
        : Map<String, dynamic>.from(jsonDecode(rawBody) as Map);
    requests.add(body);

    final index = _callCount++;
    final choices = onChatCompletions != null
        ? onChatCompletions!(index, body)
        : [
            {
              'index': 0,
              'message': {'role': 'assistant', 'content': '默认响应'},
              'finish_reason': 'stop',
            },
          ];

    final payload = jsonEncode({
      'id': 'chatcmpl_mock_$index',
      'object': 'chat.completion',
      'created': 1700000000,
      'model': body['model'] ?? 'qwen-plus',
      'choices': choices,
      'usage': {
        'prompt_tokens': 10,
        'completion_tokens': 10,
        'total_tokens': 20,
      },
    });

    return ResponseBody.fromString(
      payload,
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json; charset=utf-8'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late Directory tempDir;
  late AgentStore store;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('hfut_agent_core_test_');
    store = AgentStore(tempDir.path);
    await store.initialize();
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('AgentConfigStore 读取配置与 API Key 回退逻辑', () async {
    final secrets = <String, String>{'dashscope_key': 'sk-dashscope-fallback'};
    final configStore = AgentConfigStore(
      store,
      readSecret: (key) async => secrets[key] ?? '',
    );

    // 1. 默认配置
    final initial = await configStore.loadConfig();
    expect(initial.enabled, isTrue);
    expect(initial.autoAnswerSubmit, isFalse);
    expect(initial.autoSignSubmit, isTrue);
    expect(initial.maxSteps, 8);

    // 2. 优先 agent_api_key，为空回退 dashscope_key
    expect(await configStore.readApiKey(), 'sk-dashscope-fallback');
    secrets['agent_api_key'] = 'sk-agent-primary';
    expect(await configStore.readApiKey(), 'sk-agent-primary');

    // 3. 保存与重载配置（maxSteps 边界限制 1..16）
    await configStore.saveConfig(
      initial.copyWith(autoAnswerSubmit: true, maxSteps: 99),
    );
    final reloaded = await configStore.loadConfig();
    expect(reloaded.autoAnswerSubmit, isTrue);
    expect(reloaded.maxSteps, 16);
  });

  test('AgentConfigStore readSecret 抛异常时优雅返回空且不崩溃', () async {
    final throwingStore = AgentConfigStore(
      store,
      readSecret: (_) async => throw StateError('secret-tool unavailable'),
      environment: const {},
    );

    final apiKey = await throwingStore.readApiKey();
    final hasApiKey = apiKey.trim().isNotEmpty;
    expect(apiKey, isEmpty);
    expect(hasApiKey, isFalse);

    final envFallbackStore = AgentConfigStore(
      store,
      readSecret: (_) async => throw StateError('secret-tool unavailable'),
      environment: const {
        'HFUT_AGENT_API_KEY': 'sk-env-agent',
        'DASHSCOPE_API_KEY': 'sk-env-dashscope',
      },
    );
    expect(await envFallbackStore.readApiKey(), 'sk-env-agent');

    final dashscopeEnvStore = AgentConfigStore(
      store,
      readSecret: (_) async => throw StateError('secret-tool unavailable'),
      environment: const {'DASHSCOPE_API_KEY': 'sk-env-dashscope'},
    );
    expect(await dashscopeEnvStore.readApiKey(), 'sk-env-dashscope');

    final partialStore = AgentConfigStore(
      store,
      readSecret: (key) async {
        if (key == AgentConfigStore.apiKeySecretName) {
          throw StateError('primary secret unavailable');
        }
        return 'sk-fallback-ok';
      },
      environment: const {},
    );
    expect(await partialStore.readApiKey(), 'sk-fallback-ok');
  });

  test('Mock OpenAI 多轮 tool_calls 执行并持久化 AgentRunRecord 与 traces', () async {
    final configStore = AgentConfigStore(
      store,
      readSecret: (key) async => key == 'agent_api_key' ? 'sk-test-key' : '',
    );
    final alerts = <Map<String, dynamic>>[];

    final adapter = _MockOpenAiAdapter(
      onChatCompletions: (callIndex, body) {
        if (callIndex == 0) {
          return [
            {
              'index': 0,
              'message': {
                'role': 'assistant',
                'content': '',
                'tool_calls': [
                  {
                    'id': 'call_courses_1',
                    'type': 'function',
                    'function': {
                      'name': 'helper_list_courses',
                      'arguments': jsonEncode({'platform': 'all'}),
                    },
                  },
                ],
              },
              'finish_reason': 'tool_calls',
            },
          ];
        }
        if (callIndex == 1) {
          return [
            {
              'index': 0,
              'message': {
                'role': 'assistant',
                'content': '',
                'tool_calls': [
                  {
                    'id': 'call_cli_1',
                    'type': 'function',
                    'function': {
                      'name': 'cli_execute',
                      'arguments': jsonEncode({
                        'command': 'sessions list',
                        'args': ['--date', 'today'],
                      }),
                    },
                  },
                  {
                    'id': 'call_push_1',
                    'type': 'function',
                    'function': {
                      'name': 'push_notification',
                      'arguments': jsonEncode({
                        'category': 'lesson_start',
                        'title': '课程提醒',
                        'body': '今日课程已就绪',
                      }),
                    },
                  },
                ],
              },
              'finish_reason': 'tool_calls',
            },
          ];
        }
        return [
          {
            'index': 0,
            'message': {
              'role': 'assistant',
              'content': '已为你查询今日课表与课程列表，并发送了提醒。',
            },
            'finish_reason': 'stop',
          },
        ];
      },
    );

    final dio = Dio()..httpClientAdapter = adapter;
    final agent = ClassroomAgent(
      configStore: configStore,
      helperStore: HelperStore(store),
      dio: dio,
      onPushAlert: (category, title, body, meta) {
        alerts.add({'category': category, 'title': title, 'body': body});
      },
      cliExecutor: (command, args) async {
        expect(command, 'sessions list');
        expect(args, ['--date', 'today']);
        return {
          'sessions': [
            {'id': 's1', 'courseName': '编译原理'},
          ],
        };
      },
    );

    final record = await agent.runPrompt('帮我查看今天有什么课并推送提醒');

    expect(record.ok, isTrue);
    expect(record.reply, '已为你查询今日课表与课程列表，并发送了提醒。');
    expect(record.traces.length, 3);
    expect(
      record.traces.map((t) => t.tool).toList(),
      ['helper_list_courses', 'cli_execute', 'push_notification'],
    );
    expect(record.traces.every((t) => t.ok), isTrue);
    expect(alerts.length, 1);
    expect(alerts.first['category'], 'lesson_start');
    expect(adapter.requests.length, 3);

    // 验证持久化到 agent-runs.json
    final persisted = await configStore.loadRuns();
    expect(persisted.length, 1);
    expect(persisted.first.id, record.id);
    expect(persisted.first.traces.length, 3);
  });

  test('权限边界测试：autoAnswerSubmit=false 与 autoSignSubmit=false 拒绝越权自动提交', () async {
    final alerts = <Map<String, dynamic>>[];
    final toolbox = AgentCliToolbox(
      store: store,
      config: const AgentConfig(
        autoAnswerSubmit: false,
        autoSignSubmit: false,
      ),
      onPushAlert: (category, title, body, meta) {
        alerts.add({
          'category': category,
          'title': title,
          'body': body,
          'meta': meta,
        });
      },
      cliExecutor: (command, args) async {
        fail('策略禁止时不应执行实际 CLI 写命令: $command');
      },
    );

    // 1. solve_classroom_task 请求 submit=true，应被降级为草稿
    final solveRes = await toolbox.executeTool('solve_classroom_task', {
      'platform': 'chaoxing',
      'title': '随堂测试 1',
      'content': '1+1=?\nA. 1\nB. 2',
      'draftAnswer': '建议选 B（2）',
      'submit': true,
      'courseId': 'c1',
      'classId': 'cls1',
    });
    expect(solveRes['ok'], isTrue);
    expect(solveRes['submitted'], isFalse);
    expect(solveRes['mode'], 'draft');
    expect(solveRes['policyBlocked'], isTrue);
    expect(solveRes['draftAnswer'], '建议选 B（2）');
    expect(alerts.length, 1);
    expect(alerts.first['category'], 'auto_answer');

    // 2. cli_execute('helper sign qr') 在 autoSignSubmit=false 时应被拒绝
    final signRes = await toolbox.executeTool('cli_execute', {
      'command': 'helper sign qr',
      'args': ['--content', 'https://mobilelearn.chaoxing.com/widget/sign/e?id=123'],
    });
    expect(signRes['ok'], isFalse);
    expect(signRes['policyBlocked'], isTrue);
    expect(signRes['mode'], 'read_only');

    // 3. 非白名单命令应被拒绝
    final deniedRes = await toolbox.executeTool('cli_execute', {
      'command': 'auth login',
    });
    expect(deniedRes['ok'], isFalse);
    expect(deniedRes['policyBlocked'], isTrue);
  });

  test('异常回调测试：无 API Key 时 handleAnomalyCallback 仍兜底触发 onPushAlert', () async {
    final configStore = AgentConfigStore(
      store,
      readSecret: (_) async => '',
      environment: const {},
    );
    final alerts = <Map<String, dynamic>>[];

    final agent = ClassroomAgent(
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

    final record = await agent.handleAnomalyCallback(
      source: 'rain_ws',
      error: 'WebSocket 连接超时（504）',
      details: {'lessonId': 'lesson_42'},
    );

    expect(record.ok, isTrue);
    expect(record.trigger, 'anomaly');
    expect(alerts.length, 1);
    expect(alerts.first['category'], 'system');
    expect(alerts.first['title'], contains('rain_ws'));
    expect(alerts.first['body'], contains('WebSocket 连接超时'));
    expect((alerts.first['meta'] as Map)['fallback'], isTrue);
  });

  test('课后总结开关关闭时跳过，且签到失败自动触发异常推送', () async {
    final configStore = AgentConfigStore(
      store,
      readSecret: (_) async => '',
      environment: const {},
    );
    await configStore.saveConfig(
      const AgentConfig(
        autoAnalyzeOnEnd: false,
        autoSignSubmit: true,
        pushAnomalies: true,
      ),
    );

    final alerts = <Map<String, dynamic>>[];
    final agent = ClassroomAgent(
      configStore: configStore,
      onPushAlert: (category, title, body, meta) {
        alerts.add({'category': category, 'title': title, 'body': body});
      },
      cliExecutor: (command, args) async {
        throw StateError('Cookie 已过期');
      },
    );

    final lessonRecord = await agent.handleLessonEndedCallback(
      sessionId: 'sess_1',
      courseName: '操作系统',
    );
    expect(lessonRecord.ok, isTrue);
    expect(lessonRecord.reply, contains('已跳过'));

    final signRecord = await agent.handleSignCallback(
      qrText: 'https://mobilelearn.chaoxing.com/widget/sign/e?id=999',
      courseName: '操作系统',
    );
    expect(signRecord.ok, isFalse);
    expect(alerts.length, 1);
    expect(alerts.first['category'], 'system');
    expect(alerts.first['body'], contains('Cookie 已过期'));
  });
}
