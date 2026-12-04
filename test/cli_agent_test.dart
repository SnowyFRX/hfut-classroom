import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/agent/agent_config.dart';
import 'package:hfut_live/cli/cli.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('hfut_cli_agent_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<CliContext> makeContext(List<String> rawArgs) async {
    final args = cliParser().parse(['--data-dir', tempDir.path, ...rawArgs]);
    return CliContext.create(args);
  }

  test('capabilities 包含全部 agent 新命令且 cliParser 支持新选项', () {
    for (final cmd in [
      'agent config',
      'agent run',
      'agent analyze',
      'agent event',
      'agent runs',
      'agent templates list',
      'agent templates save',
      'agent templates delete',
      'agent schedules list',
      'agent schedules add',
      'agent schedules toggle',
      'agent schedules run',
      'agent schedules delete',
    ]) {
      expect(commandHelp.containsKey(cmd), isTrue, reason: '缺少命令: $cmd');
    }

    final parsed = cliParser().parse([
      '--prompt',
      '总结课堂重点',
      '--base-url',
      'https://example.com/v1',
      '--model',
      'qwen-max',
      '--auto-answer-submit',
      'true',
      '--auto-sign-submit',
      'false',
      '--auto-analyze',
      'true',
      '--push-anomalies',
      'false',
      '--max-steps',
      '6',
      '--error',
      'network timeout',
      '--source',
      'scanner',
      '--api-key-stdin',
      '--template-id',
      'builtin_lesson_notes',
      '--id',
      'item_1',
      '--category',
      '笔记',
      '--description',
      '自动整理笔记',
      '--cron',
      '0 21 * * 1-5',
      '--run-at',
      '2026-11-21T21:00:00Z',
      '--auto-summarize',
      'false',
    ]);
    expect(parsed['prompt'], '总结课堂重点');
    expect(parsed['base-url'], 'https://example.com/v1');
    expect(parsed['model'], 'qwen-max');
    expect(parsed['auto-answer-submit'], 'true');
    expect(parsed['auto-sign-submit'], 'false');
    expect(parsed['auto-analyze'], 'true');
    expect(parsed['push-anomalies'], 'false');
    expect(parsed['max-steps'], '6');
    expect(parsed['error'], 'network timeout');
    expect(parsed['source'], 'scanner');
    expect(parsed['api-key-stdin'], isTrue);
    expect(parsed['template-id'], 'builtin_lesson_notes');
    expect(parsed['id'], 'item_1');
    expect(parsed['category'], '笔记');
    expect(parsed['description'], '自动整理笔记');
    expect(parsed['cron'], '0 21 * * 1-5');
    expect(parsed['run-at'], '2026-11-21T21:00:00Z');
    expect(parsed['auto-summarize'], 'false');
  });

  test('agent config 支持本地读写持久化且绝不输出明文 API Key', () async {
    const secretKey = 'sk-super-secret-agent-key-12345';
    final ctxInit = await makeContext(['agent', 'config']);
    await ctxInit.store.setSecret(AgentConfigStore.apiKeySecretName, secretKey);

    final updated = await ctxInit.dispatch('agent config') as Map<String, dynamic>;
    expect(updated['hasApiKey'], isTrue);
    expect(jsonEncode(updated).contains(secretKey), isFalse);

    final ctxWrite = await makeContext([
      '--base-url',
      'https://mock.llm.local/v1',
      '--model',
      'qwen-turbo',
      '--enabled',
      'false',
      '--auto-answer-submit',
      'true',
      '--auto-sign-submit',
      'false',
      '--auto-analyze',
      'false',
      '--push-anomalies',
      'true',
      '--max-steps',
      '12',
      'agent',
      'config',
    ]);
    final writeResult =
        await ctxWrite.dispatch('agent config') as Map<String, dynamic>;
    expect(writeResult['hasApiKey'], isTrue);
    expect(jsonEncode(writeResult).contains(secretKey), isFalse);

    final ctxRead = await makeContext(['agent', 'config']);
    final readResult =
        await ctxRead.dispatch('agent config') as Map<String, dynamic>;
    final cfg = Map<String, dynamic>.from(readResult['config'] as Map);
    expect(cfg['baseUrl'], 'https://mock.llm.local/v1');
    expect(cfg['model'], 'qwen-turbo');
    expect(cfg['enabled'], isFalse);
    expect(cfg['autoAnswerSubmit'], isTrue);
    expect(cfg['autoSignSubmit'], isFalse);
    expect(cfg['autoAnalyzeOnEnd'], isFalse);
    expect(cfg['pushAnomalies'], isTrue);
    expect(cfg['maxSteps'], 12);
    expect(readResult['hasApiKey'], isTrue);
    expect(jsonEncode(readResult).contains(secretKey), isFalse);
  });

  test('agent event --kind anomaly 无 API Key 时确定性兜底输出告警 JSON 且 agent runs 可查询',
      () async {
    // 禁用 Agent 以确保即使宿主环境存在 DASHSCOPE_API_KEY 也稳定触发确定性兜底
    final disableCtx = await makeContext([
      '--enabled',
      'false',
      'agent',
      'config',
    ]);
    await disableCtx.dispatch('agent config');

    final ctxEvent = await makeContext([
      '--kind',
      'anomaly',
      '--source',
      'scan_watch',
      '--error',
      'ffmpeg 帧抽取超时',
      'agent',
      'event',
    ]);
    final eventResult =
        await ctxEvent.dispatch('agent event') as Map<String, dynamic>;
    expect(eventResult['ok'], isTrue);
    expect(eventResult['trigger'], 'anomaly');
    expect(eventResult['reply'], contains('确定性兜底'));

    final traces = (eventResult['traces'] as List).cast<Map<String, dynamic>>();
    expect(traces, isNotEmpty);
    expect(traces.first['tool'], 'fallback_push_notification');
    expect(traces.first['ok'], isTrue);

    final alerts = (eventResult['alerts'] as List).cast<Map<String, dynamic>>();
    expect(alerts, hasLength(1));
    expect(alerts.first['category'], 'system');
    expect(alerts.first['title'], contains('scan_watch'));
    expect(alerts.first['body'], 'ffmpeg 帧抽取超时');

    final ctxRuns = await makeContext(['--limit', '10', 'agent', 'runs']);
    final runsResult =
        await ctxRuns.dispatch('agent runs') as Map<String, dynamic>;
    final items = (runsResult['items'] as List).cast<Map<String, dynamic>>();
    expect(items, hasLength(1));
    expect(items.first['trigger'], 'anomaly');
    expect((items.first['traces'] as List), isNotEmpty);
  });

  test('带 --relay-url 时 agent config 与 agent run 正确调用中继 HTTP 接口', () async {
    final recordedRequests = <Map<String, dynamic>>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));

    server.listen((HttpRequest req) async {
      final rawBody = await utf8.decoder.bind(req).join();
      final body = rawBody.trim().isEmpty
          ? <String, dynamic>{}
          : Map<String, dynamic>.from(jsonDecode(rawBody) as Map);
      recordedRequests.add({
        'method': req.method,
        'path': req.uri.path,
        'auth': req.headers.value(HttpHeaders.authorizationHeader),
        'body': body,
      });

      req.response.headers.contentType = ContentType.json;
      if (req.uri.path == '/v1/agent/config' && req.method == 'GET') {
        req.response.write(jsonEncode({
          'config': const AgentConfig(model: 'qwen-plus').toJson(),
          'hasApiKey': true,
        }));
      } else if (req.uri.path == '/v1/agent/config' && req.method == 'PUT') {
        req.response.write(jsonEncode({
          'config': const AgentConfig(model: 'qwen-max', maxSteps: 10).toJson(),
          'hasApiKey': true,
        }));
      } else if (req.uri.path == '/v1/agent/run' && req.method == 'POST') {
        req.response.write(jsonEncode({
          'id': 'run_relay_1',
          'trigger': 'chat',
          'prompt': body['prompt'],
          'reply': '中继 Agent 已执行完毕',
          'ok': true,
          'traces': [
            {
              'tool': 'cli_execute',
              'arguments': {'command': 'sessions list'},
              'ok': true,
              'outputSummary': '{"items":[]}',
              'durationMs': 12,
            }
          ],
          'createdAt': DateTime.now().toIso8601String(),
          'durationMs': 45,
        }));
      } else {
        req.response.statusCode = 404;
        req.response.write(jsonEncode({'error': 'not_found'}));
      }
      await req.response.close();
    });

    final relayUrl = 'http://127.0.0.1:${server.port}';
    final seedCtx = await makeContext(['agent', 'config']);
    await seedCtx.store.setSecret('relay_token', 'relay-device-token-xyz');

    final getCtx = await makeContext(['--relay-url', relayUrl, 'agent', 'config']);
    final getRes = await getCtx.dispatch('agent config') as Map<String, dynamic>;
    expect(getRes['hasApiKey'], isTrue);
    expect((getRes['config'] as Map)['model'], 'qwen-plus');

    final putCtx = await makeContext([
      '--relay-url',
      relayUrl,
      '--model',
      'qwen-max',
      '--max-steps',
      '10',
      'agent',
      'config',
    ]);
    final putRes = await putCtx.dispatch('agent config') as Map<String, dynamic>;
    expect((putRes['config'] as Map)['model'], 'qwen-max');
    expect((putRes['config'] as Map)['maxSteps'], 10);

    final runCtx = await makeContext([
      '--relay-url',
      relayUrl,
      '--prompt',
      '查看今天课程',
      'agent',
      'run',
    ]);
    final runRes = await runCtx.dispatch('agent run') as Map<String, dynamic>;
    expect(runRes['ok'], isTrue);
    expect(runRes['reply'], '中继 Agent 已执行完毕');
    expect((runRes['traces'] as List), hasLength(1));

    expect(recordedRequests, hasLength(3));
    expect(recordedRequests[0]['method'], 'GET');
    expect(recordedRequests[0]['path'], '/v1/agent/config');
    expect(recordedRequests[0]['auth'], 'Bearer relay-device-token-xyz');

    expect(recordedRequests[1]['method'], 'PUT');
    expect(recordedRequests[1]['path'], '/v1/agent/config');
    expect((recordedRequests[1]['body'] as Map)['config'], {
      'model': 'qwen-max',
      'maxSteps': 10,
    });

    expect(recordedRequests[2]['method'], 'POST');
    expect(recordedRequests[2]['path'], '/v1/agent/run');
    expect(recordedRequests[2]['body'], {'prompt': '查看今天课程'});
  });

  test('agent templates list/save/delete 本地闭环测试', () async {
    final listCtx1 = await makeContext(['agent', 'templates', 'list']);
    final listRes1 =
        await listCtx1.dispatch('agent templates list') as Map<String, dynamic>;
    final builtinItems =
        (listRes1['items'] as List).cast<Map<String, dynamic>>();
    expect(builtinItems.length, greaterThanOrEqualTo(5));
    expect(
      builtinItems.any((t) => t['id'] == 'builtin_lesson_notes'),
      isTrue,
    );

    final saveCtx = await makeContext([
      '--id',
      'tpl_custom_1',
      '--title',
      '物理复习模板',
      '--category',
      '复习',
      '--description',
      '用于大学物理课后复习',
      '--content',
      '请整理《{{course}}》在 {{date}} 的核心公式（session={{sessionId}}）。',
      'agent',
      'templates',
      'save',
    ]);
    final saveRes =
        await saveCtx.dispatch('agent templates save') as Map<String, dynamic>;
    final saved = Map<String, dynamic>.from(saveRes['template'] as Map);
    expect(saved['id'], 'tpl_custom_1');
    expect(saved['name'], '物理复习模板');
    expect(saved['category'], '复习');

    final listCtx2 = await makeContext(['agent', 'templates', 'list']);
    final listRes2 =
        await listCtx2.dispatch('agent templates list') as Map<String, dynamic>;
    final items2 = (listRes2['items'] as List).cast<Map<String, dynamic>>();
    expect(items2.any((t) => t['id'] == 'tpl_custom_1'), isTrue);

    final delCtx = await makeContext([
      '--id',
      'tpl_custom_1',
      'agent',
      'templates',
      'delete',
    ]);
    final delRes =
        await delCtx.dispatch('agent templates delete') as Map<String, dynamic>;
    expect(delRes['deleted'], isTrue);
    expect(delRes['id'], 'tpl_custom_1');

    final listCtx3 = await makeContext(['agent', 'templates', 'list']);
    final listRes3 =
        await listCtx3.dispatch('agent templates list') as Map<String, dynamic>;
    final items3 = (listRes3['items'] as List).cast<Map<String, dynamic>>();
    expect(items3.any((t) => t['id'] == 'tpl_custom_1'), isFalse);
  });

  test('agent schedules add(transcribe)/list/toggle/run/delete 本地闭环测试', () async {
    // 非法 cron 应拒绝
    final invalidCtx = await makeContext([
      '--title',
      '错误任务',
      '--kind',
      'transcribe',
      '--cron',
      'bad cron',
      'agent',
      'schedules',
      'add',
    ]);
    await expectLater(
      invalidCtx.dispatch('agent schedules add'),
      throwsA(isA<CliFailure>().having((e) => e.code, 'code', 'invalid_arguments')),
    );

    // 新增定时转文字任务
    final addCtx = await makeContext([
      '--id',
      'sched_asr_1',
      '--title',
      '晚间高数转文字',
      '--kind',
      'transcribe',
      '--cron',
      '0 21 * * 1-5',
      '--course',
      '高等数学',
      '--channel',
      'ppt',
      '--auto-summarize',
      'false',
      'agent',
      'schedules',
      'add',
    ]);
    final addRes =
        await addCtx.dispatch('agent schedules add') as Map<String, dynamic>;
    final added = Map<String, dynamic>.from(addRes['schedule'] as Map);
    expect(added['id'], 'sched_asr_1');
    expect(added['kind'], 'transcribe');
    expect(added['cronExpr'], '0 21 * * 1-5');
    expect(added['courseFilter'], '高等数学');
    expect(added['channel'], 'ppt');
    expect(added['autoSummarizeAfterTranscribe'], isFalse);
    expect(added['enabled'], isTrue);

    // 列表查询
    final listCtx = await makeContext(['agent', 'schedules', 'list']);
    final listRes =
        await listCtx.dispatch('agent schedules list') as Map<String, dynamic>;
    final items = (listRes['items'] as List).cast<Map<String, dynamic>>();
    expect(items, hasLength(1));
    expect(items.first['id'], 'sched_asr_1');

    // 停用再启用
    final toggleOffCtx = await makeContext([
      '--id',
      'sched_asr_1',
      '--enabled',
      'false',
      'agent',
      'schedules',
      'toggle',
    ]);
    final offRes =
        await toggleOffCtx.dispatch('agent schedules toggle') as Map<String, dynamic>;
    expect((offRes['schedule'] as Map)['enabled'], isFalse);

    final toggleOnCtx = await makeContext([
      '--id',
      'sched_asr_1',
      '--enabled',
      'true',
      'agent',
      'schedules',
      'toggle',
    ]);
    final onRes =
        await toggleOnCtx.dispatch('agent schedules toggle') as Map<String, dynamic>;
    expect((onRes['schedule'] as Map)['enabled'], isTrue);

    // 立即执行（无 sessionId 时安全返回 error 状态并记录 lastRunAt）
    final runCtx = await makeContext([
      '--id',
      'sched_asr_1',
      'agent',
      'schedules',
      'run',
    ]);
    final runRes =
        await runCtx.dispatch('agent schedules run') as Map<String, dynamic>;
    final ran = Map<String, dynamic>.from(runRes['schedule'] as Map);
    expect(ran['lastStatus'], 'error');
    expect(ran['lastSummary'], contains('sessionId'));
    expect(ran['lastRunAt'], isNotNull);

    // 删除任务
    final delCtx = await makeContext([
      '--id',
      'sched_asr_1',
      'agent',
      'schedules',
      'delete',
    ]);
    final delRes =
        await delCtx.dispatch('agent schedules delete') as Map<String, dynamic>;
    expect(delRes['deleted'], isTrue);
    expect(delRes['id'], 'sched_asr_1');

    final listCtxAfter = await makeContext(['agent', 'schedules', 'list']);
    final listResAfter = await listCtxAfter.dispatch('agent schedules list')
        as Map<String, dynamic>;
    expect((listResAfter['items'] as List), isEmpty);
  });

  test('agent run --file 附件加载、--template-id 渲染、--session-id 与 --relay-url 透传',
      () async {
    final textFile = File(p.join(tempDir.path, 'notes.txt'));
    await textFile.writeAsString('微积分第三章重点：泰勒展开式');

    // 先关闭本地 Agent 避免触发外网请求，验证附件加载与模板渲染能正常进入运行记录
    await (await makeContext(['--enabled', 'false', 'agent', 'config']))
        .dispatch('agent config');

    final localCtx = await makeContext([
      '--file',
      textFile.path,
      '--template-id',
      'builtin_lesson_notes',
      '--course',
      '高等数学',
      '--session-id',
      'sess_local_99',
      '--prompt',
      '额外关注例题 3',
      'agent',
      'run',
    ]);
    final localRes =
        await localCtx.dispatch('agent run') as Map<String, dynamic>;
    expect(localRes['ok'], isFalse);
    expect(localRes['prompt'], contains('高等数学'));
    expect(localRes['prompt'], contains('额外关注例题 3'));

    // 中继透传验证：/v1/agent/run、/v1/agent/templates、/v1/agent/schedules
    final recordedRequests = <Map<String, dynamic>>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));

    server.listen((HttpRequest req) async {
      final rawBody = await utf8.decoder.bind(req).join();
      final body = rawBody.trim().isEmpty
          ? <String, dynamic>{}
          : Map<String, dynamic>.from(jsonDecode(rawBody) as Map);
      recordedRequests.add({
        'method': req.method,
        'path': req.uri.path,
        'body': body,
      });

      req.response.headers.contentType = ContentType.json;
      if (req.uri.path == '/v1/agent/run' && req.method == 'POST') {
        req.response.write(jsonEncode({
          'success': true,
          'data': {
            'id': 'run_relay_attach',
            'trigger': 'chat',
            'prompt': body['prompt'],
            'reply': '已读取附件并完成分析',
            'ok': true,
            'traces': const [],
            'createdAt': DateTime.now().toIso8601String(),
            'durationMs': 20,
          },
        }));
      } else if (req.uri.path == '/v1/agent/templates' && req.method == 'GET') {
        req.response.write(jsonEncode({
          'success': true,
          'data': {'items': const []},
        }));
      } else if (req.uri.path == '/v1/agent/templates' && req.method == 'POST') {
        req.response.write(jsonEncode({
          'success': true,
          'data': {'template': body},
        }));
      } else if (req.uri.path == '/v1/agent/templates/tpl_1' &&
          req.method == 'DELETE') {
        req.response.write(jsonEncode({
          'success': true,
          'data': {'deleted': true, 'id': 'tpl_1'},
        }));
      } else if (req.uri.path == '/v1/agent/schedules' && req.method == 'POST') {
        req.response.write(jsonEncode({
          'success': true,
          'data': {'schedule': body},
        }));
      } else if (req.uri.path == '/v1/agent/schedules/sched_1/toggle' &&
          req.method == 'POST') {
        req.response.write(jsonEncode({
          'success': true,
          'data': {
            'schedule': {'id': 'sched_1', 'enabled': body['enabled']},
          },
        }));
      } else if (req.uri.path == '/v1/agent/schedules/sched_1/run' &&
          req.method == 'POST') {
        req.response.write(jsonEncode({
          'success': true,
          'data': {
            'schedule': {'id': 'sched_1', 'lastStatus': 'ok'},
          },
        }));
      } else if (req.uri.path == '/v1/agent/schedules/sched_1' &&
          req.method == 'DELETE') {
        req.response.write(jsonEncode({
          'success': true,
          'data': {'deleted': true, 'id': 'sched_1'},
        }));
      } else {
        req.response.statusCode = 404;
        req.response.write(jsonEncode({'error': 'not_found'}));
      }
      await req.response.close();
    });

    final relayUrl = 'http://127.0.0.1:${server.port}';
    await localCtx.store.setSecret('relay_token', 'relay-token-abc');

    final relayRunCtx = await makeContext([
      '--relay-url',
      relayUrl,
      '--file',
      textFile.path,
      '--template-id',
      'builtin_lesson_notes',
      '--course',
      '大学物理',
      '--session-id',
      'sess_relay_1',
      'agent',
      'run',
    ]);
    final relayRunRes =
        await relayRunCtx.dispatch('agent run') as Map<String, dynamic>;
    expect(relayRunRes['ok'], isTrue);
    expect(relayRunRes['reply'], '已读取附件并完成分析');

    final runReq = recordedRequests[0];
    expect(runReq['path'], '/v1/agent/run');
    final runBody = runReq['body'] as Map<String, dynamic>;
    expect(runBody['sessionId'], 'sess_relay_1');
    expect(runBody['templateId'], 'builtin_lesson_notes');
    expect(runBody['prompt'], contains('大学物理'));
    final attachments = (runBody['attachments'] as List).cast<Map>();
    expect(attachments, hasLength(1));
    expect(attachments.first['name'], 'notes.txt');
    expect(attachments.first['kind'], 'text');
    expect(attachments.first['textContent'], contains('泰勒展开式'));

    final tplListRes = await (await makeContext(
            ['--relay-url', relayUrl, 'agent', 'templates', 'list']))
        .dispatch('agent templates list') as Map<String, dynamic>;
    expect(tplListRes.containsKey('success'), isFalse);
    expect(tplListRes['items'], isA<List>());

    await (await makeContext([
      '--relay-url',
      relayUrl,
      '--id',
      'tpl_1',
      '--title',
      '模板1',
      '--content',
      '内容',
      'agent',
      'templates',
      'save',
    ])).dispatch('agent templates save');
    await (await makeContext([
      '--relay-url',
      relayUrl,
      '--id',
      'tpl_1',
      'agent',
      'templates',
      'delete',
    ])).dispatch('agent templates delete');

    final schedAddRes = await (await makeContext([
      '--relay-url',
      relayUrl,
      '--id',
      'sched_1',
      '--title',
      '每日转写',
      '--kind',
      'transcribe',
      '--cron',
      '0 21 * * 1-5',
      'agent',
      'schedules',
      'add',
    ])).dispatch('agent schedules add') as Map<String, dynamic>;
    expect(schedAddRes.containsKey('success'), isFalse);
    expect((schedAddRes['schedule'] as Map)['id'], 'sched_1');
    await (await makeContext([
      '--relay-url',
      relayUrl,
      '--id',
      'sched_1',
      '--enabled',
      'false',
      'agent',
      'schedules',
      'toggle',
    ])).dispatch('agent schedules toggle');
    await (await makeContext([
      '--relay-url',
      relayUrl,
      '--id',
      'sched_1',
      'agent',
      'schedules',
      'run',
    ])).dispatch('agent schedules run');
    await (await makeContext([
      '--relay-url',
      relayUrl,
      '--id',
      'sched_1',
      'agent',
      'schedules',
      'delete',
    ])).dispatch('agent schedules delete');

    expect(recordedRequests.map((r) => '${r['method']} ${r['path']}').toList(), [
      'POST /v1/agent/run',
      'GET /v1/agent/templates',
      'POST /v1/agent/templates',
      'DELETE /v1/agent/templates/tpl_1',
      'POST /v1/agent/schedules',
      'POST /v1/agent/schedules/sched_1/toggle',
      'POST /v1/agent/schedules/sched_1/run',
      'DELETE /v1/agent/schedules/sched_1',
    ]);
  });
}
