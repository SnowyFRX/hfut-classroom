import 'dart:convert';

/// EasyTier 节点角色
enum EasyTierRole { host, client }

/// EasyTier 无 TUN 隧道配置（100% 纯 Dart）
class EasyTierConfig {
  final EasyTierRole role;
  final String instanceName;
  final String networkName;
  final String networkSecret;
  final List<String> peerUrls;
  final List<String> listeners;
  final String? virtualIp;
  final String hostname;
  final String targetVirtualIp;
  final int targetPort;
  final int localForwardPort;
  final int rpcPortalPort;
  final bool noTun;
  final List<String> stunServers;

  const EasyTierConfig({
    required this.role,
    this.instanceName = 'hfut-classroom',
    required this.networkName,
    required this.networkSecret,
    this.peerUrls = const [],
    this.listeners = const [],
    this.virtualIp,
    this.hostname = 'hfut-node',
    this.targetVirtualIp = '10.144.144.10',
    this.targetPort = 8765,
    this.localForwardPort = 18766,
    this.rpcPortalPort = 15888,
    this.noTun = true,
    this.stunServers = const [],
  });

  bool get isValid {
    if (networkName.trim().isEmpty || networkSecret.trim().isEmpty) {
      return false;
    }
    if (role == EasyTierRole.host) {
      return (virtualIp ?? '').trim().isNotEmpty;
    }
    return peerUrls.isNotEmpty &&
        targetVirtualIp.trim().isNotEmpty &&
        targetPort >= 1 &&
        targetPort <= 65535 &&
        localForwardPort >= 1024 &&
        localForwardPort <= 65535;
  }
}

/// frpc 客户端代理发布配置（100% 纯 Dart）
class FrpcConfig {
  final String serverAddr;
  final int serverPort;
  final String token;
  final String proxyName;
  final int localPort;
  final int remotePort;
  final bool tlsEnable;
  final String? serverName;
  final String? trustedCaFile;

  const FrpcConfig({
    required this.serverAddr,
    this.serverPort = 7000,
    required this.token,
    this.proxyName = 'hfut-desktop-relay',
    this.localPort = 8765,
    this.remotePort = 18765,
    this.tlsEnable = false,
    this.serverName,
    this.trustedCaFile,
  });

  bool get isValid =>
      serverAddr.trim().isNotEmpty &&
      serverPort >= 1 &&
      serverPort <= 65535 &&
      localPort >= 1 &&
      localPort <= 65535 &&
      remotePort >= 1024 &&
      remotePort <= 65535;
}

/// EasyTier 对端节点实时连接状态
class TunnelPeerInfo {
  final String ipv4;
  final String hostname;
  final String cost;
  final double? latencyMs;
  final String tunnelProto;
  final String natType;
  final String version;

  const TunnelPeerInfo({
    required this.ipv4,
    required this.hostname,
    required this.cost,
    this.latencyMs,
    this.tunnelProto = '-',
    this.natType = '',
    this.version = '',
  });

  bool get isLocal => cost.trim().toLowerCase() == 'local';

  bool get isP2p => !isLocal && cost.trim().toLowerCase().contains('p2p');

  bool get isRelay =>
      !isLocal && !isP2p && cost.trim().isNotEmpty && cost.trim() != '-';

  factory TunnelPeerInfo.fromCliJson(Map<String, dynamic> json) {
    final rawLat = '${json['lat_ms'] ?? ''}'.trim();
    final lat = double.tryParse(rawLat);
    return TunnelPeerInfo(
      ipv4: '${json['ipv4'] ?? ''}'.trim(),
      hostname: '${json['hostname'] ?? ''}'.trim(),
      cost: '${json['cost'] ?? ''}'.trim(),
      latencyMs: lat,
      tunnelProto: '${json['tunnel_proto'] ?? '-'}'.trim(),
      natType: '${json['nat_type'] ?? ''}'.trim(),
      version: '${json['version'] ?? ''}'.trim(),
    );
  }

  Map<String, dynamic> toJson() => {
    'ipv4': ipv4,
    'hostname': hostname,
    'cost': cost,
    'latencyMs': latencyMs,
    'tunnelProto': tunnelProto,
    'natType': natType,
    'isP2p': isP2p,
    'isRelay': isRelay,
  };
}

/// 隧道运行状态快照
class TunnelRuntimeStatus {
  final bool running;
  final String state;
  final String summary;
  final List<TunnelPeerInfo> peers;
  final bool hasDirectP2p;
  final String? lastError;
  final List<String> logs;

  const TunnelRuntimeStatus({
    this.running = false,
    this.state = 'stopped',
    this.summary = '未启动',
    this.peers = const [],
    this.hasDirectP2p = false,
    this.lastError,
    this.logs = const [],
  });

