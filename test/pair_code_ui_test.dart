import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/app_controller.dart';
import 'package:hfut_live/classroom_core/chaoxing_client.dart';
import 'package:hfut_live/classroom_core/rain_client.dart';
import 'package:hfut_live/classroom_core/store.dart';
import 'package:hfut_live/cli/store.dart';
import 'package:hfut_live/course_helper/api/api_service.dart';
import 'package:hfut_live/course_helper/course_helper_bootstrap.dart';
import 'package:hfut_live/main.dart';
import 'package:hfut_live/models/settings.dart';
import 'package:hfut_live/pairing/broker_server.dart';
import 'package:hfut_live/pairing/pair_code.dart';
import 'package:hfut_live/relay/server.dart';
import 'package:hfut_live/relay/tunnel_models.dart';
import 'package:hfut_live/services/hfut_api.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'widget_test.dart' show MemoryStorage;

class _StubAdapter implements HttpClientAdapter {
  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromString(
    jsonEncode({'success': true, 'data': {}}),
    200,
    headers: {
      Headers.contentTypeHeader: ['application/json; charset=utf-8'],
    },
  );
}

void main() {
  testWidgets('新设备在设置页输入配对码后自动配置中继并连接', (tester) async {
    // 本测试走真实的本机 HTTP（配对中转 + 中继），不用测试绑定的假 HttpClient
    HttpOverrides.global = null;
    await initializeDateFormatting('zh_CN');
    final root = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('hfut-pair-ui-'),
    ))!;
    SharedPreferences.setMockInitialValues({});
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      pathChannel,
      (_) async => root.path,
    );

    final broker = PairBrokerServer(trustProxy: false);
    final brokerPort = (await tester.runAsync(() => broker.start(port: 0)))!;
    final relayStore = AgentStore('${root.path}${Platform.pathSeparator}relay');
    await tester.runAsync(relayStore.initialize);
    final helperStore = HelperStore(relayStore);
    final stub = Dio()..httpClientAdapter = _StubAdapter();
    final relay = RelayServer(
      api: HfutApi(AppSettings(), client: stub),
      store: relayStore,
      origin: Uri.parse('https://relay.example.com'),
      ownerKey: '0123456789abcdef0123456789abcdef',
      mediaHosts: const {},
      readSecret: (_) async => '',
      chaoxing: HeadlessChaoxingClient(helperStore, dio: stub),
      rain: HeadlessRainClient(helperStore, dio: stub),
    );
    final relayPort = (await tester.runAsync(() => relay.start(port: 0)))!;

    final app = AppController(
      MemoryStorage(root),
      AppSettings(
        downloadDirectory: root.path,
        pairBrokerUrl: 'http://127.0.0.1:$brokerPort',
      ),
      demo: true,
    );
    await tester.runAsync(app.initialize);
    courseHelperApiInitializer = ApiService.initialize;
    await tester.runAsync(initializeCourseHelper);
    tester.view.physicalSize = const Size(1120, 860);
    tester.view.devicePixelRatio = 1;
    addTearDown(() async {
      await tester.runAsync(relay.close);
      await tester.runAsync(broker.close);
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

    // 主机侧：签发邀请并发布配对码（HTTPS 线路，本地测试用 http://127.0.0.1）
    final ticket = (await tester.runAsync(
      () => PairBrokerClient('http://127.0.0.1:$brokerPort').publish(
        RelayShareBundle(
          mode: 'https',
          relayUrl: 'http://127.0.0.1:$relayPort',
          deviceToken: relay.issueInviteToken(),
        ).toJson(),
      ),
    ))!;

    await tester.pumpWidget(ClassroomApp(controller: app));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    final scrollable = find
        .descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(
      find.text('输入配对码'),
      250,
      scrollable: scrollable,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('输入配对码'));
    await tester.pumpAndSettle();

    final dialog = find.byType(AlertDialog);
    expect(dialog, findsOneWidget);
    final input = find.descendant(of: dialog, matching: find.byType(TextField));
    await tester.enterText(input, ticket.code.value.toLowerCase());
    await tester.pump();
    expect(
      (tester.widget<TextField>(input).controller!.text),
      ticket.code.display,
    );

    await tester.tap(find.descendant(of: dialog, matching: find.text('连接')));
    for (var i = 0; i < 80 && find.text('完成').evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.textContaining('连接完成'), findsOneWidget);
    expect(app.settings.relayMode, RelayConnectionMode.relayHttps);
    expect(app.settings.relayBase, 'http://127.0.0.1:$relayPort');
    expect(app.connected, isTrue);
    expect(relay.pairedDeviceCount, 1);

    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);

    // 停止推送轮询等后台计时器
    app.relayPush.updateConnection(false);
    await tester.runAsync(relay.close);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('顶栏「快速配置」列出三种使用方式', (tester) async {
    await initializeDateFormatting('zh_CN');
    final root = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('hfut-quick-setup-'),
    ))!;
    SharedPreferences.setMockInitialValues({});
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      pathChannel,
      (_) async => root.path,
    );
    final app = AppController(
      MemoryStorage(root),
      AppSettings(downloadDirectory: root.path),
      demo: true,
    );
    await tester.runAsync(app.initialize);
    courseHelperApiInitializer = ApiService.initialize;
    await tester.runAsync(initializeCourseHelper);
    tester.view.physicalSize = const Size(1120, 860);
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

    await tester.pumpWidget(ClassroomApp(controller: app));
    await tester.pumpAndSettle();
    await tester.tap(find.text('快速配置'));
    await tester.pumpAndSettle();
    expect(find.text('连接中继（校外推荐）'), findsOneWidget);
    expect(find.text('校园网直连'), findsOneWidget);
    expect(find.text('本机作为主机'), findsOneWidget);
    expect(find.text('连接诊断'), findsOneWidget);
    // 未连接中继时不显示中继学校账号区
    expect(find.text('中继上的学校账号'), findsNothing);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });
}
