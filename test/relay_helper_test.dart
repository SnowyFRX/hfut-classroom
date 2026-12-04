import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/classroom_core/chaoxing_client.dart';
import 'package:hfut_live/classroom_core/models.dart';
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
  const ownerKey = '0123456789abcdef0123456789abcdef';

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('relay_helper_test_');
    agentStore = AgentStore(tempDir.path);
    await agentStore.initialize();
    helperStore = HelperStore(agentStore);

    final hfutDio = Dio()
      ..httpClientAdapter = _StubAdapter((options) async {
        final path = options.uri.path;
        if (path.endsWith('/api/login/info')) {
          return _jsonBody({'success': true, 'data': {'userName': '测试同学'}});
        }
        if (path.endsWith('/api/c/live/list')) {
          return _jsonBody({
            'success': true,
            'data': {
              'count': 1,
              'list': [
                {
                  'id': 'course_100',
                  'name': '数据结构与算法',
                  'teacherName': '王老师',
                  'status': 1,
                },
              ],
            },
          });
        }
        if (path.endsWith('/api/c/live/detail')) {
          return _jsonBody({
            'success': true,
            'data': {
              'id': 'course_100',
              'name': '数据结构与算法',
              'itemList': [
                {
                  'id': 'ppt_stream_1',
                  'name': 'PPT屏幕',
                  'stream': 'ppt',
                  'playUrl': 'rtmp://172.31.241.177/live/ppt_stream_1',
                },
              ],
              'fileList': [],
            },
          });
        }
        return _jsonBody({'success': false, 'code': 404}, status: 404);
      });

    final helperDio = Dio()
      ..httpClientAdapter = _StubAdapter((options) async {
        final uri = options.uri.toString();
        if (uri.contains('mobilelearn.chaoxing.com/pptSign/stuSignajax')) {
          return ResponseBody.fromString('success', 200);
        }
        if (uri.contains('yuketang.cn/api/v3/lesson/check-in/qr-code')) {
          return _jsonBody({'code': 0, 'msg': 'OK'});
        }
        return _jsonBody({'code': 0, 'data': {}});
      });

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
        'dashscope_key' => 'mock_dashscope_key',
        _ => '',
      },
      chaoxing: HeadlessChaoxingClient(helperStore, dio: helperDio),
      rain: HeadlessRainClient(helperStore, dio: helperDio),
    );
    final port = await server.start(port: 0);
    client = Dio(
      BaseOptions(
        baseUrl: 'http://127.0.0.1:$port',
        validateStatus: (_) => true,
      ),
    );

    // 完成设备配对获取合法 Token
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
    deviceToken = (claimRes.data!['data'] as Map<String, dynamic>)['token'] as String;
  });

  tearDown(() async {
    client.close(force: true);
    await server.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Options auth() => Options(headers: {'Authorization': 'Bearer $deviceToken'});

  group('课程助手接口鉴权与账号管理', () {
    test('未携带设备 Token 访问 /v1/helper/* 返回 401', () async {
      final res1 = await client.get<Map<String, dynamic>>('/v1/helper/accounts');
      expect(res1.statusCode, 401);

      final res2 = await client.post<Map<String, dynamic>>(
        '/v1/helper/sign/qr',
        data: {'qrText': 'https://mobilelearn.chaoxing.com/widget/sign/e?id=1'},
      );
      expect(res2.statusCode, 401);

      final res3 = await client.get<Map<String, dynamic>>('/v1/helper/courses');
      expect(res3.statusCode, 401);
    });

    test('GET 与 DELETE /v1/helper/accounts 返回脱敏账号并支持删除', () async {
      await helperStore.saveAccount(
        const HelperAccount(
          uid: 'cx_1001',
          name: '张三',
          phone: '13812345678',
          school: '合肥工业大学',
          platform: HelperPlatform.chaoxing,
          deviceInfo: {'secret': 'should_not_leak'},
        ),
      );
      await helperStore.saveAccount(
        const HelperAccount(
          uid: 'rc_2001',
          name: '李四',
          phone: '13987654321',
          school: '合肥工业大学',
          platform: HelperPlatform.rainClassroom,
          server: RainServer.changjiang,
        ),
      );

      final listRes = await client.get<Map<String, dynamic>>(
        '/v1/helper/accounts',
        options: auth(),
      );
      expect(listRes.statusCode, 200);
      final data = listRes.data!['data'] as Map<String, dynamic>;
      final accounts = (data['accounts'] as List).cast<Map<String, dynamic>>();
      expect(accounts.length, 2);
      expect(accounts[0]['phone'], '138****5678');
      expect(accounts[0].containsKey('deviceInfo'), isFalse);
      expect(data['active']['chaoxing'], 'cx_1001');
      expect(data['active']['rainClassroom'], 'rc_2001');

      final delRes = await client.delete<Map<String, dynamic>>(
        '/v1/helper/accounts/cx_1001',
        options: auth(),
      );
      expect(delRes.statusCode, 200);
      expect(delRes.data!['data']['deleted'], isTrue);

      final afterRes = await client.get<Map<String, dynamic>>(
        '/v1/helper/accounts',
        options: auth(),
      );
      final remaining = (afterRes.data!['data']['accounts'] as List);
      expect(remaining.length, 1);
      expect(remaining.first['uid'], 'rc_2001');
    });
  });

  group('POST /v1/helper/sign/qr', () {
    test('校验空二维码或不支持的二维码返回 400', () async {
      final emptyRes = await client.post<Map<String, dynamic>>(
        '/v1/helper/sign/qr',
        data: {'qrText': ''},
        options: auth(),
      );
      expect(emptyRes.statusCode, 400);

      final badRes = await client.post<Map<String, dynamic>>(
        '/v1/helper/sign/qr',
        data: {'qrText': 'https://example.com/not-a-sign-qr'},
        options: auth(),
      );
      expect(badRes.statusCode, 400);
    });

    test('支持学习通扫码签到并返回逐账号结果', () async {
      await helperStore.saveAccount(
        const HelperAccount(
          uid: 'cx_888',
          name: '王五',
          platform: HelperPlatform.chaoxing,
        ),
      );

      final res = await client.post<Map<String, dynamic>>(
        '/v1/helper/sign/qr',
        data: {
          'qrText':
              'https://mobilelearn.chaoxing.com/widget/sign/e?id=998877&enc=abc',
          'allAccounts': false,
        },
        options: auth(),
      );
      expect(res.statusCode, 200);
      final data = res.data!['data'] as Map<String, dynamic>;
      expect(data['platform'], 'chaoxing');
      expect(data['activeId'], '998877');
      expect(data['successCount'], 1);
      expect((data['results'] as List).first['uid'], 'cx_888');
      expect((data['results'] as List).first['success'], isTrue);
    });
  });

  group('/v1/jobs 创建与校验 auto_scan / auto_answer', () {
    test('auto_answer 参数校验与无需 sourceId 创建及取消', () async {
      // 未确认计费 -> 400
      final noBilling = await client.post<Map<String, dynamic>>(
        '/v1/jobs',
        data: {
          'kind': 'auto_answer',
          'platform': 'rainClassroom',
          'lessonId': 'lesson_001',
          'requestId': 'req_auto_ans_001',
        },
        options: auth(),
      );
      expect(noBilling.statusCode, 400);

      // 雨课堂缺少 lessonId -> 400
      final noLesson = await client.post<Map<String, dynamic>>(
        '/v1/jobs',
        data: {
          'kind': 'auto_answer',
          'platform': 'rainClassroom',
          'confirmBilling': true,
          'requestId': 'req_auto_ans_002',
        },
        options: auth(),
      );
      expect(noLesson.statusCode, 400);

      // delaySec 越界 -> 400
      final badDelay = await client.post<Map<String, dynamic>>(
        '/v1/jobs',
        data: {
          'kind': 'auto_answer',
          'platform': 'rainClassroom',
          'lessonId': 'lesson_001',
          'delaySec': 999,
          'confirmBilling': true,
          'requestId': 'req_auto_ans_003',
        },
        options: auth(),
      );
      expect(badDelay.statusCode, 400);

      // 合法创建（使用未来 notBefore 避免立即执行真实 WS 连接）
      final notBefore = DateTime.now()
          .add(const Duration(minutes: 10))
          .toUtc()
          .toIso8601String();
      final okRes = await client.post<Map<String, dynamic>>(
        '/v1/jobs',
        data: {
          'kind': 'auto_answer',
          'platform': 'rainClassroom',
          'lessonId': 'lesson_001',
          'delaySec': 10,
          'durationSec': 1800,
          'autoSubmit': false,
          'confirmBilling': true,
          'notBefore': notBefore,
          'requestId': 'req_auto_ans_004',
        },
        options: auth(),
      );
      expect(okRes.statusCode, 202);
      final job = okRes.data!['data'] as Map<String, dynamic>;
      expect(job['kind'], 'auto_answer');
      expect(job['state'], 'queued');

      // 优雅取消任务
      final cancelRes = await client.delete<Map<String, dynamic>>(
        '/v1/jobs/${job['id']}',
        options: auth(),
      );
      expect(cancelRes.statusCode, 200);
      expect(cancelRes.data!['data']['state'], 'cancelled');
    });

    test('auto_scan 参数校验与创建', () async {
      // intervalSec 越界 -> 400
      final badInterval = await client.post<Map<String, dynamic>>(
        '/v1/jobs',
        data: {
          'kind': 'auto_scan',
          'courseId': 'course_100',
          'sourceId': 'ppt_stream_1',
          'intervalSec': 2,
          'requestId': 'req_auto_scan_001',
        },
        options: auth(),
      );
      expect(badInterval.statusCode, 400);

      // 不存在的通道 -> 404
      final badSource = await client.post<Map<String, dynamic>>(
        '/v1/jobs',
        data: {
          'kind': 'auto_scan',
          'courseId': 'course_100',
          'sourceId': 'not_exists',
          'intervalSec': 15,
          'durationSec': 60,
          'requestId': 'req_auto_scan_002',
        },
        options: auth(),
      );
      expect(badSource.statusCode, 404);

      // 合法创建 auto_scan
      final notBefore = DateTime.now()
          .add(const Duration(minutes: 10))
          .toUtc()
          .toIso8601String();
      final okRes = await client.post<Map<String, dynamic>>(
        '/v1/jobs',
        data: {
          'kind': 'auto_scan',
          'courseId': 'course_100',
          'sourceId': 'ppt_stream_1',
          'intervalSec': 15,
          'durationSec': 600,
          'autoSign': true,
          'allAccounts': false,
          'notBefore': notBefore,
          'requestId': 'req_auto_scan_003',
        },
        options: auth(),
      );
      expect(okRes.statusCode, 202);
      final job = okRes.data!['data'] as Map<String, dynamic>;
      expect(job['kind'], 'auto_scan');
      expect(job['intervalSec'], 15);
      expect(job['autoSign'], isTrue);
    });
  });

  group('一键配置账号导入', () {
    test('POST /v1/helper/accounts/import 需要设备 Token', () async {
      final res = await client.post<Map<String, dynamic>>(
        '/v1/helper/accounts/import',
        data: {'accounts': []},
      );
      expect(res.statusCode, 401);
    });

    test('导入账号与雨课堂双槽 Cookie，响应脱敏', () async {
      final res = await client.post<Map<String, dynamic>>(
        '/v1/helper/accounts/import',
        options: auth(),
        data: {
          'accounts': [
            {
              'account': {
                'uid': 'rc_3001',
                'name': '王五',
                'phone': '13800001111',
                'platform': 'rainClassroom',
                'server': 'yuketang',
              },
              'active': true,
              'uri': 'https://www.yuketang.cn/',
              'cookies': {
                'web': [
                  {'name': 'sessionid', 'value': 'web-sess', 'path': '/'},
                ],
                'app': [
                  {'name': 'sessionid', 'value': 'app-sess', 'path': '/'},
                  {'name': 'bad name', 'value': 'x'},
                ],
              },
            },
          ],
        },
      );
      expect(res.statusCode, 200, reason: '${res.data}');
      final data = res.data!['data'] as Map<String, dynamic>;
      expect(data['imported'], 1);
      final account = (data['accounts'] as List).single as Map;
      expect(account['phone'], '138****1111');
      expect(account['cookies'], 2);

      final saved = await helperStore.activeAccount(
        HelperPlatform.rainClassroom,
      );
      expect(saved?.uid, 'rc_3001');
      final uri = Uri.parse('https://www.yuketang.cn/');
      final webJar = await helperStore.cookieJarFor(
        'rc_3001',
        HelperPlatform.rainClassroom,
        server: RainServer.yuketang,
      );
      final appJar = await helperStore.cookieJarFor(
        'rc_3001',
        HelperPlatform.rainClassroom,
        server: RainServer.yuketang,
        slot: CookieSlot.app,
      );
      expect((await webJar.loadForRequest(uri)).single.value, 'web-sess');
      expect((await appJar.loadForRequest(uri)).single.value, 'app-sess');
    });

    test('Cookie 域名与平台不匹配时拒绝导入', () async {
      final res = await client.post<Map<String, dynamic>>(
        '/v1/helper/accounts/import',
        options: auth(),
        data: {
          'accounts': [
            {
              'account': {
                'uid': 'cx_9',
                'name': '赵六',
                'platform': 'chaoxing',
              },
              'uri': 'https://evil.example.com/',
              'cookies': {'web': []},
            },
          ],
        },
      );
      expect(res.statusCode, 400);
      expect(await helperStore.loadAccounts(), isEmpty);
    });
  });
}
