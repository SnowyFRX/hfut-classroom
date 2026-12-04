import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/app_controller.dart';
import 'package:hfut_live/main.dart' as application;
import 'package:hfut_live/models/settings.dart';
import 'package:hfut_live/relay/tunnel_models.dart';
import 'package:hfut_live/services/hfut_api.dart';
import 'package:hfut_live/ui/desktop_host_section.dart';
import 'package:hfut_live/ui/relay_push_section.dart';
import 'package:hfut_live/ui/settings_page.dart';
import 'package:integration_test/integration_test.dart';

const _relayUrl = String.fromEnvironment('E2E_RELAY_URL');
const _accessKey = String.fromEnvironment('E2E_ACCESS_KEY');
const _deviceToken = String.fromEnvironment('E2E_DEVICE_TOKEN');
const _p2pLocalUrl = String.fromEnvironment('E2E_P2P_LOCAL_URL');

Future<(int status, String contentType, String body)> _httpCall(
  String url, {
  String method = 'GET',
  Map<String, String> headers = const {},
  Object? jsonBody,
}) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final req = await client.openUrl(method, Uri.parse(url));
    headers.forEach(req.headers.set);
    if (jsonBody != null) {
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(jsonBody));
    }
    final resp = await req.close().timeout(const Duration(seconds: 25));
    final body = await resp.transform(utf8.decoder).join();
    final ctype = resp.headers.contentType?.toString() ?? '';
    return (resp.statusCode, ctype, body);
  } finally {
    client.close(force: true);
  }
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Android 真机全页面巡检、双模式配置、公网 HTTPS+frp 鉴权与 EasyTier P2P 端到端测试', (
    tester,
  ) async {
    final root = await Directory.systemTemp.createTemp('hfut-android-e2e-');
    await File('${root.path}/settings.json').writeAsString(
      jsonEncode({'downloadDirectory': '${root.path}/downloads'}),
    );
    await application.main(['--demo', '--data-dir', root.path]);

    Future<void> pumpFrames([int count = 6]) async {
      for (var i = 0; i < count; i++) {
        await tester.pump(const Duration(milliseconds: 120));
        await Future<void>.delayed(const Duration(milliseconds: 60));
      }
    }

    await pumpFrames(10);

    final appWidget = tester.widget<application.ClassroomApp>(
      find.byType(application.ClassroomApp),
    );
    final AppController app = appWidget.controller;
    final screenshots = <String, String>{};
    final checks = <String, dynamic>{
      'platform': Platform.operatingSystem,
      'pagesVisited': <int>[],
      'desktopHostHiddenOnAndroid': false,
      'shareBundleImported': false,
      'relayPushRendered': false,
      'httpsRelayVerified': false,
      'p2pTunnelVerified': false,
    };

    Future<void> capture(String name) async {
      await tester.pump(const Duration(milliseconds: 100));
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('app-preview')),
      );
      final image = await boundary.toImage(pixelRatio: 1);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      screenshots[name] = base64Encode(data!.buffer.asUint8List());
      expect(tester.takeException(), isNull, reason: 'UI exception on $name');
    }

    try {
      // 1. 巡检全部 7 个一级页面（0..6）
      for (var page = 0; page <= 6; page++) {
        app.navigate(page);
        await pumpFrames(6);
        (checks['pagesVisited'] as List<int>).add(page);
        await capture('page-$page');
      }

      // 2. 留在设置页（page 4），确认桌面主机区块在 Android 上隐藏，验证推送组件与 P2P 口令导入
      app.navigate(4);
      await pumpFrames(10);
      expect(find.byType(SettingsPage), findsOneWidget);
      expect(find.byType(DesktopHostSection), findsNothing);
      checks['desktopHostHiddenOnAndroid'] = true;

      final listScrollable = find
          .descendant(
            of: find.byType(SettingsPage),
            matching: find.byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
              description: 'SettingsPage vertical Scrollable',
            ),
          )
          .first;

      Future<void> scrollToTarget(Finder target) async {
        final state = tester.state<ScrollableState>(listScrollable);
        final pos = state.position;
        if (target.evaluate().isEmpty) {
          pos.jumpTo(0);
          await pumpFrames(2);
          for (var step = 1; step <= 35 && target.evaluate().isEmpty; step++) {
            final next = (step * 350.0).clamp(0.0, pos.maxScrollExtent);
            pos.jumpTo(next);
            await pumpFrames(2);
            if (next >= pos.maxScrollExtent && target.evaluate().isEmpty) {
              // 再给一步触发 ListView 懒加载扩展 maxScrollExtent
              await pumpFrames(2);
            }
          }
        }
        expect(target, findsOneWidget);
        await tester.ensureVisible(target);
        await pumpFrames(4);
      }

      // 校验中继推送区块正常渲染且可交互（移动端默认为折叠的 ExpansionTile）
      await scrollToTarget(find.text('中继消息推送'));
      if (find.byType(RelayPushSection).evaluate().isEmpty) {
        await tester.tap(find.text('中继消息推送'));
        await pumpFrames(8);
      }
      await scrollToTarget(find.byType(RelayPushSection));
      expect(find.byType(RelayPushSection), findsOneWidget);
      checks['relayPushRendered'] = true;
      debugPrint('Android E2E: RelayPushSection verified');

      // 展开「连接学校平台」并测试 P2P 打洞切换与导入连接口令
      await scrollToTarget(find.text('连接学校平台'));
      if (find.text('P2P 打洞 (EasyTier)').evaluate().isEmpty) {
        await tester.tap(find.text('连接学校平台'));
        await pumpFrames(8);
      }
      await scrollToTarget(find.text('P2P 打洞 (EasyTier)'));
      await tester.tap(find.text('P2P 打洞 (EasyTier)'));
      await pumpFrames(6);
      await scrollToTarget(find.text('公网引导节点'));
      expect(find.text('公网引导节点'), findsOneWidget);

      await scrollToTarget(find.text('导入连接口令'));
      await tester.tap(find.text('导入连接口令'));
      await pumpFrames(8);

      const sampleBundle = RelayShareBundle(
        mode: 'p2p',
        p2pPeerUrl: 'wss://livekit.acgzjd.cn:443/et-ws',
        p2pNetworkName: 'imported-pad-e2e-net',
        p2pNetworkSecret: 'demo-secret-only',
        p2pTargetVirtualIp: '10.144.144.10',
        p2pTargetPort: 8765,
      );
      final dialogField = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await tester.tap(dialogField);
      await pumpFrames(4);
      await tester.enterText(dialogField, sampleBundle.encode());
      FocusManager.instance.primaryFocus?.unfocus();
      await pumpFrames(4);
      await tester.tap(find.text('解析填入'));
      await pumpFrames(8);
      await scrollToTarget(find.text('imported-pad-e2e-net'));
      expect(find.text('imported-pad-e2e-net'), findsOneWidget);
      checks['shareBundleImported'] = true;
      debugPrint('Android E2E: P2P share bundle import verified');
      await capture('settings-p2p-imported');

      // 3. 真实公网 HTTPS + frp + 双层鉴权验证
      if (_relayUrl.isNotEmpty &&
          _accessKey.isNotEmpty &&
          _deviceToken.isNotEmpty) {
        final (noKeyStatus, _, _) = await _httpCall('$_relayUrl/healthz');
        expect(noKeyStatus, 403, reason: '无 Access Key 应被 Nginx 拒绝');

        final (okStatus, _, okBody) = await _httpCall(
          '$_relayUrl/healthz',
          headers: {'X-Relay-Access-Key': _accessKey},
        );
        expect(okStatus, 200);
        expect((jsonDecode(okBody) as Map)['success'], isTrue);

        final relayApi = HfutApi(
          AppSettings(
            relayMode: RelayConnectionMode.relayHttps,
            relayBase: _relayUrl,
          ),
        );
        try {
          relayApi.setRelayAccessKey(_accessKey);
          await relayApi.restoreToken(_deviceToken);

          final templates = await relayApi.relayRequest('/v1/agent/templates');
          expect(templates['items'], isA<List>());
          expect((templates['items'] as List), isNotEmpty);

          final pushRes = await relayApi.relayRequest(
            '/v1/notifications/test',
            method: 'POST',
          );
          expect(pushRes, isA<Map<String, dynamic>>());

          final pulled = await relayApi.relayRequest('/v1/notifications');
          expect(pulled['items'], isA<List>());

          final e2eSid = 'android-e2e-${DateTime.now().millisecondsSinceEpoch}';
          final (sseStatus, sseType, sseBody) = await _httpCall(
            '$_relayUrl/v1/agent/run/stream',
            method: 'POST',
            headers: {
              'X-Relay-Access-Key': _accessKey,
              'Authorization': 'Bearer $_deviceToken',
            },
            jsonBody: {
              'prompt': '请只简短回复收到，不要调用任何工具',
              'sessionId': e2eSid,
            },
          );
          expect(sseStatus, 200);
          expect(sseType, contains('text/event-stream'));
          expect(sseBody, contains('data:'));
          await relayApi.relayRequest(
            '/v1/agent/sessions/$e2eSid',
            method: 'DELETE',
          );
          checks['httpsRelayVerified'] = true;
        } finally {
          relayApi.close();
        }
      }

      // 4. 真实 EasyTier --no-tun P2P 隧道验证（Android 经本机映射访问 192.168.8.101）
      if (_p2pLocalUrl.isNotEmpty) {
        final (hzStatus, _, hzBody) = await _httpCall('$_p2pLocalUrl/healthz');
        expect(hzStatus, 200);
        expect((jsonDecode(hzBody) as Map)['success'], isTrue);

        final p2pApi = HfutApi(
          AppSettings(
            relayMode: RelayConnectionMode.relayHttps,
            relayBase: _p2pLocalUrl,
          ),
        );
        try {
          final pair = await p2pApi.relayRequest('/v1/pair', method: 'POST');
          expect('${pair['id'] ?? ''}', isNotEmpty);
          expect('${pair['approvalUrl'] ?? ''}', isNotEmpty);
          checks['p2pTunnelVerified'] = true;
        } finally {
          p2pApi.close();
        }
      }

      binding.reportData = {
        ...checks,
        'screenshots': screenshots,
      };
    } finally {
      await app.shutdown();
      try {
        await root.delete(recursive: true);
      } catch (_) {}
    }
  }, timeout: const Timeout(Duration(minutes: 4)));
}
