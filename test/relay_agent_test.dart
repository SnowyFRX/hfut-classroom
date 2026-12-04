import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/classroom_core/chaoxing_client.dart';
import 'package:hfut_live/classroom_core/rain_client.dart';
import 'package:hfut_live/classroom_core/store.dart';
import 'package:hfut_live/cli/store.dart';
import 'package:hfut_live/models/settings.dart';
import 'package:hfut_live/relay/server.dart';
import 'package:hfut_live/services/hfut_api.dart';

class _StubAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) handler;

  _StubAdapter(this.handler);

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => handler(options);
}

class _MockOpenAiAdapter implements HttpClientAdapter {
  final List<Map<String, dynamic>> Function(
    int callIndex,
    Map<String, dynamic> body,
  )
  onChatCompletions;
  int _callCount = 0;

  _MockOpenAiAdapter({required this.onChatCompletions});

  @override
  void close({bool force = false}) {}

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
    final raw = utf8.decode(chunks);
    final body = raw.isEmpty
        ? <String, dynamic>{}
        : Map<String, dynamic>.from(jsonDecode(raw) as Map);
    final index = _callCount++;
    final choices = onChatCompletions(index, body);
    return ResponseBody.fromString(
      jsonEncode({
        'id': 'chatcmpl_relay_$index',
        'object': 'chat.completion',
        'created': 1700000000,
        'model': body['model'] ?? 'qwen-plus',
        'choices': choices,
        'usage': {
          'prompt_tokens': 10,
          'completion_tokens': 10,
          'total_tokens': 20,
        },
      }),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json; charset=utf-8'],
      },
    );
  }
}

ResponseBody _jsonBody(Object data, {int status = 200}) {
  return ResponseBody.fromString(
    jsonEncode(data),
    status,
    headers: {
      Headers.contentTypeHeader: ['application/json; charset=utf-8'],
    },
  );
}

