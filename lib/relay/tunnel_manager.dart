import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'tunnel_models.dart';

export 'tunnel_models.dart';

String _tomlQuote(String value) {
  final escaped = value
      .replaceAll(r'\', r'\\')
      .replaceAll('"', r'\"')
      .replaceAll('\r', r'\r')
      .replaceAll('\n', r'\n')
      .replaceAll('\t', r'\t');
  return '"$escaped"';
}

/// 跨平台定位 `easytier-core`、`easytier-cli`、`frpc` 可执行文件（100% 纯 Dart）
class TunnelBinaryLocator {
  const TunnelBinaryLocator._();

  static String platformName(String baseName) =>
      Platform.isWindows ? '$baseName.exe' : baseName;

  /// 按序查找工具二进制：显式配置路径 -> `<dataDir>/bin/` -> 应用同级目录 -> `PATH`
  static Future<String?> find(
    String baseName, {
    String? customPath,
    String? dataDir,
  }) async {
    final exeName = platformName(baseName);
    final custom = (customPath ?? '').trim();
    if (custom.isNotEmpty) {
      if (await File(custom).exists()) return custom;
    }

    final candidates = <String>[
      if (dataDir != null && dataDir.trim().isNotEmpty)
        p.join(dataDir.trim(), 'bin', exeName),
      p.join(p.dirname(Platform.resolvedExecutable), 'bin', exeName),
      p.join(p.dirname(Platform.resolvedExecutable), exeName),
    ];
    for (final candidate in candidates) {
      if (await File(candidate).exists()) return candidate;
    }

    final locator = Platform.isWindows ? 'where' : 'which';
    try {
      final result = await Process.run(locator, [exeName]).timeout(
        const Duration(seconds: 3),
      );
      if (result.exitCode == 0) {
        final first = '${result.stdout}'
            .split(RegExp(r'[\r\n]+'))
            .map((line) => line.trim())
            .firstWhere((line) => line.isNotEmpty, orElse: () => '');
        if (first.isNotEmpty && await File(first).exists()) {
          return first;
        }
      }
    } catch (_) {}
    return null;
  }
}

/// `easytier-core` 无 TUN 隧道与 P2P 探测管理器（100% 纯 Dart）
class EasyTierTunnelManager {
  final String stateDir;
  final String instanceTag;
  final void Function(TunnelRuntimeStatus status)? onStatusChanged;

  EasyTierConfig? _activeConfig;
  String? _cliPath;
  Process? _process;
  Timer? _pollTimer;
  Timer? _restartTimer;
  bool _manualStop = false;
  bool _pollingPeers = false;
  TunnelRuntimeStatus _status = const TunnelRuntimeStatus();
  final List<String> _logs = [];
  final List<String> _secrets = [];

  EasyTierTunnelManager({
    required this.stateDir,
    this.instanceTag = 'easytier',
    this.onStatusChanged,
  });

  TunnelRuntimeStatus get status => _status;

  /// 生成 EasyTier `--no-tun` TOML 配置文件（所有密钥只写文件、不进命令行）
  static String buildToml(EasyTierConfig config) {
    final buf = StringBuffer();
    if (config.hostname.trim().isNotEmpty) {
      buf.writeln('hostname = ${_tomlQuote(config.hostname.trim())}');
    }
    if (config.role == EasyTierRole.host &&
        (config.virtualIp ?? '').trim().isNotEmpty) {
      buf.writeln('ipv4 = ${_tomlQuote(config.virtualIp!.trim())}');
    } else if (config.role == EasyTierRole.client) {
      if ((config.virtualIp ?? '').trim().isNotEmpty) {
        buf.writeln('ipv4 = ${_tomlQuote(config.virtualIp!.trim())}');
      } else {
        buf.writeln('dhcp = true');
      }
    }
    if (config.listeners.isEmpty) {
      buf.writeln('listeners = ["udp://0.0.0.0:0"]');
    } else {
      final list = config.listeners.map(_tomlQuote).join(', ');
      buf.writeln('listeners = [$list]');
    }
    if (config.stunServers.isNotEmpty) {
      final stuns = config.stunServers.map(_tomlQuote).join(', ');
      buf.writeln('stun_servers = [$stuns]');
    }
    buf.writeln();
    buf.writeln('[network_identity]');
    buf.writeln('network_name = ${_tomlQuote(config.networkName.trim())}');
    buf.writeln('network_secret = ${_tomlQuote(config.networkSecret.trim())}');
    buf.writeln();
    for (final rawPeer in config.peerUrls) {
      final peer = rawPeer.trim();
      if (peer.isEmpty) continue;
      buf.writeln('[[peer]]');
      buf.writeln('uri = ${_tomlQuote(peer)}');
      buf.writeln();
    }
    if (config.role == EasyTierRole.client) {
      buf.writeln('[[port_forward]]');
      buf.writeln('proto = "tcp"');
      buf.writeln(
        'bind_addr = ${_tomlQuote('127.0.0.1:${config.localForwardPort}')}',
      );
      buf.writeln(
        'dst_addr = ${_tomlQuote('${config.targetVirtualIp.trim()}:${config.targetPort}')}',
      );
      buf.writeln();
    }
    buf.writeln('[flags]');
    buf.writeln('no_tun = ${config.noTun}');
    buf.writeln('latency_first = true');
    return buf.toString();
  }

  /// 启动 EasyTier 进程并定时刷新节点状态
  Future<void> start(
    EasyTierConfig config, {
    String? coreBinaryPath,
    String? cliBinaryPath,
  }) async {
    if (!config.isValid) {
      _updateStatus(
        _status.copyWith(
          running: false,
          state: 'error',
          summary: 'EasyTier 配置不完整，请填写网络名称、密钥与引导节点。',
          lastError: 'EasyTier 配置参数无效',
        ),
      );
      throw StateError('EasyTier 配置无效，请检查网络名称、密钥与虚拟地址。');
    }

    await stop();
    _manualStop = false;
    _activeConfig = config;
    _secrets
      ..clear()
      ..add(config.networkSecret.trim());

    final coreExe = await TunnelBinaryLocator.find(
      'easytier-core',
      customPath: coreBinaryPath,
      dataDir: stateDir,
    );
    if (coreExe == null) {
      _updateStatus(
        _status.copyWith(
          running: false,
          state: 'error',
          summary: '未找到 easytier-core 可执行文件',
          lastError: '未找到 easytier-core，请在设置中指定路径或放入应用 bin 目录。',
        ),
      );
      throw StateError('未找到 easytier-core，请先安装或在设置中配置路径。');
    }
    _cliPath = await TunnelBinaryLocator.find(
      'easytier-cli',
      customPath: cliBinaryPath,
      dataDir: stateDir,
    );

    final cfgFile = File(
      p.join(stateDir, 'tunnels', '$instanceTag.toml'),
    );
    await cfgFile.parent.create(recursive: true);
    await cfgFile.writeAsString(buildToml(config), flush: true);
    if (!Platform.isWindows) {
      try {
        await Process.run('chmod', ['600', cfgFile.path]);
      } catch (_) {}
    }

    await _spawnProcess(coreExe, cfgFile.path, config);

    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => unawaited(refreshPeers()),
    );
  }

  Future<void> _spawnProcess(
    String coreExe,
    String configPath,
    EasyTierConfig config,
  ) async {
    _updateStatus(
      _status.copyWith(
        running: true,
        state: 'connecting',
        summary: '正在连接 EasyTier 组网…',
        clearError: true,
      ),
    );
    _appendLog(
      '启动 easytier-core (${config.role.name}, rpc=127.0.0.1:${config.rpcPortalPort})',
    );

    final proc = await Process.start(coreExe, [
      '-c',
      configPath,
      '-r',
      '${config.rpcPortalPort}',
      '--console-log-level',
      'info',
    ], workingDirectory: p.dirname(coreExe));
    _process = proc;

    proc.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(_appendLog);
    proc.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(_appendLog);

    unawaited(
      proc.exitCode.then((code) {
        if (!identical(_process, proc)) return;
        _process = null;
        if (_manualStop) {
          _updateStatus(
            _status.copyWith(
              running: false,
              state: 'stopped',
              summary: '已停止',
              peers: const [],
              hasDirectP2p: false,
            ),
          );
          return;
        }
        _appendLog('easytier-core 意外退出（exitCode=$code），5 秒后重试');
        _updateStatus(
          _status.copyWith(
            running: false,
            state: 'error',
            summary: '隧道异常断开（退出码 $code）',
            lastError: 'easytier-core 退出码 $code',
          ),
        );
        _restartTimer?.cancel();
        _restartTimer = Timer(const Duration(seconds: 5), () {
          if (!_manualStop && _activeConfig != null) {
            unawaited(_spawnProcess(coreExe, configPath, config));
          }
        });
      }),
    );

    // 首次启动 1.5s 后触发一次快速 peer 检查
    Timer(const Duration(milliseconds: 1500), () {
      if (!_manualStop && _process != null) {
        unawaited(refreshPeers());
      }
    });
  }

  /// 调用 `easytier-cli -o json peer` 解析直连打洞或中转回退状态
  Future<TunnelRuntimeStatus> refreshPeers() async {
    if (_process == null || _activeConfig == null) {
      return _status;
    }
    if (_pollingPeers) return _status;
    _pollingPeers = true;
    try {
      final cli =
          _cliPath ??
          await TunnelBinaryLocator.find('easytier-cli', dataDir: stateDir);
      _cliPath = cli;
      if (cli == null) {
        _updateStatus(
          _status.copyWith(
            running: true,
            state: 'connected',
            summary: '隧道进程运行中（未检测到 easytier-cli）',
          ),
        );
        return _status;
      }
      final result = await Process.run(cli, [
        '-p',
        '127.0.0.1:${_activeConfig!.rpcPortalPort}',
        '-o',
        'json',
        'peer',
      ]).timeout(const Duration(seconds: 4));

      if (result.exitCode != 0) {
        return _status;
      }
      final peers = parsePeerJson('${result.stdout}');
      final remotes = peers.where((p) => !p.isLocal).toList();
      final p2p = remotes.where((p) => p.isP2p).toList();
      final hasP2p = p2p.isNotEmpty;

      String summary;
      String nextState;
      if (remotes.isEmpty) {
        nextState = 'connecting';
        summary = '已入网等待对端节点加入…';
      } else if (hasP2p) {
        nextState = 'p2p';
        final lat = p2p.first.latencyMs;
        final latText = lat != null ? ' · ${lat.toStringAsFixed(1)}ms' : '';
        summary =
            'P2P 打洞直连 (${p2p.length}/${remotes.length} 节点$latText)';
      } else {
        nextState = 'relay';
        final firstLat = remotes.first.latencyMs;
        final latText = firstLat != null
            ? ' · ${firstLat.toStringAsFixed(1)}ms'
            : '';
        summary = '公网节点加密中转 (${remotes.length} 节点$latText)';
      }

      _updateStatus(
        _status.copyWith(
          running: true,
          state: nextState,
          summary: summary,
          peers: peers,
          hasDirectP2p: hasP2p,
          clearError: true,
        ),
      );
      return _status;
    } catch (_) {
      return _status;
    } finally {
      _pollingPeers = false;
    }
  }

  /// 解析 `easytier-cli -o json peer` 输出
  static List<TunnelPeerInfo> parsePeerJson(String rawStdout) {
    final trimmed = rawStdout.trim();
    if (trimmed.isEmpty) return const [];
    final decoded = jsonDecode(trimmed);
    if (decoded is! List) return const [];
    return decoded
        .whereType<Map>()
        .map((e) => TunnelPeerInfo.fromCliJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  /// 等待本地 TCP 映射端口可连（用于客户端启动后立即发起中继请求）
  Future<bool> waitUntilLocalPortReady(
    int port, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      if (_manualStop || _process == null) return false;
      try {
        final socket = await Socket.connect(
          InternetAddress.loopbackIPv4,
          port,
          timeout: const Duration(milliseconds: 500),
        );
        await socket.close();
        return true;
      } catch (_) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    }
    return false;
  }

  Future<void> stop() async {
    _manualStop = true;
    _restartTimer?.cancel();
    _restartTimer = null;
    _pollTimer?.cancel();
    _pollTimer = null;

    final proc = _process;
    _process = null;
    if (proc != null) {
      proc.kill();
      try {
        await proc.exitCode.timeout(const Duration(seconds: 2));
      } catch (_) {
        if (!Platform.isWindows) {
          proc.kill(ProcessSignal.sigkill);
        }
      }
    }
    _updateStatus(
      const TunnelRuntimeStatus(
        running: false,
        state: 'stopped',
        summary: '未启动',
      ),
    );
  }

  void _appendLog(String line) {
    var sanitized = line.trimRight();
    if (sanitized.isEmpty) return;
    for (final secret in _secrets) {
      if (secret.isNotEmpty) {
        sanitized = sanitized.replaceAll(secret, '***');
      }
    }
    _logs.add(sanitized);
    if (_logs.length > 80) {
      _logs.removeRange(0, _logs.length - 80);
    }
    _status = _status.copyWith(logs: List<String>.unmodifiable(_logs));
    onStatusChanged?.call(_status);
  }

  void _updateStatus(TunnelRuntimeStatus next) {
    _status = next.copyWith(logs: List<String>.unmodifiable(_logs));
    onStatusChanged?.call(_status);
  }
}

/// `frpc` 代理发布管理器（100% 纯 Dart）
class FrpcTunnelManager {
  final String stateDir;
  final String instanceTag;
  final void Function(TunnelRuntimeStatus status)? onStatusChanged;

  Process? _process;
  bool _manualStop = false;
  Timer? _restartTimer;
  TunnelRuntimeStatus _status = const TunnelRuntimeStatus();
  final List<String> _logs = [];
  final List<String> _secrets = [];

  FrpcTunnelManager({
    required this.stateDir,
    this.instanceTag = 'frpc-host',
    this.onStatusChanged,
  });

  TunnelRuntimeStatus get status => _status;

  /// 生成 frpc TOML 配置文件
  static String buildToml(FrpcConfig config) {
    final buf = StringBuffer()
      ..writeln('serverAddr = ${_tomlQuote(config.serverAddr.trim())}')
      ..writeln('serverPort = ${config.serverPort}');
    if (config.token.trim().isNotEmpty) {
      buf
        ..writeln('auth.method = "token"')
        ..writeln('auth.token = ${_tomlQuote(config.token.trim())}');
    }
    if (config.tlsEnable) {
      buf.writeln('transport.tls.enable = true');
      if ((config.serverName ?? '').trim().isNotEmpty) {
        buf.writeln(
          'transport.tls.serverName = ${_tomlQuote(config.serverName!.trim())}',
        );
      }
      if ((config.trustedCaFile ?? '').trim().isNotEmpty) {
        buf.writeln(
          'transport.tls.trustedCaFile = ${_tomlQuote(config.trustedCaFile!.trim())}',
        );
      }
    } else {
      buf.writeln('transport.tls.enable = false');
    }
    buf
      ..writeln()
      ..writeln('[[proxies]]')
      ..writeln('name = ${_tomlQuote(config.proxyName.trim())}')
      ..writeln('type = "tcp"')
      ..writeln('localIP = "127.0.0.1"')
      ..writeln('localPort = ${config.localPort}')
      ..writeln('remotePort = ${config.remotePort}');
    return buf.toString();
  }

  Future<void> start(FrpcConfig config, {String? binaryPath}) async {
    if (!config.isValid) {
      _updateStatus(
        _status.copyWith(
          running: false,
          state: 'error',
          summary: 'frpc 配置参数无效',
          lastError: '请检查 frps 服务器地址与端口',
        ),
      );
      throw StateError('frpc 配置参数无效。');
    }

    await stop();
    _manualStop = false;
    _secrets
      ..clear()
      ..add(config.token.trim());

    final exe = await TunnelBinaryLocator.find(
      'frpc',
      customPath: binaryPath,
      dataDir: stateDir,
    );
    if (exe == null) {
      _updateStatus(
        _status.copyWith(
          running: false,
          state: 'error',
          summary: '未找到 frpc 可执行文件',
          lastError: '未找到 frpc，请在设置中指定路径或放入应用 bin 目录。',
        ),
      );
      throw StateError('未找到 frpc 可执行文件。');
    }

    final cfgFile = File(p.join(stateDir, 'tunnels', '$instanceTag.toml'));
    await cfgFile.parent.create(recursive: true);
    await cfgFile.writeAsString(buildToml(config), flush: true);
    if (!Platform.isWindows) {
      try {
        await Process.run('chmod', ['600', cfgFile.path]);
      } catch (_) {}
    }

    await _spawnProcess(exe, cfgFile.path, config);
  }

  Future<void> _spawnProcess(
    String exe,
    String cfgPath,
    FrpcConfig config,
  ) async {
    _updateStatus(
      _status.copyWith(
        running: true,
        state: 'connecting',
        summary: '正在连接 frps (${config.serverAddr}:${config.serverPort})…',
        clearError: true,
      ),
    );
    final proc = await Process.start(exe, [
      '-c',
      cfgPath,
    ], workingDirectory: p.dirname(exe));
    _process = proc;

    void handleLine(String line) {
      _appendLog(line);
      if (line.contains('start proxy success')) {
        _updateStatus(
          _status.copyWith(
            running: true,
            state: 'connected',
            summary: 'frp 隧道在线（远端端口 :${config.remotePort}）',
            clearError: true,
          ),
        );
      } else if (line.contains('login to server failed') ||
          line.contains('start error')) {
        _updateStatus(
          _status.copyWith(
            running: true,
            state: 'error',
            summary: 'frp 连接失败，请核对服务器与 Token',
            lastError: line.trim(),
          ),
        );
      }
    }

    proc.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(handleLine);
    proc.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(handleLine);

    unawaited(
      proc.exitCode.then((code) {
        if (!identical(_process, proc)) return;
        _process = null;
        if (_manualStop) {
          _updateStatus(
            const TunnelRuntimeStatus(
              running: false,
              state: 'stopped',
              summary: '未启动',
            ),
          );
          return;
        }
        _appendLog('frpc 意外退出（exitCode=$code），5 秒后重连');
        _updateStatus(
          _status.copyWith(
            running: false,
            state: 'error',
            summary: 'frp 隧道已断开（退出码 $code）',
            lastError: 'frpc 退出码 $code',
          ),
        );
        _restartTimer?.cancel();
        _restartTimer = Timer(const Duration(seconds: 5), () {
          if (!_manualStop) {
            unawaited(_spawnProcess(exe, cfgPath, config));
          }
        });
      }),
    );
  }

  Future<void> stop() async {
    _manualStop = true;
    _restartTimer?.cancel();
    _restartTimer = null;
    final proc = _process;
    _process = null;
    if (proc != null) {
      proc.kill();
      try {
        await proc.exitCode.timeout(const Duration(seconds: 2));
      } catch (_) {
        if (!Platform.isWindows) {
          proc.kill(ProcessSignal.sigkill);
        }
      }
    }
    _updateStatus(
      const TunnelRuntimeStatus(
        running: false,
        state: 'stopped',
        summary: '未启动',
      ),
    );
  }

  void _appendLog(String line) {
    var sanitized = line.trimRight();
    if (sanitized.isEmpty) return;
    for (final secret in _secrets) {
      if (secret.isNotEmpty) {
        sanitized = sanitized.replaceAll(secret, '***');
      }
    }
    _logs.add(sanitized);
    if (_logs.length > 80) {
      _logs.removeRange(0, _logs.length - 80);
    }
    _status = _status.copyWith(logs: List<String>.unmodifiable(_logs));
    onStatusChanged?.call(_status);
  }

  void _updateStatus(TunnelRuntimeStatus next) {
    _status = next.copyWith(logs: List<String>.unmodifiable(_logs));
    onStatusChanged?.call(_status);
  }
}
