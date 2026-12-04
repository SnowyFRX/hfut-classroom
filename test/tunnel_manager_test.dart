import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/cli/store.dart';
import 'package:hfut_live/models/settings.dart';
import 'package:hfut_live/relay/server.dart';
import 'package:hfut_live/relay/tunnel_manager.dart';
import 'package:hfut_live/services/desktop_host_service.dart';
import 'package:hfut_live/services/hfut_api.dart';
import 'package:hfut_live/services/qr_decode.dart';
import 'package:hfut_live/services/storage.dart';
import 'package:zxing2/qrcode.dart' show ErrorCorrectionLevel;

void main() {
  group('relayOrigin 与 AppSettings 多模式兼容', () {
    test('relayOrigin 仅允许 https 与带端口的本地回环 http', () {
      expect(relayOrigin('https://livelocal.cxmlbt-tec.top')?.host,
          'livelocal.cxmlbt-tec.top');
      expect(relayOrigin('http://127.0.0.1:18766')?.origin,
          'http://127.0.0.1:18766');
      expect(relayOrigin('http://localhost:8765')?.origin,
          'http://localhost:8765');

      expect(relayOrigin('http://192.168.8.101:8765'), isNull);
      expect(relayOrigin('http://example.com'), isNull);
      expect(relayOrigin('http://127.0.0.1'), isNull);
      expect(relayOrigin('https://user@example.com'), isNull);
      expect(relayOrigin('https://example.com/sub'), isNull);
    });

    test('AppSettings.fromJson 兼容旧版字段并支持 P2P / Host 字段', () {
      final legacyRelay = AppSettings.fromJson({
        'relayBase': 'https://relay.example.com',
      });
      expect(legacyRelay.relayMode, RelayConnectionMode.relayHttps);
      expect(legacyRelay.usingRelay, isTrue);
      expect(legacyRelay.effectiveRelayBase, 'https://relay.example.com');

      final legacyExternal = AppSettings.fromJson({'external': true});
      expect(legacyExternal.relayMode, RelayConnectionMode.externalLegacy);
      expect(legacyExternal.usingRelay, isFalse);

      final p2p = AppSettings(
        relayMode: RelayConnectionMode.relayP2p,
        relayBase: 'https://backup.example.com',
        p2pLocalPort: 19876,
      );
      expect(p2p.usingRelay, isTrue);
      expect(p2p.effectiveRelayBase, 'http://127.0.0.1:19876');
      expect(p2p.effectiveLiveBase, 'http://127.0.0.1:19876');

      final decoded = AppSettings.fromJson(p2p.toJson());
      expect(decoded.relayMode, RelayConnectionMode.relayP2p);
      expect(decoded.relayBase, 'https://backup.example.com');
      expect(decoded.p2pLocalPort, 19876);
    });
  });

  group('EasyTier 与 frpc 配置生成及状态解析', () {
    test('EasyTierTunnelManager.buildToml 生成合规的 --no-tun 主机与访客配置', () {
      const hostCfg = EasyTierConfig(
        role: EasyTierRole.host,
        networkName: 'hfut-net',
        networkSecret: 'sec"quote\\test',
        peerUrls: ['tcp://47.104.217.206:11010'],
        virtualIp: '10.144.144.20',
        hostname: 'win-desktop-host',
        rpcPortalPort: 15888,
      );
      final hostToml = EasyTierTunnelManager.buildToml(hostCfg);
      expect(hostToml, contains('ipv4 = "10.144.144.20"'));
      expect(hostToml, contains('no_tun = true'));
      expect(hostToml, contains('listeners = ["udp://0.0.0.0:0"]'));
      expect(hostToml, contains(r'network_secret = "sec\"quote\\test"'));
      expect(hostToml, isNot(contains('[[port_forward]]')));

      const clientCfg = EasyTierConfig(
        role: EasyTierRole.client,
        networkName: 'hfut-net',
        networkSecret: 'sec-value',
        peerUrls: ['tcp://47.104.217.206:11010'],
        targetVirtualIp: '10.144.144.10',
        targetPort: 8765,
        localForwardPort: 18766,
        rpcPortalPort: 15889,
      );
      final clientToml = EasyTierTunnelManager.buildToml(clientCfg);
      expect(clientToml, contains('dhcp = true'));
      expect(clientToml, contains('no_tun = true'));
      expect(clientToml, contains('listeners = ["udp://0.0.0.0:0"]'));
      expect(clientToml, contains('[[port_forward]]'));
      expect(clientToml, contains('bind_addr = "127.0.0.1:18766"'));
      expect(clientToml, contains('dst_addr = "10.144.144.10:8765"'));
    });

    test('parsePeerJson 准确区分 Local、p2p 与 relay 节点', () {
      const rawJson = '''
[
  {
    "ipv4": "10.144.144.11",
    "hostname": "client1",
    "cost": "Local",
    "lat_ms": "-",
    "tunnel_proto": "-",
    "nat_type": "FullCone",
    "version": "2.6.4"
  },
  {
    "ipv4": "10.144.144.10",
    "hostname": "campus-linux",
    "cost": "p2p",
    "lat_ms": "12.4",
    "tunnel_proto": "udp",
    "nat_type": "PortRestricted",
    "version": "2.6.4"
  },
  {
    "ipv4": "10.144.144.20",
    "hostname": "desktop-host",
    "cost": "relay",
    "lat_ms": "38.2",
    "tunnel_proto": "tcp",
    "nat_type": "Symmetric",
    "version": "2.6.4"
  }
]
''';
      final peers = EasyTierTunnelManager.parsePeerJson(rawJson);
      expect(peers, hasLength(3));
      expect(peers[0].isLocal, isTrue);
      expect(peers[0].isP2p, isFalse);
      expect(peers[1].isP2p, isTrue);
      expect(peers[1].latencyMs, 12.4);
      expect(peers[1].tunnelProto, 'udp');
      expect(peers[2].isP2p, isFalse);
      expect(peers[2].isRelay, isTrue);
    });

    test('FrpcTunnelManager.buildToml 与 RelayShareBundle 编解码闭环', () {
      final frpToml = FrpcTunnelManager.buildToml(
        const FrpcConfig(
          serverAddr: '47.104.217.206',
          serverPort: 7000,
          token: 'frp-secret-tok',
          localPort: 8765,
          remotePort: 18765,
        ),
      );
      expect(frpToml, contains('serverAddr = "47.104.217.206"'));
      expect(frpToml, contains('serverPort = 7000'));
      expect(frpToml, contains('auth.token = "frp-secret-tok"'));
      expect(frpToml, contains('remotePort = 18765'));

      const bundle = RelayShareBundle(
        mode: 'dual',
        relayUrl: 'https://livelocal.cxmlbt-tec.top',
        accessKey: 'gw-access-secret',
        p2pPeerUrl: 'tcp://47.104.217.206:11010',
        p2pNetworkName: 'hfut-classroom-p2p',
        p2pNetworkSecret: 'net-sec-123',
        p2pTargetVirtualIp: '10.144.144.20',
        p2pTargetPort: 8765,
        hostNodeName: 'win-host',
      );
      final encoded = bundle.encode(includeSecrets: true);
      expect(encoded, startsWith(RelayShareBundle.prefix));

      final decoded = RelayShareBundle.tryParse(encoded);
      expect(decoded, isNotNull);
      expect(decoded!.relayUrl, 'https://livelocal.cxmlbt-tec.top');
      expect(decoded.accessKey, 'gw-access-secret');
      expect(decoded.p2pNetworkName, 'hfut-classroom-p2p');
      expect(decoded.p2pNetworkSecret, 'net-sec-123');
      expect(decoded.p2pTargetVirtualIp, '10.144.144.20');
      expect(decoded.p2pTargetPort, 8765);

      final redacted = bundle.encode(includeSecrets: false);
      final decodedRedacted = RelayShareBundle.tryParse(redacted)!;
      expect(decodedRedacted.accessKey, isEmpty);
      expect(decodedRedacted.p2pNetworkSecret, isEmpty);
      expect(RelayShareBundle.tryParse('invalid-string'), isNull);
    });
  });

  group('RelayServer accessKey 鉴权与 X-Relay-Client-Origin 适配', () {
    late Directory tempDir;
    late RelayServer server;
    late Dio client;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('relay_access_test_');
      final store = AgentStore(tempDir.path);
      server = RelayServer(
        api: HfutApi(AppSettings()),
        store: store,
        origin: Uri.parse('https://livelocal.cxmlbt-tec.top'),
        ownerKey: '0123456789abcdef0123456789abcdef',
        accessKey: 'my-gateway-access-key',
        mediaHosts: const {},
        agentEnvironment: const {},
      );
      final port = await server.start(port: 0);
      client = Dio(
        BaseOptions(
          baseUrl: 'http://127.0.0.1:$port',
          validateStatus: (_) => true,
        ),
      );
    });

    tearDown(() async {
      await server.close();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('未携带 X-Relay-Access-Key 返回 403，带正确头正常放行并支持回环 origin', () async {
      final denied = await client.get<Map<String, dynamic>>('/healthz');
      expect(denied.statusCode, 403);

      final wrong = await client.get<Map<String, dynamic>>(
        '/healthz',
        options: Options(headers: {'X-Relay-Access-Key': 'wrong'}),
      );
      expect(wrong.statusCode, 403);

      final allowed = await client.get<Map<String, dynamic>>(
        '/healthz',
        options: Options(headers: {'X-Relay-Access-Key': 'my-gateway-access-key'}),
      );
      expect(allowed.statusCode, 200);
      expect((allowed.data!['data'] as Map)['relay'], isTrue);

      // 回环 X-Relay-Client-Origin 生效
      final pairLoop = await client.post<Map<String, dynamic>>(
        '/v1/pair',
        options: Options(
          headers: {
            'X-Relay-Access-Key': 'my-gateway-access-key',
            'X-Relay-Client-Origin': 'http://127.0.0.1:18766',
          },
        ),
      );
      expect(pairLoop.statusCode, 200);
      final urlLoop = (pairLoop.data!['data'] as Map)['approvalUrl'] as String;
      expect(urlLoop, startsWith('http://127.0.0.1:18766/pair/'));

      // 恶意第三方 Origin 必须被忽略并回退到服务端 origin
      final pairEvil = await client.post<Map<String, dynamic>>(
        '/v1/pair',
        options: Options(
          headers: {
            'X-Relay-Access-Key': 'my-gateway-access-key',
            'X-Relay-Client-Origin': 'https://evil.example.org',
          },
        ),
      );
      expect(pairEvil.statusCode, 200);
      final urlEvil = (pairEvil.data!['data'] as Map)['approvalUrl'] as String;
      expect(urlEvil, startsWith('https://livelocal.cxmlbt-tec.top/pair/'));
    });
  });

  group('DesktopRelayHostService 胖客户端内嵌中继', () {
    test('可真实启动并对本地/远程请求提供带 accessKey 鉴权的 RelayServer', () async {
      final root = await Directory.systemTemp.createTemp('hfut_host_svc_');
      final secrets = <String, String>{};
      final storage = _MemHostStorage(root, secrets);
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });

      final ownerKey = DesktopRelayHostService.generateRandomHex(32);
      await storage.setSecret(DesktopRelayHostService.ownerKeySecret, ownerKey);
      await storage.setSecret(
        DesktopRelayHostService.accessKeySecret,
        'desktop-gw-secret',
      );
      await storage.setSecret(
        DesktopRelayHostService.p2pSecretKey,
        'desktop-p2p-secret',
      );

      final sock = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = sock.port;
      await sock.close();

      var hostRunningCallback = false;
      final host = DesktopRelayHostService(
        storage: storage,
        onHostStateChanged: (active) async {
          hostRunningCallback = active;
        },
      );
      addTearDown(() async {
        await host.stopHost();
        host.dispose();
      });

      final settings = AppSettings(
        downloadDirectory: root.path,
        hostPort: port,
        hostPublicUrl: 'https://desktop-relay.example.org',
        hostP2pEnabled: false,
        hostFrpEnabled: false,
        hostP2pNetworkName: 'hfut-desktop-net',
        hostP2pVirtualIp: '10.144.144.20',
        hostNodeName: 'win-test-host',
      );
      await host.startHost(settings);

      expect(host.running, isTrue);
      expect(host.listeningPort, port);
      expect(hostRunningCallback, isTrue);

      final dio = Dio(
        BaseOptions(
          baseUrl: 'http://127.0.0.1:$port',
          validateStatus: (_) => true,
        ),
      );
      addTearDown(dio.close);

      final rejected = await dio.get<Map<String, dynamic>>('/healthz');
      expect(rejected.statusCode, 403);

      final ok = await dio.get<Map<String, dynamic>>(
        '/healthz',
        options: Options(headers: {'X-Relay-Access-Key': 'desktop-gw-secret'}),
      );
      expect(ok.statusCode, 200);
      expect((ok.data!['data'] as Map)['relay'], isTrue);

      final token = await host.issueLocalDeviceToken();
      expect(token, isNotNull);
      expect(host.pairedDeviceCount, 1);

      final cfg = await dio.get<Map<String, dynamic>>(
        '/v1/agent/config',
        options: Options(
          headers: {
            'X-Relay-Access-Key': 'desktop-gw-secret',
            'Authorization': 'Bearer $token',
          },
        ),
      );
      expect(cfg.statusCode, 200);

      final encoded = await host.exportShareBundle(
        settings,
        includeSecrets: true,
      );
      final decoded = RelayShareBundle.tryParse(encoded)!;
      expect(decoded.relayUrl, 'https://desktop-relay.example.org');
      expect(decoded.accessKey, 'desktop-gw-secret');
      expect(decoded.p2pNetworkSecret, 'desktop-p2p-secret');
      expect(decoded.p2pTargetVirtualIp, '10.144.144.20');
      expect(decoded.p2pTargetPort, port);

      await host.stopHost();
      expect(host.running, isFalse);
      expect(hostRunningCallback, isFalse);
    });

    test('RelayShareBundle 支持 deviceToken 编解码与脱敏清理', () {
      const bundle = RelayShareBundle(
        mode: 'dual',
        relayUrl: 'https://livekit.acgzjd.cn',
        accessKey: 'gw-secret-key',
        p2pPeerUrl: 'wss://livekit.acgzjd.cn:443/et-ws',
        p2pNetworkName: 'hfut-p2p',
        p2pNetworkSecret: 'p2p-secret-key',
        p2pTargetVirtualIp: '10.144.144.20',
        p2pTargetPort: 8765,
        hostNodeName: 'win-host',
        deviceToken: 'tok-0123456789abcdef',
      );
      expect(bundle.hasDeviceToken, isTrue);

      final decoded = RelayShareBundle.tryParse(
        bundle.encode(includeSecrets: true),
      )!;
      expect(decoded.hasDeviceToken, isTrue);
      expect(decoded.deviceToken, 'tok-0123456789abcdef');
      expect(decoded.accessKey, 'gw-secret-key');
      expect(decoded.p2pNetworkSecret, 'p2p-secret-key');

      final redacted = RelayShareBundle.tryParse(
        bundle.encode(includeSecrets: false),
      )!;
      expect(redacted.hasDeviceToken, isFalse);
      expect(redacted.deviceToken, isEmpty);
      expect(redacted.accessKey, isEmpty);
      expect(redacted.p2pNetworkSecret, isEmpty);
      expect(redacted.relayUrl, 'https://livekit.acgzjd.cn');
    });

    test('createMobilePairBundle 校验前置状态、生成可扫描二维码并支持真实鉴权', () async {
      final root = await Directory.systemTemp.createTemp('hfut_pair_qr_');
      final secrets = <String, String>{};
      final storage = _MemHostStorage(root, secrets);
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });

      final host = DesktopRelayHostService(storage: storage);
      addTearDown(() async {
        await host.stopHost();
        host.dispose();
      });

      final sock = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = sock.port;
      await sock.close();

      await storage.setSecret(
        DesktopRelayHostService.ownerKeySecret,
        DesktopRelayHostService.generateRandomHex(32),
      );
      await storage.setSecret(
        DesktopRelayHostService.accessKeySecret,
        'pair-gw-access-key',
      );
      await storage.setSecret(
        DesktopRelayHostService.p2pSecretKey,
        'pair-p2p-secret-key',
      );

      final unconfiguredSettings = AppSettings(
        downloadDirectory: root.path,
        hostPort: port,
        hostPublicUrl: '',
        hostP2pEnabled: false,
        hostFrpEnabled: false,
      );

      // 未启动时生成手机配对码必须拦截
      await expectLater(
        () => host.createMobilePairBundle(unconfiguredSettings),
        throwsStateError,
      );

      await host.startHost(unconfiguredSettings);
      // 既无公网 HTTPS 又无有效 P2P 参数时必须拦截
      await expectLater(
        () => host.createMobilePairBundle(unconfiguredSettings),
        throwsStateError,
      );
      await host.stopHost();

      final readySettings = AppSettings(
        downloadDirectory: root.path,
        hostPort: port,
        hostPublicUrl: 'https://pair-host.example.org',
        hostP2pEnabled: true,
        hostP2pPeerUrl: 'wss://livekit.acgzjd.cn:443/et-ws',
        hostP2pNetworkName: 'hfut-pair-net',
        hostP2pVirtualIp: '10.144.144.20',
        hostNodeName: 'win-pair-host',
      );
      await host.startHost(readySettings);

      final pairBundleText = await host.createMobilePairBundle(readySettings);
      final qrPng = encodeQrPreview(
        pairBundleText,
        level: ErrorCorrectionLevel.l,
      );
      final scannedText = decodeQr(qrPng);
      expect(scannedText, pairBundleText);

      final parsed = RelayShareBundle.tryParse(scannedText!)!;
      expect(parsed.hasDeviceToken, isTrue);
      expect(parsed.deviceToken.length, 64);
      expect(parsed.relayUrl, 'https://pair-host.example.org');
      expect(parsed.accessKey, 'pair-gw-access-key');
      expect(parsed.p2pNetworkName, 'hfut-pair-net');
      expect(parsed.p2pNetworkSecret, 'pair-p2p-secret-key');

      final dio = Dio(
        BaseOptions(
          baseUrl: 'http://127.0.0.1:$port',
          validateStatus: (_) => true,
        ),
      );
      addTearDown(dio.close);
      final resp = await dio.get<Map<String, dynamic>>(
        '/v1/agent/config',
        options: Options(
          headers: {
            'X-Relay-Access-Key': parsed.accessKey,
            'Authorization': 'Bearer ${parsed.deviceToken}',
          },
        ),
      );
      expect(resp.statusCode, 200);
    });
  });
}

class _MemHostStorage extends AppStorage {
  final Map<String, String> _secrets;
  _MemHostStorage(super.root, this._secrets);

  @override
  Future<String> secret(String key) async => _secrets[key] ?? '';

  @override
  Future<void> setSecret(String key, String value) async {
    if (value.isEmpty) {
      _secrets.remove(key);
    } else {
      _secrets[key] = value;
    }
  }
}