void main() {
  late Directory tempDir;
  late AgentStore agentStore;
  late HelperStore helperStore;
  late RelayServer server;
  late Dio client;
  late String deviceToken;
  late _MockOpenAiAdapter openAiAdapter;
  const ownerKey = '0123456789abcdef0123456789abcdef';

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('relay_agent_test_');
    agentStore = AgentStore(tempDir.path);
    await agentStore.initialize();
    helperStore = HelperStore(agentStore);

    final hfutDio = Dio()
      ..httpClientAdapter = _StubAdapter(
        (options) async => _jsonBody({'success': true, 'data': {}}),
      );
    final helperDio = Dio()
      ..httpClientAdapter = _StubAdapter(
        (options) async => _jsonBody({'code': 0, 'data': {}}),
      );

    openAiAdapter = _MockOpenAiAdapter(
      onChatCompletions: (index, body) {
        if (index == 0) {
          return [
            {
              'index': 0,
              'message': {
                'role': 'assistant',
                'content': null,
                'tool_calls': [
                  {
                    'id': 'call_push_1',
                    'type': 'function',
                    'function': {
                      'name': 'push_notification',
                      'arguments': jsonEncode({
                        'category': 'system',
                        'title': 'Agent 巡检通知',
                        'body': '已检查课程与账号状态，一切正常。',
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
              'content': '已完成巡检并推送通知。',
            },
            'finish_reason': 'stop',
          },
        ];
      },
    );
    final agentDio = Dio()..httpClientAdapter = openAiAdapter;

    final api = HfutApi(AppSettings(), client: hfutDio);
    await api.restoreToken('mock_school_token');

    server = RelayServer(
      api: api,
      store: agentStore,
      origin: Uri.parse('https://relay.example.com'),
      ownerKey: ownerKey,
      mediaHosts: const {'172.31.241.177'},
      readSecret: (key) async => switch (key) {
        'session_token' => 'mock_school_token',
        _ => await agentStore.secret(key),
      },
      chaoxing: HeadlessChaoxingClient(helperStore, dio: helperDio),
      rain: HeadlessRainClient(helperStore, dio: helperDio),
      agentDio: agentDio,
      agentEnvironment: const {},
    );
    final port = await server.start(port: 0);
    client = Dio(
      BaseOptions(
        baseUrl: 'http://127.0.0.1:$port',
        validateStatus: (_) => true,
      ),
    );

    final pairRes = await client.post<Map<String, dynamic>>('/v1/pair');
    final pairData = pairRes.data!['data'] as Map<String, dynamic>;
    final pairId = pairData['id'] as String;
    final verifier = pairData['verifier'] as String;

    await client.post<String>(
      '/pair/$pairId',
      data: 'key=$ownerKey',
      options: Options(contentType: 'application/x-www-form-urlencoded'),
    );
    final claimRes = await client.post<Map<String, dynamic>>(
      '/v1/pair/$pairId',
      data: {'verifier': verifier},
    );
    deviceToken = (claimRes.data!['data'] as Map<String, dynamic>)['token']
        as String;
  });

  tearDown(() async {
    await server.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Options authOptions() => Options(headers: {'Token': deviceToken});

  group('中继内置 Agent HTTP 接口', () {
    test('未携带设备 Token 访问 Agent 接口均返回 401', () async {
      final r1 = await client.get<Map<String, dynamic>>('/v1/agent/config');
      final r2 = await client.put<Map<String, dynamic>>(
        '/v1/agent/config',
        data: {'enabled': true},
      );
      final r3 = await client.post<Map<String, dynamic>>(
        '/v1/agent/run',
        data: {'prompt': 'hi'},
      );
      final r4 = await client.get<Map<String, dynamic>>('/v1/agent/runs');
      final r5 = await client.post<Map<String, dynamic>>(
        '/v1/agent/events',
        data: {'type': 'anomaly', 'error': 'test'},
      );

      expect(r1.statusCode, 401);
      expect(r2.statusCode, 401);
      expect(r3.statusCode, 401);
      expect(r4.statusCode, 401);
      expect(r5.statusCode, 401);
    });

    test('GET/PUT /v1/agent/config 持久化配置且不泄露明文 API Key', () async {
      final getInitial = await client.get<Map<String, dynamic>>(
        '/v1/agent/config',
        options: authOptions(),
      );
      expect(getInitial.statusCode, 200);
      final initialData = getInitial.data!['data'] as Map<String, dynamic>;
      expect(initialData['hasApiKey'], isFalse);

      const secretApiKey = 'sk-relay-secret-should-never-leak';
      final putRes = await client.put<Map<String, dynamic>>(
        '/v1/agent/config',
        data: {
          'enabled': true,
          'model': 'gpt-4o-mini',
          'autoAnswerSubmit': true,
          'maxSteps': 6,
          'apiKey': secretApiKey,
        },
        options: authOptions(),
      );
      expect(putRes.statusCode, 200);
      expect(jsonEncode(putRes.data), isNot(contains(secretApiKey)));

      final putData = putRes.data!['data'] as Map<String, dynamic>;
      expect(putData['hasApiKey'], isTrue);
      final putCfg = putData['config'] as Map<String, dynamic>;
      expect(putCfg['model'], 'gpt-4o-mini');
      expect(putCfg['autoAnswerSubmit'], isTrue);
      expect(putCfg['maxSteps'], 6);

      final getAfter = await client.get<Map<String, dynamic>>(
        '/v1/agent/config',
        options: authOptions(),
      );
      expect(getAfter.statusCode, 200);
      expect(jsonEncode(getAfter.data), isNot(contains(secretApiKey)));
      final afterData = getAfter.data!['data'] as Map<String, dynamic>;
      expect(afterData['hasApiKey'], isTrue);
      expect(await agentStore.secret('agent_api_key'), secretApiKey);
    });

    test('POST /v1/agent/run 执行 tool_calls 并可通过 GET /v1/agent/runs 查询', () async {
      await client.put<Map<String, dynamic>>(
        '/v1/agent/config',
        data: {'apiKey': 'sk-mock-key'},
        options: authOptions(),
      );

      final runRes = await client.post<Map<String, dynamic>>(
        '/v1/agent/run',
        data: {
          'prompt': '检查状态并发送一条系统通知',
          'history': [
            {'role': 'user', 'content': '你好'},
            {'role': 'assistant', 'content': '你好，请问有什么需要？'},
          ],
        },
        options: authOptions(),
      );
      expect(runRes.statusCode, 200);
      final runData = runRes.data!['data'] as Map<String, dynamic>;
      expect(runData['ok'], isTrue);
      expect(runData['reply'], '已完成巡检并推送通知。');

      final traces = (runData['traces'] as List).cast<Map<String, dynamic>>();
      expect(traces, isNotEmpty);
      expect(traces.first['tool'], 'push_notification');
      expect(traces.first['ok'], isTrue);

      final runsRes = await client.get<Map<String, dynamic>>(
        '/v1/agent/runs?limit=10',
        options: authOptions(),
      );
      expect(runsRes.statusCode, 200);
      final items =
          (runsRes.data!['data'] as Map<String, dynamic>)['items'] as List;
      expect(items, isNotEmpty);
      expect((items.first as Map<String, dynamic>)['id'], runData['id']);

      final notifyRes = await client.get<Map<String, dynamic>>(
        '/v1/notifications',
        options: authOptions(),
      );
      final notifyItems =
          (notifyRes.data!['data'] as Map<String, dynamic>)['items'] as List;
      expect(
        notifyItems.any(
          (item) => (item as Map<String, dynamic>)['title'] == 'Agent 巡检通知',
        ),
        isTrue,
      );
    });

    test('POST /v1/agent/events 触发异常回调并写入 notifications 队列', () async {
      final eventRes = await client.post<Map<String, dynamic>>(
        '/v1/agent/events',
        data: {
          'type': 'anomaly',
          'source': 'auto_scan_sign',
          'error': 'PPT 自动签到失败：登录态已失效',
          'details': {'courseId': 'c-101'},
        },
        options: authOptions(),
      );
      expect(eventRes.statusCode, 200);
      final record = eventRes.data!['data'] as Map<String, dynamic>;
      expect(record['ok'], isTrue);
      expect(record['trigger'], 'anomaly');

      final notifyRes = await client.get<Map<String, dynamic>>(
        '/v1/notifications',
        options: authOptions(),
      );
      expect(notifyRes.statusCode, 200);
      final items =
          (notifyRes.data!['data'] as Map<String, dynamic>)['items'] as List;
      expect(items, isNotEmpty);
      final alert = items.last as Map<String, dynamic>;
      expect(alert['category'], 'system');
      expect(alert['body'], contains('PPT 自动签到失败'));
    });
  });
}
