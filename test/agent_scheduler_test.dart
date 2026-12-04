import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/agent/agent_config.dart';
import 'package:hfut_live/agent/agent_scheduler.dart';
import 'package:hfut_live/agent/classroom_agent.dart';
import 'package:hfut_live/cli/store.dart';
import 'package:path/path.dart' as p;

class _MockOpenAiAdapter implements HttpClientAdapter {
  final List<Map<String, dynamic>> requests = [];
  final ResponseBody Function(int callIndex, Map<String, dynamic> body)
      onRequest;
  int _callCount = 0;

  _MockOpenAiAdapter({required this.onRequest});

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
    return onRequest(index, body);
  }

  @override
  void close({bool force = false}) {}

  static ResponseBody jsonChoices(List<Map<String, dynamic>> choices) {
    final payload = jsonEncode({
      'id': 'chatcmpl_mock',
      'object': 'chat.completion',
      'created': 1700000000,
      'model': 'qwen-plus',
      'choices': choices,
      'usage': {'prompt_tokens': 10, 'completion_tokens': 10, 'total_tokens': 20},
    });
    return ResponseBody.fromString(
      payload,
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json; charset=utf-8'],
      },
    );
  }

  static ResponseBody sseChunks(List<Map<String, dynamic>> chunks) {
    final lines = StringBuffer();
    for (final chunk in chunks) {
      lines.writeln('data: ${jsonEncode(chunk)}\n');
    }
    lines.writeln('data: [DONE]\n');
    final bytes = Uint8List.fromList(utf8.encode(lines.toString()));
    return ResponseBody(
      Stream<Uint8List>.value(bytes),
      200,
      headers: {
        Headers.contentTypeHeader: ['text/event-stream; charset=utf-8'],
      },
    );
  }
}

