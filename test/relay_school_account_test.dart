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

/// 学校业务接口桩：只有 Token 为 [validToken] 时返回课程，否则 401
class _SchoolAdapter implements HttpClientAdapter {
  String validToken;
  int courseCalls = 0;
  _SchoolAdapter(this.validToken);

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final token = '${options.headers['Token'] ?? ''}';
    if (token != validToken) {
      return ResponseBody.fromString('{}', 401);
    }
    if (options.uri.path == '/api/c/live/list') courseCalls++;
    return ResponseBody.fromString(
      jsonEncode({
        'success': true,
        'data': {'list': [], 'count': 0, 'userName': 'x'},
      }),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json; charset=utf-8'],
      },
    );
  }
}

/// 假 CAS 登录：第一次不带验证码时要求验证码（可配置），密码错误则报错
class _FakeLogin extends HfutApi {
  final String password;
  final String token;
  final bool requireCaptcha;
  final List<String> log;
  String _issued = '';

  _FakeLogin(this.password, this.token, this.log, {this.requireCaptcha = false})
    : super(AppSettings(), client: Dio());

  @override
  Future<LoginChallenge> prepareLogin() async {
    log.add('prepare');
    return LoginChallenge(
      const {},
      requireCaptcha,
      false,
      Uint8List.fromList([1, 2, 3]),
    );
  }

  @override
  Future<void> login(
    String username,
    String password, {
    String captcha = '',
    void Function(String)? onStage,
  }) async {
    log.add('login:$username:${captcha.isEmpty ? '-' : captcha}');
    if (password != this.password) throw const ApiException('密码错误');
    if (requireCaptcha && captcha.isEmpty) {
      throw const ApiException('请输入验证码', needsCaptcha: true);
    }
    _issued = token;
  }

  @override
  String get sessionToken => _issued;
}

