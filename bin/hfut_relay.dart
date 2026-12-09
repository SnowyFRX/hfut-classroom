import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:hfut_live/cli/store.dart';
import 'package:hfut_live/models/settings.dart';
import 'package:hfut_live/pairing/headless_pair.dart';
import 'package:hfut_live/pairing/pair_code.dart';
import 'package:hfut_live/relay/server.dart';
import 'package:hfut_live/services/hfut_api.dart';

Future<void> main(List<String> args) async {
  final parser = ArgParser()
    ..addOption('data-dir', help: '与 hfut_cli 登录使用同一个目录')
    ..addOption('public-url', help: '外网入口 HTTPS origin')
    ..addOption('port', defaultsTo: '8765')
    ..addOption('media-hosts', defaultsTo: '172.31.241.177,172.31.241.28')
    ..addOption(
      'export-credential',
      allowed: ['school-session', 'dashscope-key'],
      help: '将已有的本机凭据写入管道，用于 systemd-creds encrypt',
    )
    ..addOption('env-file', help: 'pair-code：读取管理密钥等配置的 relay.env')
    ..addOption('easytier-config', help: 'pair-code：中继主机的 EasyTier 配置文件')
    ..addOption('broker-url', defaultsTo: defaultPairBrokerUrl)
    ..addFlag('no-wait', negatable: false, help: 'pair-code：打印配对码后立即退出')
    ..addFlag('json', negatable: false)
    ..addFlag('help', negatable: false);
  RelayServer? server;
  try {
    final input = parser.parse(args);
    if (input['help'] == true) {
      stdout.writeln(
        '用法：hfut_relay --data-dir DIR --public-url URL\n'
        '      hfut_relay pair-code [--env-file F --easytier-config F --port 8765 --no-wait --json]\n'
        '${parser.usage}',
      );
      return;
    }
    if (input.rest.isNotEmpty && input.rest.first == 'pair-code') {
      exitCode = await _pairCode(input);
      return;
    }
    final origin = relayOrigin(input['public-url'] as String? ?? '');
    final directory = input['data-dir'] as String?;
    final port = int.tryParse(input['port'] as String);
    final ownerKey = Platform.environment['HFUT_RELAY_OWNER_KEY'] ?? '';
    final accessKey = Platform.environment['HFUT_RELAY_ACCESS_KEY'] ?? '';
    // 公网 Nginx 网关校验的密钥，仅在配对码邀请时交给新设备
    final gatewayKey =
        Platform.environment['HFUT_RELAY_GATEWAY_KEY'] ?? accessKey;
    if (input['export-credential'] case final String name) {
      if (stdout.hasTerminal || directory == null || directory.isEmpty) {
        stderr.writeln('请指定 --data-dir 并通过管道直接交给 systemd-creds。');
        exitCode = 2;
        return;
      }
      final key = name == 'school-session' ? 'session_token' : 'dashscope_key';
      final value = await AgentStore(directory).secret(key);
      if (value.isEmpty) {
        stderr.writeln('用户凭据库中没有此凭据。');
        exitCode = 2;
        return;
      }
      stdout.write(value);
      await stdout.flush();
      return;
    }
    if (directory == null ||
        directory.isEmpty ||
        origin == null ||
        port == null ||
        port < 1024 ||
        port > 65535 ||
        ownerKey.length < 32 ||
        ownerKey.startsWith('CHANGE_ME')) {
      stderr.writeln(
        '请指定 --data-dir、有效的 --public-url（HTTPS 或回环 http://127.0.0.1:端口）以及至少 32 字符的 HFUT_RELAY_OWNER_KEY。',
      );
      exitCode = 2;
      return;
    }
    final store = AgentStore(directory);
    final settings = await store.settings();
    settings.external = false;
    settings.relayBase = '';
    Future<String> readSecret(String key) async {
      final credentials = Platform.environment['CREDENTIALS_DIRECTORY'];
      if (credentials != null) {
        final name = key == 'session_token'
            ? 'school-session'
            : 'dashscope-key';
        final file = File('$credentials/$name');
        return await file.exists() ? (await file.readAsString()).trim() : '';
      }
      return store.secret(key);
    }

    server = RelayServer(
      api: HfutApi(settings),
      store: store,
      origin: origin,
      ownerKey: ownerKey,
      accessKey: accessKey,
      gatewayKey: gatewayKey,
      readSecret: readSecret,
      mediaHosts: (input['media-hosts'] as String)
          .split(',')
          .map((host) => host.trim().toLowerCase())
          .where((host) => host.isNotEmpty)
          .toSet(),
    );
    final listening = await server.start(port: port);
    stdout.writeln('HFUT relay listening on 127.0.0.1:$listening');
    final done = Completer<void>();
    void stop(ProcessSignal _) {
      if (!done.isCompleted) done.complete();
    }

    final interrupt = ProcessSignal.sigint.watch().listen(stop);
    final terminate = Platform.isWindows
        ? null
        : ProcessSignal.sigterm.watch().listen(stop);
    await done.future;
    await interrupt.cancel();
    await terminate?.cancel();
  } catch (_) {
    stderr.writeln('无法启动中继，请检查参数、端口及数据目录权限。');
    exitCode = 1;
  } finally {
    await server?.close();
  }
}

