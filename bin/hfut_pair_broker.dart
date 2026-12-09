import 'dart:async';
import 'dart:io';

import 'package:args/args.dart';
import 'package:hfut_live/pairing/broker_server.dart';

/// 公网配对码中转服务入口：`hfut_pair_broker --host 127.0.0.1 --port 18780`
Future<void> main(List<String> arguments) async {
  final parser = ArgParser()
    ..addOption('host', defaultsTo: '127.0.0.1', help: '监听地址，建议只听本机并由 Nginx 反代')
    ..addOption('port', defaultsTo: '18780')
    ..addFlag('trust-proxy', defaultsTo: true, help: '来自本机的请求信任 X-Real-IP')
    ..addFlag('help', abbr: 'h', negatable: false);
  final options = parser.parse(arguments);
  if (options['help'] == true) {
    stdout.writeln('HFUT 课堂配对码中转服务\n${parser.usage}');
    return;
  }
  final port = int.tryParse('${options['port']}');
  if (port == null || port < 1 || port > 65535) {
    stderr.writeln('端口无效');
    exitCode = 64;
    return;
  }
  final server = PairBrokerServer(trustProxy: options['trust-proxy'] == true);
  final bound = await server.start(host: '${options['host']}', port: port);
  stdout.writeln('pair broker listening on ${options['host']}:$bound');
  final done = Completer<void>();
  void stop(ProcessSignal _) {
    if (!done.isCompleted) done.complete();
  }

  ProcessSignal.sigint.watch().listen(stop);
  if (!Platform.isWindows) ProcessSignal.sigterm.watch().listen(stop);
  await done.future;
  await server.close();
}
