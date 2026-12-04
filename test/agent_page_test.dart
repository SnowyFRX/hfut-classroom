import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/agent/agent_config.dart';
import 'package:hfut_live/app_controller.dart';
import 'package:hfut_live/cli/store.dart';
import 'package:hfut_live/course_helper/api/api_service.dart';
import 'package:hfut_live/course_helper/course_helper_bootstrap.dart';
import 'package:hfut_live/main.dart';
import 'package:hfut_live/models/appearance.dart';
import 'package:hfut_live/models/settings.dart';
import 'package:hfut_live/ui/agent_workspace_page.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'widget_test.dart' show MemoryStorage;

class _FakeRelayAdapter implements HttpClientAdapter {
  final List<String> requests = [];
  final bool supportStream;

  _FakeRelayAdapter({this.supportStream = true});

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add('${options.method} ${options.uri.path}');
    if (options.path.endsWith('/v1/agent/config')) {
      if (options.method == 'GET') {
        return _jsonResponse({
          'success': true,
          'data': {
            'config': const AgentConfig(
              enabled: true,
              model: 'qwen-max',
              autoAnswerSubmit: true,
            ).toJson(),
            'hasApiKey': true,
            'hasDashscopeKey': true,
          },
        });
      }
      return _jsonResponse({'success': true, 'data': {'ok': true}});
    }
    if (options.path.endsWith('/v1/agent/templates')) {
      return _jsonResponse({
        'success': true,
        'data': {
          'items': PromptTemplate.builtins.map((e) => e.toJson()).toList(),
        },
      });
    }
    if (options.path.endsWith('/v1/agent/schedules')) {
      return _jsonResponse({
        'success': true,
        'data': {
          'items': [
            const AgentScheduledTask(
              id: 'sched-relay-1',
              name: '中继每日转写',
              cronExpr: '0 21 * * *',
              courseFilter: '高等数学',
            ).toJson(),
          ],
        },
      });
    }
    if (options.path.endsWith('/v1/agent/sessions')) {
      return _jsonResponse({
        'success': true,
        'data': {'items': const []},
      });
    }
    if (options.path.endsWith('/v1/agent/run/stream')) {
      if (!supportStream) {
        return _jsonResponse({'error': 'not found'}, statusCode: 404);
      }
      final events = [
        {
          'type': 'tool_start',
          'toolName': 'helper_list_activities',
          'toolArgs': {'course': '信号与系统'},
        },
        {
          'type': 'tool_end',
          'toolName': 'helper_list_activities',
          'toolArgs': {'course': '信号与系统'},
          'toolOk': true,
          'toolOutput': '共检查 2 门课程活动',
          'durationMs': 85,
        },
        {
          'type': 'text_delta',
          'text': '巡检完成：**暂无待提交随堂练习**。',
        },
        {
          'type': 'done',
          'text': '巡检完成：**暂无待提交随堂练习**。',
        },
      ];
      final sse = events.map((e) => 'data: ${jsonEncode(e)}\n\n').join();
      return ResponseBody.fromString(
        sse,
        200,
        headers: {
          Headers.contentTypeHeader: ['text/event-stream'],
        },
      );
    }
    if (options.path.endsWith('/v1/agent/run')) {
      return _jsonResponse({
        'success': true,
        'data': AgentRunRecord(
          id: 'run-relay-2',
          trigger: 'chat',
          prompt: '巡检课程活动与随堂练习',
          reply: '巡检完成：暂无待提交随堂练习。',
          ok: true,
          traces: const [
            AgentToolTrace(
              tool: 'helper_list_activities',
              arguments: {'course': '信号与系统'},
              ok: true,
              outputSummary: '共检查 2 门课程活动',
              durationMs: 85,
            ),
          ],
          createdAt: DateTime(2026, 11, 20, 10, 35),
          durationMs: 210,
        ).toJson(),
      });
    }
    return _jsonResponse({}, statusCode: 404);
  }

  ResponseBody _jsonResponse(Object data, {int statusCode = 200}) {
    return ResponseBody.fromString(
      jsonEncode(data),
      statusCode,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }
}