  TunnelRuntimeStatus copyWith({
    bool? running,
    String? state,
    String? summary,
    List<TunnelPeerInfo>? peers,
    bool? hasDirectP2p,
    String? lastError,
    bool clearError = false,
    List<String>? logs,
  }) => TunnelRuntimeStatus(
    running: running ?? this.running,
    state: state ?? this.state,
    summary: summary ?? this.summary,
    peers: peers ?? this.peers,
    hasDirectP2p: hasDirectP2p ?? this.hasDirectP2p,
    lastError: clearError ? null : (lastError ?? this.lastError),
    logs: logs ?? this.logs,
  );
}

/// 主机与客户端之间一键共享的连接配置口令（`hfut-relay://v1/...`）
class RelayShareBundle {
  static const String prefix = 'hfut-relay://v1/';

  final String mode;
  final String relayUrl;
  final String accessKey;
  final String p2pPeerUrl;
  final String p2pNetworkName;
  final String p2pNetworkSecret;
  final String p2pTargetVirtualIp;
  final int p2pTargetPort;
  final String hostNodeName;
  final String deviceToken;

  const RelayShareBundle({
    this.mode = 'dual',
    this.relayUrl = '',
    this.accessKey = '',
    this.p2pPeerUrl = '',
    this.p2pNetworkName = '',
    this.p2pNetworkSecret = '',
    this.p2pTargetVirtualIp = '10.144.144.20',
    this.p2pTargetPort = 8765,
    this.hostNodeName = 'desktop-host',
    this.deviceToken = '',
  });

  bool get hasDeviceToken => deviceToken.isNotEmpty;

  Map<String, dynamic> toJson({bool includeSecrets = true}) => {
    'v': 1,
    'mode': mode,
    if (relayUrl.isNotEmpty) 'relayUrl': relayUrl,
    if (includeSecrets && accessKey.isNotEmpty) 'accessKey': accessKey,
    if (p2pPeerUrl.isNotEmpty) 'p2pPeerUrl': p2pPeerUrl,
    if (p2pNetworkName.isNotEmpty) 'p2pNetworkName': p2pNetworkName,
    if (includeSecrets && p2pNetworkSecret.isNotEmpty)
      'p2pNetworkSecret': p2pNetworkSecret,
    if (p2pTargetVirtualIp.isNotEmpty) 'p2pTargetVirtualIp': p2pTargetVirtualIp,
    'p2pTargetPort': p2pTargetPort,
    if (hostNodeName.isNotEmpty) 'hostNodeName': hostNodeName,
    if (includeSecrets && deviceToken.isNotEmpty) 'deviceToken': deviceToken,
  };

  String encode({bool includeSecrets = true}) {
    final jsonText = jsonEncode(toJson(includeSecrets: includeSecrets));
    final b64 = base64Url.encode(utf8.encode(jsonText)).replaceAll('=', '');
    return '$prefix$b64';
  }

  static RelayShareBundle? tryParse(String raw) {
    final trimmed = raw.trim();
    if (!trimmed.startsWith(prefix)) return null;
    final payload = trimmed.substring(prefix.length).trim();
    if (payload.isEmpty) return null;
    try {
      final padded = payload + '=' * ((4 - payload.length % 4) % 4);
      final decoded = jsonDecode(utf8.decode(base64Url.decode(padded)));
      if (decoded is! Map) return null;
      return fromJson(Map<String, dynamic>.from(decoded));
    } catch (_) {
      return null;
    }
  }

  static RelayShareBundle fromJson(Map<String, dynamic> map) {
    final rawPort = map['p2pTargetPort'];
    final port = rawPort is int ? rawPort : (int.tryParse('$rawPort') ?? 8765);
    return RelayShareBundle(
      mode: '${map['mode'] ?? 'dual'}',
      relayUrl: '${map['relayUrl'] ?? ''}'.trim(),
      accessKey: '${map['accessKey'] ?? ''}'.trim(),
      p2pPeerUrl: '${map['p2pPeerUrl'] ?? ''}'.trim(),
      p2pNetworkName: '${map['p2pNetworkName'] ?? ''}'.trim(),
      p2pNetworkSecret: '${map['p2pNetworkSecret'] ?? ''}'.trim(),
      p2pTargetVirtualIp: '${map['p2pTargetVirtualIp'] ?? '10.144.144.20'}'
          .trim(),
      p2pTargetPort: port.clamp(1, 65535),
      hostNodeName: '${map['hostNodeName'] ?? ''}'.trim(),
      deviceToken: '${map['deviceToken'] ?? ''}'.trim(),
    );
  }

  bool get hasP2p =>
      p2pPeerUrl.isNotEmpty &&
      p2pNetworkName.isNotEmpty &&
      p2pNetworkSecret.isNotEmpty &&
      p2pTargetVirtualIp.isNotEmpty;
}
