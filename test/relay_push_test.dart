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
import 'package:hfut_live/services/relay_push.dart';
import 'package:hfut_live/services/storage.dart';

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
  late String baseUrl;
  late String deviceToken;
  const ownerKey = '0123456789abcdef0123456789abcdef';

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('relay_push_test_');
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
        _ => '',
      },
      chaoxing: HeadlessChaoxingClient(helperStore, dio: helperDio),
      rain: HeadlessRainClient(helperStore, dio: helperDio),
    );
    final port = await server.start(port: 0);
    baseUrl = 'http://127.0.0.1:$port';
    client = Dio(
      BaseOptions(
        baseUrl: baseUrl,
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

  group('中继服务端推送总线', () {
    test('未鉴权请求返回 401，/v1/notifications/test 返回生成消息并支持 since 增量拉取', () async {
      final unauth = await client.get<Map<String, dynamic>>('/v1/notifications');
      expect(unauth.statusCode, 401);

      final testRes = await client.post<Map<String, dynamic>>(
        '/v1/notifications/test',
        data: {
          'category': RelayPushCategory.qrSign,
          'title': '扫码命中测试',
          'body': '命中学习通动态签到码',
        },
        options: authOptions(),
      );
      expect(testRes.statusCode, 200);
      final created = testRes.data!['data'] as Map<String, dynamic>;
      expect(created['seq'], 1);
      expect(created['category'], RelayPushCategory.qrSign);
      expect(created['title'], '扫码命中测试');

      await server.notifications.publish(
        category: RelayPushCategory.lessonStart,
        title: '雨课堂开课提醒',
        body: '高等数学正在上课',
      );

      final allRes = await client.get<Map<String, dynamic>>(
        '/v1/notifications?since=0',
        options: authOptions(),
      );
      expect(allRes.statusCode, 200);
      final allData = allRes.data!['data'] as Map<String, dynamic>;
      expect(allData['latestSeq'], 2);
      expect((allData['items'] as List).length, 2);

      final incRes = await client.get<Map<String, dynamic>>(
        '/v1/notifications?since=1',
        options: authOptions(),
      );
      final incData = incRes.data!['data'] as Map<String, dynamic>;
      final incItems = incData['items'] as List;
      expect(incItems.length, 1);
      expect((incItems.first as Map)['seq'], 2);
      expect((incItems.first as Map)['category'], RelayPushCategory.lessonStart);
    });

    test('支持 categories 过滤与设备偏好读写', () async {
      await server.notifications.publish(
        category: RelayPushCategory.qrSign,
        title: '签到1',
        body: 'b1',
      );
      await server.notifications.publish(
        category: RelayPushCategory.autoAnswer,
        title: '答题1',
        body: 'b2',
      );
      await server.notifications.publish(
        category: RelayPushCategory.jobStatus,
        title: '任务1',
        body: 'b3',
      );

      final filteredRes = await client.get<Map<String, dynamic>>(
        '/v1/notifications?since=0&categories=qr_sign,job_status',
        options: authOptions(),
      );
      final filteredItems =
          ((filteredRes.data!['data'] as Map)['items'] as List)
              .cast<Map<String, dynamic>>();
      expect(
        filteredItems.map((e) => e['category']).toList(),
        [RelayPushCategory.qrSign, RelayPushCategory.jobStatus],
      );

      final putRes = await client.put<Map<String, dynamic>>(
        '/v1/notifications/prefs',
        data: {
          'enabled': true,
          'categories': [RelayPushCategory.autoAnswer],
        },
        options: authOptions(),
      );
      expect(putRes.statusCode, 200);
      expect(
        ((putRes.data!['data'] as Map)['categories'] as List),
        [RelayPushCategory.autoAnswer],
      );

      final getPrefs = await client.get<Map<String, dynamic>>(
        '/v1/notifications/prefs',
        options: authOptions(),
      );
      expect(
        ((getPrefs.data!['data'] as Map)['categories'] as List),
        [RelayPushCategory.autoAnswer],
      );

      final prefFiltered = await client.get<Map<String, dynamic>>(
        '/v1/notifications?since=0',
        options: authOptions(),
      );
      final prefItems =
          ((prefFiltered.data!['data'] as Map)['items'] as List)
              .cast<Map<String, dynamic>>();
      expect(prefItems.length, 1);
      expect(prefItems.first['category'], RelayPushCategory.autoAnswer);

      // 关闭推送总开关后返回空列表
      await client.put<Map<String, dynamic>>(
        '/v1/notifications/prefs',
        data: {'enabled': false},
        options: authOptions(),
      );
      final disabledRes = await client.get<Map<String, dynamic>>(
        '/v1/notifications?since=0',
        options: authOptions(),
      );
      expect(((disabledRes.data!['data'] as Map)['items'] as List), isEmpty);
    });
  });

  group('客户端 RelayPushService', () {
    test('支持配置持久化、activeForBackground、测试推送与增量拉取过滤', () async {
      final storageDir = Directory('${tempDir.path}/client_storage');
      await storageDir.create(recursive: true);
      final storage = AppStorage(storageDir);
      final clientApi = HfutApi(
        AppSettings(relayBase: baseUrl),
      );
      await clientApi.restoreToken(deviceToken);

      final incoming = <RelayPushMessage>[];
      final notified = <RelayPushMessage>[];

      final service = RelayPushService(
        api: clientApi,
        storage: storage,
        onIncomingMessage: incoming.add,
        notificationSender: (msg) async => notified.add(msg),
      );

      await service.initialize();
      expect(service.prefs.enabled, isFalse);
      expect(service.activeForBackground, isFalse);

      // 开启推送并只保留 qr_sign 与 system
      await service.updatePrefs(
        service.prefs.copyWith(
          enabled: true,
          categories: {RelayPushCategory.qrSign, RelayPushCategory.system},
          pollIntervalSec: 15,
        ),
      );
      expect(service.activeForBackground, isTrue);

      // 中继端发布一条不在客户端勾选范围内的 auto_answer，与一条在范围内的 qr_sign
      await server.notifications.publish(
        category: RelayPushCategory.autoAnswer,
        title: '不应收到',
        body: 'filtered out',
      );
      await server.notifications.publish(
        category: RelayPushCategory.qrSign,
        title: 'PPT 自动签到成功',
        body: '成功 1/1 个账号',
      );

      final testMsg = await service.sendTestPush();
      expect(testMsg, isNotNull);
      expect(incoming.map((m) => m.category), [
        RelayPushCategory.qrSign,
        RelayPushCategory.system,
      ]);
      expect(notified.length, 2);
      expect(service.history.length, 2);
      expect(service.prefs.lastSeq, 3);
      service.dispose();

      // 重新实例化，验证从 AppStorage 恢复配置与历史
      final restored = RelayPushService(
        api: clientApi,
        storage: storage,
        notificationSender: (_) async {},
      );
      await restored.initialize();
      expect(restored.prefs.enabled, isTrue);
      expect(restored.prefs.pollIntervalSec, 15);
      expect(restored.prefs.lastSeq, 3);
      expect(
        restored.prefs.categories,
        {RelayPushCategory.qrSign, RelayPushCategory.system},
      );
      expect(restored.history.length, 2);

      await restored.clearHistory();
      expect(restored.history, isEmpty);
      restored.dispose();
    });
  });
}
