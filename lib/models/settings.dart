import 'live_playback.dart';

class AppSettings {
  LivePlaybackStrategy liveStrategy;
  LiveTransport liveTransport;
  bool external;
  String liveBase;
  String casBase;
  String ssoService;
  String externalHost;
  String relayBase;
  bool get usingRelay => relayBase.isNotEmpty;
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
  bool qrAuto;
  int qrInterval;
  int qrCooldown;
  String feishuAppId;
  String feishuOpenId;
  AppSettings({
    this.liveStrategy = LivePlaybackStrategy.lowLatency,
    this.liveTransport = LiveTransport.auto,
    this.external = false,
    this.liveBase = 'http://172.31.241.28:8443',
    this.casBase = 'https://cas.hfut.edu.cn',
    this.ssoService = 'http://172.31.241.28:8080/somooc/api/hgd/sso/login',
    this.externalHost = 'livelocal.cxmlbt-tec.top',
    this.relayBase = '',
    this.downloadDirectory = '',
    this.ffmpegPath = 'ffmpeg',
    this.ffprobePath = 'ffprobe',
    this.cloudflaredPath = '',
    this.asrBase = 'https://dashscope.aliyuncs.com/api/v1',
    this.asrModel = 'fun-asr',
    this.asrLanguage = 'zh',
    this.audioTargetMb = 50,
    this.qrAuto = false,
    this.qrInterval = 30,
    this.qrCooldown = 180,
    this.feishuAppId = '',
    this.feishuOpenId = '',
  });
  String get effectiveLiveBase => usingRelay
      ? relayBase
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
    'external': external,
    'liveBase': liveBase,
    'casBase': casBase,
    'ssoService': ssoService,
    'externalHost': externalHost,
    'relayBase': relayBase,
    'downloadDirectory': downloadDirectory,
    'ffmpegPath': ffmpegPath,
    'ffprobePath': ffprobePath,
    'cloudflaredPath': cloudflaredPath,
    'asrBase': asrBase,
    'asrModel': asrModel,
    'asrLanguage': asrLanguage,
    'audioTargetMb': audioTargetMb,
    'qrAuto': qrAuto,
    'qrInterval': qrInterval,
    'qrCooldown': qrCooldown,
    'feishuAppId': feishuAppId,
    'feishuOpenId': feishuOpenId,
  };
  factory AppSettings.fromJson(Map<String, dynamic> v) => AppSettings(
    liveStrategy: LivePlaybackStrategy.parse(v['liveStrategy']),
    liveTransport: LiveTransport.parse(v['liveTransport']),
    external: v['external'] == true,
    liveBase: v['liveBase'] ?? 'http://172.31.241.28:8443',
    casBase: v['casBase'] ?? 'https://cas.hfut.edu.cn',
    ssoService:
        v['ssoService'] ?? 'http://172.31.241.28:8080/somooc/api/hgd/sso/login',
    externalHost: v['externalHost'] ?? 'livelocal.cxmlbt-tec.top',
    relayBase: relayOrigin(v['relayBase'] as String? ?? '')?.origin ?? '',
    downloadDirectory: v['downloadDirectory'] ?? '',
    ffmpegPath: v['ffmpegPath'] ?? 'ffmpeg',
    ffprobePath: v['ffprobePath'] ?? 'ffprobe',
    cloudflaredPath: v['cloudflaredPath'] ?? '',
    asrBase: v['asrBase'] ?? 'https://dashscope.aliyuncs.com/api/v1',
    asrModel: v['asrModel'] ?? 'fun-asr',
    asrLanguage: v['asrLanguage'] ?? 'zh',
    audioTargetMb: v['audioTargetMb'] ?? 50,
    qrAuto: v['qrAuto'] == true,
    qrInterval: v['qrInterval'] ?? 30,
    qrCooldown: v['qrCooldown'] ?? 180,
    feishuAppId: v['feishuAppId'] ?? '',
    feishuOpenId: v['feishuOpenId'] ?? '',
  );
}

Uri? relayOrigin(String value) {
  final base = Uri.tryParse(value.trim());
  if (base == null ||
      base.scheme != 'https' ||
      base.host.isEmpty ||
      base.userInfo.isNotEmpty ||
      base.hasQuery ||
      base.hasFragment ||
      (base.path.isNotEmpty && base.path != '/')) {
    return null;
  }
  return base;
}
