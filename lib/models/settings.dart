import '../pairing/pair_code.dart' show defaultPairBrokerUrl;
import 'live_playback.dart';

/// 客户端连接学校 / 中继的网络模式
enum RelayConnectionMode {
  direct,
  relayHttps,
  relayP2p,
  externalLegacy;

  static RelayConnectionMode parse(Object? raw) {
    final name = '$raw'.trim();
    for (final v in values) {
      if (v.name == name) return v;
    }
    return switch (name) {
      'relay' || 'https' => RelayConnectionMode.relayHttps,
      'p2p' || 'easytier' => RelayConnectionMode.relayP2p,
      'external' => RelayConnectionMode.externalLegacy,
      _ => RelayConnectionMode.direct,
    };
  }
}

class AppSettings {
  LivePlaybackStrategy liveStrategy;
  LiveTransport liveTransport;
  RelayConnectionMode relayMode;
  bool external;
  String liveBase;
  String casBase;
  String ssoService;
  String externalHost;
  String relayBase;

  // 隧道工具路径与 P2P 访客配置
  String easytierCorePath;
  String easytierCliPath;
  String frpcPath;
  String p2pPeerUrl;
  String p2pNetworkName;
  String p2pTargetVirtualIp;
  int p2pTargetPort;
  int p2pLocalPort;

  /// 配对码中转服务地址（默认内置公网服务器）
  String pairBrokerUrl;

  // 桌面端胖客户端（Host 模式）配置
  bool hostAutoStart;
  int hostPort;
  String hostPublicUrl;
  bool hostFrpEnabled;
  String hostFrpServer;
  int hostFrpPort;
  int hostFrpRemotePort;
  bool hostP2pEnabled;
  String hostP2pPeerUrl;
  String hostP2pNetworkName;
  String hostP2pVirtualIp;
  String hostNodeName;

  bool get usingRelay =>
      relayMode == RelayConnectionMode.relayP2p ||
      (relayMode == RelayConnectionMode.relayHttps && relayBase.isNotEmpty) ||
      (relayMode == RelayConnectionMode.direct && relayBase.isNotEmpty);

  String get effectiveRelayBase =>
      relayMode == RelayConnectionMode.relayP2p
          ? 'http://127.0.0.1:$p2pLocalPort'
          : relayBase;

  LiveTransport get effectiveLiveTransport =>
      usingRelay ? LiveTransport.hls : liveTransport;
  String downloadDirectory;
  String ffmpegPath;
  String ffprobePath;
  String cloudflaredPath;
  String asrBase;
  String asrModel;
  String asrLanguage;
  int audioTargetMb;
  int qrCooldown;

  /// 已连接中继时仍强制由本机运行全天候自动签到（一键配置选择「本机」时写入，与中继端互斥）
  bool autoSignLocal;
  AppSettings({
    this.liveStrategy = LivePlaybackStrategy.lowLatency,
    this.liveTransport = LiveTransport.auto,
    RelayConnectionMode? relayMode,
    this.external = false,
    this.liveBase = 'http://172.31.241.28:8443',
    this.casBase = 'https://cas.hfut.edu.cn',
    this.ssoService = 'http://172.31.241.28:8080/somooc/api/hgd/sso/login',
    this.externalHost = 'livelocal.cxmlbt-tec.top',
    this.relayBase = '',
    this.easytierCorePath = '',
    this.easytierCliPath = '',
    this.frpcPath = '',
    this.p2pPeerUrl = 'wss://livekit.acgzjd.cn:443/et-ws',
    this.p2pNetworkName = '',
    this.p2pTargetVirtualIp = '10.144.144.10',
    this.p2pTargetPort = 8765,
    this.p2pLocalPort = 18766,
    this.pairBrokerUrl = defaultPairBrokerUrl,
    this.hostAutoStart = false,
    this.hostPort = 8765,
    this.hostPublicUrl = '',
    this.hostFrpEnabled = false,
    this.hostFrpServer = '47.104.217.206',
    this.hostFrpPort = 7000,
    this.hostFrpRemotePort = 18765,
    this.hostP2pEnabled = true,
    this.hostP2pPeerUrl = 'wss://livekit.acgzjd.cn:443/et-ws',
    this.hostP2pNetworkName = '',
    this.hostP2pVirtualIp = '10.144.144.20',
    this.hostNodeName = 'desktop-host',
    this.downloadDirectory = '',
    this.ffmpegPath = 'ffmpeg',
    this.ffprobePath = 'ffprobe',
    this.cloudflaredPath = '',
    this.asrBase = 'https://dashscope.aliyuncs.com/api/v1',
    this.asrModel = 'fun-asr',
    this.asrLanguage = 'zh',
    this.audioTargetMb = 50,
    this.qrCooldown = 180,
    this.autoSignLocal = false,
  }) : relayMode =
           relayMode ??
           (relayBase.isNotEmpty
               ? RelayConnectionMode.relayHttps
               : (external
                     ? RelayConnectionMode.externalLegacy
                     : RelayConnectionMode.direct));
  String get effectiveLiveBase => usingRelay
      ? effectiveRelayBase
      : (external ? 'https://$externalHost:38443' : liveBase);
  String get effectiveCasBase =>
      external ? 'https://$externalHost:30443' : casBase;
  String get effectiveService => external
      ? 'https://$externalHost:38080/somooc/api/hgd/sso/login'
      : ssoService;
  String rewriteUrl(String input) {
    if (!external || usingRelay) return input;
    final uri = Uri.tryParse(input);
    if (uri == null) return input;
    if (!['172.31.241.177', '172.31.241.28'].contains(uri.host)) return input;
    if (uri.scheme == 'rtmp') {
      return uri.replace(host: externalHost, port: 31935).toString();
    }
    final port = switch (uri.port) {
      81 || 80 => 30081,
      8080 => 38080,
      8443 => 38443,
      _ => uri.port,
    };
    return uri
        .replace(scheme: 'https', host: externalHost, port: port)
        .toString();
  }

