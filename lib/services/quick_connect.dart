import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../app_controller.dart';
import '../models/settings.dart';
import '../pairing/pair_code.dart';
import '../relay/tunnel_manager.dart';
import 'desktop_host_service.dart';
import 'platform_support.dart';

/// 配对码连接的阶段
enum QuickStep {
  lookup('查找配对码'),
  configure('写入连接参数'),
  tunnel('建立网络通道'),
  verify('验证设备凭据'),
  sync('同步课程');

  final String label;
  const QuickStep(this.label);
}

enum QuickStepState { pending, running, done, warning, failed }

typedef QuickProgress =
    void Function(QuickStep step, QuickStepState state, String detail);

class QuickConnectException implements Exception {
  final String message;

  /// 失败后适合打开连接诊断
  final bool suggestDiagnostics;
  const QuickConnectException(this.message, {this.suggestDiagnostics = true});
  @override
  String toString() => message;
}

enum DiagLevel { running, ok, info, warning, error }

class DiagItem {
  final String title;
  DiagLevel level;
  String detail;

  /// 给用户的处理建议
  String advice;
  DiagItem(
    this.title, {
    this.level = DiagLevel.running,
    this.detail = '',
    this.advice = '',
  });
}

String get _deviceLabel => switch (Platform.operatingSystem) {
  'windows' => 'Windows 电脑',
  'linux' => 'Linux 电脑',
  'macos' => 'Mac 电脑',
  'android' => 'Android 手机',
  'ios' => 'iPhone',
  _ => '新设备',
};

/// 配对码快速连接与连接辅助
extension QuickConnect on AppController {
  PairBrokerClient get pairBroker => PairBrokerClient(settings.pairBrokerUrl);

  /// 能否在本机生成配对码（本机主机运行中，或已连接中继）
  bool get canCreatePairCode =>
      desktopHost.running || (settings.usingRelay && connected);

  /// 生成配对码：本机主机运行时邀请到本机；否则通过已连接的中继签发邀请。
  Future<PairTicket> createPairCode() async {
    final RelayShareBundle bundle;
    if (desktopHost.running) {
      final token = desktopHost.issueInviteToken();
      if (token == null) throw const QuickConnectException('本机主机尚未就绪');
      final raw = await desktopHost.exportShareBundle(
        settings,
        deviceToken: token,
      );
      bundle = RelayShareBundle.tryParse(raw)!;
      if (!bundle.hasP2p && relayOrigin(bundle.relayUrl) == null) {
        throw const QuickConnectException(
          '本机主机未开启 P2P 或公网 HTTPS，其他设备无法从外网连接。请先点「一键开启主机」。',
          suggestDiagnostics: false,
        );
      }
    } else if (settings.usingRelay && connected) {
      final invite = await api.relayRequest('/v1/invite', method: 'POST');
      final token = '${invite['token'] ?? ''}';
      if (token.isEmpty) throw const QuickConnectException('中继未返回邀请凭据');
      final p2pSecret = (await storage.secret('p2p_network_secret')).trim();
      final ownKey = (await storage.secret('relay_access_key')).trim();
      final hasP2p =
          settings.p2pNetworkName.trim().isNotEmpty &&
          settings.p2pPeerUrl.trim().isNotEmpty &&
          p2pSecret.isNotEmpty;
      final relayUrl =
          relayOrigin('${invite['relayUrl'] ?? ''}')?.origin ??
          relayOrigin(settings.relayBase)?.origin ??
          '';
      final gateway = '${invite['gatewayKey'] ?? ''}'.trim();
      bundle = RelayShareBundle(
        mode: hasP2p && relayUrl.isNotEmpty
            ? 'dual'
            : (hasP2p ? 'p2p' : 'https'),
        relayUrl: relayUrl,
        accessKey: gateway.isNotEmpty ? gateway : ownKey,
        p2pPeerUrl: hasP2p ? settings.p2pPeerUrl.trim() : '',
        p2pNetworkName: hasP2p ? settings.p2pNetworkName.trim() : '',
        p2pNetworkSecret: hasP2p ? p2pSecret : '',
        p2pTargetVirtualIp: settings.p2pTargetVirtualIp.trim(),
        p2pTargetPort: settings.p2pTargetPort,
        hostNodeName: '',
        deviceToken: token,
      );
    } else {
      throw const QuickConnectException(
        '请先连接中继，或在本机开启主机后再生成配对码。',
        suggestDiagnostics: false,
      );
    }
    return pairBroker.publish(
      bundle.toJson(),
      ttl: const Duration(minutes: 10),
      label: _deviceLabel,
    );
  }