void main() {
  Future<(AppController, Directory)> createTestApp(
    WidgetTester tester, {
    Size size = const Size(1100, 820),
    String relayBase = '',
  }) async {
    await initializeDateFormatting('zh_CN');
    final root = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('hfut-agent-page-'),
    ))!;
    SharedPreferences.setMockInitialValues({});
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      pathChannel,
      (_) async => root.path,
    );
    final app = AppController(
      MemoryStorage(root),
      AppSettings(downloadDirectory: root.path, relayBase: relayBase),
      demo: true,
    );
    await tester.runAsync(app.initialize);
    courseHelperApiInitializer = ApiService.initialize;
    await tester.runAsync(initializeCourseHelper);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(() async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        pathChannel,
        null,
      );
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      app.autoSign.close();
      app.api.close();
      app.dispose();
      try {
        await root.delete(recursive: true);
      } catch (_) {}
    });
    return (app, root);
  }

  Future<void> pumpUntilIoDone(
    WidgetTester tester, {
    bool Function()? until,
  }) async {
    for (var i = 0; i < 60; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump();
      if (until != null) {
        if (until()) break;
      } else if (i > 3 &&
          find.text('停止').evaluate().isEmpty &&
          find.text('保存中...').evaluate().isEmpty) {
        break;
      }
    }
    await tester.pumpAndSettle();
  }

  testWidgets('一级导航切换至智能体：课程助手仅保留3分段、策略保存、模板新增与定时转文字任务', (tester) async {
    final (app, root) = await createTestApp(tester);

    await tester.pumpWidget(ClassroomApp(controller: app));
    await tester.pumpAndSettle();

    // 1. 验证课程助手仅保留 3 分段，不含智能体
    await tester.tap(find.text('课程助手'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(SegmentedButton<int>),
        matching: find.text('智能体'),
      ),
      findsNothing,
    );

    // 2. 通过一级导航切换到第 7 项「智能体」
    await tester.tap(find.text('智能体'));
    await tester.pumpAndSettle();
    expect(app.page, 6);
    expect(find.byType(AgentWorkspacePage), findsOneWidget);
    expect(find.text('运行于本机'), findsOneWidget);

    // 3. 切换至「提示词模板」并新增模板
    await tester.tap(find.text('提示词模板'));
    await tester.pumpAndSettle();
    expect(find.text('课后笔记与作业提炼'), findsOneWidget);

    await tester.tap(find.text('新建模板'));
    await tester.pumpAndSettle();
    final dialogFields = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );
    await tester.enterText(dialogFields.at(0), '考前重点速览');
    await tester.enterText(dialogFields.at(3), '请总结《{{course}}》的核心公式');
    await tester.tap(find.text('保存模板'));
    await tester.pumpAndSettle();
    await pumpUntilIoDone(
      tester,
      until: () => find.text('考前重点速览').evaluate().isNotEmpty,
    );
    expect(find.text('考前重点速览'), findsOneWidget);

    // 4. 切换至「定时任务」创建定时转文字任务并开关启用状态
    await tester.tap(find.text('定时任务'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('新建定时任务'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, '任务名称'),
      '信号与系统自动转写',
    );
    await tester.enterText(
      find.widgetWithText(TextField, '课程名关键词（可选）'),
      '信号与系统',
    );
    await tester.tap(find.text('保存任务'));
    await tester.pumpAndSettle();
    await pumpUntilIoDone(
      tester,
      until: () => find.text('信号与系统自动转写').evaluate().isNotEmpty,
    );
    expect(find.text('信号与系统自动转写'), findsOneWidget);
    expect(find.text('转文字 (ASR)'), findsOneWidget);

    final taskSwitch = find.byType(Switch).first;
    expect(tester.widget<Switch>(taskSwitch).value, isTrue);
    await tester.tap(taskSwitch);
    await tester.pump();
    await pumpUntilIoDone(
      tester,
      until: () => tester.widget<Switch>(taskSwitch).value == false,
    );
    expect(tester.widget<Switch>(taskSwitch).value, isFalse);

    // 5. 切换至「策略与模型」保存策略
    await tester.tap(find.text('策略与模型'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'Model'),
      'qwen-turbo',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'API Key'),
      'sk-agent-test-key',
    );
    final autoAnswerSwitch = find.widgetWithText(
      SwitchListTile,
      '允许自动提交随堂练习/课堂答题',
    );
    await tester.ensureVisible(autoAnswerSwitch);
    await tester.tap(autoAnswerSwitch);
    await tester.pump();
    await pumpUntilIoDone(tester);

    final saveBtn = find.text('保存策略');
    await tester.ensureVisible(saveBtn);
    await tester.tap(saveBtn);
    await tester.pump();
    await pumpUntilIoDone(tester);

    final store = AgentConfigStore(
      AgentStore(root.path),
      readSecret: app.storage.secret,
    );
    final savedConfig = await tester.runAsync(store.loadConfig);
    expect(savedConfig?.model, 'qwen-turbo');
    expect(savedConfig?.autoAnswerSubmit, isTrue);
    expect(await app.storage.secret('agent_api_key'), 'sk-agent-test-key');
  });

  testWidgets('Codex 实时工具调用块展开与附件芯片添加/移除（中继 SSE 流式）', (tester) async {
    final (app, _) = await createTestApp(
      tester,
      relayBase: 'https://relay.example.com',
    );
    app.connected = true;
    await app.storage.setSecret('relay_token', 'relay-secret-1');

    final adapter = _FakeRelayAdapter(supportStream: true);
    final dio = Dio()..httpClientAdapter = adapter;

    // 1x1 透明 PNG
    const pngBase64 =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=';

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          extensions: [
            AppPalette.from(const AppearanceSettings(), Brightness.light),
          ],
        ),
        home: Scaffold(
          body: AgentWorkspacePage(
            app: app,
            relayDio: dio,
            pickAttachments: () async => const [
              AgentAttachment(
                id: 'att-img-1',
                name: 'homework.png',
                mimeType: 'image/png',
                kind: AgentAttachment.kindImage,
                size: 68,
                base64Data: pngBase64,
              ),
              AgentAttachment(
                id: 'att-txt-1',
                name: 'notes.md',
                mimeType: 'text/markdown',
                kind: AgentAttachment.kindText,
                size: 120,
                textContent: '# 笔记',
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('运行于 Linux 中继'), findsOneWidget);

    // 添加附件芯片并移除其中 1 个
    await tester.tap(find.text('+ 附件'));
    await tester.pumpAndSettle();
    expect(find.text('homework.png'), findsOneWidget);
    expect(find.text('notes.md'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.close).last);
    await tester.pumpAndSettle();
    expect(find.text('notes.md'), findsNothing);
    expect(find.text('homework.png'), findsOneWidget);

    // 发送指令，触发 SSE 流式工具调用
    await tester.tap(find.text('巡检课程活动与随堂练习'));
    await tester.pumpAndSettle();

    expect(find.text('helper_list_activities'), findsOneWidget);
    expect(find.text('85ms'), findsOneWidget);

    // 点击展开工具调用块查看 Arguments JSON 与 Output
    await tester.tap(find.text('helper_list_activities'));
    await tester.pumpAndSettle();
    expect(find.text('Arguments'), findsOneWidget);
    expect(find.text('Output'), findsOneWidget);
    expect(find.text('共检查 2 门课程活动'), findsOneWidget);
    expect(adapter.requests, contains('POST /v1/agent/run/stream'));

    // 验证中继模式下 `items` 列表与顶层 `hasApiKey`/`hasDashscopeKey` 正常解析
    await tester.tap(find.text('定时任务'));
    await tester.pumpAndSettle();
    expect(find.text('中继每日转写'), findsOneWidget);

    await tester.tap(find.text('策略与模型'));
    await tester.pumpAndSettle();
    expect(find.textContaining('已配置独立 Agent API Key'), findsOneWidget);
  });

  testWidgets('320px 手机窄屏下智能体一级页面与各视图零溢出', (tester) async {
    final (app, _) = await createTestApp(tester, size: const Size(320, 700));

    await tester.pumpWidget(ClassroomApp(controller: app));
    await tester.pumpAndSettle();

    // 点击底栏第 4 项「智能体」
    await tester.tap(find.text('智能体'));
    await tester.pumpAndSettle();

    expect(find.byType(AgentWorkspacePage), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 切换各个子视图验证 320px 下零溢出
    for (final label in ['模板', '定时', '策略', '对话']) {
      final target = find.text(label).first;
      await tester.ensureVisible(target);
      await tester.tap(target);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '320px view $label');
    }
  });
}
