import 'dart:io';
import 'package:hfut_live/cli/cli.dart';

Future<void> main(List<String> arguments) async {
  exitCode = await runCli(arguments);
}