void main() {
  late Directory tempDir;
  late AgentStore store;
  late AgentConfigStore configStore;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('hfut_agent_sched_test_');
    store = AgentStore(tempDir.path);
    await store.initialize();
    configStore = AgentConfigStore(
      store,
      readSecret: (key) async =>
          key == AgentConfigStore.apiKeySecretName ? 'sk-test-key' : '',
    );
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('PromptTemplate 增删改与变量替换', () async {
    final builtins = await configStore.loadTemplates();
    expect(builtins.length, 5);
    expect(builtins.every((t) => t.isBuiltin), isTrue);

    final rendered = builtins.first.render({
      'course': '高等数学',
      'date': '2026-11-21',
      'sessionId': 'sess_001',
    });
    expect(rendered, contains('高等数学'));
    expect(rendered, contains('2026-11-21'));
    expect(rendered, contains('sess_001'));

    // 新增自定义模板
    final custom = PromptTemplate(
      id: 'custom_exam',
      name: '期末重点梳理',
      category: '复习备考',
      description: '自定义考前模板',
      content: '整理《{{course}}》在 {{date}} 前的重点。',
      isBuiltin: false,
      updatedAt: DateTime.now(),
    );
    await configStore.saveTemplate(custom);
    var all = await configStore.loadTemplates();
    expect(all.length, 6);
    expect(all.last.id, 'custom_exam');

    // 修改自定义模板
    await configStore.saveTemplate(custom.copyWith(name: '期末重点梳理 v2'));
    all = await configStore.loadTemplates();
    expect(all.where((t) => t.id == 'custom_exam').single.name, '期末重点梳理 v2');

    // 删除自定义模板
    await configStore.deleteTemplate('custom_exam');
    all = await configStore.loadTemplates();
    expect(all.length, 5);
  });

  test('AgentAttachment 文本/图片/音视频构建与校验', () async {
    final textFile = File(p.join(tempDir.path, 'notes.md'));
    await textFile.writeAsString('# 课堂笔记\n拉格朗日中值定理');
    final textAtt = await AgentAttachment.fromLocalFile(textFile);
    expect(textAtt.kind, AgentAttachment.kindText);
    expect(textAtt.mimeType, 'text/markdown');
    expect(textAtt.textContent, contains('拉格朗日中值定理'));

    final imgFile = File(p.join(tempDir.path, 'board.png'));
    final fakePng = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A]);
    await imgFile.writeAsBytes(fakePng);
    final imgAtt = await AgentAttachment.fromLocalFile(imgFile);
    expect(imgAtt.kind, AgentAttachment.kindImage);
    expect(imgAtt.mimeType, 'image/png');
    expect(imgAtt.base64Data, base64Encode(fakePng));

    final audioFile = File(p.join(tempDir.path, 'lecture.mp3'));
    await audioFile.writeAsBytes([1, 2, 3, 4]);
    final audioAtt = await AgentAttachment.fromLocalFile(audioFile);
    expect(audioAtt.kind, AgentAttachment.kindAudio);
    expect(audioAtt.localPath, audioFile.path);

    // 超过 4MB 的图片应抛出异常
    final hugeImg = File(p.join(tempDir.path, 'huge.jpg'));
    await hugeImg.writeAsBytes(Uint8List(AgentAttachment.maxImageBytes + 1));
    await expectLater(
      AgentAttachment.fromLocalFile(hugeImg),
      throwsA(isA<ArgumentError>()),
    );
  });

  test('runPromptStream 实时发出 tool_start/tool_end/text_delta/done 并写入多会话', () async {
    final adapter = _MockOpenAiAdapter(
      onRequest: (index, body) {
        if (index == 0) {
          return _MockOpenAiAdapter.sseChunks([
            {
              'id': 'chatcmpl_1',
              'object': 'chat.completion.chunk',
              'created': 1700000000,
              'model': 'qwen-plus',
              'choices': [
                {
                  'index': 0,
                  'delta': {
                    'role': 'assistant',
                    'tool_calls': [
                      {
                        'index': 0,
                        'id': 'call_transcribe_1',
                        'type': 'function',
                        'function': {
                          'name': 'transcribe_session',
                          'arguments': jsonEncode({
                            'sessionId': 'sess_asr_1',
                            'channel': 'ppt',
                          }),
                        },
                      },
                    ],
                  },
                  'finish_reason': null,
                },
              ],
            },
            {
              'id': 'chatcmpl_1',
              'object': 'chat.completion.chunk',
              'created': 1700000000,
              'model': 'qwen-plus',
              'choices': [
                {'index': 0, 'delta': {}, 'finish_reason': 'tool_calls'},
              ],
            },
          ]);
        }

        return _MockOpenAiAdapter.sseChunks([
          {
            'id': 'chatcmpl_2',
            'object': 'chat.completion.chunk',
            'created': 1700000001,
            'model': 'qwen-plus',
            'choices': [
              {
                'index': 0,
                'delta': {'role': 'assistant', 'content': '转写完成，'},
                'finish_reason': null,
              },
            ],
          },
          {
            'id': 'chatcmpl_2',
            'object': 'chat.completion.chunk',
            'created': 1700000001,
            'model': 'qwen-plus',
            'choices': [
              {
                'index': 0,
                'delta': {'content': '重点已整理。'},
                'finish_reason': null,
              },
            ],
          },
          {
            'id': 'chatcmpl_2',
            'object': 'chat.completion.chunk',
            'created': 1700000001,
            'model': 'qwen-plus',
            'choices': [
              {'index': 0, 'delta': {}, 'finish_reason': 'stop'},
            ],
          },
        ]);
      },
    );

    final dio = Dio()..httpClientAdapter = adapter;
    var transcribeCalled = false;
    final agent = ClassroomAgent(
      configStore: configStore,
      dio: dio,
      transcribeExecutor: (args) async {
        transcribeCalled = true;
        return {
          'ok': true,
          'sessionId': args['sessionId'],
          'text': '今天讲解了特征值与特征向量。',
        };
      },
    );

    final imgAtt = AgentAttachment(
      id: 'att_img_1',
      name: 'slide.png',
      mimeType: 'image/png',
      kind: AgentAttachment.kindImage,
      size: 4,
      base64Data: base64Encode([1, 2, 3, 4]),
    );

    final events = await agent
        .runPromptStream(
          '请帮我转写这节课并结合截图总结重点',
          sessionId: 'chat_001',
          attachments: [imgAtt],
        )
        .toList();

    expect(transcribeCalled, isTrue);
    expect(
      events.map((e) => e.type),
      containsAllInOrder([
        AgentStreamEvent.typeToolStart,
        AgentStreamEvent.typeToolEnd,
        AgentStreamEvent.typeTextDelta,
        AgentStreamEvent.typeDone,
      ]),
    );

    final toolStart =
        events.firstWhere((e) => e.type == AgentStreamEvent.typeToolStart);
    expect(toolStart.toolName, 'transcribe_session');
    expect(toolStart.toolArgs?['sessionId'], 'sess_asr_1');

    final toolEnd =
        events.firstWhere((e) => e.type == AgentStreamEvent.typeToolEnd);
    expect(toolEnd.toolOk, isTrue);
    expect(toolEnd.toolOutput, contains('特征值'));

    final deltas = events
        .where((e) => e.type == AgentStreamEvent.typeTextDelta)
        .map((e) => e.text)
        .join();
    expect(deltas, '转写完成，重点已整理。');

    final done = events.last;
    expect(done.type, AgentStreamEvent.typeDone);
    expect(done.record?.ok, isTrue);
    expect(done.record?.reply, '转写完成，重点已整理。');

    // 验证多模态图片已随请求发出
    final firstUserMsg = (adapter.requests.first['messages'] as List)
        .where((m) => m['role'] == 'user')
        .first as Map;
    expect(firstUserMsg['content'], isA<List>());
    final parts = firstUserMsg['content'] as List;
    expect(parts.any((part) => part['type'] == 'image_url'), isTrue);

    // 验证已持久化到多会话存储
    final session = await agent.getSession('chat_001');
    expect(session, isNotNull);
    expect(session!.messages.length, 2);
    expect(session.messages.first.attachments.length, 1);
    expect(session.messages.last.text, '转写完成，重点已整理。');
    expect(session.messages.last.traces.length, 1);
  });

  test('AgentTaskScheduler Cron 校验与 runNow 定时转文字 + 自动总结 + 推送', () async {
    final adapter = _MockOpenAiAdapter(
      onRequest: (index, body) {
        if (index == 0) {
          return _MockOpenAiAdapter.jsonChoices([
            {
              'index': 0,
              'message': {
                'role': 'assistant',
                'content': null,
                'tool_calls': [
                  {
                    'id': 'call_save_sum',
                    'type': 'function',
                    'function': {
                      'name': 'analyze_and_save_summary',
                      'arguments': jsonEncode({
                        'sessionId': 'sess_linear_01',
                        'title': '线性代数课后总结',
                        'markdown': '# 线性代数\n- 矩阵求逆\n- 作业：习题3.2',
                      }),
                    },
                  },
                ],
              },
              'finish_reason': 'tool_calls',
            },
          ]);
        }
        return _MockOpenAiAdapter.jsonChoices([
          {
            'index': 0,
            'message': {
              'role': 'assistant',
              'content': '已完成线性代数转写内容总结并保存。',
            },
            'finish_reason': 'stop',
          },
        ]);
      },
    );

    final dio = Dio()..httpClientAdapter = adapter;
    final alerts = <Map<String, dynamic>>[];

    final agent = ClassroomAgent(
      configStore: configStore,
      dio: dio,
      onPushAlert: (category, title, body, meta) {
        alerts.add({'category': category, 'title': title, 'body': body});
      },
    );

    final scheduler = AgentTaskScheduler(
      configStore: configStore,
      agent: agent,
      onTranscribeTask: (task) async {
        return const AgentTranscribeResult(
          ok: true,
          sessionId: 'sess_linear_01',
          courseName: '线性代数',
          transcriptText: '今天主要讲解了矩阵求逆与初等行变换，课后作业习题3.2。',
        );
      },
      onPushAlert: (category, title, body, meta) {
        alerts.add({'category': category, 'title': title, 'body': body});
      },
    );

    expect(scheduler.validateCron('0 21 * * 1-5'), isTrue);
    expect(scheduler.validateCron('*/15 * * * *'), isTrue);
    expect(scheduler.validateCron('invalid cron'), isFalse);
    expect(scheduler.validateCron('* * *'), isFalse);

    const task = AgentScheduledTask(
      id: 'task_linear_nightly',
      name: '每晚线性代数自动转写总结',
      kind: AgentScheduledTask.kindTranscribe,
      cronExpr: '0 21 * * 1-5',
      enabled: true,
      courseFilter: '线性代数',
      channel: 'ppt',
      templateId: 'builtin_lesson_notes',
      autoSummarizeAfterTranscribe: true,
      notifyOnComplete: true,
    );
    await configStore.saveSchedule(task);

    await scheduler.start();
    expect(scheduler.isRunning, isTrue);

    final updated = await scheduler.runNow('task_linear_nightly');
    expect(updated.lastStatus, 'ok');
    expect(updated.lastRunAt, isNotNull);
    expect(updated.lastSummary, contains('已完成线性代数转写内容总结'));

    expect(alerts, isNotEmpty);
    expect(alerts.last['category'], 'job_status');
    expect(alerts.last['title'], contains('定时转写与总结'));

    // 验证持久化状态
    final savedTasks = await configStore.loadSchedules();
    expect(savedTasks.single.lastStatus, 'ok');

    await scheduler.stop();
    expect(scheduler.isRunning, isFalse);
  });
}