  Map<String, dynamic> toJson() => {
    'liveStrategy': liveStrategy.name,
    'liveTransport': liveTransport.name,
    'relayMode': relayMode.name,
    'external': external,
    'liveBase': liveBase,
    'casBase': casBase,
    'ssoService': ssoService,
    'externalHost': externalHost,
    'relayBase': relayBase,
    'easytierCorePath': easytierCorePath,
    'easytierCliPath': easytierCliPath,
    'frpcPath': frpcPath,
    'p2pPeerUrl': p2pPeerUrl,
    'p2pNetworkName': p2pNetworkName,
    'p2pTargetVirtualIp': p2pTargetVirtualIp,
    'p2pTargetPort': p2pTargetPort,
    'p2pLocalPort': p2pLocalPort,
    'pairBrokerUrl': pairBrokerUrl,
    'hostAutoStart': hostAutoStart,
    'hostPort': hostPort,
    'hostPublicUrl': hostPublicUrl,
    'hostFrpEnabled': hostFrpEnabled,
    'hostFrpServer': hostFrpServer,
    'hostFrpPort': hostFrpPort,
    'hostFrpRemotePort': hostFrpRemotePort,
    'hostP2pEnabled': hostP2pEnabled,
    'hostP2pPeerUrl': hostP2pPeerUrl,
    'hostP2pNetworkName': hostP2pNetworkName,
    'hostP2pVirtualIp': hostP2pVirtualIp,
    'hostNodeName': hostNodeName,
    'downloadDirectory': downloadDirectory,
    'ffmpegPath': ffmpegPath,
    'ffprobePath': ffprobePath,
    'cloudflaredPath': cloudflaredPath,
    'asrBase': asrBase,
    'asrModel': asrModel,
    'asrLanguage': asrLanguage,
    'audioTargetMb': audioTargetMb,
    'qrCooldown': qrCooldown,
    'autoSignLocal': autoSignLocal,
  };
  factory AppSettings.fromJson(Map<String, dynamic> v) {
    final parsedExternal = v['external'] == true;
    final parsedRelayBase =
        relayOrigin(v['relayBase'] as String? ?? '')?.origin ?? '';
    final parsedMode = v.containsKey('relayMode') && v['relayMode'] != null
        ? RelayConnectionMode.parse(v['relayMode'])
        : (parsedRelayBase.isNotEmpty
              ? RelayConnectionMode.relayHttps
              : (parsedExternal
                    ? RelayConnectionMode.externalLegacy
                    : RelayConnectionMode.direct));
    int portOr(Object? raw, int fallback) {
      final n = raw is int ? raw : int.tryParse('$raw');
      return (n != null && n >= 1 && n <= 65535) ? n : fallback;
    }

    return AppSettings(
      liveStrategy: LivePlaybackStrategy.parse(v['liveStrategy']),
      liveTransport: LiveTransport.parse(v['liveTransport']),
      relayMode: parsedMode,
      external: parsedExternal,
      liveBase: v['liveBase'] ?? 'http://172.31.241.28:8443',
      casBase: v['casBase'] ?? 'https://cas.hfut.edu.cn',
      ssoService:
          v['ssoService'] ?? 'http://172.31.241.28:8080/somooc/api/hgd/sso/login',
      externalHost: v['externalHost'] ?? 'livelocal.cxmlbt-tec.top',
      relayBase: parsedRelayBase,
      easytierCorePath: '${v['easytierCorePath'] ?? ''}',
      easytierCliPath: '${v['easytierCliPath'] ?? ''}',
      frpcPath: '${v['frpcPath'] ?? ''}',
      p2pPeerUrl:
          (v['p2pPeerUrl'] as String?)?.trim().isNotEmpty == true
              ? (v['p2pPeerUrl'] as String).trim()
              : 'wss://livekit.acgzjd.cn:443/et-ws',
      p2pNetworkName: '${v['p2pNetworkName'] ?? ''}',
      p2pTargetVirtualIp:
          (v['p2pTargetVirtualIp'] as String?)?.trim().isNotEmpty == true
              ? (v['p2pTargetVirtualIp'] as String).trim()
              : '10.144.144.10',
      p2pTargetPort: portOr(v['p2pTargetPort'], 8765),
      p2pLocalPort: portOr(v['p2pLocalPort'], 18766),
      pairBrokerUrl: pairBrokerOrigin(v['pairBrokerUrl']),
      hostAutoStart: v['hostAutoStart'] == true,
      hostPort: portOr(v['hostPort'], 8765),
      hostPublicUrl:
          relayOrigin(v['hostPublicUrl'] as String? ?? '')?.origin ?? '',
      hostFrpEnabled: v['hostFrpEnabled'] == true,
      hostFrpServer:
          (v['hostFrpServer'] as String?)?.trim().isNotEmpty == true
              ? (v['hostFrpServer'] as String).trim()
              : '47.104.217.206',
      hostFrpPort: portOr(v['hostFrpPort'], 7000),
      hostFrpRemotePort: portOr(v['hostFrpRemotePort'], 18765),
      hostP2pEnabled: v['hostP2pEnabled'] is bool
          ? v['hostP2pEnabled'] as bool
          : true,
      hostP2pPeerUrl:
          (v['hostP2pPeerUrl'] as String?)?.trim().isNotEmpty == true
              ? (v['hostP2pPeerUrl'] as String).trim()
              : 'wss://livekit.acgzjd.cn:443/et-ws',
      hostP2pNetworkName: '${v['hostP2pNetworkName'] ?? ''}',
      hostP2pVirtualIp:
          (v['hostP2pVirtualIp'] as String?)?.trim().isNotEmpty == true
              ? (v['hostP2pVirtualIp'] as String).trim()
              : '10.144.144.20',
      hostNodeName:
          (v['hostNodeName'] as String?)?.trim().isNotEmpty == true
              ? (v['hostNodeName'] as String).trim()
              : 'desktop-host',
      downloadDirectory: v['downloadDirectory'] ?? '',
      ffmpegPath: v['ffmpegPath'] ?? 'ffmpeg',
      ffprobePath: v['ffprobePath'] ?? 'ffprobe',
      cloudflaredPath: v['cloudflaredPath'] ?? '',
      asrBase: v['asrBase'] ?? 'https://dashscope.aliyuncs.com/api/v1',
      asrModel: v['asrModel'] ?? 'fun-asr',
      asrLanguage: v['asrLanguage'] ?? 'zh',
      audioTargetMb: v['audioTargetMb'] ?? 50,
      qrCooldown: v['qrCooldown'] ?? 180,
      autoSignLocal: v['autoSignLocal'] == true,
    );
  }
}

/// 配对中转地址允许带路径前缀（如 `https://host/rdv`），非法时回退内置地址
String pairBrokerOrigin(Object? raw) {
  final text = '${raw ?? ''}'.trim().replaceAll(RegExp(r'/+$'), '');
  final uri = Uri.tryParse(text);
  if (uri == null ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment) {
    return defaultPairBrokerUrl;
  }
  final local = uri.host == '127.0.0.1' || uri.host == 'localhost';
  if (uri.scheme == 'https' || (uri.scheme == 'http' && local)) return text;
  return defaultPairBrokerUrl;
}

Uri? relayOrigin(String value) {
  final base = Uri.tryParse(value.trim());
  if (base == null ||
      base.host.isEmpty ||
      base.userInfo.isNotEmpty ||
      base.hasQuery ||
      base.hasFragment ||
      (base.path.isNotEmpty && base.path != '/')) {
    return null;
  }
  if (base.scheme == 'https') return base;
  if (base.scheme == 'http' &&
      (base.host == '127.0.0.1' ||
          base.host == 'localhost' ||
          base.host == '::1') &&
      base.hasPort) {
    return base;
  }
  return null;
}
