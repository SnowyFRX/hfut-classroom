import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/course.dart';
import '../models/settings.dart';
import '../pairing/headless_pair.dart';
import '../pairing/pair_code.dart';
import '../relay/tunnel_manager.dart';
import 'cli.dart';
import 'store.dart';

/// 中继代理与远程任务管理 CLI（100% 纯 Dart）
class RelayCli {
  final CliContext context;

  RelayCli(this.context);

  Future<dynamic> dispatch(String command) async {
    switch (command) {
      case 'relay mode':
        return _mode();
      case 'relay status':
        return _status();
      case 'relay pair':
        return _pair();
      case 'relay join':
        return _join();
      case 'relay pair-code':
        return _pairCode();
      case 'relay p2p-config':
        return _p2pConfig();
      case 'relay p2p-status':
        return _p2pStatus();
      case 'relay frp-config':
        return _frpConfig();
      case 'relay jobs list':
        return _jobsList();
      case 'relay jobs status':
        return _jobsStatus();
      case 'relay jobs submit':
        return _jobsSubmit();
      case 'relay jobs cancel':
        return _jobsCancel();
      case 'relay helper accounts':
        return _helperAccounts();
      case 'relay helper courses':
        return _helperCourses();
      case 'relay helper sign-qr':
        return _helperSignQr();
      case 'relay notifications list':
        return _notificationsList();
      case 'relay notifications prefs':
        return _notificationsPrefs();
      case 'relay notifications test':
        return _notificationsTest();
      default:
        throw const CliFailure('invalid_command', '未知的 relay 命令。', 2);
    }
  }

  /// 验证中继地址（允许 https://，本地调试/测试允许回环地址 http://127.0.0.1 或 http://localhost）
  Uri _parseRelayUri(String raw) {
    final trimmed = raw.trim();
    final httpsOrigin = relayOrigin(trimmed);
    if (httpsOrigin != null) return httpsOrigin;

    final parsed = Uri.tryParse(trimmed);
    final isLoopback =
        parsed != null &&
        parsed.scheme == 'http' &&
        (parsed.host == '127.0.0.1' ||
            parsed.host == 'localhost' ||
            parsed.host == '::1') &&
        parsed.userInfo.isEmpty &&
        !parsed.hasQuery &&
        !parsed.hasFragment &&
        (parsed.path.isEmpty || parsed.path == '/');
    if (isLoopback) return parsed;

    throw const CliFailure(
      'invalid_arguments',
      '无效的 --relay-url，请使用 https:// 根域名（或本地回环地址）。',
      2,
    );
  }

  Future<Uri> _resolveRelayUri({bool required = true}) async {
    final argUrl = context.args['relay-url'] as String?;
    if (argUrl != null && argUrl.trim().isNotEmpty) {
      return _parseRelayUri(argUrl);
    }
    final settings = await context.store.settings();
    if (settings.effectiveRelayBase.isNotEmpty) {
      return _parseRelayUri(settings.effectiveRelayBase);
    }
    if (required) {
      throw const CliFailure(
        'invalid_arguments',
        '尚未配置中继地址，请提供 --relay-url 或先运行 relay mode --mode relay --relay-url ...。',
        2,
      );
    }
    return Uri();
  }

  Future<String> _relayToken({bool required = true}) async {
    final envToken = (Platform.environment['RELAY_TOKEN'] ?? '').trim();
    final token = envToken.isNotEmpty
        ? envToken
        : await context.store.secret('relay_token');
    if (required && token.isEmpty) {
      throw const CliFailure(
        'authentication_required',
        '缺少中继设备 Token，请先运行 relay pair --wait 或 relay mode --relay-token-stdin。',
        3,
      );
    }
    return token;
  }

