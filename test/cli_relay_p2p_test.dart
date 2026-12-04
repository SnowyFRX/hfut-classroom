import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hfut_live/cli/cli.dart';
import 'package:hfut_live/cli/store.dart';
import 'package:hfut_live/models/settings.dart';
import 'package:hfut_live/relay/server.dart';
import 'package:hfut_live/services/hfut_api.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('hfut_cli_p2p_test_');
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

  test('capabilities 包含 p2p/frp 新命令且 relay mode 支持 p2p 模式切换', () async {
    expect(commandHelp.containsKey('relay p2p-config'), isTrue);
    expect(commandHelp.containsKey('relay p2p-status'), isTrue);
    expect(commandHelp.containsKey('relay frp-config'), isTrue);

    final ctx = await makeContext(['--mode', 'p2p', 'relay', 'mode']);
    final res = await ctx.dispatch('relay mode') as Map<String, dynamic>;
    expect(res['mode'], 'p2p');
    expect(res['usingRelay'], isTrue);
    expect(res['relayBase'], 'http://127.0.0.1:18766');
    ctx.api.close();

    final persisted = await AgentStore(tempDir.path).settings();
    expect(persisted.relayMode, RelayConnectionMode.relayP2p);
    expect(persisted.effectiveRelayBase, 'http://127.0.0.1:18766');
  });

  test('relay p2p-config 与 relay frp-config 生成正确 TOML 配置文件', () async {
    final store = AgentStore(tempDir.path);
    await store.setSecret('host_p2p_secret', 'p2p-secret-for-test');
    await store.setSecret('host_frp_token', 'frp-token-for-test');

    final hostCtx = await makeContext([
      '--role',
      'host',
      '--peer-url',
      'tcp://47.104.217.206:11010',
      '--network-name',
      'hfut-test-net',
      '--virtual-ip',
      '10.144.144.20',
      '--rpc-port',
      '15888',
      'relay',
      'p2p-config',
    ]);
    final hostRes =
        await hostCtx.dispatch('relay p2p-config') as Map<String, dynamic>;
    expect(hostRes['hasSecret'], isTrue);
    final hostTomlPath = hostRes['configPath'] as String;
    final hostToml = await File(hostTomlPath).readAsString();
    expect(hostToml, contains('ipv4 = "10.144.144.20"'));
    expect(hostToml, contains('no_tun = true'));
    expect(hostToml, contains('network_name = "hfut-test-net"'));
    hostCtx.api.close();

    final frpCtx = await makeContext([
      '--frp-server',
      '47.104.217.206',
      '--frp-port',
      '7000',
      '--local-port',
      '8765',
      '--remote-port',
      '18765',
      'relay',
      'frp-config',
    ]);
    final frpRes =
        await frpCtx.dispatch('relay frp-config') as Map<String, dynamic>;
    expect(frpRes['hasToken'], isTrue);
    final frpToml = await File(frpRes['configPath'] as String).readAsString();
    expect(frpToml, contains('serverAddr = "47.104.217.206"'));
    expect(frpToml, contains('remotePort = 18765'));
    frpCtx.api.close();
  });

  test('CLI 自动携带 X-Relay-Access-Key 对接启用网关鉴权的真实 RelayServer', () async {
    final serverDir = await Directory.systemTemp.createTemp('relay_srv_cli_');
    addTearDown(() async {
      if (await serverDir.exists()) await serverDir.delete(recursive: true);
    });
    final srvStore = AgentStore(serverDir.path);
    final server = RelayServer(
      api: HfutApi(AppSettings()),
      store: srvStore,
      origin: Uri.parse('https://livelocal.cxmlbt-tec.top'),
      ownerKey: '0123456789abcdef0123456789abcdef',
      accessKey: 'cli-gateway-key-999',
      mediaHosts: const {},
      agentEnvironment: const {},
    );
    final port = await server.start(port: 0);
    addTearDown(server.close);
    final deviceToken = await server.issueLocalDeviceToken();

    final cliStore = AgentStore(tempDir.path);
    await cliStore.setSecret('relay_access_key', 'cli-gateway-key-999');
    await cliStore.setSecret('relay_token', deviceToken);

    final url = 'http://127.0.0.1:$port';
    final statusCtx = await makeContext(['--relay-url', url, 'relay', 'status']);
    final statusRes =
        await statusCtx.dispatch('relay status') as Map<String, dynamic>;
    expect(statusRes['reachable'], isTrue);
    expect((statusRes['health'] as Map)['relay'], isTrue);
    statusCtx.api.close();

    final agentCtx = await makeContext(['--relay-url', url, 'agent', 'config']);
    final agentRes =
        await agentCtx.dispatch('agent config') as Map<String, dynamic>;
    expect(agentRes['config'], isA<Map>());
    agentCtx.api.close();

    // 缺少 accessKey 时应明确鉴权失败
    final otherDir = p.join(tempDir.path, 'no_key_profile');
    final noKeyArgs = cliParser().parse([
      '--data-dir',
      otherDir,
      '--relay-url',
      url,
      'relay',
      'status',
    ]);
    final noKeyCtx = await CliContext.create(noKeyArgs);
    final noKeyRes =
        await noKeyCtx.dispatch('relay status') as Map<String, dynamic>;
    expect(noKeyRes['reachable'], isFalse);
    noKeyCtx.api.close();
  });
}
