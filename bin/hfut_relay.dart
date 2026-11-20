import 'dart:async';
import 'dart:io';

import 'package:args/args.dart';
import 'package:hfut_live/cli/store.dart';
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
    ..addFlag('help', negatable: false);
  RelayServer? server;
  try {
    final input = parser.parse(args);
    if (input['help'] == true) {
      stdout.writeln(parser.usage);
      return;
    }
    final origin = Uri.tryParse(input['public-url'] as String? ?? '');
    final directory = input['data-dir'] as String?;
    final port = int.tryParse(input['port'] as String);
    final ownerKey = Platform.environment['HFUT_RELAY_OWNER_KEY'] ?? '';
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
        origin.scheme != 'https' ||
        origin.host.isEmpty ||
        origin.userInfo.isNotEmpty ||
        (origin.path.isNotEmpty && origin.path != '/') ||
        origin.hasQuery ||
        origin.hasFragment ||
        port == null ||
        port < 1024 ||
        port > 65535 ||
        ownerKey.length < 32 ||
        ownerKey.startsWith('CHANGE_ME')) {
      stderr.writeln(
        '请指定 --data-dir、--public-url HTTPS 域名以及至少 32 字符的 HFUT_RELAY_OWNER_KEY。',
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
