import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/classroom_core/chaoxing_client.dart';
import 'package:hfut_live/classroom_core/rain_client.dart';
import 'package:hfut_live/classroom_core/store.dart';
import 'package:hfut_live/cli/cli.dart';
import 'package:hfut_live/cli/store.dart';
import 'package:hfut_live/models/settings.dart';
import 'package:hfut_live/pairing/broker_server.dart';
import 'package:hfut_live/pairing/headless_pair.dart';
import 'package:hfut_live/pairing/pair_code.dart';
import 'package:hfut_live/relay/server.dart';
import 'package:hfut_live/relay/tunnel_models.dart';
import 'package:hfut_live/services/hfut_api.dart';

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
  group('配对码', () {
    test('生成 8 位码，输入容错（小写、空格、连字符、O/I/L）', () {
      final code = PairCode.generate(Random(7));
      expect(code.value, hasLength(8));
      expect(code.display, matches(RegExp(r'^[0-9A-Z]{4}-[0-9A-Z]{4}$')));
      expect(PairCode.tryParse(code.display.toLowerCase())?.value, code.value);
      expect(PairCode.tryParse('ab cd-ef gh'), isNotNull);
      expect(PairCode.tryParse('O1IL-2345')?.value, '01112345');
      expect(PairCode.tryParse('ABCD-EFG'), isNull);
      expect(PairCode.tryParse('ABCD-EFGU'), isNull);
    });

    test('派生密钥稳定、加密内容只能用同一配对码解开', () {
      final a = PairCode.deriveSync('ABCD2345');
      final again = PairCode.deriveSync('ABCD2345');
      final b = PairCode.deriveSync('ABCD2346');
      expect(a.lookup, again.lookup);
      expect(a.lookup, isNot(b.lookup));
      expect(a.lookup, matches(RegExp(r'^[a-f0-9]{64}$')));
      final blob = PairCode.seal(a, {'deviceToken': 'secret-token'});
      expect(blob.contains('secret-token'), isFalse);
      expect(PairCode.open(again, blob)['deviceToken'], 'secret-token');
      expect(() => PairCode.open(b, blob), throwsA(isA<PairCodeException>()));
    });
  });

  group('配对码中转服务', () {
    late PairBrokerServer broker;
    late PairBrokerClient client;

    setUp(() async {
      broker = PairBrokerServer(trustProxy: false);
      final port = await broker.start(port: 0);
      client = PairBrokerClient('http://127.0.0.1:$port');
    });

    tearDown(() => broker.close());

    test('发布 → 领取一次 → 再次领取提示已使用，主机能看到已领取', () async {
      final bundle = const RelayShareBundle(
        relayUrl: 'https://relay.example.org',
        accessKey: 'gw',
        deviceToken: 'tok',
      );
      final ticket = await client.publish(bundle.toJson(), label: 'Windows 电脑');
      expect(ticket.manageToken, isNotEmpty);
      expect((await client.status(ticket)).state, PairTicketState.waiting);

      final payload = await client.claim(
        PairCode.tryParse(ticket.code.display.toLowerCase())!,
        label: 'Android 手机',
      );
      final got = RelayShareBundle.fromJson(payload);
      expect(got.deviceToken, 'tok');
      expect(got.relayUrl, 'https://relay.example.org');

      final status = await client.status(ticket);
      expect(status.state, PairTicketState.claimed);
      expect(status.claimedBy, 'Android 手机');

      await expectLater(
        client.claim(ticket.code),
        throwsA(
          isA<PairCodeException>().having(
            (e) => e.message,
            'message',
            contains('已被使用'),
          ),
        ),
      );
    });

    test('取消后无法领取；错误码多次后限流', () async {
      final ticket = await client.publish({'deviceToken': 'x'});
      await client.cancel(ticket);
      await expectLater(
        client.claim(ticket.code),
        throwsA(isA<PairCodeException>()),
      );

      for (var i = 0; i < 19; i++) {
        await expectLater(
          client.claim(PairCode.generate()),
          throwsA(
            isA<PairCodeException>().having(
              (e) => e.message,
              'm',
              contains('不存在'),
            ),
          ),
        );
      }
      await expectLater(
        client.claim(PairCode.generate()),
        throwsA(
          isA<PairCodeException>().having(
            (e) => e.message,
            'm',
            contains('次数过多'),
          ),
        ),
      );
    });

    test('拒绝非法查询键与超大数据，probe 返回 IP 与时间', () async {
      final http = HttpClient();
      try {
        final req = await http.postUrl(client.base.replace(path: '/v1/codes'));
        req.headers.contentType = ContentType.json;
        req.write(jsonEncode({'lookup': 'nothex', 'blob': 'AAAA'}));
        final res = await req.close();
        await res.drain<void>();
        expect(res.statusCode, 400);
      } finally {
        http.close(force: true);
      }
      final probe = await client.probe();
      expect(probe.publicIp, '127.0.0.1');
      expect(
        probe.clockSkew(DateTime.now()).abs(),
        lessThan(const Duration(seconds: 5)),
      );
    });
  });

  group('中继邀请 Token', () {
    late Directory tempDir;
    late RelayServer server;
    late Dio http;
    late String deviceToken;
    const ownerKey = '0123456789abcdef0123456789abcdef';

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('pair_invite_test_');
      final store = AgentStore(tempDir.path);
      await store.initialize();
      final helperStore = HelperStore(store);
      final stub = Dio()..httpClientAdapter = _StubAdapter();
      final api = HfutApi(AppSettings(), client: stub);
      server = RelayServer(
        api: api,
        store: store,
        origin: Uri.parse('https://relay.example.com'),
        ownerKey: ownerKey,
        gatewayKey: 'gateway-key',
        mediaHosts: const {'172.31.241.177'},
        readSecret: (_) async => '',
        chaoxing: HeadlessChaoxingClient(helperStore, dio: stub),
        rain: HeadlessRainClient(helperStore, dio: stub),
      );
      final port = await server.start(port: 0);
      http = Dio(
        BaseOptions(
          baseUrl: 'http://127.0.0.1:$port',
          validateStatus: (_) => true,
        ),
      );
      deviceToken = await server.issueLocalDeviceToken();
    });

    tearDown(() async {
      await server.close();
      // 设备转正时的落盘是异步的，Windows 上稍等文件句柄释放
      await Future<void>.delayed(const Duration(milliseconds: 200));
      try {
        await tempDir.delete(recursive: true);
      } on FileSystemException {
        // 临时目录由系统清理
      }
    });

    Options auth(String token) => Options(headers: {'Token': token});

    test('已配对设备可签发邀请，邀请首次使用后成为正式设备', () async {
      final unauth = await http.post<Map<String, dynamic>>('/v1/invite');
      expect(unauth.statusCode, 401);

      final res = await http.post<Map<String, dynamic>>(
        '/v1/invite',
        options: auth(deviceToken),
      );
      expect(res.statusCode, 200);
      final data = res.data!['data'] as Map<String, dynamic>;
      expect(data['relayUrl'], 'https://relay.example.com');
      expect(data['gatewayKey'], 'gateway-key');
      final invite = data['token'] as String;
      final before = server.pairedDeviceCount;

      final jobs = await http.get<Map<String, dynamic>>(
        '/v1/jobs',
        options: auth(invite),
      );
      expect(jobs.statusCode, 200);
      expect(server.pairedDeviceCount, before + 1);
      // 转正后继续有效
      final again = await http.get<Map<String, dynamic>>(
        '/v1/jobs',
        options: auth(invite),
      );
      expect(again.statusCode, 200);
    });

    test('过期的邀请作废', () async {
      final token = server.issueInviteToken(
        ttl: const Duration(milliseconds: 1),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final res = await http.get<Map<String, dynamic>>(
        '/v1/jobs',
        options: auth(token),
      );
      expect(res.statusCode, 401);
    });

    test('主机本机用管理密钥申请邀请；密钥错误 5 次后限流', () async {
      final ok = await http.post<Map<String, dynamic>>(
        '/v1/admin/invite',
        options: Options(headers: {'X-Relay-Owner-Key': ownerKey}),
      );
      expect(ok.statusCode, 200);
      expect((ok.data!['data'] as Map)['token'], isNotEmpty);
      for (var i = 0; i < 5; i++) {
        final bad = await http.post<Map<String, dynamic>>(
          '/v1/admin/invite',
          options: Options(headers: {'X-Relay-Owner-Key': 'wrong-$i'}),
        );
        expect(bad.statusCode, 403);
      }
      final limited = await http.post<Map<String, dynamic>>(
        '/v1/admin/invite',
        options: Options(headers: {'X-Relay-Owner-Key': ownerKey}),
      );
      expect(limited.statusCode, 429);
    });

    test('无头主机 pair-code 生成的码可被领取，含 P2P 参数和可用凭据', () async {
      final broker = PairBrokerServer(trustProxy: false);
      final brokerPort = await broker.start(port: 0);
      addTearDown(broker.close);
      final client = PairBrokerClient('http://127.0.0.1:$brokerPort');
      final env = parseEnvFile(
        '# comment\nHFUT_RELAY_OWNER_KEY="$ownerKey"\nexport HFUT_RELAY_PUBLIC_URL=https://x.example\n',
      );
      expect(env['HFUT_RELAY_OWNER_KEY'], ownerKey);
      expect(env['HFUT_RELAY_PUBLIC_URL'], 'https://x.example');
      final info = EasyTierHostInfo.parse(
        'hostname = "campus-linux"\n'
        'ipv4 = "10.144.144.10"\n'
        '[network_identity]\n'
        'network_name = "hfut-classroom-p2p"\n'
        'network_secret = "s3cret"\n'
        '[[peer]]\n'
        'uri = "wss://livekit.acgzjd.cn:443/et-ws"\n',
      );
      expect(info.complete, isTrue);
      final port = Uri.parse(http.options.baseUrl).port;
      final (ticket, routes) = await HeadlessHostPairing(
        relayPort: port,
        ownerKey: env['HFUT_RELAY_OWNER_KEY']!,
        broker: client,
        p2p: info,
      ).create();
      expect(routes, ['P2P', '公网 HTTPS']);
      final bundle = RelayShareBundle.fromJson(await client.claim(ticket.code));
      expect(bundle.hasP2p, isTrue);
      expect(bundle.p2pTargetVirtualIp, '10.144.144.10');
      expect(bundle.relayUrl, 'https://relay.example.com');
      expect(bundle.accessKey, 'gateway-key');
      final jobs = await http.get<Map<String, dynamic>>(
        '/v1/jobs',
        options: auth(bundle.deviceToken),
      );
      expect(jobs.statusCode, 200);
      final status = await waitForClaim(client, ticket);
      expect(status.state, PairTicketState.claimed);
    });

    test('hfut_cli relay join 输入配对码后写入设置与凭据并验证可用', () async {
      final broker = PairBrokerServer(trustProxy: false);
      final brokerPort = await broker.start(port: 0);
      addTearDown(broker.close);
      final client = PairBrokerClient('http://127.0.0.1:$brokerPort');
      final relayBase = http.options.baseUrl;
      final ticket = await client.publish(
        RelayShareBundle(
          mode: 'https',
          relayUrl: relayBase,
          deviceToken: server.issueInviteToken(),
        ).toJson(),
      );
      final cliDir = await Directory.systemTemp.createTemp('pair_cli_join_');
      addTearDown(() async {
        try {
          await cliDir.delete(recursive: true);
        } catch (_) {}
      });
      final ctx = await CliContext.create(
        cliParser().parse([
          '--data-dir',
          cliDir.path,
          '--code',
          ticket.code.display.toLowerCase(),
          '--broker-url',
          'http://127.0.0.1:$brokerPort',
          'relay',
          'join',
        ]),
      );
      final res = await ctx.dispatch('relay join') as Map<String, dynamic>;
      ctx.api.close();
      expect(res['joined'], isTrue);
      expect(res['mode'], 'https');
      expect(res['verified'], isTrue);
      final saved = await AgentStore(cliDir.path).settings();
      expect(saved.relayMode, RelayConnectionMode.relayHttps);
      expect(saved.relayBase, relayBase);
      expect(await AgentStore(cliDir.path).secret('relay_token'), isNotEmpty);
    });
  });
}
