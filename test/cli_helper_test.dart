import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/classroom_core/models.dart';
import 'package:hfut_live/classroom_core/store.dart';
import 'package:hfut_live/cli/cli.dart';
import 'package:hfut_live/services/qr_decode.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('hfut_cli_helper_test_');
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

  test('capabilities 包含所有新增 helper 与 relay 命令及选项', () {
    for (final cmd in [
      'helper accounts list',
      'helper accounts remove',
      'helper login qr',
      'helper courses list',
      'helper activities list',
      'helper sign qr',
      'helper scan-watch',
      'helper auto-answer',
      'relay mode',
      'relay status',
      'relay pair',
      'relay jobs list',
      'relay jobs status',
      'relay jobs submit',
      'relay jobs cancel',
      'relay helper accounts',
      'relay helper courses',
      'relay helper sign-qr',
      'relay notifications list',
      'relay notifications prefs',
      'relay notifications test',
    ]) {
      expect(commandHelp.containsKey(cmd), isTrue, reason: '缺少命令: $cmd');
    }

    final parsed = cliParser().parse([
      '--platform',
      'rainClassroom',
      '--server',
      'pro',
      '--course-id',
      '1',
      '--class-id',
      '2',
      '--cpi',
      '3',
      '--lesson-id',
      '4',
      '--content',
      'https://example.com',
      '--uid',
      'u1',
      '--all-accounts',
      '--auto-sign',
      '--auto-submit',
      '--confirm-billing',
      '--interval',
      '15',
      '--duration',
      '60',
      '--delay',
      '10',
      '--mode',
      'relay',
      '--relay-url',
      'https://relay.example.com',
      '--relay-token-stdin',
      '--since',
      '5',
      '--categories',
      'qr_sign,auto_answer',
      '--enabled',
      'true',
    ]);
    expect(parsed['all-accounts'], isTrue);
    expect(parsed['auto-sign'], isTrue);
    expect(parsed['auto-submit'], isTrue);
    expect(parsed['confirm-billing'], isTrue);
    expect(parsed['relay-token-stdin'], isTrue);
    expect(parsed['platform'], 'rainClassroom');
    expect(parsed['server'], 'pro');
    expect(parsed['since'], '5');
    expect(parsed['categories'], 'qr_sign,auto_answer');
    expect(parsed['enabled'], 'true');
  });

  test('helper accounts list 脱敏输出且 remove 可删除账号', () async {
    final ctx = await makeContext([]);
    try {
      final helperStore = HelperStore(ctx.store);
      await helperStore.saveAccount(
        const HelperAccount(
          uid: '10086',
          name: '张三',
          phone: '13800138000',
          school: 'HFUT',
          platform: HelperPlatform.chaoxing,
        ),
        setActive: true,
      );

      final listRes =
          await ctx.dispatch('helper accounts list') as Map<String, dynamic>;
      expect(listRes['total'], 1);
      final items = listRes['accounts'] as List;
      final first = items.first as Map<String, dynamic>;
      expect(first['uid'], '10086');
      expect(first['phone'], '138****8000');
      expect(first.containsKey('cookie'), isFalse);
      expect(first.containsKey('password'), isFalse);
      expect(first['active'], isTrue);

      final ctxRemove = await makeContext(['--uid', '10086']);
      try {
        final remRes =
            await ctxRemove.dispatch('helper accounts remove')
                as Map<String, dynamic>;
        expect(remRes['removed'], isTrue);
      } finally {
        ctxRemove.api.close();
      }

      final afterRes =
          await ctx.dispatch('helper accounts list') as Map<String, dynamic>;
      expect(afterRes['total'], 0);
    } finally {
      ctx.api.close();
    }
  });

  test('helper sign qr 可解码本地模拟二维码图片并分发识别', () async {
    const qrUrl =
        'https://mobilelearn.chaoxing.com/widget/sign/e?id=998877&c=1';
    final pngBytes = encodeQrPreview(qrUrl);
    final qrFile = File(p.join(tempDir.path, 'mock_sign_qr.png'));
    await qrFile.writeAsBytes(pngBytes, flush: true);

    final ctx = await makeContext(['--file', qrFile.path]);
    try {
      final res = await ctx.dispatch('helper sign qr') as Map<String, dynamic>;
      expect(res['mode'], 'file');
      expect(res['found'], isTrue);
      expect(res['decodedText'], qrUrl);
      final classification = res['classification'] as Map<String, dynamic>;
      expect(classification['kind'], 'chaoxing');
      expect(classification['activeId'], '998877');
    } finally {
      ctx.api.close();
    }
  });

  test('relay mode 支持直连与中继模式切换并持久化 settings.json', () async {
    final ctxRelay = await makeContext([
      '--mode',
      'relay',
      '--relay-url',
      'https://relay.example.com',
    ]);
    try {
      final res = await ctxRelay.dispatch('relay mode') as Map<String, dynamic>;
      expect(res['mode'], 'relay');
      expect(res['usingRelay'], isTrue);
      expect(res['relayBase'], 'https://relay.example.com');
    } finally {
      ctxRelay.api.close();
    }

    final savedJson = jsonDecode(
      await File(p.join(tempDir.path, 'settings.json')).readAsString(),
    ) as Map<String, dynamic>;
    expect(savedJson['relayBase'], 'https://relay.example.com');

    final ctxDirect = await makeContext(['--mode', 'direct']);
    try {
      final res =
          await ctxDirect.dispatch('relay mode') as Map<String, dynamic>;
      expect(res['mode'], 'direct');
      expect(res['usingRelay'], isFalse);
      expect(res['relayBase'], '');
    } finally {
      ctxDirect.api.close();
    }
  });

  test('relay status 可检查本地 mock HttpServer /healthz 连通性', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      if (req.uri.path == '/healthz') {
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({'relay': true, 'version': 1}));
      } else {
        req.response.statusCode = 404;
      }
      await req.response.close();
    });

    try {
      final url = 'http://127.0.0.1:${server.port}';
      final ctx = await makeContext(['--relay-url', url]);
      try {
        final res = await ctx.dispatch('relay status') as Map<String, dynamic>;
        expect(res['reachable'], isTrue);
        expect(res['relayBase'], url);
        expect((res['health'] as Map)['relay'], isTrue);
      } finally {
        ctx.api.close();
      }
    } finally {
      await server.close(force: true);
    }
  });

  test('relay notifications list/prefs/test 可对接中继通知接口', () async {
    var prefs = <String, dynamic>{
      'enabled': true,
      'categories': ['qr_sign', 'system'],
    };
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final auth = req.headers.value(HttpHeaders.authorizationHeader);
      if (auth != 'Bearer mock-relay-token') {
        req.response.statusCode = 401;
        await req.response.close();
        return;
      }
      req.response.headers.contentType = ContentType.json;
      if (req.uri.path == '/v1/notifications' && req.method == 'GET') {
        req.response.write(
          jsonEncode({
            'since': int.tryParse(req.uri.queryParameters['since'] ?? '0') ?? 0,
            'categories': req.uri.queryParameters['categories'],
            'limit': int.tryParse(req.uri.queryParameters['limit'] ?? '50') ?? 50,
            'items': [
              {
                'seq': 11,
                'category': 'qr_sign',
                'title': '签到成功',
                'body': '已自动完成学习通签到',
              },
            ],
          }),
        );
      } else if (req.uri.path == '/v1/notifications/prefs') {
        if (req.method == 'PUT') {
          final body =
              jsonDecode(await utf8.decoder.bind(req).join())
                  as Map<String, dynamic>;
          prefs = {
            'enabled': body['enabled'] ?? prefs['enabled'],
            'categories': body['categories'] ?? prefs['categories'],
          };
        }
        req.response.write(jsonEncode(prefs));
      } else if (req.uri.path == '/v1/notifications/test' &&
          req.method == 'POST') {
        req.response.write(
          jsonEncode({'seq': 12, 'category': 'system', 'title': '中继推送测试'}),
        );
      } else {
        req.response.statusCode = 404;
      }
      await req.response.close();
    });

    try {
      final url = 'http://127.0.0.1:${server.port}';
      final seedCtx = await makeContext([]);
      try {
        await seedCtx.store.setSecret('relay_token', 'mock-relay-token');
      } finally {
        seedCtx.api.close();
      }

      final listCtx = await makeContext([
        '--relay-url',
        url,
        '--since',
        '10',
        '--categories',
        'qr_sign',
        '--limit',
        '20',
      ]);
      try {
        final res =
            await listCtx.dispatch('relay notifications list')
                as Map<String, dynamic>;
        expect(res['since'], 10);
        expect(res['categories'], 'qr_sign');
        expect(res['limit'], 20);
        expect((res['items'] as List).length, 1);
      } finally {
        listCtx.api.close();
      }

      final getPrefsCtx = await makeContext(['--relay-url', url]);
      try {
        final res =
            await getPrefsCtx.dispatch('relay notifications prefs')
                as Map<String, dynamic>;
        expect(res['enabled'], isTrue);
      } finally {
        getPrefsCtx.api.close();
      }

      final putPrefsCtx = await makeContext([
        '--relay-url',
        url,
        '--enabled',
        'false',
        '--categories',
        'qr_sign,auto_answer',
      ]);
      try {
        final res =
            await putPrefsCtx.dispatch('relay notifications prefs')
                as Map<String, dynamic>;
        expect(res['enabled'], isFalse);
        expect(res['categories'], ['qr_sign', 'auto_answer']);
      } finally {
        putPrefsCtx.api.close();
      }

      final testCtx = await makeContext(['--relay-url', url]);
      try {
        final res =
            await testCtx.dispatch('relay notifications test')
                as Map<String, dynamic>;
        expect(res['seq'], 12);
        expect(res['title'], '中继推送测试');
      } finally {
        testCtx.api.close();
      }
    } finally {
      await server.close(force: true);
    }
  });
}