  /// 中继上学校账号的状态（不含密码）
  Future<Map<String, dynamic>> relaySchoolStatus() =>
      api.relayRequest('/v1/school');

  /// 在中继上登录学校账号；需要验证码时返回 needsCaptcha、challengeId、image(base64)
  Future<Map<String, dynamic>> relaySchoolLogin({
    required String username,
    required String password,
    bool remember = true,
    String captcha = '',
    String challengeId = '',
  }) async {
    final result = await api.relayRequest(
      '/v1/school/login',
      method: 'POST',
      data: {
        'username': username,
        'password': password,
        'remember': remember,
        if (captcha.isNotEmpty) 'captcha': captcha,
        if (challengeId.isNotEmpty) 'challengeId': challengeId,
      },
    );
    if (result['needsCaptcha'] != true) unawaited(refresh());
    return result;
  }

  Future<Map<String, dynamic>> relayForgetSchoolPassword() =>
      api.relayRequest('/v1/school/password', method: 'DELETE');

  /// 桌面端一键开启本机主机：自动生成管理密钥、P2P 网络与密钥，使用内置公网引导节点。
  Future<void> startHostQuick() async {
    if (!AppPlatform.desktop) {
      throw const QuickConnectException(
        '只有电脑端可以作为主机',
        suggestDiagnostics: false,
      );
    }
    final binary = await TunnelBinaryLocator.find(
      'easytier-core',
      customPath: settings.easytierCorePath,
      dataDir: storage.root.path,
    );
    if (binary == null) {
      throw const QuickConnectException(
        '没有找到 EasyTier 组件（easytier-core）。请使用完整安装包，或在设置中指定路径。',
        suggestDiagnostics: false,
      );
    }
    String? ownerKey;
    if ((await storage.secret(
          DesktopRelayHostService.ownerKeySecret,
        )).trim().length <
        32) {
      ownerKey = DesktopRelayHostService.generateRandomHex();
    }
    String? p2pSecret;
    if ((await storage.secret(
      DesktopRelayHostService.p2pSecretKey,
    )).trim().isEmpty) {
      p2pSecret = DesktopRelayHostService.generateRandomHex();
    }
    final json = settings.toJson();
    json['hostP2pEnabled'] = true;
    json['hostAutoStart'] = true;
    if (settings.hostP2pNetworkName.trim().isEmpty) {
      json['hostP2pNetworkName'] =
          'hfut-${DesktopRelayHostService.generateRandomHex(6)}';
    }
    if (settings.hostP2pPeerUrl.trim().isEmpty) {
      json['hostP2pPeerUrl'] = 'wss://livekit.acgzjd.cn:443/et-ws';
    }
    await saveSettings(
      AppSettings.fromJson(json),
      hostOwnerKey: ownerKey,
      hostP2pSecret: p2pSecret,
    );
    await desktopHost.startHost(settings);
  }