  Future<void> _saveSettings(AppSettings settings) async {
    final file = File(p.join(context.store.root.path, 'settings.json'));
    await file.parent.create(recursive: true);
    final temp = File('${file.path}.${nonce()}.tmp');
    try {
      await temp.writeAsString(jsonEncode(settings.toJson()), flush: true);
      await temp.rename(file.path);
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }

  Future<String> _relayAccessKey() async {
    final envKey = (Platform.environment['RELAY_ACCESS_KEY'] ?? '').trim();
    if (envKey.isNotEmpty) return envKey;
    try {
      return (await context.store.secret('relay_access_key')).trim();
    } catch (_) {
      return '';
    }
  }

  String _currentModeName(AppSettings s) => switch (s.relayMode) {
    RelayConnectionMode.relayP2p => 'p2p',
    RelayConnectionMode.relayHttps => 'relay',
    RelayConnectionMode.externalLegacy => 'external',
    RelayConnectionMode.direct =>
      s.usingRelay ? 'relay' : (s.external ? 'external' : 'direct'),
  };

  Future<Map<String, dynamic>> _mode() async {
    final settings = await context.store.settings();
    final modeArg = context.args['mode'] as String?;
    final relayUrlArg = context.args['relay-url'] as String?;
    final tokenStdin = context.args['relay-token-stdin'] == true;
    final accessKeyStdin = context.args['relay-access-key-stdin'] == true;

    var changed = false;

    if (tokenStdin && accessKeyStdin) {
      throw const CliFailure(
        'invalid_arguments',
        '--relay-token-stdin 与 --relay-access-key-stdin 请分两次传入，或改用环境变量 RELAY_ACCESS_KEY。',
        2,
      );
    }

    if (tokenStdin) {
      final token = (await stdin.transform(utf8.decoder).join()).trim();
      if (token.isEmpty) {
        throw const CliFailure('secret_required', '标准输入中未读取到中继 Token。', 3);
      }
      await context.store.setSecret('relay_token', token);
    }

    if (accessKeyStdin) {
      final key = (await stdin.transform(utf8.decoder).join()).trim();
      await context.store.setSecret('relay_access_key', key);
    }

    if (modeArg != null) {
      final normalized = modeArg.trim().toLowerCase();
      switch (normalized) {
        case 'direct':
          settings.relayMode = RelayConnectionMode.direct;
          settings.external = false;
          settings.relayBase = '';
          changed = true;
          break;
        case 'external':
          settings.relayMode = RelayConnectionMode.externalLegacy;
          settings.external = true;
          settings.relayBase = '';
          changed = true;
          break;
        case 'p2p':
          settings.relayMode = RelayConnectionMode.relayP2p;
          settings.external = false;
          changed = true;
          break;
        case 'relay':
          final targetUrl = (relayUrlArg ?? '').trim().isNotEmpty
              ? relayUrlArg!
              : settings.relayBase;
          if (targetUrl.trim().isEmpty) {
            throw const CliFailure(
              'invalid_arguments',
              '切换到 relay 模式必须提供 --relay-url。',
              2,
            );
          }
          final uri = _parseRelayUri(targetUrl);
          settings.relayMode = RelayConnectionMode.relayHttps;
          settings.external = false;
          settings.relayBase = uri.origin;
          changed = true;
          break;
        default:
          throw const CliFailure(
            'invalid_arguments',
            '--mode 必须为 direct、relay、p2p 或 external。',
            2,
          );
      }
    } else if (relayUrlArg != null && relayUrlArg.trim().isNotEmpty) {
      final uri = _parseRelayUri(relayUrlArg);
      settings.relayMode = RelayConnectionMode.relayHttps;
      settings.external = false;
      settings.relayBase = uri.origin;
      changed = true;
    }

    if (changed) {
      await _saveSettings(settings);
    }

    final hasToken = (await _relayToken(required: false)).isNotEmpty;
    final hasAccessKey = (await _relayAccessKey()).isNotEmpty;
    return {
      'mode': _currentModeName(settings),
      'usingRelay': settings.usingRelay,
      'external': settings.external,
      'relayBase': settings.effectiveRelayBase,
      'hasToken': hasToken,
      'hasAccessKey': hasAccessKey,
    };
  }

  Future<Map<String, dynamic>> _status() async {
    final settings = await context.store.settings();
    final argUrl = context.args['relay-url'] as String?;
    final hasTarget =
        (argUrl != null && argUrl.trim().isNotEmpty) || settings.usingRelay;

    if (!hasTarget) {
      return {
        'mode': _currentModeName(settings),
        'usingRelay': false,
        'reachable': false,
        'reason': 'not_configured',
      };
    }

    final base = await _resolveRelayUri();
    try {
      final health = await _requestJson('GET', base.resolve('/healthz'));
      return {
        'mode': _currentModeName(settings),
        'usingRelay': settings.usingRelay,
        'relayBase': base.origin,
        'reachable': true,
        'health': health,
      };
    } on CliFailure catch (e) {
      return {
        'mode': _currentModeName(settings),
        'usingRelay': settings.usingRelay,
        'relayBase': base.origin,
        'reachable': false,
        'error': e.message,
      };
    }
  }

  Future<Map<String, dynamic>> _pair() async {
    final base = await _resolveRelayUri();
    final wait = context.args['wait'] == true;
    final timeoutSec = positiveOption(
      context.args,
      'timeout',
      180,
      maximum: 600,
    );
    final output = context.args['output'] as String?;

    final created = await _requestJson('POST', base.resolve('/v1/pair'));
    final id = '${created['id'] ?? ''}';
    final verifier = '${created['verifier'] ?? ''}';
    final approvalUrl = '${created['approvalUrl'] ?? ''}';
    if (id.isEmpty || verifier.isEmpty) {
      throw const CliFailure('api_error', '中继未返回有效的配对凭据。', 5);
    }

    if (output != null && output.trim().isNotEmpty) {
      final infoFile = File(output);
      await infoFile.parent.create(recursive: true);
      await infoFile.writeAsString(
        jsonEncode({
          'id': id,
          'approvalUrl': approvalUrl,
          'expiresIn': created['expiresIn'],
        }),
        flush: true,
      );
    }

    if (!wait) {
      return {
        'paired': false,
        'id': id,
        'approvalUrl': approvalUrl,
        'expiresIn': created['expiresIn'],
        if (output != null && output.trim().isNotEmpty) 'output': output,
      };
    }

    final deadline = DateTime.now().add(Duration(seconds: timeoutSec));
    while (DateTime.now().isBefore(deadline)) {
      final claimed = await _requestJson(
        'POST',
        base.resolve('/v1/pair/$id'),
        body: {'verifier': verifier},
      );
      final token = claimed['token'] as String?;
      if (token != null && token.isNotEmpty) {
        await context.store.setSecret('relay_token', token);
        final settings = await context.store.settings();
        settings.external = false;
        if (settings.relayMode != RelayConnectionMode.relayP2p) {
          settings.relayMode = RelayConnectionMode.relayHttps;
          settings.relayBase = base.origin;
        }
        await _saveSettings(settings);
        return {
          'paired': true,
          'id': id,
          'relayBase': base.origin,
          'savedToken': true,
        };
      }
      await Future<void>.delayed(const Duration(seconds: 2));
    }
    throw const CliFailure('pair_timeout', '中继设备配对超时。', 3);
  }

  Future<void> _storeSecret(String key, String value) async {
    try {
      await context.store.setSecret(key, value);
    } catch (_) {
      throw const CliFailure(
        'secret_store_unavailable',
        '系统密钥库不可用。无头 Linux 请先解锁 GNOME Keyring（或用 dbus-run-session 运行），也可以用环境变量 RELAY_TOKEN / RELAY_ACCESS_KEY 传入凭据。',
        4,
      );
    }
  }

  PairBrokerClient _broker(AppSettings settings) {
    final raw = (context.args['broker-url'] as String? ?? '').trim();
    return PairBrokerClient(raw.isNotEmpty ? raw : settings.pairBrokerUrl);
  }

  /// 输入配对码加入中继：自动写入线路、密钥和设备凭据
  Future<Map<String, dynamic>> _join() async {
    final code = PairCode.tryParse(context.args['code'] as String? ?? '');
    if (code == null) {
      throw const CliFailure('invalid_arguments', '请用 --code 提供 8 位配对码。', 2);
    }
    final prefer = (context.args['prefer'] as String? ?? '').trim();
    if (prefer.isNotEmpty && prefer != 'p2p' && prefer != 'https') {
      throw const CliFailure(
        'invalid_arguments',
        '--prefer 只能是 p2p 或 https。',
        2,
      );
    }
    final settings = await context.store.settings();
    final RelayShareBundle bundle;
    try {
      bundle = RelayShareBundle.fromJson(
        await _broker(settings).claim(code, label: 'Linux 命令行'),
      );
    } on PairCodeException catch (e) {
      throw CliFailure('pair_failed', e.message, 3);
    }
    if (!bundle.hasDeviceToken) {
      throw const CliFailure('pair_failed', '配对数据缺少设备凭据，请让对方重新生成。', 3);
    }
    final https = relayOrigin(bundle.relayUrl)?.origin ?? '';
    // 命令行默认走 HTTPS（立即可用）；P2P 需要另外常驻 easytier-core
    final useP2p = bundle.hasP2p && (prefer == 'p2p' || https.isEmpty);
    if (!useP2p && https.isEmpty) {
      throw const CliFailure('pair_failed', '配对码没有可用线路。', 3);
    }

    settings.external = false;
    settings.relayMode = useP2p
        ? RelayConnectionMode.relayP2p
        : RelayConnectionMode.relayHttps;
    settings.relayBase = https;
    if (bundle.hasP2p) {
      settings.p2pPeerUrl = bundle.p2pPeerUrl;
      settings.p2pNetworkName = bundle.p2pNetworkName;
      settings.p2pTargetVirtualIp = bundle.p2pTargetVirtualIp;
      settings.p2pTargetPort = bundle.p2pTargetPort;
    }
    await _storeSecret('relay_token', bundle.deviceToken);
    await _storeSecret('relay_access_key', bundle.accessKey);
    if (bundle.hasP2p) {
      await _storeSecret('p2p_network_secret', bundle.p2pNetworkSecret);
    }
    await _saveSettings(settings);

    String? tomlPath;
    if (bundle.hasP2p) {
      final file = File(
        p.join(context.store.root.path, 'tunnels', 'easytier-client.toml'),
      );
      await file.parent.create(recursive: true);
      await file.writeAsString(
        EasyTierTunnelManager.buildToml(
          EasyTierConfig(
            role: EasyTierRole.client,
            networkName: bundle.p2pNetworkName,
            networkSecret: bundle.p2pNetworkSecret,
            peerUrls: [bundle.p2pPeerUrl],
            hostname: 'hfut-cli',
            targetVirtualIp: bundle.p2pTargetVirtualIp,
            targetPort: bundle.p2pTargetPort,
            localForwardPort: settings.p2pLocalPort,
            rpcPortalPort: 15889,
          ),
        ),
        flush: true,
      );
      if (!Platform.isWindows) {
        try {
          await Process.run('chmod', ['600', file.path]);
        } catch (_) {}
      }
      tomlPath = file.path;
    }

    var verified = false;
    var note = '';
    try {
      await _requestJson(
        'GET',
        _parseRelayUri(settings.effectiveRelayBase).resolve('/v1/jobs'),
        token: bundle.deviceToken,
      );
      verified = true;
    } on CliFailure catch (e) {
      note = useP2p
          ? 'P2P 隧道尚未运行：执行 easytier-core -c $tomlPath -r 15889 后即可使用。'
          : e.message;
    } catch (e) {
      note = '$e';
    }
    return {
      'joined': true,
      'mode': useP2p ? 'p2p' : 'https',
      'relayBase': settings.effectiveRelayBase,
      'routes': [if (bundle.hasP2p) 'p2p', if (https.isNotEmpty) 'https'],
      'verified': verified,
      if (tomlPath != null) 'p2pConfigPath': tomlPath,
      if (note.isNotEmpty) 'note': note,
    };
  }

  /// 已连接中继的命令行设备邀请其他设备：生成配对码并（默认）等待领取
  Future<Map<String, dynamic>> _pairCode() async {
    final settings = await context.store.settings();
    final base = await _resolveRelayUri();
    final token = await _relayToken();
    final invite = await _requestJson(
      'POST',
      base.resolve('/v1/invite'),
      token: token,
    );
    final p2pSecret = await () async {
      try {
        return (await context.store.secret('p2p_network_secret')).trim();
      } catch (_) {
        return '';
      }
    }();
    final hasP2p =
        settings.p2pNetworkName.trim().isNotEmpty &&
        settings.p2pPeerUrl.trim().isNotEmpty &&
        p2pSecret.isNotEmpty;
    final relayUrl =
        relayOrigin('${invite['relayUrl'] ?? ''}')?.origin ??
        relayOrigin(settings.relayBase)?.origin ??
        '';
    final gateway = '${invite['gatewayKey'] ?? ''}'.trim();
    final bundle = RelayShareBundle(
      mode: hasP2p && relayUrl.isNotEmpty ? 'dual' : (hasP2p ? 'p2p' : 'https'),
      relayUrl: relayUrl,
      accessKey: gateway.isNotEmpty ? gateway : await _relayAccessKey(),
      p2pPeerUrl: hasP2p ? settings.p2pPeerUrl.trim() : '',
      p2pNetworkName: hasP2p ? settings.p2pNetworkName.trim() : '',
      p2pNetworkSecret: hasP2p ? p2pSecret : '',
      p2pTargetVirtualIp: settings.p2pTargetVirtualIp.trim(),
      p2pTargetPort: settings.p2pTargetPort,
      deviceToken: '${invite['token'] ?? ''}',
    );
    if (!bundle.hasDeviceToken) {
      throw const CliFailure('api_error', '中继未返回邀请凭据。', 5);
    }
    final broker = _broker(settings);
    final PairTicket ticket;
    try {
      ticket = await broker.publish(bundle.toJson(), label: 'Linux 命令行');
    } on PairCodeException catch (e) {
      throw CliFailure('pair_failed', e.message, 5);
    }
    final result = <String, dynamic>{
      'code': ticket.code.display,
      'expiresAt': ticket.expiresAt.toIso8601String(),
      'routes': [if (hasP2p) 'p2p', if (relayUrl.isNotEmpty) 'https'],
    };
    if (context.args['wait'] != true) return result;
    stderr.writeln('配对码：${ticket.code.display}（等待新设备输入…）');
    final status = await waitForClaim(broker, ticket);
    return {
      ...result,
      'claimed': status.state == PairTicketState.claimed,
      if (status.claimedBy.isNotEmpty) 'claimedBy': status.claimedBy,
    };
  }

  Future<Map<String, dynamic>> _p2pConfig() async {
    final settings = await context.store.settings();
    final roleRaw = (context.args['role'] as String? ?? 'client')
        .trim()
        .toLowerCase();
    if (roleRaw != 'host' && roleRaw != 'client') {
      throw const CliFailure(
        'invalid_arguments',
        '--role 必须为 host 或 client。',
        2,
      );
    }
    final isHost = roleRaw == 'host';
    final peerUrl = (context.args['peer-url'] as String? ?? '').trim();
    final networkName = (context.args['network-name'] as String? ?? '').trim();
    final virtualIp = (context.args['virtual-ip'] as String? ?? '').trim();
    final targetIp = (context.args['target-ip'] as String? ?? '').trim();
    final targetPort = context.args['target-port'] != null
        ? positiveOption(context.args, 'target-port', 8765, maximum: 65535)
        : (isHost ? settings.hostPort : settings.p2pTargetPort);
    final localPort = context.args['local-port'] != null
        ? positiveOption(context.args, 'local-port', 18766, maximum: 65535)
        : settings.p2pLocalPort;
    final rpcPort = context.args['rpc-port'] != null
        ? positiveOption(
            context.args,
            'rpc-port',
            isHost ? 15888 : 15889,
            maximum: 65535,
          )
        : (isHost ? 15888 : 15889);

    var secret = (Platform.environment['HFUT_P2P_SECRET'] ?? '').trim();
    if (context.args['network-secret-stdin'] == true) {
      secret = (await stdin.transform(utf8.decoder).join()).trim();
      if (secret.isEmpty) {
        throw const CliFailure('secret_required', '标准输入中未读取到 P2P 网络密钥。', 3);
      }
    }

    var changed = false;
    if (isHost) {
      if (peerUrl.isNotEmpty) {
        settings.hostP2pPeerUrl = peerUrl;
        changed = true;
      }
      if (networkName.isNotEmpty) {
        settings.hostP2pNetworkName = networkName;
        changed = true;
      }
      if (virtualIp.isNotEmpty) {
        settings.hostP2pVirtualIp = virtualIp;
        changed = true;
      }
      if (context.args['target-port'] != null) {
        settings.hostPort = targetPort;
        changed = true;
      }
    } else {
      if (peerUrl.isNotEmpty) {
        settings.p2pPeerUrl = peerUrl;
        changed = true;
      }
      if (networkName.isNotEmpty) {
        settings.p2pNetworkName = networkName;
        changed = true;
      }
      if (targetIp.isNotEmpty) {
        settings.p2pTargetVirtualIp = targetIp;
        changed = true;
      }
      if (context.args['target-port'] != null) {
        settings.p2pTargetPort = targetPort;
        changed = true;
      }
      if (context.args['local-port'] != null) {
        settings.p2pLocalPort = localPort;
        changed = true;
      }
    }
    if (changed) await _saveSettings(settings);

    final secretKey = isHost ? 'host_p2p_secret' : 'p2p_network_secret';
    if (secret.isNotEmpty) {
      try {
        await context.store.setSecret(secretKey, secret);
      } catch (_) {}
    } else {
      try {
        secret = (await context.store.secret(secretKey)).trim();
      } catch (_) {}
    }

    final effName = isHost
        ? settings.hostP2pNetworkName.trim()
        : settings.p2pNetworkName.trim();
    final effPeer = isHost
        ? settings.hostP2pPeerUrl.trim()
        : settings.p2pPeerUrl.trim();
    String? tomlPath;
    if (effName.isNotEmpty && secret.isNotEmpty) {
      final cfg = EasyTierConfig(
        role: isHost ? EasyTierRole.host : EasyTierRole.client,
        networkName: effName,
        networkSecret: secret,
        peerUrls: [if (effPeer.isNotEmpty) effPeer],
        virtualIp: isHost ? settings.hostP2pVirtualIp : null,
        hostname: isHost ? settings.hostNodeName : 'hfut-cli',
        targetVirtualIp: settings.p2pTargetVirtualIp,
        targetPort: settings.p2pTargetPort,
        localForwardPort: settings.p2pLocalPort,
        rpcPortalPort: rpcPort,
      );
      final file = File(
        p.join(context.store.root.path, 'tunnels', 'easytier-$roleRaw.toml'),
      );
      await file.parent.create(recursive: true);
      await file.writeAsString(
        EasyTierTunnelManager.buildToml(cfg),
        flush: true,
      );
      if (!Platform.isWindows) {
        try {
          await Process.run('chmod', ['600', file.path]);
        } catch (_) {}
      }
      tomlPath = file.path;
    }

    return {
      'role': roleRaw,
      'peerUrl': effPeer,
      'networkName': effName,
      'virtualIp': isHost
          ? settings.hostP2pVirtualIp
          : settings.p2pTargetVirtualIp,
      'targetPort': targetPort,
      'localPort': localPort,
      'rpcPort': rpcPort,
      'hasSecret': secret.isNotEmpty,
      if (tomlPath != null) 'configPath': tomlPath,
    };
  }

  Future<Map<String, dynamic>> _p2pStatus() async {
    final rpcPort = positiveOption(
      context.args,
      'rpc-port',
      15889,
      maximum: 65535,
    );
    final cliExe = await TunnelBinaryLocator.find(
      'easytier-cli',
      dataDir: context.store.root.path,
    );
    if (cliExe == null) {
      throw const CliFailure('not_found', '未找到 easytier-cli 可执行文件。', 4);
    }
    final result = await Process.run(cliExe, [
      '-p',
      '127.0.0.1:$rpcPort',
      '-o',
      'json',
      'peer',
    ]).timeout(const Duration(seconds: 5));
    if (result.exitCode != 0) {
      throw CliFailure(
        'network_error',
        '无法连接到 EasyTier RPC (127.0.0.1:$rpcPort)：${result.stderr}',
        5,
      );
    }
    final peers = EasyTierTunnelManager.parsePeerJson('${result.stdout}');
    return {
      'rpcPort': rpcPort,
      'hasDirectP2p': peers.any((p) => p.isP2p),
      'peers': peers.map((p) => p.toJson()).toList(),
    };
  }

  Future<Map<String, dynamic>> _frpConfig() async {
    final settings = await context.store.settings();
    final server = (context.args['frp-server'] as String? ?? '').trim();
    if (server.isNotEmpty) settings.hostFrpServer = server;
    if (context.args['frp-port'] != null) {
      settings.hostFrpPort = positiveOption(
        context.args,
        'frp-port',
        7000,
        maximum: 65535,
      );
    }
    if (context.args['local-port'] != null) {
      settings.hostPort = positiveOption(
        context.args,
        'local-port',
        8765,
        maximum: 65535,
      );
    }
    if (context.args['remote-port'] != null) {
      settings.hostFrpRemotePort = positiveOption(
        context.args,
        'remote-port',
        18765,
        maximum: 65535,
      );
    }
    settings.hostFrpEnabled = true;
    await _saveSettings(settings);

    var token = (Platform.environment['HFUT_FRP_TOKEN'] ?? '').trim();
    if (token.isEmpty) {
      try {
        token = (await context.store.secret('host_frp_token')).trim();
      } catch (_) {}
    }

    String? configPath;
    if (token.isNotEmpty) {
      final cfg = FrpcConfig(
        serverAddr: settings.hostFrpServer,
        serverPort: settings.hostFrpPort,
        token: token,
        localPort: settings.hostPort,
        remotePort: settings.hostFrpRemotePort,
      );
      final file = File(
        p.join(context.store.root.path, 'tunnels', 'frpc-host.toml'),
      );
      await file.parent.create(recursive: true);
      await file.writeAsString(FrpcTunnelManager.buildToml(cfg), flush: true);
      if (!Platform.isWindows) {
        try {
          await Process.run('chmod', ['600', file.path]);
        } catch (_) {}
      }
      configPath = file.path;
    }

    return {
      'frpServer': settings.hostFrpServer,
      'frpPort': settings.hostFrpPort,
      'localPort': settings.hostPort,
      'remotePort': settings.hostFrpRemotePort,
      'hasToken': token.isNotEmpty,
      if (configPath != null) 'configPath': configPath,
    };
  }

  Future<Map<String, dynamic>> _jobsList() async {
    final base = await _resolveRelayUri();
    final token = await _relayToken();
    return _requestJson('GET', base.resolve('/v1/jobs'), token: token);
  }

  Future<Map<String, dynamic>> _jobsStatus() async {
    final base = await _resolveRelayUri();
    final token = await _relayToken();
    final id = requiredOption(context.args, 'job-id');
    return _requestJson('GET', base.resolve('/v1/jobs/$id'), token: token);
  }

  Future<Map<String, dynamic>> _jobsSubmit() async {
    final base = await _resolveRelayUri();
    final token = await _relayToken();
    final sessionId = requiredOption(context.args, 'session-id');
    final sourceId = requiredOption(context.args, 'source-id');
    final kind = requiredOption(context.args, 'kind');
    const allowedKinds = [
      'video',
      'audio',
      'transcript',
      'scan',
      'answer',
      'auto_scan',
      'auto_answer',
    ];
    if (!allowedKinds.contains(kind)) {
      throw CliFailure(
        'invalid_arguments',
        '--kind 必须为 ${allowedKinds.join('、')} 之一。',
        2,
      );
    }
    final requestId =
        (context.args['request-id'] as String?)?.trim().isNotEmpty == true
        ? (context.args['request-id'] as String).trim()
        : 'cli_${nonce()}';
    final confirmBilling = context.args['confirm-billing'] == true;
    final question = context.args['content'] as String?;

    return _requestJson(
      'POST',
      base.resolve('/v1/jobs'),
      token: token,
      body: {
        'kind': kind,
        'courseId': sessionId,
        'sourceId': sourceId,
        'requestId': requestId,
        'confirmBilling': confirmBilling,
        if (question != null) 'question': question,
      },
    );
  }

  Future<Map<String, dynamic>> _jobsCancel() async {
    final base = await _resolveRelayUri();
    final token = await _relayToken();
    final id = requiredOption(context.args, 'job-id');
    return _requestJson('DELETE', base.resolve('/v1/jobs/$id'), token: token);
  }

  Future<Map<String, dynamic>> _helperAccounts() async {
    final base = await _resolveRelayUri();
    final token = await _relayToken();
    return _requestJson(
      'GET',
      base.resolve('/v1/helper/accounts'),
      token: token,
    );
  }

  Future<Map<String, dynamic>> _helperCourses() async {
    final base = await _resolveRelayUri();
    final token = await _relayToken();
    final platform = context.args['platform'] as String?;
    final uri = base
        .resolve('/v1/helper/courses')
        .replace(
          queryParameters: platform == null ? null : {'platform': platform},
        );
    return _requestJson('GET', uri, token: token);
  }

  Future<Map<String, dynamic>> _helperSignQr() async {
    final base = await _resolveRelayUri();
    final token = await _relayToken();
    final content = context.args['content'] as String?;
    final filePath = context.args['file'] as String?;
    final allAccounts = context.args['all-accounts'] == true;

    String? imageBase64;
    if ((content == null || content.trim().isEmpty) &&
        (filePath == null || filePath.trim().isEmpty)) {
      throw const CliFailure(
        'invalid_arguments',
        '请提供 --content URL 或 --file IMAGE_PATH。',
        2,
      );
    }
    if (filePath != null && filePath.trim().isNotEmpty) {
      final file = File(filePath);
      if (!await file.exists()) {
        throw CliFailure('file_not_found', '找不到图片文件: $filePath', 4);
      }
      imageBase64 = base64Encode(await file.readAsBytes());
    }

    return _requestJson(
      'POST',
      base.resolve('/v1/helper/sign-qr'),
      token: token,
      body: {
        if (content != null && content.trim().isNotEmpty)
          'content': content.trim(),
        if (imageBase64 != null) 'imageBase64': imageBase64,
        'allAccounts': allAccounts,
      },
    );
  }

  Future<Map<String, dynamic>> _notificationsList() async {
    final base = await _resolveRelayUri();
    final token = await _relayToken();
    final sinceRaw = context.args['since'] as String?;
    final since = sinceRaw == null ? 0 : int.tryParse(sinceRaw);
    if (since == null || since < 0) {
      throw const CliFailure('invalid_arguments', '--since 必须为非负整数。', 2);
    }
    final limit = positiveOption(context.args, 'limit', 50, maximum: 200);
    final categories = (context.args['categories'] as String?)?.trim();
    final query = <String, String>{
      'since': '$since',
      'limit': '$limit',
      if (categories != null && categories.isNotEmpty) 'categories': categories,
    };
    final uri = base
        .resolve('/v1/notifications')
        .replace(queryParameters: query);
    return _requestJson('GET', uri, token: token);
  }

  Future<Map<String, dynamic>> _notificationsPrefs() async {
    final base = await _resolveRelayUri();
    final token = await _relayToken();
    final categoriesRaw = context.args['categories'] as String?;
    final enabledRaw = context.args['enabled'] as String?;

    if (categoriesRaw == null && enabledRaw == null) {
      return _requestJson(
        'GET',
        base.resolve('/v1/notifications/prefs'),
        token: token,
      );
    }

    bool? enabled;
    if (enabledRaw != null) {
      final normalized = enabledRaw.trim().toLowerCase();
      if (normalized == 'true') {
        enabled = true;
      } else if (normalized == 'false') {
        enabled = false;
      } else {
        throw const CliFailure(
          'invalid_arguments',
          '--enabled 必须为 true 或 false。',
          2,
        );
      }
    }

    List<String>? categories;
    if (categoriesRaw != null) {
      categories = categoriesRaw
          .split(',')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
    }

    return _requestJson(
      'PUT',
      base.resolve('/v1/notifications/prefs'),
      token: token,
      body: {
        if (enabled != null) 'enabled': enabled,
        if (categories != null) 'categories': categories,
      },
    );
  }

  Future<Map<String, dynamic>> _notificationsTest() async {
    final base = await _resolveRelayUri();
    final token = await _relayToken();
    return _requestJson(
      'POST',
      base.resolve('/v1/notifications/test'),
      token: token,
      body: const {},
    );
  }

  Future<Map<String, dynamic>> _requestJson(
    String method,
    Uri uri, {
    String? token,
    Map<String, dynamic>? body,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final request = await client.openUrl(method, uri);
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final accessKey = await _relayAccessKey();
      if (accessKey.isNotEmpty) {
        request.headers.set('X-Relay-Access-Key', accessKey);
      }
      if (uri.scheme == 'http' &&
          (uri.host == '127.0.0.1' || uri.host == 'localhost') &&
          uri.path == '/v1/pair') {
        request.headers.set('X-Relay-Client-Origin', uri.origin);
      }
      if (token != null && token.isNotEmpty) {
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      }
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(body));
      }
      final response = await request.close().timeout(
        const Duration(seconds: 15),
      );
      final raw = await response.transform(utf8.decoder).join();
      final decoded = raw.trim().isEmpty
          ? <String, dynamic>{}
          : jsonDecode(raw);
      if (response.statusCode >= 400) {
        final msg = decoded is Map
            ? '${decoded['message'] ?? decoded['error'] ?? raw}'
            : '$decoded';
        final code = response.statusCode == 401 || response.statusCode == 403
            ? 'authentication_required'
            : response.statusCode == 404
            ? 'not_found'
            : 'relay_error';
        final exit = response.statusCode == 401 || response.statusCode == 403
            ? 3
            : response.statusCode == 404
            ? 4
            : 5;
        throw CliFailure(code, msg, exit);
      }
      if (decoded is Map) {
        final map = jsonMap(decoded);
        if (map['success'] == true && map['data'] is Map) {
          return jsonMap(map['data']);
        }
        return map;
      }
      return {'data': decoded};
    } on CliFailure {
      rethrow;
    } on SocketException catch (e) {
      throw CliFailure('network_error', '无法连接中继服务: ${e.message}', 5);
    } on TimeoutException {
      throw const CliFailure('network_timeout', '连接中继服务超时。', 5);
    } finally {
      client.close(force: true);
    }
  }
}
