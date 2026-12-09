import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../relay/tunnel_models.dart';
import 'pair_code.dart';

/// 无头 Linux（中继主机或 CLI 客户端）使用的配对码工具函数

/// 解析 systemd EnvironmentFile 风格的 `KEY=VALUE` 文件
Map<String, String> parseEnvFile(String text) {
  final values = <String, String>{};
  for (final raw in const LineSplitter().convert(text)) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    final eq = line.indexOf('=');
    if (eq <= 0) continue;
    final key = line
        .substring(0, eq)
        .trim()
        .replaceFirst(RegExp(r'^export\s+'), '');
    var value = line.substring(eq + 1).trim();
    if (value.length >= 2 &&
        ((value.startsWith('"') && value.endsWith('"')) ||
            (value.startsWith("'") && value.endsWith("'")))) {
      value = value.substring(1, value.length - 1);
    }
    values[key] = value;
  }
  return values;
}

/// 从中继主机的 EasyTier 配置读出客户端需要的 P2P 参数
class EasyTierHostInfo {
  final String networkName;
  final String networkSecret;
  final String virtualIp;
  final String peerUrl;
  const EasyTierHostInfo(
    this.networkName,
    this.networkSecret,
    this.virtualIp,
    this.peerUrl,
  );

  bool get complete =>
      networkName.isNotEmpty &&
      networkSecret.isNotEmpty &&
      virtualIp.isNotEmpty &&
      peerUrl.isNotEmpty;

  static EasyTierHostInfo parse(String toml) {
    String value(String key) {
      final match = RegExp(
        '^\\s*$key\\s*=\\s*"([^"]*)"',
        multiLine: true,
      ).firstMatch(toml);
      return match?.group(1)?.trim() ?? '';
    }

    final ip = value('ipv4').split('/').first;
    return EasyTierHostInfo(
      value('network_name'),
      value('network_secret'),
      ip,
      value('uri'),
    );
  }
}

String get homeDirectory =>
    Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '.';

/// 按顺序返回第一个存在的文件
File? firstExisting(Iterable<String> paths) {
  for (final path in paths) {
    if (path.isEmpty) continue;
    final file = File(path);
    if (file.existsSync()) return file;
  }
  return null;
}

/// 中继主机侧：用管理密钥向本机正在运行的中继申请邀请，发布配对码。
class HeadlessHostPairing {
  final int relayPort;
  final String ownerKey;
  final String accessKey;
  final String publicUrl;
  final EasyTierHostInfo? p2p;
  final int p2pTargetPort;
  final PairBrokerClient broker;

  HeadlessHostPairing({
    required this.relayPort,
    required this.ownerKey,
    required this.broker,
    this.accessKey = '',
    this.publicUrl = '',
    this.p2p,
    this.p2pTargetPort = 8765,
  });

  Future<Map<String, dynamic>> _adminInvite() async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    try {
      final request = await client.postUrl(
        Uri.parse('http://127.0.0.1:$relayPort/v1/admin/invite'),
      );
      request.headers.set('X-Relay-Owner-Key', ownerKey);
      if (accessKey.isNotEmpty) {
        request.headers.set('X-Relay-Access-Key', accessKey);
      }
      final response = await request.close().timeout(
        const Duration(seconds: 10),
      );
      final text = await utf8.decodeStream(response);
      Map<String, dynamic> data = const {};
      try {
        data = Map<String, dynamic>.from(jsonDecode(text) as Map);
      } catch (_) {}
      if (response.statusCode == 404) {
        throw const PairCodeException('本机中继版本过旧，不支持配对码，请先升级 hfut_relay');
      }
      if (response.statusCode >= 400 || data['success'] != true) {
        throw PairCodeException(
          '${data['message'] ?? '中继返回 HTTP ${response.statusCode}'}',
        );
      }
      return Map<String, dynamic>.from(data['data'] as Map);
    } on SocketException {
      throw PairCodeException(
        '连不上本机中继 127.0.0.1:$relayPort，请确认 hfut-relay 服务正在运行',
      );
    } on TimeoutException {
      throw const PairCodeException('本机中继响应超时');
    } finally {
      client.close(force: true);
    }
  }

  /// 返回 (配对码票据, 可用线路说明)
  Future<(PairTicket, List<String>)> create() async {
    final invite = await _adminInvite();
    final relayUrl = '${invite['relayUrl'] ?? ''}'.isNotEmpty
        ? '${invite['relayUrl']}'
        : publicUrl;
    final info = p2p;
    final hasP2p = info != null && info.complete;
    final https = relayUrl.startsWith('https://');
    final bundle = RelayShareBundle(
      mode: hasP2p && https ? 'dual' : (hasP2p ? 'p2p' : 'https'),
      relayUrl: https ? relayUrl : '',
      accessKey: '${invite['gatewayKey'] ?? ''}',
      p2pPeerUrl: hasP2p ? info.peerUrl : '',
      p2pNetworkName: hasP2p ? info.networkName : '',
      p2pNetworkSecret: hasP2p ? info.networkSecret : '',
      p2pTargetVirtualIp: hasP2p ? info.virtualIp : '',
      p2pTargetPort: p2pTargetPort,
      hostNodeName: Platform.localHostname,
      deviceToken: '${invite['token']}',
    );
    if (!hasP2p && !https) {
      throw const PairCodeException(
        '没有可用线路：既没有 EasyTier P2P 配置，也没有公网 HTTPS 地址',
      );
    }
    final ticket = await broker.publish(bundle.toJson(), label: 'Linux 中继主机');
    return (ticket, [if (hasP2p) 'P2P', if (https) '公网 HTTPS']);
  }
}

/// 轮询直到配对码被领取或过期；返回最终状态
Future<PairTicketStatus> waitForClaim(
  PairBrokerClient broker,
  PairTicket ticket, {
  Duration interval = const Duration(seconds: 2),
}) async {
  while (true) {
    if (DateTime.now().toUtc().isAfter(ticket.expiresAt)) {
      return const PairTicketStatus(PairTicketState.expired);
    }
    try {
      final status = await broker.status(ticket);
      if (status.state != PairTicketState.waiting) return status;
    } on PairCodeException {
      // 网络抖动，下一轮再查
    }
    await Future<void>.delayed(interval);
  }
}