  /// 输入配对码后自动完成：领取参数 → 写入配置 → 建立通道（P2P 失败回退 HTTPS）→ 验证 → 同步。
  Future<void> pairWithCode(String input, {QuickProgress? onProgress}) async {
    void report(QuickStep step, QuickStepState state, [String detail = '']) =>
        onProgress?.call(step, state, detail);

    final code = PairCode.tryParse(input);
    if (code == null) {
      throw const QuickConnectException(
        '配对码应为 8 位字母或数字',
        suggestDiagnostics: false,
      );
    }

    report(QuickStep.lookup, QuickStepState.running, '正在向配对服务器查询');
    final RelayShareBundle bundle;
    try {
      bundle = RelayShareBundle.fromJson(
        await pairBroker.claim(code, label: _deviceLabel),
      );
    } on PairCodeException catch (e) {
      report(QuickStep.lookup, QuickStepState.failed, e.message);
      throw QuickConnectException(
        e.message,
        suggestDiagnostics:
            e.message.contains('网络') || e.message.contains('服务器'),
      );
    }
    if (!bundle.hasDeviceToken) {
      report(QuickStep.lookup, QuickStepState.failed, '配对数据缺少设备凭据');
      throw const QuickConnectException('配对数据缺少设备凭据，请让对方重新生成');
    }
    final https = relayOrigin(bundle.relayUrl)?.origin ?? '';
    final routes = [if (bundle.hasP2p) 'P2P', if (https.isNotEmpty) '公网 HTTPS'];
    report(
      QuickStep.lookup,
      QuickStepState.done,
      routes.isEmpty ? '已取得设备凭据' : '可用线路：${routes.join('、')}',
    );

    // 选择线路：电脑端优先 P2P（需要 EasyTier 组件），手机只能走 HTTPS
    report(QuickStep.configure, QuickStepState.running);
    var useP2p = false;
    if (AppPlatform.desktop && bundle.hasP2p) {
      final binary = await TunnelBinaryLocator.find(
        'easytier-core',
        customPath: settings.easytierCorePath,
        dataDir: storage.root.path,
      );
      useP2p = binary != null;
      if (!useP2p && https.isEmpty) {
        report(QuickStep.configure, QuickStepState.failed, '缺少 EasyTier 组件');
        throw const QuickConnectException(
          '这个配对码只提供 P2P 线路，但本机没有 EasyTier 组件。请使用完整安装包后重试。',
          suggestDiagnostics: false,
        );
      }
    }
    if (!useP2p && https.isEmpty) {
      report(QuickStep.configure, QuickStepState.failed, '没有可用线路');
      throw const QuickConnectException(
        '这个配对码只提供 P2P 线路，手机需要主机开启公网 HTTPS 才能连接。',
        suggestDiagnostics: false,
      );
    }
    report(
      QuickStep.configure,
      QuickStepState.done,
      useP2p ? '使用 P2P 打洞线路' : '使用公网 HTTPS 线路',
    );
    // 保存 P2P 设置时会启动 EasyTier 并等待主机响应（最长约 30 秒）
    report(
      QuickStep.tunnel,
      QuickStepState.running,
      useP2p ? '正在打洞连接主机，最长约 30 秒' : '正在检查公网入口',
    );
    await _applyBundle(bundle, useP2p: useP2p);
    var tunnelOk = useP2p
        ? await AppController.waitForRelayHealth(
            settings.p2pLocalPort,
            timeout: const Duration(seconds: 6),
          )
        : (await _relayHealth(https, bundle.accessKey)).$1;
    if (!tunnelOk && useP2p && https.isNotEmpty) {
      report(QuickStep.tunnel, QuickStepState.running, 'P2P 未打通，改用公网 HTTPS');
      await _applyBundle(bundle, useP2p: false);
      useP2p = false;
      tunnelOk = (await _relayHealth(https, bundle.accessKey)).$1;
      if (tunnelOk) {
        report(
          QuickStep.tunnel,
          QuickStepState.warning,
          'P2P 未打通，已自动改用公网 HTTPS',
        );
      }
    } else if (tunnelOk) {
      final peer = _hostPeer(bundle.p2pTargetVirtualIp);
      report(
        QuickStep.tunnel,
        QuickStepState.done,
        useP2p
            ? (peer == null
                  ? 'P2P 通道已建立'
                  : (peer.isP2p ? 'P2P 直连' : '经公网服务器中转') +
                        (peer.latencyMs == null
                            ? ''
                            : '，延迟 ${peer.latencyMs!.round()} ms'))
            : '公网入口可用',
      );
    }
    if (!tunnelOk) {
      // 凭据已保存，网络恢复后启动时会自动重连
      await storage.setSecret('relay_token', bundle.deviceToken);
      report(QuickStep.tunnel, QuickStepState.failed, '无法连接到主机');
      throw const QuickConnectException('配置已保存，但暂时连不上主机。请确认主机在线，稍后点刷新会自动重连。');
    }

    report(QuickStep.verify, QuickStepState.running);
    try {
      await connectRelay(
        bundle.deviceToken,
        settings.effectiveRelayBase,
        refreshAfter: false,
      );
    } catch (e) {
      report(QuickStep.verify, QuickStepState.failed, '$e');
      throw QuickConnectException('设备凭据验证失败：$e');
    }
    if (!connected) {
      report(QuickStep.verify, QuickStepState.failed, '连接被取消');
      throw const QuickConnectException('连接未完成，请重试');
    }
    report(QuickStep.verify, QuickStepState.done, '设备已加入');

    report(QuickStep.sync, QuickStepState.running);
    error = '';
    await refresh();
    if (error.isNotEmpty) {
      report(QuickStep.sync, QuickStepState.warning, '课程暂未同步：$error');
    } else {
      report(QuickStep.sync, QuickStepState.done, '共 ${courses.length} 条课程');
    }
  }