/// 在中继主机上生成配对码：读取 relay.env 的管理密钥与 easytier.toml 的 P2P 参数
Future<int> _pairCode(ArgResults input) async {
  final json = input['json'] == true;
  void fail(String message) {
    if (json) {
      stdout.writeln(jsonEncode({'ok': false, 'error': message}));
    } else {
      stderr.writeln(message);
    }
  }

  final home = homeDirectory;
  final envFile = firstExisting([
    input['env-file'] as String? ?? '',
    if (input['env-file'] == null) ...[
      '$home/.config/hfut-relay/relay.env',
      '/etc/hfut-relay/relay.env',
    ],
  ]);
  final env = {
    if (envFile != null) ...parseEnvFile(envFile.readAsStringSync()),
    ...Platform.environment,
  };
  final ownerKey = (env['HFUT_RELAY_OWNER_KEY'] ?? '').trim();
  if (ownerKey.length < 32) {
    fail(
      '没有找到管理密钥 HFUT_RELAY_OWNER_KEY：请用 --env-file 指定 relay.env，或以有权读取它的用户运行。',
    );
    return 2;
  }
  final etFile = firstExisting([
    input['easytier-config'] as String? ?? '',
    if (input['easytier-config'] == null) ...[
      '$home/.config/hfut-relay/easytier.toml',
      '/etc/hfut-relay/easytier.toml',
    ],
  ]);
  final p2p = etFile == null
      ? null
      : EasyTierHostInfo.parse(etFile.readAsStringSync());
  final port = int.tryParse('${input['port']}') ?? 8765;
  final broker = PairBrokerClient('${input['broker-url']}');
  try {
    final (ticket, routes) = await HeadlessHostPairing(
      relayPort: port,
      ownerKey: ownerKey,
      accessKey: (env['HFUT_RELAY_ACCESS_KEY'] ?? '').trim(),
      publicUrl: (env['HFUT_RELAY_PUBLIC_URL'] ?? '').trim(),
      p2p: p2p,
      p2pTargetPort: port,
      broker: broker,
    ).create();
    final minutes =
        ticket.expiresAt.difference(DateTime.now().toUtc()).inMinutes + 1;
    if (json) {
      stdout.writeln(
        jsonEncode({
          'ok': true,
          'code': ticket.code.display,
          'expiresAt': ticket.expiresAt.toIso8601String(),
          'routes': routes,
        }),
      );
    } else {
      stdout.writeln('');
      stdout.writeln('    配对码：${ticket.code.display}');
      stdout.writeln('');
      stdout.writeln(
        '在新设备上点「输入配对码」，或运行 hfut_cli relay join --code ${ticket.code.display}',
      );
      stdout.writeln('可用线路：${routes.join('、')}；$minutes 分钟内有效，只能使用一次。');
    }
    if (input['no-wait'] == true) return 0;

    if (!json) stdout.writeln('等待新设备输入…（Ctrl+C 取消并作废）');
    final cancelled = Completer<void>();
    final sub = ProcessSignal.sigint.watch().listen((_) {
      if (!cancelled.isCompleted) cancelled.complete();
    });
    try {
      final result = await Future.any<PairTicketStatus?>([
        waitForClaim(broker, ticket),
        cancelled.future.then((_) => null),
      ]);
      if (result == null) {
        await broker.cancel(ticket).catchError((Object _) {});
        fail('已取消，配对码作废。');
        return 130;
      }
      if (result.state == PairTicketState.claimed) {
        final who = result.claimedBy.isEmpty ? '新设备' : result.claimedBy;
        if (json) {
          stdout.writeln(
            jsonEncode({'ok': true, 'claimed': true, 'claimedBy': who}),
          );
        } else {
          stdout.writeln('已被$who使用，配对完成。');
        }
        return 0;
      }
      fail('配对码已过期，未被使用。');
      return 3;
    } finally {
      await sub.cancel();
    }
  } on PairCodeException catch (e) {
    fail(e.message);
    return 1;
  }
}