void main() {
  const ownerKey = '0123456789abcdef0123456789abcdef';
  late Directory dir;
  late AgentStore store;
  late _SchoolAdapter school;
  late List<String> log;
  late Dio http;
  late String device;
  var requireCaptcha = false;
  var casPassword = 'right-pass';
  var casToken = 'fresh-1';
  RelayServer? server;

  Future<RelayServer> startRelay() async {
    final helperStore = HelperStore(store);
    final helperDio = Dio();
    final relay = RelayServer(
      api: HfutApi(AppSettings(), client: Dio()..httpClientAdapter = school),
      store: store,
      origin: Uri.parse('https://relay.example.com'),
      ownerKey: ownerKey,
      mediaHosts: const {},
      readSecret: (key) async => key == 'session_token' ? 'old-token' : '',
      schoolLoginApi: () => _FakeLogin(
        casPassword,
        casToken,
        log,
        requireCaptcha: requireCaptcha,
      ),
      chaoxing: HeadlessChaoxingClient(helperStore, dio: helperDio),
      rain: HeadlessRainClient(helperStore, dio: helperDio),
    );
    final port = await relay.start(port: 0);
    http = Dio(
      BaseOptions(
        baseUrl: 'http://127.0.0.1:$port',
        validateStatus: (_) => true,
      ),
    );
    device = await relay.issueLocalDeviceToken();
    return relay;
  }

  Options auth() => Options(headers: {'Token': device});

  Future<Response<Map<String, dynamic>>> listCourses() =>
      http.post<Map<String, dynamic>>(
        '/api/c/live/list',
        data: {'pageNo': 1, 'pageSize': 1},
        options: auth(),
      );

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('relay_school_test_');
    store = AgentStore(dir.path);
    await store.initialize();
    school = _SchoolAdapter('never');
    log = [];
    requireCaptcha = false;
    casPassword = 'right-pass';
    casToken = 'fresh-1';
    server = await startRelay();
  });

  tearDown(() async {
    await server?.close();
    await Future<void>.delayed(const Duration(milliseconds: 150));
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  test('会话过期且未保存账号：返回 503 并提示在客户端重新登录', () async {
    final res = await listCourses();
    expect(res.statusCode, 503);
    final status = await http.get<Map<String, dynamic>>(
      '/v1/school',
      options: auth(),
    );
    expect((status.data!['data'] as Map)['autoRelogin'], isFalse);
  });

  test('客户端提交学校账号（含验证码一步），保存加密并能读课表；重启后仍在', () async {
    requireCaptcha = true;
    school.validToken = casToken;
    final first = await http.post<Map<String, dynamic>>(
      '/v1/school/login',
      data: {'username': '2023001', 'password': 'right-pass', 'remember': true},
      options: auth(),
    );
    expect(first.statusCode, 200);
    final need = first.data!['data'] as Map;
    expect(need['needsCaptcha'], isTrue);
    expect(base64Decode('${need['image']}'), [1, 2, 3]);

    final second = await http.post<Map<String, dynamic>>(
      '/v1/school/login',
      data: {
        'username': '2023001',
        'password': 'right-pass',
        'captcha': 'ab12',
        'challengeId': need['challengeId'],
      },
      options: auth(),
    );
    expect(second.statusCode, 200);
    final status = second.data!['data'] as Map;
    expect(status['username'], '2023001');
    expect(status['autoRelogin'], isTrue);
    expect(log, contains('login:2023001:ab12'));

    final raw = await File(store.path('relay-school.json')).readAsString();
    expect(raw.contains('right-pass'), isFalse);
    expect(raw.contains(casToken), isFalse);

    expect((await listCourses()).statusCode, 200);

    await server!.close();
    server = await startRelay();
    expect(server!.school.hasPassword, isTrue);
    expect(server!.school.sessionToken, casToken);
    expect((await listCourses()).statusCode, 200);
  });

  test('会话过期时用保存的账号自动续登，再次读课表成功', () async {
    school.validToken = 'fresh-1';
    final login = await http.post<Map<String, dynamic>>(
      '/v1/school/login',
      data: {'username': '2023001', 'password': 'right-pass'},
      options: auth(),
    );
    expect(login.statusCode, 200);
    expect((await listCourses()).statusCode, 200);

    // 学校侧让旧会话失效，下一次登录会签发 fresh-2；重启中继后首个请求即触发自动续登
    casToken = 'fresh-2';
    school.validToken = 'fresh-2';
    log.clear();
    await server!.close();
    server = await startRelay();
    final res = await listCourses();
    expect(res.statusCode, 200, reason: '保存的会话过期后应自动续登并读到课表');
    expect(log, contains('login:2023001:-'));
    expect(server!.school.sessionToken, 'fresh-2');
  });

  test('密码错误：不保存账号；自动续登失败后停用以免锁号', () async {
    final bad = await http.post<Map<String, dynamic>>(
      '/v1/school/login',
      data: {'username': '2023001', 'password': 'wrong'},
      options: auth(),
    );
    expect(bad.statusCode, 400);
    expect(server!.school.username, isEmpty);

    school.validToken = 'fresh-1';
    await http.post<Map<String, dynamic>>(
      '/v1/school/login',
      data: {'username': '2023001', 'password': 'right-pass'},
      options: auth(),
    );
    // 学校改了密码，会话也过期了
    casPassword = 'changed';
    school.validToken = 'none';
    await server!.close();
    server = await startRelay();
    expect((await listCourses()).statusCode, 503);
    expect(server!.school.autoReloginBlocked, isTrue);
    final status = await http.get<Map<String, dynamic>>(
      '/v1/school',
      options: auth(),
    );
    final data = status.data!['data'] as Map;
    expect(data['autoRelogin'], isFalse);
    expect('${data['lastError']}', contains('密码错误'));

    final forget = await http.delete<Map<String, dynamic>>(
      '/v1/school/password',
      options: auth(),
    );
    expect((forget.data!['data'] as Map)['rememberPassword'], isFalse);
  });

  test('无系统密钥库时保存智能体 API Key：改存加密文件，不再 503', () async {
    await server?.close();
    final noVault = _NoVaultStore(dir.path);
    await noVault.initialize();
    final helperStore = HelperStore(noVault);
    final relay = RelayServer(
      api: HfutApi(AppSettings(), client: Dio()..httpClientAdapter = school),
      store: noVault,
      origin: Uri.parse('https://relay.example.com'),
      ownerKey: ownerKey,
      mediaHosts: const {},
      readSecret: (_) async => '',
      chaoxing: HeadlessChaoxingClient(helperStore, dio: Dio()),
      rain: HeadlessRainClient(helperStore, dio: Dio()),
    );
    server = relay;
    final port = await relay.start(port: 0);
    final client = Dio(
      BaseOptions(baseUrl: 'http://127.0.0.1:$port', validateStatus: (_) => true),
    );
    final token = await relay.issueLocalDeviceToken();
    final res = await client.put<Map<String, dynamic>>(
      '/v1/agent/config',
      data: {'enabled': true, 'apiKey': 'sk-test-123'},
      options: Options(headers: {'Token': token}),
    );
    expect(res.statusCode, 200, reason: '${res.data}');
    expect((res.data!['data'] as Map)['hasApiKey'], isTrue);
    expect(await relay.readSecret('agent_api_key'), 'sk-test-123');
    final raw = await File(noVault.path('relay-secrets.json')).readAsString();
    expect(raw.contains('sk-test-123'), isFalse);
  });
}

/// 模拟无头 Linux：系统密钥库不可用
class _NoVaultStore extends AgentStore {
  _NoVaultStore(super.directory);

  @override
  Future<void> setSecret(String key, String value) async =>
      throw const ProcessException('secret-tool', [], 'no secret service');

  @override
  Future<String> secret(String key) async =>
      throw const ProcessException('secret-tool', [], 'no secret service');
}