  Future<void> _applyBundle(
    RelayShareBundle bundle, {
    required bool useP2p,
  }) async {
    final https = relayOrigin(bundle.relayUrl)?.origin ?? '';
    final json = settings.toJson()
      ..['external'] = false
      ..['relayMode'] =
          (useP2p
                  ? RelayConnectionMode.relayP2p
                  : RelayConnectionMode.relayHttps)
              .name
      ..['relayBase'] = https;
    if (bundle.hasP2p) {
      json
        ..['p2pPeerUrl'] = bundle.p2pPeerUrl
        ..['p2pNetworkName'] = bundle.p2pNetworkName
        ..['p2pTargetVirtualIp'] = bundle.p2pTargetVirtualIp
        ..['p2pTargetPort'] = bundle.p2pTargetPort;
    }
    await saveSettings(
      AppSettings.fromJson(json),
      relayAccessKey: bundle.accessKey,
      p2pSecret: bundle.hasP2p ? bundle.p2pNetworkSecret : null,
    );
  }

  TunnelPeerInfo? _hostPeer(String virtualIp) {
    final ip = virtualIp.trim();
    for (final peer in clientP2pTunnel.status.peers) {
      if (peer.ipv4.split('/').first == ip) return peer;
    }
    return null;
  }

  /// GET /healthz：返回 (是否可用, 说明)
  Future<(bool, String)> _relayHealth(String base, String accessKey) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final request = await client
          .getUrl(Uri.parse('$base/healthz'))
          .timeout(const Duration(seconds: 8));
      if (accessKey.isNotEmpty) {
        request.headers.set('X-Relay-Access-Key', accessKey);
      }
      final response = await request.close().timeout(
        const Duration(seconds: 8),
      );
      await response.drain<void>();
      return switch (response.statusCode) {
        200 => (true, '中继服务在线'),
        403 => (false, '入口网关拒绝访问（访问密钥无效）'),
        502 || 504 => (false, '公网入口在线，但中继主机离线（frp 未连接）'),
        final code => (false, '中继返回 HTTP $code'),
      };
    } on TimeoutException {
      return (false, '连接超时');
    } on HandshakeException {
      return (false, 'HTTPS 证书校验失败（检查系统时间或代理）');
    } catch (e) {
      return (false, '无法连接：${e is SocketException ? e.message : e}');
    } finally {
      client.close(force: true);
    }
  }

  /// 以设备凭据请求中继：返回 HTTP 状态码（0 表示网络错误）
  Future<int> _relayStatus(
    String base,
    String path,
    String token,
    String accessKey, {
    Map<String, dynamic>? body,
  }) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final uri = Uri.parse('$base$path');
      final request =
          await (body == null ? client.getUrl(uri) : client.postUrl(uri))
              .timeout(const Duration(seconds: 8));
      request.headers
        ..set(HttpHeaders.authorizationHeader, 'Bearer $token')
        ..set('Token', token);
      if (accessKey.isNotEmpty) {
        request.headers.set('X-Relay-Access-Key', accessKey);
      }
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(body));
      }
      final response = await request.close().timeout(
        const Duration(seconds: 40),
      );
      await response.drain<void>();
      return response.statusCode;
    } catch (_) {
      return 0;
    } finally {
      client.close(force: true);
    }
  }

  /// 连接辅助：逐项检查并给出处理建议
  Future<void> diagnoseConnection(
    void Function(List<DiagItem> items) onUpdate,
  ) async {
    final items = <DiagItem>[];
    DiagItem add(String title) {
      final item = DiagItem(title);
      items.add(item);
      onUpdate(List.of(items));
      return item;
    }

    void finish(
      DiagItem item,
      DiagLevel level,
      String detail, [
      String advice = '',
    ]) {
      item
        ..level = level
        ..detail = detail
        ..advice = advice;
      onUpdate(List.of(items));
    }

    // 1. 时区：课表与预约按北京时间计算，设备时区错误会导致定时任务错位
    final zone = add('设备时区');
    final offset = DateTime.now().timeZoneOffset;
    final hours = offset.inMinutes / 60;
    final zoneText =
        'UTC${hours >= 0 ? '+' : ''}${hours % 1 == 0 ? hours.toInt() : hours}';
    if (offset == const Duration(hours: 8)) {
      finish(zone, DiagLevel.ok, '$zoneText（北京时间）');
    } else {
      finish(
        zone,
        DiagLevel.info,
        '当前为 $zoneText；应用内课表、预约和定时任务已统一按北京时间计算',
        '系统托盘时钟等应用外的时间仍按设备时区显示。',
      );
    }

    // 2. 公网与配对服务器
    final net = add('公网连接（配对服务器）');
    try {
      final probe = await pairBroker.probe();
      final skew = probe.clockSkew(DateTime.now());
      final rtt = probe.roundTrip.inMilliseconds;
      finish(net, DiagLevel.ok, '可访问，往返 $rtt ms，公网出口 ${probe.publicIp}');
      if (skew.abs() > const Duration(minutes: 2)) {
        final clock = add('系统时钟');
        finish(
          clock,
          DiagLevel.warning,
          '本机时钟与服务器相差约 ${skew.inMinutes.abs()} 分钟',
          '开启系统的「自动设置时间」，否则 HTTPS 和定时任务可能出错。',
        );
      }
    } on PairCodeException catch (e) {
      finish(net, DiagLevel.error, e.message, '检查网络、代理或防火墙；校园网内可改用「校园网直连」。');
    }

    final mode = settings.relayMode;
    final modeItem = add('连接方式');
    if (!settings.usingRelay) {
      finish(
        modeItem,
        DiagLevel.info,
        mode == RelayConnectionMode.externalLegacy ? '外网映射（兼容模式）' : '校园网直连',
        '在校外请用「输入配对码」连接中继。',
      );
      return;
    }
    finish(
      modeItem,
      DiagLevel.ok,
      mode == RelayConnectionMode.relayP2p ? 'P2P 打洞中继' : '公网 HTTPS 中继',
    );

    final accessKey = (await storage.secret('relay_access_key')).trim();
    final base = settings.effectiveRelayBase;

    // 3. P2P 通道
    if (mode == RelayConnectionMode.relayP2p) {
      final comp = add('EasyTier 组件');
      final binary = await TunnelBinaryLocator.find(
        'easytier-core',
        customPath: settings.easytierCorePath,
        dataDir: storage.root.path,
      );
      if (binary == null) {
        finish(
          comp,
          DiagLevel.error,
          '没有找到 easytier-core',
          '使用完整安装包（自带 bin\\easytier-core.exe），或在设置中指定路径。',
        );
      } else {
        finish(comp, DiagLevel.ok, binary);
      }
      final tunnel = add('P2P 通道');
      if (!clientP2pTunnel.status.running && binary != null) {
        finish(tunnel, DiagLevel.running, '隧道未运行，正在启动');
        await restartClientP2p();
      }
      final status = await clientP2pTunnel.refreshPeers();
      final peer = _hostPeer(settings.p2pTargetVirtualIp);
      final relayNode = status.peers.any((p) => !p.isLocal);
      if (!status.running) {
        finish(
          tunnel,
          DiagLevel.error,
          status.lastError ?? status.summary,
          '点「重启隧道」；仍失败时查看隧道日志。',
        );
      } else if (peer == null) {
        finish(
          tunnel,
          DiagLevel.error,
          relayNode
              ? '已连上公网引导节点，但找不到主机 ${settings.p2pTargetVirtualIp}'
              : '还没有连上任何节点',
          relayNode
              ? '主机可能离线，或网络名称、密钥与主机不一致。请让主机重新生成配对码。'
              : '检查公网连接；若网络限制 UDP/WebSocket，可改用公网 HTTPS。',
        );
      } else {
        final lat = peer.latencyMs == null
            ? ''
            : '，延迟 ${peer.latencyMs!.round()} ms';
        finish(
          tunnel,
          peer.isP2p ? DiagLevel.ok : DiagLevel.info,
          peer.isP2p ? 'P2P 直连$lat' : '经公网服务器中转$lat',
          peer.isP2p ? '' : '直连未打通时会自动走中转，速度受服务器带宽限制，可正常使用。',
        );
      }
    }

    // 4. 中继服务
    final relay = add('中继服务');
    final (healthy, healthText) = await _relayHealth(base, accessKey);
    if (!healthy) {
      finish(
        relay,
        DiagLevel.error,
        healthText,
        mode == RelayConnectionMode.relayP2p && settings.relayBase.isNotEmpty
            ? '可在设置里切换到「公网 HTTPS」线路，或重新输入配对码。'
            : '确认主机或中继在线；网关密钥错误时请重新输入配对码。',
      );
      return;
    }
    finish(relay, DiagLevel.ok, healthText);

    // 5. 设备凭据
    final cred = add('设备凭据');
    final token = (await storage.secret('relay_token')).trim();
    if (token.isEmpty) {
      finish(cred, DiagLevel.error, '本机尚未配对', '点「输入配对码」完成配对。');
      return;
    }
    final jobsCode = await _relayStatus(base, '/v1/jobs', token, accessKey);
    if (jobsCode == 401) {
      finish(cred, DiagLevel.error, '凭据已失效或被撤销', '请在已连接的设备上生成新的配对码，再在本机输入。');
      return;
    }
    if (jobsCode != 200) {
      finish(cred, DiagLevel.warning, '无法确认（HTTP $jobsCode）');
    } else {
      finish(cred, DiagLevel.ok, connected ? '有效，已登录' : '有效');
    }

    // 6. 中继端学校会话
    final school = add('中继端学校账号');
    final code = await _relayStatus(
      base,
      '/api/c/live/list',
      token,
      accessKey,
      body: {'pageNo': 1, 'pageSize': 1},
    );
    if (code == 200) {
      finish(school, DiagLevel.ok, '可读取课表');
    } else if (code == 503) {
      finish(
        school,
        DiagLevel.error,
        '中继无法访问学校课堂服务',
        '学校会话可能已过期：在顶栏「快速配置」→「中继上的学校账号」重新登录，勾选保存密码后会自动续登。',
      );
    } else {
      finish(school, DiagLevel.warning, '无法确认（HTTP $code）');
    }
  }
}
