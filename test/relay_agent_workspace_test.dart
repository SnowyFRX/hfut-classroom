import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/agent/agent_models.dart';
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
  final List<Map<String, dynamic>> capturedBodies = [];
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
    capturedBodies.add(body);
    final index = _callCount++;
    final choices = onChatCompletions(index, body);

    if (body['stream'] == true) {
      final buffer = StringBuffer();
      final msg = choices.first['message'] as Map<String, dynamic>;
      final toolCalls = msg['tool_calls'] as List?;
      final content = msg['content']?.toString();
      if (toolCalls != null && toolCalls.isNotEmpty) {
        final tc = toolCalls.first as Map<String, dynamic>;
        final fn = tc['function'] as Map<String, dynamic>;
        buffer.writeln(
          'data: ${jsonEncode({
            'id': 'chatcmpl_stream_$index',
            'object': 'chat.completion.chunk',
            'created': 1700000000,
            'model': body['model'] ?? 'qwen-plus',
            'choices': [
              {
                'index': 0,
                'delta': {
                  'role': 'assistant',
                  'tool_calls': [
                    {
                      'index': 0,
                      'id': tc['id'],
                      'type': 'function',
                      'function': {
                        'name': fn['name'],
                        'arguments': fn['arguments'],
                      },
                    },
                  ],
                },
                'finish_reason': null,
              },
            ],
          })}\n',
        );
        buffer.writeln(
          'data: ${jsonEncode({
            'id': 'chatcmpl_stream_$index',
            'object': 'chat.completion.chunk',
            'created': 1700000000,
            'model': body['model'] ?? 'qwen-plus',
            'choices': [
              {'index': 0, 'delta': <String, dynamic>{}, 'finish_reason': 'tool_calls'},
            ],
          })}\n',
        );
      } else {
        buffer.writeln(
          'data: ${jsonEncode({
            'id': 'chatcmpl_stream_$index',
            'object': 'chat.completion.chunk',
            'created': 1700000000,
            'model': body['model'] ?? 'qwen-plus',
            'choices': [
              {
                'index': 0,
                'delta': {'role': 'assistant', 'content': content ?? ''},
                'finish_reason': null,
              },
            ],
          })}\n',
        );
        buffer.writeln(
          'data: ${jsonEncode({
            'id': 'chatcmpl_stream_$index',
            'object': 'chat.completion.chunk',
            'created': 1700000000,
            'model': body['model'] ?? 'qwen-plus',
            'choices': [
              {'index': 0, 'delta': <String, dynamic>{}, 'finish_reason': 'stop'},
            ],
          })}\n',
        );
      }
      buffer.writeln('data: [DONE]\n');
      return ResponseBody.fromString(
        buffer.toString(),
        200,
        headers: {
          Headers.contentTypeHeader: ['text/event-stream; charset=utf-8'],
        },
      );
    }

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
  int mockMode = 0;
  const ownerKey = '0123456789abcdef0123456789abcdef';

  setUp(() async {
    mockMode = 0;
    tempDir = await Directory.systemTemp.createTemp('relay_agent_ws_test_');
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
        if (mockMode == 1 && index == 0) {
          return [
            {
              'index': 0,
              'message': {
                'role': 'assistant',
                'content': null,
                'tool_calls': [
                  {
                    'id': 'call_cli_1',
                    'type': 'function',
                    'function': {
                      'name': 'cli_execute',
                      'arguments': jsonEncode({'command': 'sessions list'}),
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
              'content': '已完成处理：${mockMode == 1 ? "流式工具调用结束" : "普通回复"}',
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
      onScheduledTranscribe: (task) async => AgentTranscribeResult(
        ok: true,
        sessionId: task.sessionId ?? 'sess_rec_999',
        courseName: task.courseFilter.isEmpty ? '高等数学' : task.courseFilter,
        transcriptPath: '${tempDir.path}/transcript.txt',
        transcriptText: '[00:00] 今天讲解多元函数微分学与泰勒展开。',
      ),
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
    deviceToken =
        (claimRes.data!['data'] as Map<String, dynamic>)['token'] as String;

    await client.put<Map<String, dynamic>>(
      '/v1/agent/config',
      data: {
        'enabled': true,
        'apiKey': 'sk-mock-workspace-key',
        'model': 'qwen-plus',
      },
      options: Options(headers: {'Authorization': 'Bearer $deviceToken'}),
    );
  });

  tearDown(() async {
    await server.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Options authOptions() =>
      Options(headers: {'Authorization': 'Bearer $deviceToken'});

  test('SSE /v1/agent/run/stream 推送 tool_start、tool_end 与 done 事件', () async {
    mockMode = 1;
    final res = await client.post<ResponseBody>(
      '/v1/agent/run/stream',
      data: {'prompt': '列出当前会话', 'sessionId': 'sess_stream_1'},
      options: Options(
        headers: {'Authorization': 'Bearer $deviceToken'},
        responseType: ResponseType.stream,
      ),
    );

    expect(res.statusCode, 200);
    expect(
      res.headers.value(Headers.contentTypeHeader),
      contains('text/event-stream'),
    );

    final rawBytes = <int>[];
    await for (final chunk in res.data!.stream) {
      rawBytes.addAll(chunk);
    }
    final sseText = utf8.decode(rawBytes);
    final events = sseText
        .split('\n\n')
        .map((block) => block.trim())
        .where((block) => block.startsWith('data:'))
        .map(
          (block) =>
              jsonDecode(block.substring(5).trim()) as Map<String, dynamic>,
        )
        .toList();

    final types = events.map((e) => e['type']).toList();
    expect(types, contains('tool_start'));
    expect(types, contains('tool_end'));
    expect(types.last, 'done');
    final doneEvent = events.last;
    expect(doneEvent['text'], contains('流式工具调用结束'));
    expect((doneEvent['record'] as Map)['ok'], isTrue);
  });

  test('POST /v1/agent/run 支持大附件与 sessionId，且普通接口保持 24KB 限制', () async {
    final largeBase64 = base64Encode(List<int>.filled(30000, 65));
    final runRes = await client.post<Map<String, dynamic>>(
      '/v1/agent/run',
      data: {
        'prompt': '请分析这张课堂板书图片',
        'sessionId': 'sess_attach_1',
        'attachments': [
          {
            'id': 'att_img_1',
            'name': 'board.png',
            'mimeType': 'image/png',
            'kind': 'image',
            'size': 30000,
            'base64Data': largeBase64,
          },
        ],
      },
      options: authOptions(),
    );

    expect(runRes.statusCode, 200);
    expect(runRes.data!['success'], isTrue);
    expect((runRes.data!['data'] as Map)['ok'], isTrue);

    try {
      final tooLargeTplRes = await client.post<Map<String, dynamic>>(
        '/v1/agent/templates',
        data: {'name': '超大模板', 'content': 'A' * 30000},
        options: authOptions(),
      );
      expect(tooLargeTplRes.statusCode, 413);
    } on DioException catch (e) {
      // 服务端在读取到超过 24KB 时立即中断请求体并返回 413，Windows loopback 可能直接触发连接关闭
      expect(
        e.response?.statusCode == 413 ||
            e.type == DioExceptionType.connectionError,
        isTrue,
      );
    }
  });

  test('GET /v1/agent/sessions 与 DELETE /v1/agent/sessions/:id 管理多会话', () async {
    await client.post<Map<String, dynamic>>(
      '/v1/agent/run',
      data: {'prompt': '第一轮问题', 'sessionId': 'sess_keep_1'},
      options: authOptions(),
    );

    final listRes = await client.get<Map<String, dynamic>>(
      '/v1/agent/sessions',
      options: authOptions(),
    );
    expect(listRes.statusCode, 200);
    final items = (listRes.data!['data'] as Map)['items'] as List;
    expect(items.any((s) => (s as Map)['id'] == 'sess_keep_1'), isTrue);

    final delRes = await client.delete<Map<String, dynamic>>(
      '/v1/agent/sessions/sess_keep_1',
      options: authOptions(),
    );
    expect(delRes.statusCode, 200);
    expect((delRes.data!['data'] as Map)['deleted'], isTrue);

    final listAfter = await client.get<Map<String, dynamic>>(
      '/v1/agent/sessions',
      options: authOptions(),
    );
    final itemsAfter = (listAfter.data!['data'] as Map)['items'] as List;
    expect(itemsAfter.any((s) => (s as Map)['id'] == 'sess_keep_1'), isFalse);
  });

  test('GET/POST/DELETE /v1/agent/templates 管理提示词模板', () async {
    final listRes = await client.get<Map<String, dynamic>>(
      '/v1/agent/templates',
      options: authOptions(),
    );
    expect(listRes.statusCode, 200);
    final builtins = (listRes.data!['data'] as Map)['items'] as List;
    expect(builtins.isNotEmpty, isTrue);

    final createRes = await client.post<Map<String, dynamic>>(
      '/v1/agent/templates',
      data: {
        'id': 'tpl_custom_1',
        'name': '高数重点提炼',
        'category': '课堂总结',
        'description': '提炼公式与例题',
        'content': '请总结《{{course}}》重点公式。',
      },
      options: authOptions(),
    );
    expect(createRes.statusCode, 200);
    expect((createRes.data!['data'] as Map)['id'], 'tpl_custom_1');

    final listAfterCreate = await client.get<Map<String, dynamic>>(
      '/v1/agent/templates',
      options: authOptions(),
    );
    final items = (listAfterCreate.data!['data'] as Map)['items'] as List;
    expect(items.any((t) => (t as Map)['id'] == 'tpl_custom_1'), isTrue);

    final delRes = await client.delete<Map<String, dynamic>>(
      '/v1/agent/templates/tpl_custom_1',
      options: authOptions(),
    );
    expect(delRes.statusCode, 200);

    final listAfterDel = await client.get<Map<String, dynamic>>(
      '/v1/agent/templates',
      options: authOptions(),
    );
    final itemsAfterDel = (listAfterDel.data!['data'] as Map)['items'] as List;
    expect(
      itemsAfterDel.any((t) => (t as Map)['id'] == 'tpl_custom_1'),
      isFalse,
    );
  });

  test('/v1/agent/schedules 增改查删及 /run 触发定时转文字与通知推送', () async {
    final createRes = await client.post<Map<String, dynamic>>(
      '/v1/agent/schedules',
      data: {
        'id': 'sched_asr_1',
        'name': '每晚高数转文字',
        'kind': 'transcribe',
        'cronExpr': '0 22 * * 1-5',
        'courseFilter': '高等数学',
        'sessionId': 'sess_course_101',
        'autoSummarizeAfterTranscribe': true,
        'notifyOnComplete': true,
      },
      options: authOptions(),
    );
    expect(createRes.statusCode, 200);
    expect((createRes.data!['data'] as Map)['id'], 'sched_asr_1');

    final listRes = await client.get<Map<String, dynamic>>(
      '/v1/agent/schedules',
      options: authOptions(),
    );
    expect(listRes.statusCode, 200);
    expect(((listRes.data!['data'] as Map)['items'] as List).length, 1);

    final putRes = await client.put<Map<String, dynamic>>(
      '/v1/agent/schedules/sched_asr_1',
      data: {'name': '每晚高数转文字（已更新）'},
      options: authOptions(),
    );
    expect(putRes.statusCode, 200);
    expect((putRes.data!['data'] as Map)['name'], '每晚高数转文字（已更新）');

    final toggleOff = await client.post<Map<String, dynamic>>(
      '/v1/agent/schedules/sched_asr_1/toggle',
      data: {'enabled': false},
      options: authOptions(),
    );
    expect(toggleOff.statusCode, 200);
    expect((toggleOff.data!['data'] as Map)['enabled'], isFalse);

    final toggleOn = await client.post<Map<String, dynamic>>(
      '/v1/agent/schedules/sched_asr_1/toggle',
      options: authOptions(),
    );
    expect(toggleOn.statusCode, 200);
    expect((toggleOn.data!['data'] as Map)['enabled'], isTrue);

    final cfgRes = await client.get<Map<String, dynamic>>(
      '/v1/agent/config',
      options: authOptions(),
    );
    expect(cfgRes.statusCode, 200);
    final cfgData = cfgRes.data!['data'] as Map<String, dynamic>;
    expect(cfgData.containsKey('hasDashscopeKey'), isTrue);
    expect(cfgData['hasDashscopeKey'], isFalse);

    final runRes = await client.post<Map<String, dynamic>>(
      '/v1/agent/schedules/sched_asr_1/run',
      options: authOptions(),
    );
    expect(runRes.statusCode, 200);
    final runData = runRes.data!['data'] as Map<String, dynamic>;
    expect(runData['lastStatus'], 'ok');
    expect(runData['lastSummary'], contains('普通回复'));

    final notifRes = await client.get<Map<String, dynamic>>(
      '/v1/notifications',
      options: authOptions(),
    );
    expect(notifRes.statusCode, 200);
    final notifItems = (notifRes.data!['data'] as Map)['items'] as List;
    expect(
      notifItems.any(
        (n) =>
            (n as Map)['category'] == 'job_status' &&
            (n['title'] as String).contains('每晚高数转文字'),
      ),
      isTrue,
    );

    final delRes = await client.delete<Map<String, dynamic>>(
      '/v1/agent/schedules/sched_asr_1',
      options: authOptions(),
    );
    expect(delRes.statusCode, 200);

    final listAfterDel = await client.get<Map<String, dynamic>>(
      '/v1/agent/schedules',
      options: authOptions(),
    );
    expect(((listAfterDel.data!['data'] as Map)['items'] as List), isEmpty);
  });
}
