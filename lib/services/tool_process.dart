import 'dart:io';

/// The same command contract for desktop subprocesses and Android JNI sessions.
abstract class ToolProcess {
  Stream<List<int>> get stdout;
  Stream<List<int>> get stderr;
  Future<int> get exitCode;
  bool kill();
}

class SystemToolProcess implements ToolProcess {
  final Process process;
  SystemToolProcess(this.process);
  @override
  Stream<List<int>> get stdout => process.stdout;
  @override
  Stream<List<int>> get stderr => process.stderr;
  @override
  Future<int> get exitCode => process.exitCode;
  @override
  bool kill() => process.kill();
}
